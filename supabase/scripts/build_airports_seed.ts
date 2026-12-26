// Usage:
//   deno run -A supabase/scripts/build_airports_seed.ts supabase/seed/airports.csv > supabase/migrations/20261028000002_airports_seed.sql
//
// Input is the filtered OurAirports CSV (scheduled_service = yes, 4-letter ident) with the
// original columns. OurAirports has no timezone column, so tz is derived from the
// coordinates with geo-tz.
// To refresh the input from the full dataset, run with --filter:
//   deno run -A supabase/scripts/build_airports_seed.ts --filter airports_full.csv > supabase/seed/airports.csv
//
// Business airports (airports without scheduled service that private jets use) live in a second input,
// supabase/seed/airports_business.csv, picked from the full dataset by --business and turned into a migration
// by --insert (rows keyed by their real ICAO code, whatever scheduled_service says):
//   deno run -A supabase/scripts/build_airports_seed.ts --business airports_full.csv runways_full.csv supabase/seed/airports.csv > supabase/seed/airports_business.csv
//   deno run -A supabase/scripts/build_airports_seed.ts --insert supabase/seed/airports_business.csv > supabase/migrations/20261225000004_business_airports.sql
// The rule (see businessRows): not already listed, a real four-letter ICAO code (not XXXX), not closed (type or
// a name marked closed or under construction), and either a
// large or medium airport, or a small one with an IATA code and a hard runway of at least 2,000 m.
import { find } from "npm:geo-tz@8.1.2";

function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let field = "";
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { field += '"'; i++; }
      else if (c === '"') quoted = false;
      else field += c;
    } else if (c === '"') quoted = true;
    else if (c === ",") { row.push(field); field = ""; }
    else if (c === "\n" || c === "\r") {
      if (c === "\r" && text[i + 1] === "\n") i++;
      row.push(field); field = "";
      if (row.length > 1 || row[0] !== "") rows.push(row);
      row = [];
    } else field += c;
  }
  if (field !== "" || row.length) { row.push(field); rows.push(row); }
  return rows;
}

function csvLine(cells: string[]): string {
  return cells.map((c) => /[",\n\r]/.test(c) ? `"${c.replaceAll('"', '""')}"` : c).join(",");
}

const sql = (s: string | null | undefined) =>
  s === null || s === undefined || s === "" ? "null" : `'${s.replaceAll("'", "''")}'`;

const args = Deno.args;
if (args[0] === "--filter") {
  const rows = parseCsv(await Deno.readTextFile(args[1]));
  const h = rows[0];
  const ix = (n: string) => h.indexOf(n);
  const out = [csvLine(h)];
  for (const r of rows.slice(1)) {
    if (r[ix("scheduled_service")] === "yes" && /^[A-Z]{4}$/.test(r[ix("ident")])) out.push(csvLine(r));
  }
  console.log(out.join("\n"));
  Deno.exit(0);
}

const HARD = ["ASP", "CON", "BIT", "PEM", "PAV", "TAR"];
const MIN_RUNWAY_FT = 2000 / 0.3048;
const isIcao = (c: string | undefined) => /^[A-Z]{4}$/.test(c ?? "");

/** The OurAirports rows to add to the list: see the rule in the header. An IATA code a listed airport already holds is emptied. */
function businessRows(full: string[][], runways: string[][], listed: string[][]): string[][] {
  const h = full[0];
  const ix = (n: string) => h.indexOf(n);
  const lh = listed[0];
  const lx = (n: string) => lh.indexOf(n);
  const taken = new Set<string>(), takenIata = new Set<string>();
  for (const r of listed.slice(1)) {
    taken.add(r[lx("ident")]);
    if (isIcao(r[lx("icao_code")])) taken.add(r[lx("icao_code")]);
    if (r[lx("iata_code")]) takenIata.add(r[lx("iata_code")]);
  }
  const rh = runways[0];
  const longest = new Map<string, number>();
  for (const r of runways.slice(1)) {
    const surface = (r[rh.indexOf("surface")] ?? "").toUpperCase();
    if (r[rh.indexOf("closed")] === "1" || !HARD.some((k) => surface.includes(k))) continue;
    const id = r[rh.indexOf("airport_ident")];
    longest.set(id, Math.max(longest.get(id) ?? 0, Number(r[rh.indexOf("length_ft")]) || 0));
  }
  const picked: string[][] = [];
  const seen = new Set<string>();
  for (const r of full.slice(1)) {
    const code = r[ix("icao_code")], type = r[ix("type")], iata = r[ix("iata_code")];
    // Not a real airport: the placeholder code, or a name that says it is closed.
    if (code === "XXXX" || /closed|under construction/i.test(r[ix("name")])) continue;
    if (!isIcao(code) || taken.has(code) || taken.has(r[ix("ident")]) || seen.has(code)) continue;
    const big = type === "large_airport" || type === "medium_airport";
    const jetSmall = type === "small_airport" && iata !== "" && (longest.get(r[ix("ident")]) ?? 0) >= MIN_RUNWAY_FT;
    if (!big && !jetSmall) continue;
    seen.add(code);
    picked.push(r);
  }
  picked.sort((a, b) => (a[ix("icao_code")] < b[ix("icao_code")] ? -1 : 1));
  for (const r of picked) {
    const iata = r[ix("iata_code")];
    if (iata && takenIata.has(iata)) r[ix("iata_code")] = "";
    else if (iata) takenIata.add(iata);
  }
  return [h, ...picked];
}

if (args[0] === "--business") {
  const out = businessRows(
    parseCsv(await Deno.readTextFile(args[1])),
    parseCsv(await Deno.readTextFile(args[2])),
    parseCsv(await Deno.readTextFile(args[3])),
  );
  console.log(out.map(csvLine).join("\n"));
  Deno.exit(0);
}

const insertMode = args[0] === "--insert";
const rows = parseCsv(await Deno.readTextFile(insertMode ? args[1] : args[0]));
const h = rows[0];
const col = (r: string[], n: string) => r[h.indexOf(n)];

const seen = new Set<string>();
const seenIata = new Set<string>();
const values: string[] = [];
for (const r of rows.slice(1)) {
  const icao = insertMode ? col(r, "icao_code") : col(r, "ident");
  if ((!insertMode && col(r, "scheduled_service") !== "yes") || !/^[A-Z]{4}$/.test(icao) || seen.has(icao)) continue;
  const lat = Number(col(r, "latitude_deg"));
  const lon = Number(col(r, "longitude_deg"));
  if (!Number.isFinite(lat) || !Number.isFinite(lon)) continue;
  seen.add(icao);
  let iata: string | null = col(r, "iata_code") || null;
  if (iata && seenIata.has(iata)) iata = null;
  if (iata) seenIata.add(iata);
  const tz = find(lat, lon)[0] ?? null;
  values.push(
    `(${sql(icao)}, ${sql(iata)}, ${sql(col(r, "name"))}, ${sql(col(r, "municipality"))}, ${sql(col(r, "iso_country"))}, ${lat}, ${lon}, ${sql(tz)})`,
  );
}

console.log(`-- Generated by supabase/scripts/build_airports_seed.ts from supabase/seed/${insertMode ? "airports_business" : "airports"}.csv. Do not edit.`);
if (insertMode) {
  console.log("-- Airports without scheduled service that private jets use (large and medium airports, and small ones with");
  console.log("-- an IATA code and a hard runway of 2,000 m or more). Keyed by their real ICAO code; none is in the first seed.");
}
console.log("insert into airports (icao, iata, name, city, country, lat, lon, tz) values");
console.log(values.join(",\n"));
console.log("on conflict (icao) do nothing;");
