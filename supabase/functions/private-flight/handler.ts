// The traveller's own private flight, visible to them alone. Every answer is { flight }, the flights row.
//   POST  { registration, origin, destination, departure, arrival?, aircraftType? } creates and follows it;
//         also answers created: false with the flight there is when it was already added
//   PATCH { flightId, ...the same fields } replaces them, until take-off
//   POST  { flightId, action: "took_off" | "landed" | "canceled", at?, airport? } what the traveller says
// An action does not go through process_alert: a time the traveller types makes no event and no push. The
// tracking job writes the same rows, so edits and actions are SQL functions (migration 20261225000003) that
// lock the flight, check it and change it with its track in one transaction.
// Removing a private flight is an unfollow (follow-flight). Logs carry the flight id only.
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { resolveAirport } from "../_shared/airports.ts";
import { requireUser, type TokenVerifier } from "../_shared/auth.ts";
import { ApiError, errorResponse, json } from "../_shared/errors.ts";
import { checkRate } from "../_shared/limits.ts";
import {
  cleanRegistration,
  distanceKm,
  estimateMinutes,
  type LatLon,
  privateSource,
} from "../_shared/private_flight.ts";
import type { Env } from "../_shared/providers/select.ts";

export const PRIVATE_MAX_PER_HOUR = 60;
export const PAST_MS = 12 * 3_600_000;
export const AHEAD_MS = 30 * 24 * 3_600_000;
/** The longest flight a traveller can type: it bounds how long tracking runs. */
export const MAX_FLIGHT_MS = 24 * 3_600_000;
/** A phone clock this far ahead still means now. */
export const CLOCK_SKEW_MS = 60_000;

export interface Deps {
  db: SupabaseClient;
  env: Env;
  now?: () => Date;
  verifier?: TokenVerifier;
}

type Body = Record<string, unknown>;
interface Flight {
  id: string;
  status: string;
  actual_off: string | null;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ISO =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})$/;

/** With no actual_off, a flight that has not left. */
const BEFORE_TAKE_OFF = ["scheduled", "departed", "unknown"];

const invalid = (message: string) =>
  new ApiError("invalid_request", 400, message);

export async function handler(req: Request, deps: Deps): Promise<Response> {
  try {
    if (req.method !== "POST" && req.method !== "PATCH") {
      throw new ApiError("invalid_request", 405, "POST or PATCH only");
    }
    const { userId } = await requireUser(req, deps.verifier);
    await checkRate(
      userId,
      "private-flight",
      PRIVATE_MAX_PER_HOUR,
      60,
      deps.db,
    );
    const body = (await req.json().catch(() => null) ?? {}) as Body;
    const now = (deps.now ?? (() => new Date()))();

    if (req.method === "PATCH") {
      return json({ flight: await edit(deps, userId, body, now) });
    }
    if (body.action !== undefined) {
      return json({ flight: await act(deps.db, userId, body, now) });
    }
    return json(await create(deps, userId, body, now));
  } catch (e) {
    return errorResponse(e);
  }
}

// MARK: Create and edit

interface Airport extends LatLon {
  icao: string;
  iata: string | null;
}

interface Plan {
  registration: string;
  origin: Airport;
  destination: Airport;
  out: string;
  in: string;
  /** No arrival was given: `in` is worked out from the distance. */
  estimated: boolean;
  type: string | null;
}

function instant(raw: unknown, name: string): Date {
  const at = new Date(typeof raw === "string" && ISO.test(raw) ? raw : NaN);
  // Postgres has no year 0.
  if (Number.isNaN(at.getTime()) || at.getUTCFullYear() < 1) {
    throw invalid(`${name} must be an ISO 8601 time with its zone`);
  }
  return at;
}

async function readPlan(
  db: SupabaseClient,
  body: Body,
  now: Date,
): Promise<Plan> {
  const registration = typeof body.registration === "string"
    ? cleanRegistration(body.registration)
    : null;
  if (!registration) throw invalid("Invalid registration");

  const out = instant(body.departure, "departure");
  const ahead = out.getTime() - now.getTime();
  if (ahead < -PAST_MS || ahead > AHEAD_MS) {
    throw new ApiError(
      "out_of_window",
      400,
      "departure must be from 12 hours ago to 30 days ahead",
    );
  }
  const arrival = body.arrival == null
    ? null
    : instant(body.arrival, "arrival");
  if (arrival && arrival <= out) {
    throw invalid("arrival must be after departure");
  }
  if (arrival && arrival.getTime() - out.getTime() > MAX_FLIGHT_MS) {
    throw invalid("arrival must be within 24 hours of departure");
  }

  const [origin, destination] = await Promise.all([
    loadAirport(db, body.origin),
    loadAirport(db, body.destination),
  ]);
  if (origin.icao === destination.icao) {
    throw invalid("origin and destination must differ");
  }

  let type: string | null = null;
  if (body.aircraftType != null) {
    if (typeof body.aircraftType !== "string") {
      throw invalid("Unknown aircraft type");
    }
    type = body.aircraftType.trim().toUpperCase();
    const known = await db.from("aircraft_types").select("icao_type")
      .eq("icao_type", type).maybeSingle();
    if (known.error) {
      throw new Error(`aircraft type read failed: ${known.error.message}`);
    }
    if (!known.data) throw invalid("Unknown aircraft type");
  }

  const minutes = estimateMinutes(distanceKm(origin, destination));
  return {
    registration,
    origin,
    destination,
    out: out.toISOString(),
    in: (arrival ?? new Date(out.getTime() + minutes * 60_000)).toISOString(),
    estimated: arrival === null,
    type,
  };
}

async function loadAirport(
  db: SupabaseClient,
  code: unknown,
): Promise<Airport> {
  const icao = await resolveAirport(db, code);
  const { data, error } = await db.from("airports")
    .select("icao, iata, lat, lon").eq("icao", icao).single();
  if (error) throw new Error(`airport read failed: ${error.message}`);
  return data as Airport;
}

const freshState = (env: Env) => privateSource(env) ? "waiting" : "off";

async function create(deps: Deps, userId: string, body: Body, now: Date) {
  const { db, env } = deps;
  const plan = await readPlan(db, body, now);
  const { data, error } = await db.rpc("create_private_flight", {
    p_user: userId,
    p_registration: plan.registration,
    p_origin: plan.origin.icao,
    p_destination: plan.destination.icao,
    p_out: plan.out,
    p_in: plan.in,
    p_in_estimated: plan.estimated,
    p_type: plan.type,
    p_state: freshState(env),
  });
  if (error) throw new Error(`create_private_flight failed: ${error.message}`);
  if (data.result !== "ok" && data.result !== "exists") {
    throw refusal(data.result);
  }
  return {
    flight: await loadOwn(db, userId, data.flight_id),
    created: data.result === "ok",
  };
}

async function edit(deps: Deps, userId: string, body: Body, now: Date) {
  const { db, env } = deps;
  const flight = await loadOwn(db, userId, flightIdOf(body));
  // Said before the fields are checked: an old departure would answer out_of_window instead.
  if (flight.actual_off || !BEFORE_TAKE_OFF.includes(flight.status)) {
    throw refusal("too_late");
  }
  const plan = await readPlan(db, body, now);
  return await change(db, "edit_private_flight", {
    p_user: userId,
    p_flight: flight.id,
    p_registration: plan.registration,
    p_origin: plan.origin.icao,
    p_destination: plan.destination.icao,
    p_out: plan.out,
    p_in: plan.in,
    p_in_estimated: plan.estimated,
    p_type: plan.type,
    p_state: freshState(env),
  });
}

// MARK: Actions

async function act(
  db: SupabaseClient,
  userId: string,
  body: Body,
  now: Date,
) {
  const { id } = await loadOwn(db, userId, flightIdOf(body));
  const { action } = body;
  if (action !== "took_off" && action !== "landed" && action !== "canceled") {
    throw invalid("action must be took_off, landed or canceled");
  }
  const airport = action === "landed" && body.airport != null
    ? await resolveAirport(db, body.airport)
    : null;
  return await change(db, "act_on_private_flight", {
    p_user: userId,
    p_flight: id,
    p_action: action,
    p_at: action === "canceled" ? null : saidAt(body.at, now),
    p_destination: airport,
  });
}

/** The time of an action: now when absent, never later than now. */
function saidAt(raw: unknown, now: Date): string {
  if (raw == null) return now.toISOString();
  const at = instant(raw, "at");
  if (at.getTime() > now.getTime() + CLOCK_SKEW_MS) {
    throw invalid("at is in the future");
  }
  return new Date(Math.min(at.getTime(), now.getTime())).toISOString();
}

// MARK: Rows

function flightIdOf(body: Body): string {
  if (typeof body.flightId !== "string" || !UUID.test(body.flightId)) {
    throw invalid("flightId must be a uuid");
  }
  return body.flightId;
}

/** The caller's own private flight; an airline flight and someone else's are as unknown as a missing one. */
async function loadOwn(
  db: SupabaseClient,
  userId: string,
  flightId: string,
): Promise<Flight> {
  const { data, error } = await db.from("flights").select()
    .eq("id", flightId).eq("owner_id", userId).maybeSingle();
  if (error) throw new Error(`flight read failed: ${error.message}`);
  if (!data) throw refusal("not_found");
  return data as Flight;
}

/** Runs a function of migration 20261225000003: the changed row, or its refusal as the answer it means. */
async function change(
  db: SupabaseClient,
  name: "edit_private_flight" | "act_on_private_flight",
  args: Record<string, unknown>,
): Promise<Flight> {
  const { data, error } = await db.rpc(name, args);
  if (error) throw new Error(`${name} failed: ${error.message}`);
  if (data.result !== "ok") throw refusal(data.result);
  return data.flight as Flight;
}

function refusal(result: string): Error {
  switch (result) {
    case "not_found":
      return new ApiError("not_found", 404, "Unknown flight");
    case "too_late":
      return new ApiError("invalid_request", 409, "Too late for this change");
    case "exists":
      return new ApiError(
        "duplicate_flight",
        409,
        "Another flight has this registration and departure",
      );
    case "monthly_limit":
      return new ApiError(
        "monthly_limit",
        429,
        "10 private flights in 30 days",
      );
    case "plan_limit":
      return new ApiError(
        "plan_limit",
        403,
        "Free plan allows 3 followed flights",
      );
    case "too_early":
      return invalid("at is over 12 hours before the planned departure");
    case "before_take_off":
      return invalid("at is before take-off");
    default:
      return new Error(`unknown result ${result}`);
  }
}
