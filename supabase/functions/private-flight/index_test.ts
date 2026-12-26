import { assertEquals } from "jsr:@std/assert@1";
import {
  fakeVerifier,
  insertPrivateFlight,
  loadIndexHandler,
  makeUser,
  test,
  testDb,
  trackFlightId,
} from "../_shared/test_util.ts";
import { distanceKm, estimateMinutes } from "../_shared/private_flight.ts";
import { handler } from "./handler.ts";

const db = await testDb();
const NOW = new Date("2026-12-25T15:00:00Z");
const HOUR = 3_600_000;
const iso = (ms: number) => new Date(NOW.getTime() + ms).toISOString();

const TRACKING: Record<string, string> = {
  PRIVATE_TRACKING: "true",
  SUPABASE_URL: "http://127.0.0.1:58321",
};
const deps = (vars: Record<string, string> = TRACKING) => ({
  db,
  env: (n: string) => vars[n],
  now: () => NOW,
  verifier: fakeVerifier,
});

const FORM = {
  registration: "fhtym",
  origin: "LFPG",
  destination: "KSFO",
  departure: iso(3 * HOUR),
};

function send(
  method: string,
  user: string | null,
  body: unknown,
  d = deps(),
): Promise<Response> {
  return handler(
    new Request("http://localhost/private-flight", {
      method,
      headers: user ? { authorization: `Bearer ${user}` } : {},
      body: JSON.stringify(body),
    }),
    d,
  );
}

async function refused(res: Response, status: number, code: string) {
  const body = await res.json();
  assertEquals([res.status, body.error?.code], [status, code]);
}

async function ok(res: Response) {
  const body = await res.json();
  assertEquals(res.status, 200, JSON.stringify(body));
  return body;
}

/** An instant as the database writes it, in one form. */
const t = (v: string | null) => v && new Date(v).toISOString();

async function flightOf(id: string) {
  const r = await db.from("flights").select().eq("id", id).single();
  if (r.error) throw r.error;
  return r.data;
}
async function trackOf(id: string) {
  const r = await db.from("private_flight_tracks").select().eq("flight_id", id)
    .single();
  if (r.error) throw r.error;
  return r.data;
}
async function setTrack(id: string, over: Record<string, unknown>) {
  const r = await db.from("private_flight_tracks").update(over).eq(
    "flight_id",
    id,
  );
  if (r.error) throw r.error;
}
async function eventsOf(id: string) {
  const r = await db.from("flight_events").select("id").eq("flight_id", id);
  if (r.error) throw r.error;
  return r.data;
}
/** A private flight of `user` that leaves at 14:00, an hour before NOW. */
const leaving = (user: string, over: Record<string, unknown> = {}) =>
  insertPrivateFlight(db, user, {
    scheduled_out: iso(-HOUR),
    scheduled_in: iso(HOUR),
    ...over,
  });
const EN_ROUTE = { status: "en_route", actual_off: iso(-50 * 60_000) };

// MARK: Create

test(db, "create without an arrival estimates it", async () => {
  const a = await makeUser(db);
  const { flight, created } = await ok(await send("POST", a, FORM));
  assertEquals(created, true);
  const km = distanceKm({ lat: 49.00896, lon: 2.554117 }, {
    lat: 37.619806,
    lon: -122.374821,
  });
  assertEquals(
    t(flight.estimated_in),
    iso(3 * HOUR + estimateMinutes(km) * 60_000),
  );
  assertEquals(flight.scheduled_in, null);
  assertEquals(t(flight.scheduled_out), FORM.departure);
  assertEquals(
    [flight.owner_id, flight.ident, flight.registration, flight.status],
    [a, "F-HTYM", "F-HTYM", "scheduled"],
  );
  assertEquals([flight.origin_iata, flight.destination_iata], ["CDG", "SFO"]);
  assertEquals(flight.aircraft_type, null);
  const uf = await db.from("user_flights").select("user_id").eq(
    "flight_id",
    flight.id,
  );
  assertEquals(uf.data, [{ user_id: a }]);
});

test(db, "create with an arrival keeps it as planned", async () => {
  const a = await makeUser(db);
  const { flight } = await ok(
    await send("POST", a, {
      ...FORM,
      origin: "cdg",
      arrival: iso(14 * HOUR),
      aircraftType: "glf6",
    }),
  );
  assertEquals(t(flight.scheduled_in), iso(14 * HOUR));
  assertEquals(flight.estimated_in, null);
  assertEquals([flight.origin_icao, flight.aircraft_type], ["LFPG", "GLF6"]);
});

test(db, "tracking waits with a source and is off without one", async () => {
  const a = await makeUser(db);
  const on = await ok(await send("POST", a, FORM));
  assertEquals((await trackOf(on.flight.id)).state, "waiting");
  const off = await ok(
    await send("POST", a, { ...FORM, registration: "N628TS" }, deps({})),
  );
  assertEquals((await trackOf(off.flight.id)).state, "off");
});

const INVALID: [string, Record<string, unknown>][] = [
  ["bad registration", { registration: "N1_2" }],
  ["no registration", { registration: undefined }],
  ["unknown airport", { origin: "ZZZZ" }],
  ["no airport", { destination: undefined }],
  ["same airports, by either code", { origin: "SFO" }],
  ["no departure", { departure: undefined }],
  ["departure without a zone", { departure: "2026-12-25T18:00:00" }],
  ["arrival at departure", { arrival: FORM.departure }],
  ["arrival before departure", { arrival: iso(2 * HOUR) }],
  ["unreadable arrival", { arrival: "soon" }],
  ["unknown aircraft type", { aircraftType: "ZZZ9" }],
  ["aircraft type of another kind", { aircraftType: 6 }],
];
const OUT_OF_WINDOW = [iso(-12 * HOUR - 60_000), iso(30 * 24 * HOUR + 60_000)];

test(db, "create refuses bad fields", async () => {
  const a = await makeUser(db);
  for (const [name, over] of INVALID) {
    const res = await send("POST", a, { ...FORM, ...over });
    const body = await res.json();
    assertEquals(
      [res.status, body.error?.code],
      [400, "invalid_request"],
      name,
    );
  }
  await refused(await send("POST", a, null), 400, "invalid_request");
  const left = await db.from("flights").select("id").eq("owner_id", a);
  assertEquals(left.data, []);
});

test(db, "a departure is from 12 hours ago to 30 days ahead", async () => {
  const a = await makeUser(db);
  for (const departure of OUT_OF_WINDOW) {
    await refused(
      await send("POST", a, { ...FORM, departure }),
      400,
      "out_of_window",
    );
  }
  await ok(await send("POST", a, { ...FORM, departure: iso(-12 * HOUR) }));
  await ok(await send("POST", a, { ...FORM, departure: iso(30 * 24 * HOUR) }));
});

test(db, "the free plan's follows limit private flights", async () => {
  const a = await makeUser(db);
  for (const registration of ["N1", "N2", "N3"]) {
    await ok(await send("POST", a, { ...FORM, registration }));
  }
  await refused(
    await send("POST", a, { ...FORM, registration: "N4" }),
    403,
    "plan_limit",
  );
});

test(db, "10 private flights a month, then rate_limited", async () => {
  const a = await makeUser(db, "pro");
  const r = await db.from("private_flight_adds").insert(
    Array.from({ length: 10 }, () => ({ user_id: a })),
  );
  if (r.error) throw r.error;
  await refused(await send("POST", a, FORM), 429, "rate_limited");
});

test(db, "the same flight again opens the one there is", async () => {
  const a = await makeUser(db);
  const first = await ok(await send("POST", a, FORM));
  const again = await ok(
    await send("POST", a, {
      ...FORM,
      registration: "F-HTYM",
      departure: iso(4 * HOUR),
    }),
  );
  assertEquals([again.created, again.flight.id], [false, first.flight.id]);
  assertEquals(t(again.flight.scheduled_out), FORM.departure);
});

// MARK: Who may change it

test(
  db,
  "nobody else's flight, airline flight or unknown id answers",
  async () => {
    const [a, b] = [await makeUser(db), await makeUser(db)];
    const { id } = await leaving(a);
    const airline = await db.from("flights").insert({
      provider_id: `TST-${crypto.randomUUID()}`,
      ident: "AF84",
      scheduled_out: iso(HOUR),
      status: "scheduled",
    }).select("id").single();
    if (airline.error) throw airline.error;
    trackFlightId(airline.data.id);
    const before = await flightOf(id);
    const answers = new Set<string>();
    for (const flightId of [id, airline.data.id, crypto.randomUUID()]) {
      for (
        const [method, body] of [
          ["PATCH", { ...FORM, flightId }],
          ["PATCH", { flightId }],
          ["POST", { flightId, action: "took_off" }],
          ["POST", { flightId, action: "landed" }],
          ["POST", { flightId, action: "canceled" }],
        ] as const
      ) {
        const res = await send(method, b, body);
        assertEquals(res.status, 404);
        answers.add(await res.text());
      }
    }
    assertEquals(answers.size, 1);
    assertEquals(JSON.parse([...answers][0]).error.code, "not_found");
    assertEquals(await flightOf(id), before);
  },
);

test(db, "a malformed request is refused", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a);
  await refused(await send("PATCH", a, FORM), 400, "invalid_request");
  await refused(
    await send("POST", a, { flightId: "nope", action: "landed" }),
    400,
    "invalid_request",
  );
  await refused(
    await send("POST", a, { flightId: id, action: "explode" }),
    400,
    "invalid_request",
  );
  await refused(await send("DELETE", a, {}), 405, "invalid_request");
  await refused(await send("POST", null, FORM), 401, "unauthorized");
});

// MARK: Edit

test(db, "a new registration restarts tracking", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a, {
    position_lat: 49,
    position_lon: 2.5,
    position_altitude_ft: 0,
    position_ground_speed_kt: 4,
    position_heading: 90,
    position_at: iso(-60_000),
  });
  await setTrack(id, {
    icao24: "39abcd",
    state: "tracked",
    last_seen_at: iso(-60_000),
    last_checked_at: iso(-60_000),
    asked_at: iso(-60_000),
  });
  const { flight } = await ok(
    await send("PATCH", a, {
      ...FORM,
      flightId: id,
      origin: "LSGG",
      destination: "NCE",
      aircraftType: "CL35",
    }),
  );
  assertEquals([flight.ident, flight.registration], ["F-HTYM", "F-HTYM"]);
  assertEquals(
    [
      flight.origin_icao,
      flight.origin_iata,
      flight.destination_icao,
      flight.destination_iata,
      flight.aircraft_type,
    ],
    ["LSGG", "GVA", "LFMN", "NCE", "CL35"],
  );
  assertEquals(t(flight.scheduled_out), FORM.departure);
  assertEquals(flight.scheduled_in, null);
  assertEquals(typeof flight.estimated_in, "string");
  for (
    const c of [
      "lat",
      "lon",
      "altitude_ft",
      "ground_speed_kt",
      "heading",
      "at",
    ]
  ) assertEquals(flight[`position_${c}`], null, c);
  assertEquals(await trackOf(id), {
    flight_id: id,
    icao24: null,
    state: "waiting",
    off_source: null,
    on_source: null,
    last_seen_at: null,
    last_checked_at: null,
    asked_at: null,
  });
});

test(
  db,
  "a new time keeps the aircraft, and reopens a tracking that gave up",
  async () => {
    const a = await makeUser(db);
    const { id } = await leaving(a, {
      registration: "F-HTYM",
      ident: "F-HTYM",
      position_lat: 49,
      position_lon: 2.5,
    });
    const edit = { ...FORM, flightId: id, arrival: iso(14 * HOUR) };
    await setTrack(id, {
      icao24: "39abcd",
      state: "blocked",
      asked_at: iso(0),
    });
    const { flight } = await ok(await send("PATCH", a, edit));
    assertEquals(
      [t(flight.scheduled_in), flight.estimated_in, flight.position_lat],
      [iso(14 * HOUR), null, 49],
    );
    let track = await trackOf(id);
    assertEquals([track.icao24, track.state, track.asked_at], [
      "39abcd",
      "blocked",
      null,
    ]);
    await setTrack(id, { state: "done" });
    await ok(await send("PATCH", a, edit));
    track = await trackOf(id);
    assertEquals([track.icao24, track.state], ["39abcd", "waiting"]);
  },
);

test(db, "an edit is checked like a creation", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a);
  const before = await flightOf(id);
  for (const [name, over] of INVALID) {
    const res = await send("PATCH", a, { ...FORM, flightId: id, ...over });
    const body = await res.json();
    assertEquals(
      [res.status, body.error?.code],
      [400, "invalid_request"],
      name,
    );
  }
  for (const departure of OUT_OF_WINDOW) {
    await refused(
      await send("PATCH", a, { ...FORM, flightId: id, departure }),
      400,
      "out_of_window",
    );
  }
  assertEquals(await flightOf(id), before);
});

test(db, "no edit or cancel after take-off, landing or cancel", async () => {
  const a = await makeUser(db, "pro");
  for (
    const over of [
      EN_ROUTE,
      { status: "en_route" },
      { actual_off: iso(-60_000) },
      { status: "landed", actual_on: iso(-60_000) },
      { status: "arrived" },
      { status: "canceled" },
    ]
  ) {
    const { id } = await leaving(a, over);
    await setTrack(id, { icao24: "39abcd", state: "tracked" });
    const before = [await flightOf(id), await trackOf(id)];
    await refused(
      await send("PATCH", a, { ...FORM, flightId: id }),
      409,
      "invalid_request",
    );
    await refused(
      await send("POST", a, { flightId: id, action: "canceled" }),
      409,
      "invalid_request",
    );
    assertEquals([await flightOf(id), await trackOf(id)], before);
  }
});

// MARK: Actions

test(db, "took_off stores the typed time and sends nothing", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a);
  const { flight } = await ok(
    await send("POST", a, {
      flightId: id,
      action: "took_off",
      at: "2026-12-25T14:05:00Z",
    }),
  );
  assertEquals([flight.status, t(flight.actual_off)], [
    "en_route",
    "2026-12-25T14:05:00.000Z",
  ]);
  assertEquals((await trackOf(id)).off_source, "entered");
  assertEquals(await eventsOf(id), []);
});

test(db, "took_off replaces a time that was seen", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a, EN_ROUTE);
  await setTrack(id, { off_source: "seen", state: "tracked" });
  const { flight } = await ok(
    await send("POST", a, {
      flightId: id,
      action: "took_off",
      at: "2026-12-25T14:05:00Z",
    }),
  );
  assertEquals(t(flight.actual_off), "2026-12-25T14:05:00.000Z");
  const track = await trackOf(id);
  assertEquals([track.off_source, track.state], ["entered", "tracked"]);
});

test(
  db,
  "took_off without a time is now; never in the future or once over",
  async () => {
    const a = await makeUser(db);
    const { id } = await leaving(a);
    const act = (at?: unknown) =>
      send("POST", a, { flightId: id, action: "took_off", at });
    await refused(await act(iso(5 * 60_000)), 400, "invalid_request");
    await refused(await act("14:05"), 400, "invalid_request");
    assertEquals(t((await ok(await act())).flight.actual_off), iso(0));
    for (const status of ["landed", "canceled"]) {
      await db.from("flights").update({ status }).eq("id", id);
      await refused(await act(iso(-60_000)), 409, "invalid_request");
    }
  },
);

test(db, "a phone clock a few seconds ahead still means now", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a);
  const { flight } = await ok(
    await send("POST", a, {
      flightId: id,
      action: "took_off",
      at: iso(20_000),
    }),
  );
  assertEquals(t(flight.actual_off), iso(0));
});

test(db, "landed ends the flight", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a, EN_ROUTE);
  const act = (over: Record<string, unknown>) =>
    send("POST", a, { flightId: id, action: "landed", ...over });
  await refused(await act({ at: iso(-51 * 60_000) }), 400, "invalid_request");
  await refused(await act({ at: iso(5 * 60_000) }), 400, "invalid_request");
  await refused(await act({ airport: "ZZZZ" }), 400, "invalid_request");
  assertEquals((await flightOf(id)).status, "en_route");

  const { flight } = await ok(await act({ at: iso(-60_000) }));
  assertEquals([flight.status, t(flight.actual_on)], ["landed", iso(-60_000)]);
  assertEquals([flight.destination_icao, flight.destination_iata], [
    "KSFO",
    "SFO",
  ]);
  const track = await trackOf(id);
  assertEquals([track.state, track.on_source], ["done", "entered"]);
  assertEquals(await eventsOf(id), []);
});

test(
  db,
  "landed elsewhere changes the destination, and can be corrected",
  async () => {
    const a = await makeUser(db);
    const { id } = await leaving(a, EN_ROUTE);
    const act = (over: Record<string, unknown>) =>
      send("POST", a, { flightId: id, action: "landed", ...over });
    let { flight } = await ok(await act({ airport: "LFMN" }));
    assertEquals([flight.destination_icao, flight.destination_iata], [
      "LFMN",
      "NCE",
    ]);
    assertEquals(t(flight.actual_on), iso(0));
    ({ flight } = await ok(await act({ at: iso(-10 * 60_000) })));
    assertEquals([t(flight.actual_on), flight.destination_icao], [
      iso(-10 * 60_000),
      "LFMN",
    ]);
  },
);

test(db, "landed without a take-off leaves its time empty", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a);
  const { flight } = await ok(
    await send("POST", a, { flightId: id, action: "landed" }),
  );
  assertEquals([flight.status, flight.actual_off, t(flight.actual_on)], [
    "landed",
    null,
    iso(0),
  ]);
  const track = await trackOf(id);
  assertEquals([track.off_source, track.on_source], [null, "entered"]);
});

test(db, "a canceled flight does not land", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a, { status: "canceled" });
  await refused(
    await send("POST", a, { flightId: id, action: "landed" }),
    409,
    "invalid_request",
  );
});

test(db, "canceled ends the flight before take-off", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a);
  const { flight } = await ok(
    await send("POST", a, { flightId: id, action: "canceled" }),
  );
  assertEquals([flight.status, flight.actual_off], ["canceled", null]);
  assertEquals((await trackOf(id)).state, "done");
  assertEquals(await eventsOf(id), []);
});

// MARK: The tracking job writes between our read and our write

/** `db`, but `write` runs once, just before the first update of flights is sent. */
function racing(write: () => Promise<void>) {
  let done = false;
  return {
    rpc: db.rpc.bind(db),
    from(table: string) {
      const q = db.from(table);
      if (table !== "flights") return q;
      const update = q.update.bind(q);
      // deno-lint-ignore no-explicit-any
      (q as any).update = (values: any) => {
        const b = update(values);
        const then = b.then.bind(b);
        // deno-lint-ignore no-explicit-any
        (b as any).then = (res: any, rej: any) =>
          (done ? Promise.resolve() : (done = true, write()))
            .then(() => then(res, rej));
        return b;
      };
      return q;
    },
  } as unknown as typeof db;
}
async function setFlight(id: string, over: Record<string, unknown>) {
  const r = await db.from("flights").update(over).eq("id", id);
  if (r.error) throw r.error;
}

test(
  db,
  "a change that lost a race to the tracking job is refused",
  async () => {
    const a = await makeUser(db, "pro");
    const race = async (
      method: string,
      body: Record<string, unknown>,
      job: Record<string, unknown>,
      start: Record<string, unknown> = {},
    ) => {
      const { id } = await leaving(a, start);
      const res = await send(method, a, { ...body, flightId: id }, {
        ...deps(),
        db: racing(() => setFlight(id, job)),
      });
      const f = await flightOf(id);
      return { status: res.status, f };
    };
    const landed = { status: "landed", actual_on: iso(-60_000) };

    const edit = await race("PATCH", FORM, EN_ROUTE);
    assertEquals([edit.status, edit.f.status], [409, "en_route"]);
    assertEquals(edit.f.registration !== "F-HTYM", true);

    const cancel = await race("POST", { action: "canceled" }, EN_ROUTE);
    assertEquals([cancel.status, cancel.f.status], [409, "en_route"]);

    const off = await race("POST", { action: "took_off" }, landed, EN_ROUTE);
    assertEquals([off.status, off.f.status], [409, "landed"]);

    const on = await race(
      "POST",
      { action: "landed", at: iso(-55 * 60_000) },
      EN_ROUTE,
    );
    assertEquals([on.status, on.f.status, on.f.actual_on], [
      400,
      "en_route",
      null,
    ]);
  },
);

test(db, "the function starts and asks for a sign in", async () => {
  const serve = await loadIndexHandler(
    new URL("./index.ts", import.meta.url).href,
  );
  assertEquals(
    (await serve(
      new Request("http://local/private-flight", { method: "POST" }),
    )).status,
    401,
  );
});
