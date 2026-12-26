// Pure parser for flight confirmation emails, HTML markup (JSON-LD / microdata),
// plain/PDF text, and Apple Wallet .pkpass attachments (ZIP + pass.json + IATA BCBP).

export type SeatClass = "economy" | "premium_economy" | "business" | "first";

export interface EmailAttachment {
  filename?: string;
  contentType?: string;
  contentBase64: string;
}

export interface EmailPayload {
  subject?: string;
  html?: string;
  text?: string;
  pdfTexts?: string[];
  attachments?: EmailAttachment[];
  sentAt?: string;
}

export interface ParsedFlight {
  ident: string;
  origin?: string;
  destination?: string;
  departureDay: string; // YYYY-MM-DD
  departureTime?: string; // HH:MM
  arrivalDay?: string;
  arrivalTime?: string;
  bookingReference?: string;
  seat?: string;
  seatClass?: SeatClass;
  boardingPassBarcode?: string;
  canceled?: boolean;
  source: "json-ld" | "microdata" | "pkpass" | "text";
}

const NOT_AIRPORTS = new Set([
  "THE", "AND", "FOR", "YOU", "PNR", "REF", "VIA", "NON", "ONE", "TWO", "ALL",
  "ARE", "NOT", "PER", "OUR", "BAG", "MON", "TUE", "WED", "THU", "FRI", "SAT",
  "SUN", "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT",
  "NOV", "DEC", "USD", "EUR", "GBP", "CAD", "AUD", "JPY", "CHF", "TAX", "VAT",
  "FEE", "UTC", "GMT", "PST", "PDT", "EST", "EDT", "CST", "CDT", "CET", "BST",
  "MST", "MDT", "ETA", "ETD", "MRS", "MISS", "ADT", "CHD", "INF", "AIR", "NEW",
  "YES", "QTY", "TBA", "TBD", "ECO", "BUS", "FLT", "DEP", "ARR", "SEAT", "ROW",
  "APP", "WEB", "FAQ", "PDF", "DIR", "STD", "STA", "EMD", "TKT", "OUT", "RET",
  "AVE", "AVR", "VOL", "DES", "LES", "UNE", "AUX", "PAR", "SUR", "VON", "UND",
  "DER", "DIE", "DAS", "DEL", "LOS", "LAS", "CON",
]);

const MONTHS: Record<string, number> = {
  jan: 1, january: 1, janv: 1, janvier: 1, januar: 1, ene: 1, enero: 1,
  feb: 2, february: 2, fev: 2, "févr": 2, fevr: 2, "février": 2, fevrier: 2,
  februar: 2, febrero: 2,
  mar: 3, march: 3, mars: 3, "märz": 3, marz: 3, marzo: 3, "mär": 3,
  apr: 4, april: 4, avr: 4, avril: 4, abr: 4, abril: 4,
  may: 5, mai: 5, mayo: 5,
  jun: 6, june: 6, juin: 6, juni: 6, junio: 6,
  jul: 7, july: 7, juil: 7, juillet: 7, juli: 7, julio: 7,
  aug: 8, august: 8, "août": 8, aout: 8, ago: 8, agosto: 8,
  sep: 9, sept: 9, september: 9, septembre: 9, septiembre: 9,
  oct: 10, october: 10, octobre: 10, okt: 10, oktober: 10, octubre: 10,
  nov: 11, november: 11, novembre: 11, noviembre: 11,
  dec: 12, december: 12, "déc": 12, "décembre": 12, decembre: 12, dez: 12,
  dezember: 12, dic: 12, diciembre: 12,
};

const NON_AIRLINE_PREFIXES = new Set([
  "AM", "PM", "NO", "ID", "OR", "IN", "ON", "AT", "TO", "BY", "OF", "AS", "IS",
  "IT", "IF", "MY", "WE", "US", "SO", "DO", "GO", "UP", "AN", "BE", "HE", "ME",
]);

function pad2(n: number): string {
  return String(n).padStart(2, "0");
}

function validYmd(y: number, m: number, d: number): string | null {
  if (y < 1990 || y > 2100 || m < 1 || m > 12 || d < 1 || d > 31) return null;
  const dt = new Date(Date.UTC(y, m - 1, d));
  if (
    dt.getUTCFullYear() !== y || dt.getUTCMonth() !== m - 1 ||
    dt.getUTCDate() !== d
  ) {
    return null;
  }
  return `${y}-${pad2(m)}-${pad2(d)}`;
}

function normalizeIdent(raw: string | undefined | null): string | null {
  if (!raw) return null;
  const clean = raw.replace(/\s+/g, "").toUpperCase();
  const m = /^([A-Z]{2,3}|[A-Z][0-9]|[0-9][A-Z])0*([1-9][0-9]{0,3}[A-Z]?)$/.exec(
    clean,
  );
  if (!m) return null;
  return `${m[1]}${m[2]}`;
}

function normalizeSeat(raw: string | undefined | null): string | null {
  if (!raw) return null;
  const s = raw.trim().toUpperCase().replace(/^0+/, "");
  return /^[0-9]{1,3}[A-K]$/.test(s) ? s : null;
}

function normalizeBooking(raw: string | undefined | null): string | null {
  if (!raw) return null;
  const s = raw.trim().toUpperCase();
  return /^[A-Z0-9]{5,8}$/.test(s) && /[A-Z]/.test(s) ? s : null;
}

function normalizeAirport(raw: string | undefined | null): string | undefined {
  if (!raw) return undefined;
  const s = raw.trim().toUpperCase();
  if (/^[A-Z]{3,4}$/.test(s) && !NOT_AIRPORTS.has(s)) return s;
  return undefined;
}

export function normalizeSeatClass(
  raw: string | undefined | null,
): SeatClass | undefined {
  if (!raw) return undefined;
  const s = raw.trim().toLowerCase();
  if (s.includes("premium")) return "premium_economy";
  if (s.includes("first") || s.includes("première") || s.includes("premiere")) {
    return "first";
  }
  if (s.includes("business") || s.includes("affaires")) return "business";
  if (s.includes("economy") || s.includes("coach") || s.includes("économique")) {
    return "economy";
  }
  return undefined;
}

function compartmentToSeatClass(c: string): SeatClass | undefined {
  switch (c.toUpperCase()) {
    case "F":
    case "A":
    case "P":
      return "first";
    case "J":
    case "C":
    case "D":
    case "I":
    case "Z":
    case "R":
      return "business";
    case "W":
      return "premium_economy";
    case "":
      return undefined;
    default:
      return "economy";
  }
}

function localStamp(
  s: string,
): { day: string; time?: string } | null {
  const m =
    /(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2}))?/.exec(s);
  if (!m) return null;
  const day = validYmd(Number(m[1]), Number(m[2]), Number(m[3]));
  if (!day) return null;
  const h = m[4] !== undefined ? Number(m[4]) : NaN;
  const mi = m[5] !== undefined ? Number(m[5]) : NaN;
  const time = Number.isFinite(h) && Number.isFinite(mi) && h < 24 && mi < 60
    ? `${pad2(h)}:${pad2(mi)}`
    : undefined;
  return { day, time };
}

function decodeHtmlEntities(s: string): string {
  return s
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&apos;/gi, "'")
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&#x([0-9a-f]+);/gi, (_, h) =>
      String.fromCodePoint(parseInt(h, 16)),
    );
}

export function stripHtml(html: string): string {
  return decodeHtmlEntities(
    html
      .replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, "\n")
      .replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, "\n")
      .replace(/<\/(p|div|tr|li|h[1-6]|section|article|header|footer|br)\b[^>]*>|<br\s*\/?>/gi, "\n")
      .replace(/<\/(td|th)\b[^>]*>/gi, " ")
      .replace(/<[^>]+>/g, " "),
  )
    .replace(/[ \t]+/g, " ")
    .replace(/\n[ \t]+/g, "\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

// --- JSON-LD ---

type JsonObj = Record<string, unknown>;

function asObj(v: unknown): JsonObj | null {
  if (Array.isArray(v)) return asObj(v[0]);
  return v && typeof v === "object" ? (v as JsonObj) : null;
}

function asStr(v: unknown): string | undefined {
  if (typeof v === "string") {
    const t = v.trim();
    return t || undefined;
  }
  if (typeof v === "number" && Number.isFinite(v)) return String(v);
  return undefined;
}

function typeNames(v: unknown): string[] {
  const arr = typeof v === "string" ? [v] : Array.isArray(v) ? v : [];
  return arr
    .filter((x): x is string => typeof x === "string")
    .map((x) => x.split("/").pop() ?? x);
}

function collectReservations(root: unknown): JsonObj[] {
  const out: JsonObj[] = [];
  function walk(v: unknown, depth: number) {
    if (depth > 12 || v === null || typeof v !== "object") return;
    if (Array.isArray(v)) {
      for (const item of v) walk(item, depth + 1);
      return;
    }
    const obj = v as JsonObj;
    const types = typeNames(obj["@type"]);
    if (types.includes("FlightReservation")) {
      if (Array.isArray(obj.reservationFor)) {
        for (const leg of obj.reservationFor) {
          out.push({ ...obj, reservationFor: leg });
        }
      } else {
        out.push(obj);
      }
      return;
    }
    if (types.includes("Flight")) {
      out.push({ "@type": "FlightReservation", reservationFor: obj });
      return;
    }
    for (const [k, val] of Object.entries(obj)) {
      if (k !== "@context") walk(val, depth + 1);
    }
  }
  walk(root, 0);
  return out;
}

function flightFromReservation(
  r: JsonObj,
  source: "json-ld" | "microdata",
): ParsedFlight | null {
  const leg = asObj(r.reservationFor);
  if (!leg) return null;

  const airlineObj = asObj(leg.airline) ?? asObj(leg.provider);
  let airline = asStr(airlineObj?.iataCode) ?? asStr(leg.airline) ??
    asStr(airlineObj?.name);
  let number = asStr(leg.flightNumber);
  if (number) {
    const compact = number.replace(/\s+/g, "").toUpperCase();
    const m = /^([A-Z]{2,3}|[A-Z][0-9]|[0-9][A-Z])([0-9]{1,4}[A-Z]?)$/.exec(
      compact,
    );
    if (m) {
      if (!airline || airline.length > 3) airline = m[1];
      number = m[2];
    }
  }
  const ident = normalizeIdent(
    airline && number ? `${airline}${number}` : number ?? undefined,
  );
  if (!ident) return null;

  const depObj = asObj(leg.departureAirport);
  const arrObj = asObj(leg.arrivalAirport);
  const origin = normalizeAirport(
    asStr(depObj?.iataCode) ?? asStr(depObj?.icaoCode) ??
      asStr(leg.departureAirport),
  );
  const destination = normalizeAirport(
    asStr(arrObj?.iataCode) ?? asStr(arrObj?.icaoCode) ??
      asStr(leg.arrivalAirport),
  );

  const depText = asStr(leg.departureTime) ?? asStr(r.departureTime);
  const dep = depText ? localStamp(depText) : null;
  if (!dep) return null;

  const arrText = asStr(leg.arrivalTime);
  const arr = arrText ? localStamp(arrText) : null;

  const ticket = asObj(r.reservedTicket);
  const seatObj = asObj(ticket?.ticketedSeat);
  const seat = normalizeSeat(
    asStr(r.airplaneSeat) ?? asStr(seatObj?.seatNumber),
  ) ?? undefined;
  const seatClass = normalizeSeatClass(
    asStr(r.airplaneSeatClass) ??
      asStr(asObj(r.airplaneSeatClass)?.name) ??
      asStr(seatObj?.seatingType),
  );
  const bookingReference = normalizeBooking(
    asStr(r.reservationNumber) ?? asStr(r.reservationId),
  ) ?? undefined;
  const status = asStr(r.reservationStatus)?.toLowerCase();

  return {
    ident,
    origin,
    destination,
    departureDay: dep.day,
    departureTime: dep.time,
    arrivalDay: arr?.day,
    arrivalTime: arr?.time,
    bookingReference,
    seat,
    seatClass,
    canceled: status ? status.includes("cancel") : undefined,
    source,
  };
}

function parseJsonLd(html: string): ParsedFlight[] {
  const out: ParsedFlight[] = [];
  const re =
    /<script\b[^>]*type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  for (const m of html.matchAll(re)) {
    const raw = m[1].trim();
    if (!raw) continue;
    try {
      const parsed = JSON.parse(raw);
      for (const r of collectReservations(parsed)) {
        const f = flightFromReservation(r, "json-ld");
        if (f) out.push(f);
      }
    } catch {
      // ignore malformed JSON-LD blocks
    }
  }
  return out;
}

// --- Microdata ---

function parseAttrs(tag: string): Record<string, string> {
  const attrs: Record<string, string> = {};
  const re = /([a-zA-Z_:][-a-zA-Z0-9_:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
  for (const m of tag.matchAll(re)) {
    const name = m[1].toLowerCase();
    const val = m[2] ?? m[3] ?? m[4] ?? "";
    attrs[name] = decodeHtmlEntities(val);
  }
  return attrs;
}

function parseMicrodata(html: string): ParsedFlight[] {
  if (!/itemtype=["'][^"']*FlightReservation/i.test(html)) return [];
  const VOID_TAGS = new Set([
    "meta", "link", "br", "hr", "img", "input", "source", "track", "wbr",
  ]);
  interface ScopeFrame {
    tag: string;
    prop?: string;
    obj: JsonObj;
    isScope: boolean;
    textBuf?: string;
    attrVal?: string;
  }

  const roots: JsonObj[] = [];
  const stack: ScopeFrame[] = [];
  const tokenRe = /<(\/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>|([^<]+)/g;

  for (const m of html.matchAll(tokenRe)) {
    if (m[4] !== undefined) {
      for (let i = stack.length - 1; i >= 0; i--) {
        if (stack[i].textBuf !== undefined) {
          stack[i].textBuf += m[4];
          break;
        }
      }
      continue;
    }

    const closing = m[1] === "/";
    const tag = m[2].toLowerCase();
    const rest = m[3] ?? "";
    const selfClosing = VOID_TAGS.has(tag) || rest.trimEnd().endsWith("/");

    if (closing) {
      for (let i = stack.length - 1; i >= 0; i--) {
        if (stack[i].tag === tag) {
          const popped = stack.splice(i);
          for (let j = popped.length - 1; j >= 0; j--) {
            const frame = popped[j];
            if (!frame.isScope && frame.prop) {
              const parentScope = [...stack, ...popped.slice(0, j)]
                .reverse()
                .find((f) => f.isScope);
              if (parentScope) {
                const val = frame.attrVal ??
                  decodeHtmlEntities((frame.textBuf ?? "").trim());
                if (val) attachProp(parentScope.obj, frame.prop, val);
              }
            }
          }
          break;
        }
      }
      continue;
    }

    const attrs = parseAttrs(rest);
    const hasScope = "itemscope" in attrs;
    const prop = attrs.itemprop;

    if (hasScope) {
      const obj: JsonObj = {};
      if (attrs.itemtype) obj["@type"] = attrs.itemtype;
      const parentScope = [...stack].reverse().find((f) => f.isScope);
      if (parentScope && prop) {
        attachProp(parentScope.obj, prop, obj);
      } else {
        roots.push(obj);
      }
      if (!selfClosing) {
        stack.push({ tag, prop, obj, isScope: true });
      }
    } else if (prop) {
      const attrVal = attrs.content ?? attrs.datetime ?? attrs.href ??
        attrs.value;
      if (selfClosing) {
        const parentScope = [...stack].reverse().find((f) => f.isScope);
        if (parentScope && attrVal) attachProp(parentScope.obj, prop, attrVal);
      } else {
        stack.push({
          tag,
          prop,
          obj: {},
          isScope: false,
          textBuf: attrVal ? undefined : "",
          attrVal: attrVal || undefined,
        });
      }
    } else if (!selfClosing) {
      stack.push({ tag, obj: {}, isScope: false });
    }
  }

  const out: ParsedFlight[] = [];
  for (const r of roots) {
    for (const res of collectReservations(r)) {
      const f = flightFromReservation(res, "microdata");
      if (f) out.push(f);
    }
  }
  return out;
}

function attachProp(obj: JsonObj, prop: string, val: unknown): void {
  for (const name of prop.split(/\s+/).filter(Boolean)) {
    const existing = obj[name];
    if (existing === undefined) {
      obj[name] = val;
    } else if (Array.isArray(existing)) {
      existing.push(val);
    } else {
      obj[name] = [existing, val];
    }
  }
}

// --- Plain text / PDF text ---

function inferYear(month: number, day: number, ref: Date): number {
  const floorMs = ref.getTime() - 30 * 86_400_000;
  const floor = new Date(floorMs);
  const floorKey = floor.getUTCFullYear() * 10000 +
    (floor.getUTCMonth() + 1) * 100 + floor.getUTCDate();
  const refYear = ref.getUTCFullYear();
  for (const y of [refYear - 1, refYear, refYear + 1]) {
    if (y * 10000 + month * 100 + day >= floorKey) return y;
  }
  return refYear;
}

function findDates(text: string, ref: Date): { index: number; day: string }[] {
  const found: { index: number; day: string }[] = [];
  const add = (index: number, y: number | null, m: number, d: number) => {
    const year = y !== null ? (y < 100 ? 2000 + y : y) : inferYear(m, d, ref);
    const ymd = validYmd(year, m, d);
    if (ymd) found.push({ index, day: ymd });
  };

  for (const m of text.matchAll(/(\d{4})-(\d{2})-(\d{2})/g)) {
    add(m.index ?? 0, Number(m[1]), Number(m[2]), Number(m[3]));
  }
  for (
    const m of text.matchAll(
      /(?:^|[^\d])(\d{1,2})(?:st|nd|rd|th|er)?\.?\s+([A-Za-zÀ-ÿ]{3,9})\.?(?:,?\s+(\d{4}))?(?![A-Za-z])/g,
    )
  ) {
    const mo = MONTHS[m[2].toLowerCase()];
    if (mo) {
      add(m.index ?? 0, m[3] ? Number(m[3]) : null, mo, Number(m[1]));
    }
  }
  for (
    const m of text.matchAll(
      /(?:^|[^A-Za-z])([A-Za-zÀ-ÿ]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?![\d:])(?:,?\s+(\d{4}))?/g,
    )
  ) {
    const mo = MONTHS[m[1].toLowerCase()];
    if (mo) {
      add(m.index ?? 0, m[3] ? Number(m[3]) : null, mo, Number(m[2]));
    }
  }
  for (
    const m of text.matchAll(
      /(?:^|[^A-Za-z0-9])(\d{2})(JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC)(\d{2})?(?![A-Za-z0-9])/g,
    )
  ) {
    const mo = MONTHS[m[2].toLowerCase()];
    if (mo) add(m.index ?? 0, m[3] ? Number(m[3]) : null, mo, Number(m[1]));
  }
  for (
    const m of text.matchAll(
      /(?:^|[^\d/.])(\d{1,2})[/.](\d{1,2})[/.](\d{4})(?!\d)/g,
    )
  ) {
    const a = Number(m[1]);
    const b = Number(m[2]);
    const [d, mo] = a > 12 || b <= 12 ? [a, b] : [b, a];
    add(m.index ?? 0, Number(m[3]), mo, d);
  }
  return found.sort((a, b) => a.index - b.index);
}

function findAirports(text: string): string[] {
  const out: string[] = [];
  for (
    const m of text.matchAll(
      /(?:^|[^A-Za-z0-9])([A-Z]{3})(?![A-Za-z0-9])/g,
    )
  ) {
    const code = m[1];
    if (!NOT_AIRPORTS.has(code) && !out.includes(code)) {
      out.push(code);
      if (out.length === 2) break;
    }
  }
  return out;
}

function findTimes(text: string): string[] {
  const out: string[] = [];
  for (
    const m of text.matchAll(
      /(?:^|[^\d:])(\d{1,2})[:h]([0-5]\d)(?!\d)\s*([AaPp]\.?[Mm]\.?)?/g,
    )
  ) {
    let h = Number(m[1]);
    const ampm = m[3]?.toLowerCase();
    if (ampm) {
      if (ampm.startsWith("p") && h < 12) h += 12;
      if (ampm.startsWith("a") && h === 12) h = 0;
    }
    if (h >= 0 && h < 24) out.push(`${pad2(h)}:${m[2]}`);
  }
  return out;
}

function findSeat(text: string): string | undefined {
  const m =
    /(?:seat|si[eè]ge|sitzplatz|asiento)s?\s*(?:number|no\.?|n°)?\s*:?\s*([0-9]{1,3}[A-K])(?![A-Za-z0-9])/i
      .exec(text);
  return m ? normalizeSeat(m[1]) ?? undefined : undefined;
}

function findBooking(text: string): string | undefined {
  const m =
    /(?:booking\s+(?:reference|ref\.?|code|number)|confirmation\s+(?:code|number|#)|reservation\s+(?:code|number)|record\s+locator|pnr|r[eé]f[eé]rence\s+de\s+(?:r[eé]servation|dossier)|reference\s+de\s+reservation|num[eé]ro\s+de\s+r[eé]servation|code\s+de\s+r[eé]servation|buchungscode|buchungsnummer|c[oó]digo\s+de\s+reserva|localizador)\s*[:#]?\s*\n?\s*([A-Z0-9]{5,8})(?![A-Za-z0-9])/i
      .exec(text);
  return m ? normalizeBooking(m[1]) ?? undefined : undefined;
}

function findFlightNumbers(
  text: string,
): { ident: string; start: number; end: number }[] {
  const out: { ident: string; start: number; end: number }[] = [];
  const re =
    /(?:^|[^A-Za-z0-9])([A-Z]{2}|[A-Z]\d|\d[A-Z])\s*0*([1-9]\d{0,3}[A-Z]?)(?![A-Za-z0-9])/g;
  for (const m of text.matchAll(re)) {
    const carrier = m[1];
    if (NON_AIRLINE_PREFIXES.has(carrier)) continue;
    const prefixLen = m[0].length - m[0].trimStart().length;
    const start = (m.index ?? 0) + prefixLen;
    out.push({
      ident: `${carrier}${m[2]}`,
      start,
      end: (m.index ?? 0) + m[0].length,
    });
  }
  return out;
}

function parsePlainText(raw: string, ref: Date): ParsedFlight[] {
  const text = raw.replace(/\r/g, "\n").replace(/\u00A0/g, " ");
  const numbers = findFlightNumbers(text);
  if (numbers.length === 0) return [];
  const booking = findBooking(text);
  const window = 160;
  const segmentLimit = 700;
  const before = text.slice(Math.max(0, numbers[0].start - window), numbers[0].start);
  const dayFirst = findDates(before, ref).length > 0;

  const out: ParsedFlight[] = [];
  for (let i = 0; i < numbers.length; i++) {
    const n = numbers[i];
    const segEnd = i + 1 < numbers.length ? numbers[i + 1].start : text.length;
    const after = text.slice(n.end, Math.min(segEnd, n.end + segmentLimit));
    const prevEnd = i > 0 ? numbers[i - 1].end : 0;
    const lead = text.slice(Math.max(prevEnd, n.start - window), n.start);

    const leadDates = findDates(lead, ref);
    const afterDates = findDates(after, ref);
    const day = dayFirst
      ? (leadDates.at(-1)?.day ?? afterDates[0]?.day)
      : (afterDates[0]?.day ?? leadDates.at(-1)?.day);
    if (!day) continue;

    let codes = findAirports(after);
    if (codes.length < 2) codes = findAirports(`${lead}\n${after}`);
    if (codes.length < 2) continue;

    const times = findTimes(after);
    const canceled = /cancel/i.test(after) && !/cancellation\s+polic/i.test(after);
    out.push({
      ident: n.ident,
      origin: codes[0],
      destination: codes[1],
      departureDay: day,
      departureTime: times[0],
      arrivalTime: times[1],
      bookingReference: booking,
      seat: findSeat(after) ?? (numbers.length === 1 ? findSeat(text) : undefined),
      seatClass: normalizeSeatClass(after) ??
        (numbers.length === 1 ? normalizeSeatClass(text) : undefined),
      canceled: canceled || undefined,
      source: "text",
    });
  }
  return out;
}

// --- .pkpass (ZIP + pass.json + IATA BCBP) ---

function decodeBase64(b64: string): Uint8Array {
  const clean = b64.replace(/\s+/g, "");
  const bin = atob(clean);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

async function inflateRaw(data: Uint8Array): Promise<Uint8Array> {
  const ds = new DecompressionStream("deflate-raw");
  const out = new Response(ds.readable).arrayBuffer();
  const writer = ds.writable.getWriter();
  await writer.write(data as unknown as BufferSource);
  await writer.close();
  return new Uint8Array(await out);
}

/** Reads ZIP entries via Central Directory (supports stored & deflate-raw). */
export async function unzipEntries(
  zip: Uint8Array,
): Promise<Map<string, Uint8Array>> {
  const view = new DataView(zip.buffer, zip.byteOffset, zip.byteLength);
  const out = new Map<string, Uint8Array>();

  // Locate End of Central Directory (PK\x05\x06) scanning backwards.
  let eocd = -1;
  const minOffset = Math.max(0, zip.length - 65557);
  for (let i = zip.length - 22; i >= minOffset; i--) {
    if (view.getUint32(i, true) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) return out;

  const cdCount = view.getUint16(eocd + 10, true);
  let ptr = view.getUint32(eocd + 16, true);
  const decoder = new TextDecoder();

  for (let i = 0; i < cdCount && ptr + 46 <= zip.length; i++) {
    if (view.getUint32(ptr, true) !== 0x02014b50) break;
    const method = view.getUint16(ptr + 10, true);
    const compSize = view.getUint32(ptr + 20, true);
    const nameLen = view.getUint16(ptr + 28, true);
    const extraLen = view.getUint16(ptr + 30, true);
    const commentLen = view.getUint16(ptr + 32, true);
    const localOffset = view.getUint32(ptr + 42, true);
    const name = decoder.decode(zip.subarray(ptr + 46, ptr + 46 + nameLen));
    ptr += 46 + nameLen + extraLen + commentLen;

    if (
      localOffset + 30 > zip.length ||
      view.getUint32(localOffset, true) !== 0x04034b50
    ) continue;
    const lNameLen = view.getUint16(localOffset + 26, true);
    const lExtraLen = view.getUint16(localOffset + 28, true);
    const dataStart = localOffset + 30 + lNameLen + lExtraLen;
    if (dataStart + compSize > zip.length) continue;
    const raw = zip.subarray(dataStart, dataStart + compSize);
    if (method === 0) {
      out.set(name, raw);
    } else if (method === 8) {
      out.set(name, await inflateRaw(raw));
    }
  }
  return out;
}

function julianDayToYmd(julianDay: number, ref: Date): string | null {
  if (julianDay < 1 || julianDay > 366) return null;
  const refYear = ref.getUTCFullYear();
  let best: string | null = null;
  let bestDiff = Infinity;
  for (const y of [refYear - 1, refYear, refYear + 1]) {
    const dt = new Date(Date.UTC(y, 0, julianDay));
    if (dt.getUTCFullYear() !== y) continue; // e.g. 366 in non-leap year
    const diff = Math.abs(dt.getTime() - ref.getTime());
    if (diff < bestDiff) {
      bestDiff = diff;
      best = dt.toISOString().slice(0, 10);
    }
  }
  return best;
}

export function parseBcbp(
  raw: string,
  ref: Date,
): Omit<ParsedFlight, "source">[] {
  const text = raw.replace(/^[\r\n]+|[\r\n]+$/g, "");
  if (!text.toUpperCase().startsWith("M") || text.length < 60) return [];
  const legCount = Number(text[1]);
  if (!Number.isInteger(legCount) || legCount < 1 || legCount > 4) return [];

  let pos = 23; // 1 format + 1 legs + 20 name + 1 eticket
  const out: Omit<ParsedFlight, "source">[] = [];

  for (let i = 0; i < legCount; i++) {
    if (pos + 37 > text.length) break;
    const pnr = normalizeBooking(text.slice(pos, pos + 7)) ?? undefined;
    const from = normalizeAirport(text.slice(pos + 7, pos + 10));
    const to = normalizeAirport(text.slice(pos + 10, pos + 13));
    const carrier = text.slice(pos + 13, pos + 16).trim().toUpperCase();
    const num = text.slice(pos + 16, pos + 21).trim().toUpperCase();
    const julian = Number(text.slice(pos + 21, pos + 24).trim());
    const compartment = text.slice(pos + 24, pos + 25).trim();
    const seat = normalizeSeat(text.slice(pos + 25, pos + 29)) ?? undefined;
    // sequence (5) + passengerStatus (1) = 6 chars, then 2 hex chars for variable size
    const varHex = text.slice(pos + 35, pos + 37);
    const varSize = /^[0-9A-Fa-f]{2}$/.test(varHex) ? parseInt(varHex, 16) : 0;
    pos += 37 + varSize;

    const ident = normalizeIdent(`${carrier}${num}`);
    const departureDay = julianDayToYmd(julian, ref);
    if (ident && departureDay) {
      out.push({
        ident,
        origin: from,
        destination: to,
        departureDay,
        bookingReference: pnr,
        seat,
        seatClass: compartmentToSeatClass(compartment),
        boardingPassBarcode: text,
      });
    }
  }
  return out;
}

interface PassField {
  key?: string;
  label?: string;
  value?: unknown;
}

function collectPassFields(bp: JsonObj): PassField[] {
  const keys = [
    "headerFields",
    "primaryFields",
    "secondaryFields",
    "auxiliaryFields",
    "backFields",
  ];
  const out: PassField[] = [];
  for (const k of keys) {
    if (Array.isArray(bp[k])) {
      for (const f of bp[k] as unknown[]) {
        if (f && typeof f === "object") out.push(f as PassField);
      }
    }
  }
  return out;
}

async function parsePkpass(
  b64: string,
  ref: Date,
): Promise<ParsedFlight[]> {
  let entries: Map<string, Uint8Array>;
  try {
    entries = await unzipEntries(decodeBase64(b64));
  } catch {
    return [];
  }
  const passBytes = entries.get("pass.json");
  if (!passBytes) return [];

  let pass: JsonObj;
  try {
    pass = JSON.parse(new TextDecoder().decode(passBytes)) as JsonObj;
  } catch {
    return [];
  }

  const relevant = asStr(pass.relevantDate);
  const relStamp = relevant ? localStamp(relevant) : null;
  const effectiveRef = relStamp ? new Date(`${relStamp.day}T12:00:00Z`) : ref;

  const barcodes: JsonObj[] = [];
  if (Array.isArray(pass.barcodes)) {
    for (const b of pass.barcodes) {
      if (b && typeof b === "object") barcodes.push(b as JsonObj);
    }
  }
  if (pass.barcode && typeof pass.barcode === "object") {
    barcodes.push(pass.barcode as JsonObj);
  }

  const bp = asObj(pass.boardingPass);
  const fields = bp ? collectPassFields(bp) : [];
  const fieldVal = (match: RegExp): string | undefined => {
    for (const f of fields) {
      const k = `${f.key ?? ""} ${f.label ?? ""}`.toLowerCase();
      if (match.test(k) && f.value !== undefined && f.value !== null) {
        return String(f.value).trim();
      }
    }
    return undefined;
  };

  const passSeat = normalizeSeat(fieldVal(/seat/)) ?? undefined;
  const passBooking = normalizeBooking(
    fieldVal(/booking|pnr|confirmation|locator|record/),
  ) ?? undefined;
  const passCabin = normalizeSeatClass(fieldVal(/cabin|class/));
  const passFlight = normalizeIdent(fieldVal(/flight/));

  const out: ParsedFlight[] = [];
  for (const b of barcodes) {
    const msg = asStr(b.message);
    if (!msg) continue;
    for (const leg of parseBcbp(msg, effectiveRef)) {
      out.push({
        ...leg,
        departureTime: leg.departureTime ?? relStamp?.time,
        seat: leg.seat ?? passSeat,
        bookingReference: leg.bookingReference ?? passBooking,
        seatClass: leg.seatClass ?? passCabin,
        source: "pkpass",
      });
    }
  }

  if (out.length === 0 && passFlight && relStamp) {
    const origin = normalizeAirport(
      fieldVal(/origin|from|depart/) ??
        asStr(fields.find((f) => /^[A-Z]{3}$/.test(String(f.value ?? "")))?.value),
    );
    const destination = normalizeAirport(fieldVal(/dest|to|arriv/));
    out.push({
      ident: passFlight,
      origin,
      destination,
      departureDay: relStamp.day,
      departureTime: relStamp.time,
      seat: passSeat,
      bookingReference: passBooking,
      seatClass: passCabin,
      source: "pkpass",
    });
  }
  return out;
}

// --- Deduplication & Entrypoint ---

export function dedupeFlights(flights: ParsedFlight[]): ParsedFlight[] {
  const order: string[] = [];
  const byKey = new Map<string, ParsedFlight>();
  for (const f of flights) {
    const key = `${f.ident} ${f.departureDay}`;
    const kept = byKey.get(key);
    if (kept) {
      kept.origin ??= f.origin;
      kept.destination ??= f.destination;
      kept.departureTime ??= f.departureTime;
      kept.arrivalDay ??= f.arrivalDay;
      kept.arrivalTime ??= f.arrivalTime;
      kept.bookingReference ??= f.bookingReference;
      kept.seat ??= f.seat;
      kept.seatClass ??= f.seatClass;
      kept.boardingPassBarcode ??= f.boardingPassBarcode;
      kept.canceled = kept.canceled || f.canceled;
    } else {
      order.push(key);
      byKey.set(key, { ...f });
    }
  }
  return order.map((k) => byKey.get(k)!);
}

export async function parseEmailFlights(
  payload: EmailPayload,
  now: Date = new Date(),
): Promise<ParsedFlight[]> {
  const sent = payload.sentAt && !Number.isNaN(Date.parse(payload.sentAt))
    ? new Date(payload.sentAt)
    : now;

  const collected: ParsedFlight[] = [];

  for (const att of payload.attachments ?? []) {
    const name = (att.filename ?? "").toLowerCase();
    const ct = (att.contentType ?? "").toLowerCase();
    if (
      (name.endsWith(".pkpass") || ct.includes("vnd.apple.pkpass")) &&
      att.contentBase64
    ) {
      collected.push(...await parsePkpass(att.contentBase64, sent));
    }
  }

  if (payload.html) {
    const jsonLd = parseJsonLd(payload.html);
    if (jsonLd.length > 0) {
      collected.push(...jsonLd);
    } else {
      const micro = parseMicrodata(payload.html);
      if (micro.length > 0) collected.push(...micro);
    }
  }

  const hasStructured = collected.some((f) =>
    f.source === "json-ld" || f.source === "microdata"
  );
  if (!hasStructured) {
    const texts: string[] = [];
    if (payload.text?.trim()) texts.push(payload.text);
    else if (payload.html?.trim()) texts.push(stripHtml(payload.html));
    for (const p of payload.pdfTexts ?? []) {
      if (p.trim()) texts.push(p);
    }
    for (const t of texts) {
      collected.push(...parsePlainText(t, sent));
    }
  }

  return dedupeFlights(collected);
}
