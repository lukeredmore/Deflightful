// The traveller's own private flight, visible to them alone. Every answer is { flight }, the flights row.
//   POST  { registration, origin, destination, departure, arrival?, aircraftType? } creates and follows it;
//         also answers created: false with the flight there is when it was already added
//   PATCH { flightId, ...the same fields } replaces them, until take-off
//   POST  { flightId, action: "took_off" | "landed" | "canceled", at?, airport? } what the traveller says
// Actions write the row directly, not through process_alert: a time the traveller types makes no event and
// no push. The tracking job writes the same rows, so each change repeats its conditions in the UPDATE.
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
  registration: string | null;
  status: string;
  actual_off: string | null;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ISO =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})$/;

/** Statuses before take-off (with no actual_off), and those an action may start from. */
const BEFORE_TAKE_OFF = ["scheduled", "departed", "unknown"];
const NOT_LANDED = [...BEFORE_TAKE_OFF, "en_route"];
/** Landed again: a correction of the time or the airport. */
const CAN_LAND = [...NOT_LANDED, "landed"];

const invalid = (message: string) =>
  new ApiError("invalid_request", 400, message);
const tooLate = (message: string) =>
  new ApiError("invalid_request", 409, message);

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
  if (Number.isNaN(at.getTime())) {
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
  if (data.result === "plan_limit") {
    throw new ApiError(
      "plan_limit",
      403,
      "Free plan allows 3 followed flights",
    );
  }
  if (data.result === "monthly_limit") {
    throw new ApiError("rate_limited", 429, "10 private flights in 30 days");
  }
  return {
    flight: await loadOwn(db, userId, data.flight_id),
    created: data.result === "ok",
  };
}

async function edit(deps: Deps, userId: string, body: Body, now: Date) {
  const { db, env } = deps;
  const flight = await loadOwn(db, userId, flightIdOf(body));
  refuseAfterTakeOff(flight);
  const plan = await readPlan(db, body, now);

  // The track goes first: if the second write fails, the same edit sent again finds the old registration
  // still there and resets it again. The other way round would keep following the old aircraft.
  const otherAircraft = plan.registration !== flight.registration;
  await writeTrack(
    db,
    flight.id,
    otherAircraft
      ? {
        icao24: null,
        state: freshState(env),
        last_seen_at: null,
        last_checked_at: null,
        asked_at: null,
      }
      : { asked_at: null },
  );
  if (!otherAircraft) {
    // Tracking had given up on the old times.
    const { error } = await db.from("private_flight_tracks")
      .update({ state: freshState(env) })
      .eq("flight_id", flight.id).eq("state", "done");
    if (error) throw new Error(`track write failed: ${error.message}`);
  }

  const { data, error } = await db.from("flights").update({
    ident: plan.registration,
    registration: plan.registration,
    aircraft_type: plan.type,
    origin_icao: plan.origin.icao,
    origin_iata: plan.origin.iata,
    destination_icao: plan.destination.icao,
    destination_iata: plan.destination.iata,
    scheduled_out: plan.out,
    scheduled_in: plan.estimated ? null : plan.in,
    estimated_in: plan.estimated ? plan.in : null,
    ...(otherAircraft
      ? {
        position_lat: null,
        position_lon: null,
        position_altitude_ft: null,
        position_ground_speed_kt: null,
        position_heading: null,
        position_at: null,
      }
      : {}),
    updated_at: now.toISOString(),
  }).eq("id", flight.id).eq("owner_id", userId)
    .in("status", BEFORE_TAKE_OFF).is("actual_off", null)
    .select().maybeSingle();
  if (error) throw new Error(`flight write failed: ${error.message}`);
  return data ??
    await lostRace(db, userId, flight.id, refuseAfterTakeOff);
}

// MARK: Actions

async function act(
  db: SupabaseClient,
  userId: string,
  body: Body,
  now: Date,
) {
  const flight = await loadOwn(db, userId, flightIdOf(body));
  const updated_at = now.toISOString();
  const row = () => db.from("flights");
  let write;
  let check: (f: Flight) => void;
  let track: Record<string, unknown>;

  switch (body.action) {
    case "took_off": {
      const at = saidAt(body.at, now);
      check = (f) => {
        if (!NOT_LANDED.includes(f.status)) throw tooLate("Flight is over");
      };
      write = row().update({ actual_off: at, status: "en_route", updated_at })
        .in("status", NOT_LANDED);
      track = { off_source: "entered" };
      break;
    }
    case "landed": {
      const at = saidAt(body.at, now);
      check = (f) => {
        if (!CAN_LAND.includes(f.status)) throw tooLate("Flight is over");
        if (f.actual_off && new Date(at) < new Date(f.actual_off)) {
          throw invalid("at is before take-off");
        }
      };
      const airport = body.airport == null
        ? null
        : await loadAirport(db, body.airport);
      write = row().update({
        actual_on: at,
        status: "landed",
        ...(airport
          ? { destination_icao: airport.icao, destination_iata: airport.iata }
          : {}),
        updated_at,
      }).in("status", CAN_LAND)
        .or(`actual_off.is.null,actual_off.lte.${at}`);
      track = { on_source: "entered", state: "done" };
      break;
    }
    case "canceled":
      check = refuseAfterTakeOff;
      write = row().update({ status: "canceled", updated_at })
        .in("status", BEFORE_TAKE_OFF).is("actual_off", null);
      track = { state: "done" };
      break;
    default:
      throw invalid("action must be took_off, landed or canceled");
  }

  check(flight);
  const { data, error } = await write.eq("id", flight.id)
    .eq("owner_id", userId).select().maybeSingle();
  if (error) throw new Error(`flight write failed: ${error.message}`);
  if (!data) return await lostRace(db, userId, flight.id, check);
  await writeTrack(db, flight.id, track);
  return data;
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
  if (!data) throw new ApiError("not_found", 404, "Unknown flight");
  return data as Flight;
}

function refuseAfterTakeOff(f: Flight): void {
  if (f.actual_off !== null || !BEFORE_TAKE_OFF.includes(f.status)) {
    throw tooLate("Flight has left or is over");
  }
}

/** The update matched no row: the flight changed after it was read. Says why, from the row as it is now. */
async function lostRace(
  db: SupabaseClient,
  userId: string,
  flightId: string,
  check: (f: Flight) => void,
): Promise<never> {
  check(await loadOwn(db, userId, flightId));
  throw tooLate("Flight changed meanwhile");
}

async function writeTrack(
  db: SupabaseClient,
  flightId: string,
  fields: Record<string, unknown>,
): Promise<void> {
  const { error } = await db.from("private_flight_tracks").update(fields)
    .eq("flight_id", flightId);
  if (error) throw new Error(`track write failed: ${error.message}`);
}
