// POST /email-inbound: ingests forwarded flight confirmation emails and .pkpass boarding passes,
// looks up matching flights, auto-follows them, and stores booking code / seat / pass notes.
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { secretMatches } from "../aeroapi-webhook/handler.ts";
import { ApiError, errorResponse, json } from "../_shared/errors.ts";
import { type AlertApi, ensureAlert } from "../_shared/follow.ts";
import {
  type ProviderFlight,
  rowOf,
  type StatusProvider,
} from "../_shared/providers/types.ts";
import { type EmailPayload, type ParsedFlight, parseEmailFlights } from "./parser.ts";

const DAY_MS = 86_400_000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_NOTES_LEN = 2000;

export interface Deps {
  db: SupabaseClient;
  status: Pick<StatusProvider, "flightsByIdent">;
  aero: AlertApi | null;
  secret?: () => string | undefined;
  userId?: () => string | undefined;
  now?: () => Date;
}

function extractSecret(req: Request): string {
  const auth = req.headers.get("authorization") ?? "";
  const bearer = /^Bearer\s+(.+)$/i.exec(auth)?.[1];
  if (bearer) return bearer.trim();
  return (req.headers.get("x-webhook-secret") ?? "").trim();
}

function airportMatches(
  code: string | undefined,
  iata: string | null,
  icao: string | null,
): boolean {
  if (!code) return true;
  const c = code.toUpperCase();
  return iata?.toUpperCase() === c || icao?.toUpperCase() === c;
}

function pickMatch(
  leg: ParsedFlight,
  candidates: ProviderFlight[],
): ProviderFlight | null {
  const targetMs = Date.parse(`${leg.departureDay}T12:00:00Z`);
  const valid = candidates.filter((c) => {
    if (!c.origin_icao || !c.destination_icao || !c.scheduled_out) return false;
    if (!airportMatches(leg.origin, c.origin_iata, c.origin_icao)) {
      return false;
    }
    if (
      !airportMatches(leg.destination, c.destination_iata, c.destination_icao)
    ) {
      return false;
    }
    const outMs = Date.parse(c.scheduled_out);
    return Number.isFinite(outMs) && Math.abs(outMs - targetMs) <= 36 * 3600_000;
  });
  if (valid.length === 0) return null;
  valid.sort((a, b) =>
    Math.abs(Date.parse(a.scheduled_out!) - targetMs) -
    Math.abs(Date.parse(b.scheduled_out!) - targetMs)
  );
  return valid[0];
}

function buildNotes(
  existing: string | null | undefined,
  leg: ParsedFlight,
): string | undefined {
  if (!leg.boardingPassBarcode) return undefined;
  const line = `Boarding pass (${leg.ident}): ${leg.boardingPassBarcode}`;
  if (existing?.includes(leg.boardingPassBarcode)) return undefined;
  const combined = existing?.trim() ? `${existing.trim()}\n${line}` : line;
  return combined.slice(0, MAX_NOTES_LEN);
}

export async function handler(req: Request, deps: Deps): Promise<Response> {
  try {
    if (req.method !== "POST") {
      throw new ApiError("invalid_request", 405, "POST only");
    }

    const expectedSecret = (deps.secret ?? (() =>
      Deno.env.get("EMAIL_INBOUND_SECRET")))()?.trim();
    if (!expectedSecret) {
      throw new ApiError(
        "provider_unavailable",
        503,
        "EMAIL_INBOUND_SECRET is not configured",
      );
    }

    const givenSecret = extractSecret(req);
    if (!givenSecret || !(await secretMatches(givenSecret, expectedSecret))) {
      throw new ApiError("unauthorized", 401, "Invalid webhook secret");
    }

    const body = await req.json().catch(() => null) as
      | (EmailPayload & { userId?: unknown })
      | null;
    if (!body || typeof body !== "object" || Array.isArray(body)) {
      throw new ApiError("invalid_request", 400, "Invalid JSON body");
    }

    const envUser = (deps.userId ?? (() =>
      Deno.env.get("EMAIL_INBOUND_USER_ID")))()?.trim();
    const bodyUser = typeof body.userId === "string"
      ? body.userId.trim()
      : undefined;
    const userId = envUser || bodyUser;
    if (!userId || !UUID.test(userId)) {
      throw new ApiError(
        "invalid_request",
        400,
        "Missing or invalid target userId",
      );
    }

    const now = (deps.now ?? (() => new Date()))();
    const todayUtc = now.toISOString().slice(0, 10);
    const parsed = await parseEmailFlights(body, now);

    const followed: {
      flightId: string;
      ident: string;
      departureDay: string;
      source: ParsedFlight["source"];
    }[] = [];
    const skipped: { ident: string; departureDay: string; reason: string }[] =
      [];
    const errors: { ident: string; departureDay: string; message: string }[] =
      [];

    for (const leg of parsed) {
      if (leg.canceled) {
        skipped.push({
          ident: leg.ident,
          departureDay: leg.departureDay,
          reason: "canceled",
        });
        continue;
      }
      if (leg.departureDay < todayUtc) {
        skipped.push({
          ident: leg.ident,
          departureDay: leg.departureDay,
          reason: "past",
        });
        continue;
      }

      try {
        const dayStart = Date.parse(`${leg.departureDay}T00:00:00Z`);
        const from = new Date(
          Math.max(dayStart - 2 * DAY_MS, now.getTime() - 10 * DAY_MS),
        );
        const to = new Date(dayStart + 3 * DAY_MS);
        if (from.getTime() >= to.getTime()) {
          skipped.push({
            ident: leg.ident,
            departureDay: leg.departureDay,
            reason: "out_of_window",
          });
          continue;
        }

        const candidates = await deps.status.flightsByIdent(
          leg.ident,
          from,
          to,
          leg.departureDay,
        );
        const match = pickMatch(leg, candidates);
        if (!match) {
          skipped.push({
            ident: leg.ident,
            departureDay: leg.departureDay,
            reason: "not_found",
          });
          continue;
        }
        if (match.status === "arrived" || match.status === "canceled") {
          skipped.push({
            ident: leg.ident,
            departureDay: leg.departureDay,
            reason: match.status,
          });
          continue;
        }

        const upserted = await deps.db.rpc("upsert_provider_flights", {
          p_rows: [rowOf(match)],
        });
        if (upserted.error) {
          throw new Error(`flights upsert failed: ${upserted.error.message}`);
        }
        const flightId = (upserted.data as { id: string }[] | null)?.[0]?.id;
        if (!flightId) {
          throw new Error("flights upsert returned no flight id");
        }

        const followRes = await deps.db.rpc("try_follow", {
          p_user: userId,
          p_flight: flightId,
          p_notify: null,
        });
        if (followRes.error) {
          throw new Error(`try_follow failed: ${followRes.error.message}`);
        }
        if (followRes.data === "plan_limit") {
          skipped.push({
            ident: leg.ident,
            departureDay: leg.departureDay,
            reason: "plan_limit",
          });
          continue;
        }

        try {
          await ensureAlert(deps.db, deps.aero, flightId);
        } catch (e) {
          if (followRes.data === "ok") {
            await deps.db.from("user_flights").delete()
              .eq("user_id", userId)
              .eq("flight_id", flightId);
          }
          throw e;
        }

        const patch: Record<string, string> = {};
        if (leg.bookingReference) patch.booking_code = leg.bookingReference;
        if (leg.seat) patch.seat = leg.seat;
        if (leg.seatClass) patch.seat_class = leg.seatClass;
        if (leg.boardingPassBarcode) {
          const cur = await deps.db.from("user_flights").select("notes")
            .eq("user_id", userId)
            .eq("flight_id", flightId)
            .maybeSingle();
          const nextNotes = buildNotes(
            cur.data?.notes as string | null | undefined,
            leg,
          );
          if (nextNotes) patch.notes = nextNotes;
        }
        if (Object.keys(patch).length > 0) {
          const upd = await deps.db.from("user_flights").update(patch)
            .eq("user_id", userId)
            .eq("flight_id", flightId);
          if (upd.error) {
            throw new Error(`user_flights update failed: ${upd.error.message}`);
          }
        }

        followed.push({
          flightId,
          ident: leg.ident,
          departureDay: leg.departureDay,
          source: leg.source,
        });
      } catch (e) {
        errors.push({
          ident: leg.ident,
          departureDay: leg.departureDay,
          message: e instanceof Error ? e.message : "unknown error",
        });
      }
    }

    return json({
      ok: true,
      parsed: parsed.length,
      followed,
      skipped,
      errors,
    });
  } catch (e) {
    return errorResponse(e);
  }
}
