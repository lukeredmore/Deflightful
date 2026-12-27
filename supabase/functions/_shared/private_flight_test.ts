import { assertEquals } from "jsr:@std/assert@1";
import {
  cleanRegistration,
  distanceKm,
  estimateMinutes,
  privateSource,
} from "./private_flight.ts";

Deno.test("a registration is stored in capitals with its hyphen", () => {
  assertEquals(cleanRegistration(" fhtym "), "F-HTYM");
  assertEquals(cleanRegistration("F-HTYM"), "F-HTYM");
  assertEquals(cleanRegistration("n628ts"), "N628TS");
  assertEquals(cleanRegistration("HB-JXK"), "HB-JXK");
  // The hyphen is added only where one letter of country is followed by four letters.
  assertEquals(cleanRegistration("cfabc"), "C-FABC");
  assertEquals(cleanRegistration("HBJXK"), "HBJXK");
  assertEquals(cleanRegistration("F1234"), "F1234");
});

Deno.test("anything else is no registration", () => {
  for (const s of ["A", "N1_2", "", "--", "F HTYM", "ABCDEFGHIJK"]) {
    assertEquals(cleanRegistration(s), null, s);
  }
  assertEquals(cleanRegistration("ABCDEFGHIJ"), "ABCDEFGHIJ");
});

Deno.test("distance is the great circle in km", () => {
  const cdg = { lat: 49.00896, lon: 2.554117 };
  const sfo = { lat: 37.619806, lon: -122.374821 };
  // What the SQL haversine_km answers for the same points.
  assertEquals(Math.round(distanceKm(cdg, sfo)), 8963);
  assertEquals(distanceKm(cdg, cdg), 0);
});

Deno.test("an estimate is 750 km/h plus 20 minutes", () => {
  assertEquals(estimateMinutes(750), 80);
  assertEquals(estimateMinutes(0), 20);
});

Deno.test("private tracking needs its switch, and the source's yes when hosted", () => {
  const env = (vars: Record<string, string>) => (n: string) => vars[n];
  const hosted = { SUPABASE_URL: "https://abc.supabase.co" };
  const local = { SUPABASE_URL: "http://127.0.0.1:58321" };
  const on = { PRIVATE_TRACKING: "true" };
  assertEquals(privateSource(env({ ...local })), null);
  assertEquals(privateSource(env({ ...local, PRIVATE_TRACKING: "1" })), null);
  assertEquals(privateSource(env({ ...hosted, ...on })), null);
  assertEquals(privateSource(env({ ...on })), null);
  assertEquals(
    privateSource(env({ ...hosted, ...on, ADSBLOL_COMMERCIAL: "true" })),
    "adsblol",
  );
  assertEquals(
    privateSource(env({ ...hosted, ADSBLOL_COMMERCIAL: "true" })),
    null,
  );
  assertEquals(privateSource(env({ ...local, ...on })), "adsblol");
});
