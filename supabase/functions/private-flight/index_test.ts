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
import { handler, PRIVATE_MAX_PER_HOUR } from "./handler.ts";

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
async function addMonth(user: string, length: number) {
  const r = await db.from("private_flight_adds").insert(
    Array.from({ length }, () => ({ user_id: user })),
  );
  if (r.error) throw r.error;
}
async function addsOf(user: string) {
  const r = await db.from("private_flight_adds").select("user_id")
    .eq("user_id", user);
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
  ["arrival over 24 hours after departure", {
    arrival: iso(27 * HOUR + 60_000),
  }],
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

test(db, "10 private flights a month, then monthly_limit", async () => {
  const a = await makeUser(db, "pro");
  await addMonth(a, 10);
  await refused(await send("POST", a, FORM), 429, "monthly_limit");
});

test(db, "too many calls in an hour stay rate_limited", async () => {
  const a = await makeUser(db);
  for (let i = 0; i < PRIVATE_MAX_PER_HOUR; i++) {
    await refused(await send("POST", a, {}), 400, "invalid_request");
  }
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
    const edit = { ...FORM, flightId: id, arrival: iso(27 * HOUR) };
    await setTrack(id, {
      icao24: "39abcd",
      state: "blocked",
      asked_at: iso(0),
    });
    const { flight } = await ok(await send("PATCH", a, edit));
    assertEquals(
      [t(flight.scheduled_in), flight.estimated_in, flight.position_lat],
      [iso(27 * HOUR), null, 49],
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
  const before = [await flightOf(id), await trackOf(id)];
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
  assertEquals([await flightOf(id), await trackOf(id)], before);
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

test(
  db,
  "another registration counts as an add, other edits are free",
  async () => {
    const a = await makeUser(db);
    const { id } = await leaving(a);
    await addMonth(a, 9);
    await setTrack(id, { icao24: "39abcd", state: "tracked" });
    const before = [await flightOf(id), await trackOf(id)];
    await refused(
      await send("PATCH", a, { ...FORM, flightId: id }),
      429,
      "monthly_limit",
    );
    assertEquals([await flightOf(id), await trackOf(id)], before);
    const { registration } = before[0];
    await ok(await send("PATCH", a, { ...FORM, registration, flightId: id }));
    assertEquals((await addsOf(a)).length, 10);
  },
);

test(db, "an edit cannot become another flight of the traveller", async () => {
  const a = await makeUser(db);
  await ok(await send("POST", a, FORM));
  const { id } = await leaving(a);
  await setTrack(id, { icao24: "39abcd", state: "tracked" });
  const before = [await flightOf(id), await trackOf(id)];
  const departure = iso(4 * HOUR);
  await refused(
    await send("PATCH", a, { ...FORM, departure, flightId: id }),
    409,
    "duplicate_flight",
  );
  assertEquals([await flightOf(id), await trackOf(id)], before);
  assertEquals((await addsOf(a)).length, 2);
});

test(db, "an edit turns tracking on or off with its source", async () => {
  const a = await makeUser(db);
  const { flight } = await ok(await send("POST", a, FORM, deps({})));
  const edit = { ...FORM, flightId: flight.id };
  assertEquals((await trackOf(flight.id)).state, "off");
  await ok(await send("PATCH", a, edit));
  assertEquals((await trackOf(flight.id)).state, "waiting");
  await setTrack(flight.id, { state: "done" });
  await ok(await send("PATCH", a, edit, deps({})));
  assertEquals((await trackOf(flight.id)).state, "off");
});

// MARK: Actions

test(
  db,
  "a typed time is at most 12 hours before the planned departure",
  async () => {
    const a = await makeUser(db);
    const { id } = await leaving(a);
    const before = [await flightOf(id), await trackOf(id)];
    for (const action of ["took_off", "landed"]) {
      for (
        const at of [
          iso(-13 * HOUR - 1),
          "2001-01-01T00:00:00Z",
          "0000-01-01T00:00:00Z",
          "0001-01-01T00:00:00+05:00",
        ]
      ) {
        await refused(
          await send("POST", a, { flightId: id, action, at }),
          400,
          "invalid_request",
        );
      }
    }
    assertEquals([await flightOf(id), await trackOf(id)], before);
    const at = iso(-13 * HOUR);
    await ok(await send("POST", a, { flightId: id, action: "took_off", at }));
  },
);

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

// MARK: Something else writes between our read and our write

/** `db`, but `write` runs just before the function that changes the flight is called. */
function racing(write: () => Promise<void>) {
  return {
    from: db.from.bind(db),
    async rpc(name: string, args: Record<string, unknown>) {
      if (/^(edit|act_on)_private_flight$/.test(name)) await write();
      return await db.rpc(name, args);
    },
  } as unknown as typeof db;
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
      let after: unknown;
      const res = await send(method, a, { ...body, flightId: id }, {
        ...deps(),
        db: racing(async () => {
          await setTrack(id, { icao24: "39abcd", state: "tracked" });
          const r = await db.from("flights").update(job).eq("id", id);
          if (r.error) throw r.error;
          after = [await flightOf(id), await trackOf(id)];
        }),
      });
      // What the job wrote stays, flight and track.
      assertEquals([await flightOf(id), await trackOf(id)], after);
      await refused(res, res.status, "invalid_request");
      return res.status;
    };
    const landed = { status: "landed", actual_on: iso(-60_000) };
    assertEquals(await race("PATCH", FORM, EN_ROUTE), 409);
    assertEquals(await race("POST", { action: "canceled" }, EN_ROUTE), 409);
    assertEquals(
      await race("POST", { action: "took_off" }, landed, EN_ROUTE),
      409,
    );
    const early = { action: "landed", at: iso(-55 * 60_000) };
    assertEquals(await race("POST", early, EN_ROUTE), 400);
    assertEquals((await addsOf(a)).length, 4); // the four flights, not the lost edit
  },
);

test(db, "a flight removed meanwhile answers as unknown", async () => {
  const a = await makeUser(db);
  const { id } = await leaving(a);
  const res = await send("PATCH", a, { ...FORM, flightId: id }, {
    ...deps(),
    db: racing(async () => {
      const r = await db.from("flights").delete().eq("id", id);
      if (r.error) throw r.error;
    }),
  });
  await refused(res, 404, "not_found");
});

test(db, "edits at once cannot pass the monthly limit", async () => {
  const a = await makeUser(db, "pro");
  const ids = [(await leaving(a)).id, (await leaving(a)).id];
  await addMonth(a, 7);
  const answers = await Promise.all(
    ids.map((flightId, i) =>
      send("PATCH", a, { ...FORM, registration: `N${i + 1}AB`, flightId })
    ),
  );
  assertEquals(answers.map((r) => r.status).sort(), [200, 429]);
  assertEquals((await addsOf(a)).length, 10);
});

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
