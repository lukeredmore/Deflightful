import { assert, assertEquals } from "jsr:@std/assert@1";
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { handler } from "./handler.ts";
import { parseEmailFlights } from "./parser.ts";
import type { ProviderFlight } from "../_shared/providers/types.ts";

const SECRET = "test-email-inbound-secret";
const USER_ID = "11111111-1111-4111-8111-111111111111";
const NOW = new Date("2027-03-10T12:00:00Z");

/** Builds a real deflated ZIP archive in memory (with Central Directory) for .pkpass tests. */
async function buildZip(files: Record<string, string>): Promise<string> {
  const enc = new TextEncoder();
  const parts: Uint8Array[] = [];
  const cds: Uint8Array[] = [];
  let offset = 0;

  for (const [name, content] of Object.entries(files)) {
    const nameBytes = enc.encode(name);
    const raw = enc.encode(content);
    const cs = new CompressionStream("deflate-raw");
    const compBuf = new Response(cs.readable).arrayBuffer();
    const writer = cs.writable.getWriter();
    await writer.write(raw);
    await writer.close();
    const comp = new Uint8Array(await compBuf);

    const lh = new Uint8Array(30 + nameBytes.length);
    const lv = new DataView(lh.buffer);
    lv.setUint32(0, 0x04034b50, true);
    lv.setUint16(4, 20, true);
    lv.setUint16(8, 8, true); // deflate
    lv.setUint32(18, comp.length, true);
    lv.setUint32(22, raw.length, true);
    lv.setUint16(26, nameBytes.length, true);
    lh.set(nameBytes, 30);

    const cd = new Uint8Array(46 + nameBytes.length);
    const cv = new DataView(cd.buffer);
    cv.setUint32(0, 0x02014b50, true);
    cv.setUint16(4, 20, true);
    cv.setUint16(6, 20, true);
    cv.setUint16(10, 8, true);
    cv.setUint32(20, comp.length, true);
    cv.setUint32(24, raw.length, true);
    cv.setUint16(28, nameBytes.length, true);
    cv.setUint32(42, offset, true);
    cd.set(nameBytes, 46);

    parts.push(lh, comp);
    cds.push(cd);
    offset += lh.length + comp.length;
  }

  const cdSize = cds.reduce((s, c) => s + c.length, 0);
  const eocd = new Uint8Array(22);
  const ev = new DataView(eocd.buffer);
  ev.setUint32(0, 0x06054b50, true);
  ev.setUint16(8, cds.length, true);
  ev.setUint16(10, cds.length, true);
  ev.setUint32(12, cdSize, true);
  ev.setUint32(16, offset, true);

  const total = offset + cdSize + eocd.length;
  const out = new Uint8Array(total);
  let ptr = 0;
  for (const p of [...parts, ...cds, eocd]) {
    out.set(p, ptr);
    ptr += p.length;
  }
  let bin = "";
  for (const b of out) bin += String.fromCharCode(b);
  return btoa(bin);
}

interface MockState {
  flights: Map<string, { id: string; provider_id: string; alert_id: number | null; status: string; scheduled_out: string | null; origin_icao: string | null }>;
  userFlights: Map<string, Record<string, unknown>>;
  planLimit?: boolean;
}

function fakeDb(state: MockState): SupabaseClient {
  return {
    rpc(fn: string, args: Record<string, unknown>) {
      if (fn === "upsert_provider_flights") {
        const rows = args.p_rows as ProviderFlight[];
        const saved = rows.map((r) => {
          const existing = state.flights.get(r.provider_id);
          const id = existing?.id ?? crypto.randomUUID();
          state.flights.set(r.provider_id, {
            id,
            provider_id: r.provider_id,
            alert_id: existing?.alert_id ?? null,
            status: r.status,
            scheduled_out: r.scheduled_out,
            origin_icao: r.origin_icao,
          });
          return { id, ...r };
        });
        return Promise.resolve({ data: saved, error: null });
      }
      if (fn === "try_follow") {
        if (state.planLimit) return Promise.resolve({ data: "plan_limit", error: null });
        const key = `${args.p_user}:${args.p_flight}`;
        const existed = state.userFlights.has(key);
        if (!existed) {
          state.userFlights.set(key, {
            user_id: args.p_user,
            flight_id: args.p_flight,
            notes: null,
          });
        }
        return Promise.resolve({ data: existed ? "already" : "ok", error: null });
      }
      return Promise.resolve({ data: null, error: { message: `unknown rpc ${fn}` } });
    },
    from(table: string) {
      if (table === "flights") {
        const ctx: { id?: string; isNullAlert?: boolean } = {};
        const q = {
          select() { return q; },
          eq(col: string, val: string) {
            if (col === "id") ctx.id = val;
            return q;
          },
          is(col: string, val: unknown) {
            if (col === "alert_id" && val === null) ctx.isNullAlert = true;
            return q;
          },
          maybeSingle() {
            const found = [...state.flights.values()].find((f) => f.id === ctx.id) ?? null;
            return Promise.resolve({ data: found, error: null });
          },
          update(patch: Record<string, unknown>) {
            return {
              eq(col: string, val: string) {
                if (col === "id") ctx.id = val;
                return this;
              },
              is() { return this; },
              select() {
                const found = [...state.flights.values()].find((f) => f.id === ctx.id);
                if (found && "alert_id" in patch) {
                  found.alert_id = patch.alert_id as number | null;
                }
                return Promise.resolve({ data: found ? [{ id: found.id }] : [], error: null });
              },
            };
          },
        };
        return q;
      }
      if (table === "airports") {
        const q = {
          select() { return q; },
          eq() { return q; },
          maybeSingle() { return Promise.resolve({ data: { tz: "Europe/Paris" }, error: null }); },
        };
        return q;
      }
      if (table === "user_flights") {
        const ctx: { userId?: string; flightId?: string } = {};
        const q = {
          select() { return q; },
          eq(col: string, val: string) {
            if (col === "user_id") ctx.userId = val;
            if (col === "flight_id") ctx.flightId = val;
            return q;
          },
          maybeSingle() {
            const row = state.userFlights.get(`${ctx.userId}:${ctx.flightId}`) ?? null;
            return Promise.resolve({ data: row, error: null });
          },
          update(patch: Record<string, unknown>) {
            const upd = {
              eq(col: string, val: string) {
                if (col === "user_id") ctx.userId = val;
                if (col === "flight_id") ctx.flightId = val;
                return upd;
              },
              then(resolve: (v: unknown) => void) {
                const key = `${ctx.userId}:${ctx.flightId}`;
                const row = state.userFlights.get(key);
                if (row) Object.assign(row, patch);
                resolve({ data: null, error: null });
              },
            };
            return upd;
          },
          delete() {
            const del = {
              eq(col: string, val: string) {
                if (col === "user_id") ctx.userId = val;
                if (col === "flight_id") ctx.flightId = val;
                return del;
              },
              then(resolve: (v: unknown) => void) {
                state.userFlights.delete(`${ctx.userId}:${ctx.flightId}`);
                resolve({ data: null, error: null });
              },
            };
            return del;
          },
        };
        return q;
      }
      throw new Error(`unexpected table ${table}`);
    },
  } as unknown as SupabaseClient;
}

function providerFlight(over: Partial<ProviderFlight> = {}): ProviderFlight {
  return {
    provider_id: "AFR84-20270314-CDG-SFO",
    ident: "AF84",
    operator: "AFR",
    origin_icao: "LFPG",
    origin_iata: "CDG",
    destination_icao: "KSFO",
    destination_iata: "SFO",
    status: "scheduled",
    scheduled_out: "2027-03-14T10:15:00Z",
    scheduled_in: "2027-03-14T22:40:00Z",
    estimated_out: null,
    estimated_in: null,
    scheduled_off: null,
    scheduled_on: null,
    estimated_off: null,
    estimated_on: null,
    actual_out: null,
    actual_off: null,
    actual_on: null,
    actual_in: null,
    gate_origin: null,
    gate_destination: null,
    terminal_origin: null,
    terminal_destination: null,
    baggage_belt: null,
    aircraft_type: "B77W",
    registration: null,
    updated_at: "2027-03-10T12:00:00Z",
    ...over,
  };
}

Deno.test("auth: missing secret env -> 503, bad secret -> 401, non-POST -> 405", async () => {
  const db = fakeDb({ flights: new Map(), userFlights: new Map() });
  const status = { flightsByIdent: () => Promise.resolve([]) };

  const res503 = await handler(
    new Request("http://localhost/email-inbound", {
      method: "POST",
      headers: { authorization: `Bearer ${SECRET}` },
      body: "{}",
    }),
    { db, status, aero: null, secret: () => undefined, userId: () => USER_ID },
  );
  assertEquals(res503.status, 503);

  const res401 = await handler(
    new Request("http://localhost/email-inbound", {
      method: "POST",
      headers: { "x-webhook-secret": "wrong" },
      body: "{}",
    }),
    { db, status, aero: null, secret: () => SECRET, userId: () => USER_ID },
  );
  assertEquals(res401.status, 401);

  const res405 = await handler(
    new Request("http://localhost/email-inbound", { method: "GET" }),
    { db, status, aero: null, secret: () => SECRET, userId: () => USER_ID },
  );
  assertEquals(res405.status, 405);

  const res400 = await handler(
    new Request("http://localhost/email-inbound", {
      method: "POST",
      headers: { "x-webhook-secret": SECRET },
      body: JSON.stringify({ text: "hello" }),
    }),
    { db, status, aero: null, secret: () => SECRET, userId: () => undefined },
  );
  assertEquals(res400.status, 400);
});

Deno.test("parser: JSON-LD FlightReservation with multi-leg & seat/cabin/PNR", async () => {
  const html = `
    <html><head>
      <script type="application/ld+json">
      {
        "@context": "http://schema.org",
        "@type": "FlightReservation",
        "reservationNumber": "ABC123",
        "airplaneSeat": "14A",
        "airplaneSeatClass": "Business",
        "reservationFor": [
          {
            "@type": "Flight",
            "flightNumber": "AF84",
            "airline": { "@type": "Airline", "iataCode": "AF" },
            "departureAirport": { "@type": "Airport", "iataCode": "CDG" },
            "arrivalAirport": { "@type": "Airport", "iataCode": "SFO" },
            "departureTime": "2027-03-14T10:15:00+01:00"
          },
          {
            "@type": "Flight",
            "flightNumber": "123",
            "airline": { "@type": "Airline", "iataCode": "UA" },
            "departureAirport": { "@type": "Airport", "iataCode": "SFO" },
            "arrivalAirport": { "@type": "Airport", "iataCode": "LAX" },
            "departureTime": "2027-03-14T15:30:00-07:00"
          }
        ]
      }
      </script>
    </head></html>`;

  const flights = await parseEmailFlights({ html }, NOW);
  assertEquals(flights.length, 2);
  assertEquals(flights[0].ident, "AF84");
  assertEquals(flights[0].origin, "CDG");
  assertEquals(flights[0].destination, "SFO");
  assertEquals(flights[0].departureDay, "2027-03-14");
  assertEquals(flights[0].bookingReference, "ABC123");
  assertEquals(flights[0].seat, "14A");
  assertEquals(flights[0].seatClass, "business");
  assertEquals(flights[0].source, "json-ld");

  assertEquals(flights[1].ident, "UA123");
  assertEquals(flights[1].origin, "SFO");
  assertEquals(flights[1].destination, "LAX");
});

Deno.test("parser: microdata FlightReservation", async () => {
  const html = `
    <div itemscope itemtype="http://schema.org/FlightReservation">
      <meta itemprop="reservationNumber" content="XYZ9KL" />
      <meta itemprop="airplaneSeat" content="23C" />
      <div itemprop="reservationFor" itemscope itemtype="http://schema.org/Flight">
        <span itemprop="airline" itemscope itemtype="http://schema.org/Airline">
          <meta itemprop="iataCode" content="DL" />
        </span>
        <span itemprop="flightNumber">405</span>
        <div itemprop="departureAirport" itemscope itemtype="http://schema.org/Airport">
          <meta itemprop="iataCode" content="JFK" />
        </div>
        <div itemprop="arrivalAirport" itemscope itemtype="http://schema.org/Airport">
          <meta itemprop="iataCode" content="LHR" />
        </div>
        <time itemprop="departureTime" datetime="2027-04-02T19:00:00-04:00"></time>
      </div>
    </div>`;

  const flights = await parseEmailFlights({ html }, NOW);
  assertEquals(flights.length, 1);
  assertEquals(flights[0].ident, "DL405");
  assertEquals(flights[0].origin, "JFK");
  assertEquals(flights[0].destination, "LHR");
  assertEquals(flights[0].departureDay, "2027-04-02");
  assertEquals(flights[0].bookingReference, "XYZ9KL");
  assertEquals(flights[0].seat, "23C");
  assertEquals(flights[0].source, "microdata");
});

Deno.test("parser: plain text + PDF text + deduplication + canceled/past detection", async () => {
  const text = `
    Booking reference: Q1W2E3
    Sun 14 Mar 2027 · AF 84 · Paris (CDG) 10:15 -> San Francisco (SFO) 12:40
    Seat: 21F · Premium Economy
  `;
  const pdfTexts = [
    `Confirmation code: Q1W2E3\nAF 84 14 Mar 2027 CDG SFO 10:15 12:40`,
    `Mon 01 Mar 2027 · BA 117 · LHR JFK 08:20 11:15`,
  ];

  const flights = await parseEmailFlights({ text, pdfTexts }, NOW);
  assertEquals(flights.length, 2);
  assertEquals(flights[0].ident, "AF84");
  assertEquals(flights[0].seat, "21F");
  assertEquals(flights[0].seatClass, "premium_economy");
  assertEquals(flights[0].bookingReference, "Q1W2E3");
  assertEquals(flights[1].ident, "BA117");
  assertEquals(flights[1].departureDay, "2027-03-01");
});

Deno.test("handler: real ZIP .pkpass with BCBP M1 auto-follows and updates user_flights", async () => {
  // 2027-03-14 is Julian day 073 (31 Jan + 28 Feb + 14 Mar = 73).
  const bcbp = "M1DESMARAIS/LUC       EABC123 CDGSFOAF 0084 073J014A0012 100";
  const passJson = JSON.stringify({
    formatVersion: 1,
    relevantDate: "2027-03-14T10:15:00+01:00",
    barcodes: [{
      format: "PKBarcodeFormatAztec",
      message: bcbp,
      messageEncoding: "iso-8859-1",
    }],
    boardingPass: { transitType: "PKTransitTypeAir" },
  });
  const pkpassB64 = await buildZip({ "pass.json": passJson });

  const state: MockState = { flights: new Map(), userFlights: new Map() };
  const db = fakeDb(state);
  const aeroCalls: string[] = [];
  const res = await handler(
    new Request("http://localhost/email-inbound", {
      method: "POST",
      headers: { authorization: `Bearer ${SECRET}` },
      body: JSON.stringify({
        subject: "Your Air France boarding pass",
        attachments: [{
          filename: "boarding-pass.pkpass",
          contentType: "application/vnd.apple.pkpass",
          contentBase64: pkpassB64,
        }],
        sentAt: "2027-03-10T12:00:00Z",
        userId: USER_ID,
      }),
    }),
    {
      db,
      status: {
        flightsByIdent: () => Promise.resolve([providerFlight()]),
      },
      aero: {
        createAlert(ident) {
          aeroCalls.push(ident);
          return Promise.resolve(999);
        },
        deleteAlert: () => Promise.resolve(),
      },
      secret: () => SECRET,
      now: () => NOW,
    },
  );

  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.ok, true);
  assertEquals(body.parsed, 1);
  assertEquals(body.followed.length, 1);
  assertEquals(body.followed[0].ident, "AF84");
  assertEquals(body.followed[0].source, "pkpass");
  assertEquals(aeroCalls, ["AFR84"]);

  const uf = [...state.userFlights.values()][0];
  assertEquals(uf.booking_code, "ABC123");
  assertEquals(uf.seat, "14A");
  assertEquals(uf.seat_class, "business");
  assert(String(uf.notes).includes(bcbp));
});

Deno.test("handler: skips past & canceled legs and handles plan_limit gracefully", async () => {
  const state: MockState = {
    flights: new Map(),
    userFlights: new Map(),
    planLimit: true,
  };
  const db = fakeDb(state);
  const html = `
    <script type="application/ld+json">
    [
      {
        "@type": "FlightReservation",
        "reservationNumber": "PAST01",
        "reservationFor": {
          "@type": "Flight",
          "flightNumber": "AF84",
          "departureAirport": { "iataCode": "CDG" },
          "arrivalAirport": { "iataCode": "SFO" },
          "departureTime": "2027-03-01T10:15:00Z"
        }
      },
      {
        "@type": "FlightReservation",
        "reservationNumber": "CANC01",
        "reservationStatus": "http://schema.org/ReservationCancelled",
        "reservationFor": {
          "@type": "Flight",
          "flightNumber": "AF85",
          "departureAirport": { "iataCode": "SFO" },
          "arrivalAirport": { "iataCode": "CDG" },
          "departureTime": "2027-03-20T10:15:00Z"
        }
      },
      {
        "@type": "FlightReservation",
        "reservationNumber": "FUT001",
        "reservationFor": {
          "@type": "Flight",
          "flightNumber": "AF84",
          "departureAirport": { "iataCode": "CDG" },
          "arrivalAirport": { "iataCode": "SFO" },
          "departureTime": "2027-03-14T10:15:00Z"
        }
      }
    ]
    </script>`;

  const res = await handler(
    new Request("http://localhost/email-inbound", {
      method: "POST",
      headers: { "x-webhook-secret": SECRET },
      body: JSON.stringify({ html }),
    }),
    {
      db,
      status: { flightsByIdent: () => Promise.resolve([providerFlight()]) },
      aero: null,
      secret: () => SECRET,
      userId: () => USER_ID,
      now: () => NOW,
    },
  );

  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.followed.length, 0);
  assertEquals(body.skipped, [
    { ident: "AF84", departureDay: "2027-03-01", reason: "past" },
    { ident: "AF85", departureDay: "2027-03-20", reason: "canceled" },
    { ident: "AF84", departureDay: "2027-03-14", reason: "plan_limit" },
  ]);
  assertEquals(body.errors, []);
});
