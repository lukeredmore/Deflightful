// Rules of a private flight the server applies: the registration as stored, the estimated arrival, and
// whether a tracking source may be asked (spec docs/superpowers/specs/2026-12-25-private-jet-own-flight-design.md).
import { type Env, isProduction, licensed } from "./providers/select.ts";

export interface LatLon {
  lat: number;
  lon: number;
}

/**
 * Capitals, 2 to 10 letters, digits or hyphens; null for anything else. The hyphen matters to the
 * tracking source, so it is added where one country letter is followed by four letters (FHTYM is F-HTYM).
 */
export function cleanRegistration(raw: string): string | null {
  const s = raw.trim().toUpperCase();
  if (!/^[A-Z0-9][A-Z0-9-]{0,8}[A-Z0-9]$/.test(s)) return null;
  return /^[FGDCI][A-Z]{4}$/.test(s) ? `${s[0]}-${s.slice(1)}` : s;
}

/** Great circle distance, with the earth radius of the SQL haversine_km. */
export function distanceKm(a: LatLon, b: LatLon): number {
  const rad = (deg: number) => deg * Math.PI / 180;
  const h = Math.sin(rad(b.lat - a.lat) / 2) ** 2 +
    Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) *
      Math.sin(rad(b.lon - a.lon) / 2) ** 2;
  return 2 * 6371 * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** Minutes for a distance at 750 km/h, plus 20 for the climb and the approach. */
export function estimateMinutes(km: number): number {
  return Math.round(km / 750 * 60) + 20;
}

/**
 * The source that may track private flights, null for none: PRIVATE_TRACKING turns it on, and the hosted
 * project also needs adsb.lol's written yes to commercial use (ADSBLOL_COMMERCIAL).
 */
export function privateSource(env: Env): "adsblol" | null {
  if (env("PRIVATE_TRACKING") !== "true") return null;
  return licensed("adsblol", env) || !isProduction(env) ? "adsblol" : null;
}
