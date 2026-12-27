# Private Jet, My Own Flight: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A traveller adds a private flight they are on, follows it live, and finds it in the Passport, visible to them alone.

**Architecture:** A private flight is a row of `flights` with an `owner_id`, so following, realtime, pushes, Live Activity and archive keep working. A new `private-flight` function creates and edits it. A job in `maintenance` reads adsb.lol for flights in their window, and pure functions find take-off and landing in the trace.

**Tech Stack:** Postgres and pgTAP, Supabase Edge Functions (Deno, TypeScript), Swift 6, SwiftUI, Swift Testing, `Localizable.xcstrings`.

**Spec:** `docs/superpowers/specs/2026-12-25-private-jet-own-flight-design.md`

## Global Constraints

- Work on `main` in the main checkout. No worktree. Commit messages start with `FL-50`. No Claude attribution. No em dash anywhere.
- Commit named files only, never `git add -A`. Do not push without the owner's word.
- **Nothing is deployed**: no cloud migration, function deploy, secret or key without the owner's explicit yes. Everything runs on the local stack.
- Logs carry the flight ID, never a registration, a route or a position.
- Every new SQL function is revoked from `public, anon, authenticated`, then granted to `service_role`.
- Someone else's private flight answers `not_found`, 404, exactly as an unknown ID does.
- A value on screen comes from real data. Times from receivers say "around"; typed times do not.
- Load the `charte-design` skill before Tasks 7, 8 and 9. One line of text per element. Every string ships in English and French.
- One simulator, `iPhone`, driven with the T3 device tools, shut down afterwards. Never `Karla` or `Cleon`.
- Run from the repo root: `npx supabase start` once, then `npx supabase db reset` after each migration change (local data only).
  SQL tests: `npx supabase test db`. Function tests: `cd supabase/functions && deno test -A <path>`. Swift: `swift test --package-path Packages/FlightKit --filter <name>`.

## Review Focus

Inputs the spec implies that are easy to miss. Each has its test in the task named.

1. **A tail typed without its hyphen** (`FHTYM`): the source finds nothing without it. Expected: stored as `F-HTYM` (Task 4).
2. **The airport changes after the time is picked**: 14:05 must stay 14:05, in the new airport's zone (Task 7).
3. **Two people on the same aircraft**: each has their own row, both are tracked, with one aircraft looked up (Task 12).
4. **A pickup leg, or circling before landing at the departure airport**: must not count as the take-off (Task 10).
5. **The landed flight during its first hour in the Passport**, before the server archives it: it must already show as private and must not appear twice (Task 5).

## Choices made while planning

- `private_flight_tracks.state` gets a sixth value, `off`: no source is configured. The app needs it for "Live tracking is unavailable".
- The app side is a new protocol, `PrivateFlightService`, and not new members of `FlightService`. Six test stubs implement `FlightService` and need no change this way.
- The limit of 10 private flights per 30 days needs its own small table, because a removed flight's row is deleted at once. It stores the account and the time only.
- `push_tokens` gets the same owner trigger as `user_flights`: a Live Activity token on someone else's flight would receive its updates.
- adsb.fi is not wired for this job. Development uses adsb.lol without a key.

---

## Part A: private base, adding, Passport (works with no source and no cost)

### Task 1: A private flight is readable by its owner alone

**Files:**
- Create: `supabase/migrations/20261225000001_private_flights.sql`
- Test: `supabase/tests/private_flights_test.sql`

**Interfaces, produced:**
- `flights.owner_id uuid null references auth.users (id) on delete cascade`, with a partial index where not null.
- `private_flight_tracks (flight_id uuid primary key references flights on delete cascade, icao24 text, state text not null default 'waiting' check (state in ('off','waiting','searching','tracked','blocked','done')), off_source text, on_source text, last_seen_at timestamptz, last_checked_at timestamptz, asked_at timestamptz)`. Both sources are checked in `('seen','entered')`.
- `private_flight_adds (user_id uuid references auth.users on delete cascade, created_at timestamptz default now())`. RLS on, no policy, no client grant.
- `create_private_flight(p_user uuid, p_registration text, p_origin text, p_destination text, p_out timestamptz, p_in timestamptz, p_in_estimated boolean, p_type text, p_state text) returns jsonb`, giving `{"result": "ok"|"exists"|"plan_limit"|"monthly_limit", "flight_id": uuid|null}`.

- [ ] **Step 1: Write the failing pgTAP tests.** Users A and B. Cases, one assertion each:
  - `create_private_flight` for A gives `ok`; the row has `provider_id like 'private:%'`, `ident = registration`, `operator is null`, `owner_id = A`, a `user_flights` row for A and a track row.
  - As A (role `authenticated`, JWT claims set as in `rls_test.sql`): the flight, its event and its track are readable.
  - As B: zero rows from `flights`, `flight_events` and `private_flight_tracks`. An airline flight is still readable.
  - Inserting B into `user_flights` for A's flight, and a `push_tokens` row of B with that `flight_id`, each raise `private flight`.
  - A second call with the same registration, departure one hour later: `exists`, same ID. Three hours later: `ok`.
  - A fourth followed flight on the free plan: `plan_limit`, and no `flights` row is left behind.
  - With ten rows in `private_flight_adds` in the last 30 days: `monthly_limit`.
  - `poll_candidates` omits the flight. `friend_flights` (as a friend of A) and `friend_alert_watchers` omit it.
  - `authenticated` cannot execute `create_private_flight`.
  - Deleting user A deletes the flight.
- [ ] **Step 2: Run them.** `npx supabase test db`. Expected: the new file fails, `owner_id` does not exist.
- [ ] **Step 3: Write the migration.** Decisions it must follow:
  - `flights_read`: `owner_id is null or owner_id = auth.uid()`. `flight_events_read`: `exists` on `flights`, whose own policy then applies. `private_flight_tracks` has a select policy of the same form.
  - One trigger function, `refuse_foreign_private_flight()`, before insert or update on `user_flights` and `push_tokens`.
  - `create_private_flight` takes the lock `follow:<user>` that `try_follow` uses, checks the duplicate (same owner and registration, departure within 2 hours, not finished), then the monthly limit, inserts, and calls `try_follow`. On `plan_limit` it deletes the flight before returning.
  - `p_in` goes to `estimated_in` when `p_in_estimated`, else to `scheduled_in`. `scheduled_out` is `p_out`. IATA codes come from `airports`.
  - `poll_candidates`, `friend_flights`, `friend_alert_watchers`: `create or replace` with the current body plus `f.owner_id is null`.
  - A daily cron job deletes `private_flight_adds` older than 30 days.
- [ ] **Step 4: Run.** `npx supabase db reset && npx supabase test db`. Expected: every file passes.
- [ ] **Step 5: Commit.** `FL-50 Private flights: owner, access rules, creation`

### Task 2: No function shows someone else's private flight

**Files:**
- Create: `supabase/functions/_shared/visible_flight.ts`, `supabase/functions/_shared/visible_flight_test.ts`
- Modify: the `handler.ts` of `flight-position`, `follow-flight`, `share-flight`, `flight-page`, `flight-insights`; `_shared/follow.ts`; `_shared/test_util.ts`
- Test: the `index_test.ts` of each

**Interfaces, produced:**
- `canSee(flight: { owner_id?: string | null }, userId: string | null): boolean`
- `isPrivateFlight(flight: { owner_id?: string | null }): boolean`
- `insertPrivateFlight(db, userId, over?): Promise<{ id: string }>` in `test_util.ts`, cleaned up by the existing `cleanup`.

- [ ] **Step 1: Write the failing tests.** With A's private flight:
  - `flight-position`, `follow-flight` (POST), `share-flight` and `flight-insights` called by B: 404 `not_found`, the same body as for a random UUID.
  - `flight-position` called by A on an `en_route` private flight: 200 with the stored row, and the provider stub is never called.
  - `share-flight` and `flight-insights` called by A: 404.
  - `flight-page` with a share row forced onto the private flight: the same page as for an unknown token.
  - `follow-flight` DELETE by A: the `flights` row is gone. For an airline flight the row stays.
- [ ] **Step 2: Run them.** `deno test -A _shared/visible_flight_test.ts flight-position follow-flight share-flight flight-page flight-insights`. Expected: the new cases fail.
- [ ] **Step 3: Implement.** Add `owner_id` to each select and check with the helper right after the row is read. In `unfollow`, after the follow is deleted, delete from `flights` where `id = flightId and owner_id = userId`. `flight-lookup`, `alternate-flights` and `faa-status` read by provider ID or by followed flight: add `.is("owner_id", null)` to their `flights` query.
- [ ] **Step 4: Run the same command plus** `flight-lookup alternate-flights faa-status delete-account`. Expected: all pass.
- [ ] **Step 5: Commit.** `FL-50 Other people's private flights answer as unknown`

### Task 3: A private flight lands in the Passport as private

**Files:**
- Create: `supabase/migrations/20261225000002_archive_private_flights.sql`
- Test: `supabase/tests/private_archive_test.sql`

- [ ] **Step 1: Write the failing tests.** Private flights, then one run of `archive_landed_flights()`:

| Case | Expected `past_flights` row |
|---|---|
| `landed`, off and on 95 minutes apart, landed 2 h ago, arrived 40 minutes after `scheduled_in` | `ident ''`, `airline` null, registration kept, `air_minutes 95`, `block_minutes` null, `delay_minutes 0`, both signed delays null, `completed` |
| `landed` with `actual_on` only | same, `air_minutes` null |
| `en_route`, no `actual_off`, planned arrival 80 h ago, not updated for 50 h | `completed`, no times |
| `scheduled`, never seen, planned arrival 80 h ago, not updated for 50 h | none, and the follow is removed |
| `canceled` | `canceled` |

  Also: `archive_test.sql` passes unchanged.
- [ ] **Step 2: Run.** Expected: FAIL, `ident` holds the registration.
- [ ] **Step 3: Implement.** Copy the function from `20261103000001_archive_after_an_hour.sql` and change only: `ident`, `airline` and the three delay values when `f.owner_id is not null`; the `stuck_flown` test also true for a private flight with `actual_off` set or status `en_route`.
- [ ] **Step 4: Run.** `npx supabase db reset && npx supabase test db`. Expected: all pass.
- [ ] **Step 5: Commit.** `FL-50 Private flights are archived without airline, number or delay`

### Task 4: The `private-flight` function

**Files:**
- Create: `supabase/functions/private-flight/{index.ts,handler.ts,index_test.ts}`, `supabase/functions/_shared/private_flight.ts`, `supabase/functions/_shared/private_flight_test.ts`
- Modify: `supabase/config.toml` (`[functions.private-flight]`, `verify_jwt = true`), `docs/api-contract.md`

**Interfaces, produced:**
- `cleanRegistration(raw: string): string | null`
- `distanceKm(a: LatLon, b: LatLon): number`, with `LatLon = { lat: number; lon: number }`
- `estimateMinutes(km: number): number`, equal to `Math.round(km / 750 * 60) + 20`
- `privateSource(env: Env): "adsblol" | null`: `adsblol` when `PRIVATE_TRACKING` is `"true"` and either `licensed("adsblol", env)` or `!isProduction(env)`
- HTTP, all answering `{ flight }` and 200:
  - `POST { registration, origin, destination, departure, arrival?, aircraftType? }`, also with `created: boolean`
  - `PATCH { flightId, ...the same fields }`
  - `POST { flightId, action: "took_off" | "landed" | "canceled", at?, airport? }`

- [ ] **Step 1: Write the failing unit tests.** `cleanRegistration`: `" fhtym "` gives `F-HTYM`, `F-HTYM` is unchanged, `n628ts` gives `N628TS`, `HB-JXK` is unchanged, `A` and `N1_2` give null. A hyphen is added only for `^[FGDCI][A-Z]{4}$`. `estimateMinutes(750)` is 80. `privateSource`: unset gives null; `true` on a hosted URL without `ADSBLOL_COMMERCIAL` gives null; with it, or on a local URL, gives `adsblol`.
- [ ] **Step 2: Write the failing handler tests.**
  - Create without arrival: `estimated_in` is departure plus the estimate and `scheduled_in` is null. With arrival: the reverse.
  - Track state is `off` without a source, `waiting` with one.
  - 400 `invalid_request`: bad registration, unknown airport, same airports, arrival not after departure, unknown aircraft type.
  - 400 `out_of_window`: departure more than 12 h ago or more than 30 days ahead.
  - 403 `plan_limit`; 429 `rate_limited` for the monthly limit; a duplicate gives `created: false`.
  - PATCH by B: 404. PATCH after take-off: 409 `invalid_request`. PATCH with a new registration: `ident` follows, `icao24` and the position are cleared, state is back to `waiting`.
  - `took_off` at 14:05: `actual_off`, status `en_route`, `off_source = 'entered'`, and no `flight_events` row. It also replaces a time that was `seen`.
  - `landed`: `actual_on`, status `landed`, state `done`. Before take-off time, or in the future: 400. With `airport: "LFMN"`: the destination changes.
  - `canceled`: status `canceled`, state `done`. After take-off: 409.
- [ ] **Step 3: Run.** `deno test -A _shared/private_flight_test.ts private-flight`. Expected: FAIL, modules not found.
- [ ] **Step 4: Implement.** Follow `follow-flight/handler.ts` for shape: `requireUser`, `checkRate(userId, "private-flight", 60, 60, db)`, `Deps { db, env, now?, verifier? }`, `withCors`. Manual actions write the row directly, not through `process_alert`, so no push goes out.
- [ ] **Step 5: Run the same command.** Expected: PASS. Then `deno lint private-flight _shared/private_flight.ts`. Expected: clean.
- [ ] **Step 6: Document the endpoint** in `docs/api-contract.md`, in the table and in its own section.
- [ ] **Step 7: Commit.** `FL-50 private-flight function: add, edit, took off, landed, canceled`

### Task 5: The app knows a private flight

**Files:**
- Modify: `Models/Flight.swift`, `App/ReferenceData.swift`, `Stores/LandedFlights.swift`, `Stores/DelayReport.swift`, `UI/Screens/MyFlightsView.swift:343,373`, `UI/Screens/FlightDetailView.swift:242`, `UI/Screens/Friends/FriendPageView.swift:167`, `Stores/FrequentlyUsed.swift:43,52`, `Models/StatusTracker.swift:71`, `Models/PastFlightRules.swift` (all in `Packages/FlightKit/Sources/FlightKit`)
- Test: `Packages/FlightKit/Tests/FlightKitTests/PrivateFlightModelTests.swift`

**Interfaces, produced:**
- `Flight.ownerId: UUID?` (last `init` parameter, default nil; coded as `owner_id`), `Flight.isPrivate: Bool`, `Flight.displayIdent: String`
- `ReferenceData.airline(for flight: Flight) -> Airline?`, nil for a private flight, else operator then ident
- `PastFlightRules.looksLikeRegistration(_ s: String) -> Bool`

- [ ] **Step 1: Write the failing tests.**

```swift
#expect(privateFlight.isPrivate)                       // decoded from JSON holding owner_id
#expect(!airlineFlight.isPrivate)                      // the same JSON without owner_id
#expect(privateFlight.displayIdent == "N628TS")        // not "N6 28TS"
#expect(reference.airline(for: privateFlight) == nil)
#expect(PastFlightRules.looksLikeRegistration("f-htym"))
#expect(PastFlightRules.looksLikeRegistration("N628TS"))
#expect(!PastFlightRules.looksLikeRegistration("AF84"))
#expect(!PastFlightRules.looksLikeRegistration("SFO-CDG"))
```

  Also:
  - Encoding then decoding a private flight keeps `ownerId` (the offline cache).
  - The Passport row made from a landed private flight has `ident == ""`, `airline == nil`, `delayMinutes == 0`, both signed delays nil, `isPrivate == true`; `LandedFlights.same` matches it with the server's archived row.
  - `DelayReport.airlineKey` is `""` for a `PastFlight` with ident `N628TS` and no airline, and an empty key makes no airline row.
- [ ] **Step 2: Run.** `--filter PrivateFlightModelTests`. Expected: build fails, `isPrivate` not found.
- [ ] **Step 3: Implement.** `looksLikeRegistration` matches `[A-Z0-9]{1,2}-[A-Z0-9]{3,5}` or `N[1-9][0-9]{0,4}[A-Z]{0,2}`, and is false when `FlightQuery.parse` reads a flight number. `airlineKey` returns `""` when there is no airline and `PastFlightRules.ident` refuses the ident.
- [ ] **Step 4: Run the whole package.** Expected: no failure that was not there before.
- [ ] **Step 5: Commit.** `FL-50 The app tells a private flight from an airline one`

### Task 6: The app talks to `private-flight`

**Files:**
- Create: `Services/PrivateFlightService.swift`, `Services/Supabase/SupabasePrivateFlightService.swift`
- Modify: `Services/Fakes/FakeServices.swift`, the environment type that holds the services
- Test: `PrivateFlightServiceTests.swift`

**Interfaces, produced:**

```swift
public struct PrivateFlightDraft: Sendable, Equatable {
    public var registration: String, origin: String, destination: String   // ICAO codes
    public var departure: Date, arrival: Date?, aircraftType: String?
}
public struct PrivateTrack: Decodable, Sendable, Equatable {
    public enum State: String, Decodable, Sendable { case off, waiting, searching, tracked, blocked, done }
    public enum Source: String, Decodable, Sendable { case seen, entered }
    public var state: State, offSource: Source?, onSource: Source?, lastSeenAt: Date?
}
public enum PrivateFlightAction: Sendable, Equatable { case tookOff(Date), landed(Date, airport: String?), canceled }
public protocol PrivateFlightService: Sendable {
    func add(_ draft: PrivateFlightDraft) async throws(APIError) -> Flight
    func edit(_ id: Flight.ID, _ draft: PrivateFlightDraft) async throws(APIError) -> Flight
    func perform(_ action: PrivateFlightAction, on id: Flight.ID) async throws(APIError) -> Flight
    func track(_ id: Flight.ID) async throws(APIError) -> PrivateTrack?
}
```

- [ ] **Step 1: Write the failing tests.** The request body of each call equals the contract of Task 4, field by field. A track row decodes, and an unknown state decodes as `.off`. The fake: `add` makes the flight appear in `FakeFlightService.followed()`; a fourth flight throws `.planLimit`; `perform(.landed)` sets the status.
- [ ] **Step 2: Run.** `--filter PrivateFlightServiceTests`. Expected: build fails.
- [ ] **Step 3: Implement.** The Supabase version uses `SupabaseBackend.call`; `track` reads `private_flight_tracks` with `backend.rows`. `FakeFlightService` conforms to both protocols.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit.** `FL-50 Private flight service, real and fake`

### Task 7: Adding a private flight

**Files:**
- Create: `UI/Screens/PrivateFlightSheet.swift` (model and view)
- Modify: `UI/Screens/SearchView.swift`, `UI/Screens/SearchStartSection.swift`, `Apps/iOS/RootTabView.swift:550`, `Apps/macOS/RootSidebarView.swift:179`, `Apps/Shared/Localizable.xcstrings`
- Test: `PrivateFlightSheetTests.swift`, `SearchViewModelTests.swift`

**Interfaces, produced:**
- `PrivateFlightSheetModel` (`@MainActor @Observable`), `init(flight: Flight? = nil, registration: String = "", airport: @escaping (String) -> Airport?, now: Date)`, `draft() -> Result<PrivateFlightDraft, Invalid>`, `save(with: any PrivateFlightService) async -> Flight?`
- `SearchView` gains `onPrivate: ((String) -> Void)? = nil`, called with the typed registration or `""`.

**Copy:**

| English | French |
|---|---|
| Private flight | Vol privé |
| Only for a flight you are on. Only you can see it. | Réservé à un vol que vous prenez. Vous seul le voyez. |
| Add my flight | Ajouter mon vol |
| Enter the registration, like F-HTYM | Saisissez l'immatriculation, par exemple F-HTYM |
| Choose two different airports | Choisissez deux aéroports différents |
| Departure must be within 30 days | Le départ doit être dans les 30 jours |
| Arrival must be after departure | L'arrivée doit suivre le départ |
| You are offline. Your flight is not added yet. | Vous êtes hors ligne. Le vol n'est pas encore ajouté. |

- [ ] **Step 1: Write the failing tests.**
  - Departure picked as 14:05 with origin LFPB gives 14:05 in Paris. Changing the origin to EGLF keeps 14:05, now in London.
  - Arrival is read in the destination's zone. Empty gives `arrival == nil`.
  - Each invalid field gives its message and no call. The window is 12 h back to 30 days ahead.
  - `.offline` keeps every field and shows the offline line. `.planLimit` opens the paywall, as following does.
  - The search shows the "Private flight" row for `F-HTYM` and for an empty field, and not for `AF84`.
- [ ] **Step 2: Run.** `--filter "PrivateFlightSheet|SearchViewModel"`. Expected: FAIL.
- [ ] **Step 3: Implement.** Reuse the airport and aircraft pickers of `PastFlightEditor.swift`: move the airport picker to its own file if it is private there. After a save, call the same `onFollowed` as an airline flight.
- [ ] **Step 4: Run, then check strings.** Tests pass. `check-strings.py` as in FL-49: 0 missing, 0 without French.
- [ ] **Step 5: Commit.** `FL-50 Add a private flight from Search`

### Task 8: The private flight page

**Files:**
- Create: `UI/Detail/PrivateFlightSection.swift` (status line, action buttons, edit), `Models/PrivateFlightStatus.swift`
- Modify: `UI/Screens/FlightDetailView.swift`, `UI/Detail/DepartArrive.swift`, `UI/Detail/AtAGlance.swift`, `UI/Screens/MyFlightRow.swift`, `Stores/FlightDetailStore.swift`, `Localizable.xcstrings`
- Test: `PrivateFlightPageTests.swift`

**Interfaces, produced:** `PrivateFlightStatus.line(_ flight: Flight, track: PrivateTrack?, now: Date, origin: TimeZone, destination: TimeZone, clock: ...) -> String?`, with the same clock type as the other detail formatters. It returns nil when the usual live line applies.

**Copy:**

| Case | English | French |
|---|---|---|
| `off` | Live tracking is unavailable | Suivi en direct indisponible |
| more than 1 h before departure | Tracking starts 1 hour before departure | Suivi dès 1 heure avant le départ |
| in the window, not seen | Not seen yet | Pas encore vu |
| off `seen` | Took off around 14:05 | Décollage vers 14:05 |
| off `entered` | Took off at 14:05 | Décollage à 14:05 |
| no signal for 15 min | Last seen 14:52 | Vu à 14:52 |
| on `seen` | Landed around 16:10 | Atterrissage vers 16:10 |
| on `entered` | Landed at 16:10 | Atterrissage à 16:10 |
| `blocked` | This aircraft is not tracked live | Cet avion n'est pas suivi en direct |
| buttons | I took off, I landed, Flight canceled | J'ai décollé, J'ai atterri, Vol annulé |

- [ ] **Step 1: Write the failing tests.** One per row above, with fixed dates. A canceled flight gives nil. Landed wins over `blocked` and over `off`. Also a pure `PrivateFlightPage.hides(_ section)` test: true for connections, cancellation kit, security, brief, forecast, inbound, airline, updates source, share, gates, boarding pass and boarding group; false for aircraft, timetable, notes, sun, window, landmarks and destination.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** The store reads the track on load and whenever the flight changes, and asks for no brief, insights, gate history, FAA or security data when `isPrivate`. The three actions open a small time picker set to now. "I landed" also offers the airport. "Edit" opens Task 7's sheet and is hidden after take-off. An arrival held only in `estimatedIn` is labelled "Estimated".
- [ ] **Step 4: Run the package,** then view the page on the `iPhone` simulator with the fake service: before departure, in the air, landed; English and French; largest text size. Expected: no cut text and no airline element.
- [ ] **Step 5: Commit.** `FL-50 The private flight page`

### Task 9: Widgets, Live Activity and Watch

**Files:**
- Modify: `Sources/FlightActivityKit/{FlightActivityAttributes,FlightActivityDisplay,FlightWidgetDisplay,WidgetSnapshot,FlightAnswer}.swift`, `LiveActivity/{FlightActivityAttributes+Flight,WidgetSnapshotWriter}.swift`, `Sources/FlightWatchKit/WatchFlightDetail.swift`, `Calendar/CalendarEventBuilder.swift`, `Reminders/ReminderCopy.swift`
- Test: `WidgetSnapshotTests.swift`, `LiveActivityStateTests.swift`, `WatchTests.swift`, `ReminderTests.swift`

**Interfaces, produced:** `isPrivate: Bool?` on `FlightActivityAttributes` and `WidgetFlight`. It is optional, so snapshots written by older versions still decode. `FlightActivityDisplay.ident(_ raw: String, isPrivate: Bool = false) -> String`.

- [ ] **Step 1: Write the failing tests.** An old snapshot without the key decodes. A private flight shows `N628TS`, no "TBA", no gate or belt slot, and no airline mark. Calendar and reminder texts name the registration and give no check-in, gate or boarding advice.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement,** then build the iOS, macOS and Watch schemes in Debug. Expected: BUILD SUCCEEDED for each.
- [ ] **Step 4: Run the package.** Expected: PASS.
- [ ] **Step 5: Commit.** `FL-50 Private flights in widgets, Live Activity and Watch`

**Checkpoint A.** Run all SQL, function and Swift tests. Then, on the local stack, add a flight, press "I took off" and "I landed", run the archive, and find it in the Passport. Tell the owner the result before Part B.

---

## Part B: live tracking (off by default)

### Task 10: Finding take-off and landing in a trace

**Files:**
- Create: `supabase/functions/_shared/private_track.ts`, `private_track_test.ts`, `_shared/fixtures/trace_f-htve.json` (a public airliner trace, cut to two legs)

**Interfaces, produced:**

```ts
export interface TracePoint { t: number; lat: number; lon: number; alt: number | "ground" | null; gs: number | null }
export interface Detection {
  off: { at: string | null } | null;   // at null: in the air, time unknown
  on: { at: string } | null;
  last: TracePoint | null;             // null when nothing may be shown
}
export function detect(points: TracePoint[], o: {
  origin: LatLon; destination: LatLon; windowStart: number; now: number; offAt: number | null;
}): Detection
export function readTrace(body: unknown): { hex: string; flags: number; type: string | null; points: TracePoint[] }
export const isBlocked = (flags: number) => (flags & 12) !== 0;   // 4 PIA, 8 LADD
export const NEAR_KM = 10, LEFT_KM = 20, FAR_KM = 100, SLOW_KT = 200,
  OFF_SILENCE_MS = 5 * 60_000, ON_SILENCE_MS = 10 * 60_000;
```

The algorithm, which the tests alone do not settle:

1. A **start** is a moving point within `NEAR_KM` of the origin that is the first of the trace, follows a ground point, or follows a silence of at least `OFF_SILENCE_MS`. Starts are found on the whole trace, then those before `windowStart` are dropped.
2. The take-off is the first start followed by a point farther than `LEFT_KM` with no other start in between.
3. Without one: if the first point in the window is in the air, between `LEFT_KM` and `FAR_KM` from the origin, and the next point is farther, `off` is `{ at: null }`.
4. With `offAt` given, steps 1 to 3 are skipped.
5. The landing is the first point after take-off within `NEAR_KM` of the destination that is on the ground, or is slower than `SLOW_KT` and followed by a silence of `ON_SILENCE_MS`, counted up to `now` for the last point.
6. Without a take-off, `last` is null.

- [ ] **Step 1: Write the failing tests,** with a small `leg(from, to, start, minutes)` helper that builds points:
  normal flight; pickup leg landing at the origin 40 minutes before; circling the origin before landing there; trace that begins 60 km out and moves away (`at: null`); trace that begins 60 km out and comes closer (nothing, `last` null); aircraft flying elsewhere (nothing); signal lost at 15,000 ft, 60 km from the destination (no landing); landing seen only as 134 kt then silence, `now` 9 minutes later (none), 10 minutes later (last point's time); overflight of the destination at 450 kt; fuel stop at a third airport (no landing); `offAt` given with a trace that starts at midnight UTC. On the real fixture: take-off and landing at Orly, times equal to those read by hand and written in the test. `isBlocked`: 0 and 1 false; 4, 8 and 9 true.
- [ ] **Step 2: Run.** `deno test -A _shared/private_track_test.ts`. Expected: FAIL.
- [ ] **Step 3: Implement,** with `distanceKm` from Task 4. `readTrace` turns `timestamp + point[0]` seconds into milliseconds and throws on a body without `trace`.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit.** `FL-50 Find take-off and landing in an aircraft trace`

### Task 11: Asking adsb.lol for several aircraft and for a trace

**Files:**
- Modify: `supabase/functions/_shared/providers/readsb.ts`, its test file, `_shared/providers/http.ts`

**Interfaces, produced, on `Readsb`:**
- `seen(hexes: string[]): Promise<SeenAircraft[]>`, one request per 50 addresses
- `byRegistration(registration: string): Promise<SeenAircraft | null>`
- `trace(hex: string): Promise<ReturnType<typeof readTrace> | null>`, null on 404
- `SeenAircraft = { hex: string; type: string | null; flags: number; position: PositionRow | null; onGround: boolean }`

- [ ] **Step 1: Write the failing tests** with a fetch stub: 51 addresses make 2 requests and 2 charges. `F-HTVE` is asked at `/v2/reg/F-HTVE`, and the existing registration lookup moves to `/reg/` too. A gzip body without a `content-encoding` header is read, and so is a plain one. `alt_baro: "ground"` gives `onGround: true`. A 404 trace gives null. 429 stays `rate_limited`.
- [ ] **Step 2: Run.** `deno test -A _shared/providers`. Expected: the new cases fail.
- [ ] **Step 3: Implement.** Detect gzip by the first two bytes, `1f 8b`, and use `DecompressionStream("gzip")`. Refuse a body larger than 20 MB once inflated.
- [ ] **Step 4: Try the list form of `/v2/reg/a,b` once by hand** with two airliners. If it answers for both, add `byRegistrations(list)` and use it in Task 12. Write the result in `docs/free-providers.md` either way.
- [ ] **Step 5: Run and commit.** Expected: PASS. `FL-50 adsb.lol: several aircraft in one call, and traces`

### Task 12: The tracking job

**Files:**
- Create: `supabase/functions/_shared/private_job.ts`, `private_job_test.ts`, `supabase/migrations/20261225000003_private_tracking.sql`
- Modify: `_shared/providers/poll.ts` (export `apply` as `applyAlert`, with a last parameter `eventCode = "change"`), `maintenance/{handler,index}.ts`, `maintenance/index_test.ts`
- Test: `supabase/tests/private_tracking_test.sql`

**Interfaces, produced:**
- SQL `private_candidates(p_limit int default 500)`: followed private flights not finished, with both airports' coordinates and the track, departing within 1 hour or already past departure.
- `runPrivate(deps: { db; source: Pick<Readsb, "seen" | "byRegistration" | "trace"> | null; pace: QuotaCharge; push; now? }): Promise<{ checked: number; tracked: number; departed: number; landed: number; blocked: number; asked: number; failed: number; stoppedBy: string | null }>`
- `POST /maintenance?mode=private`, cron `private-track`, `*/5 * * * *`.

- [ ] **Step 1: Write the failing tests,** with a scripted source and a fixed clock:
  - No candidate: no source call. Departure in 61 minutes: not a candidate. In 59 minutes: asked, state `searching`.
  - Aircraft found: `icao24` and an empty `aircraft_type` are filled. A blocked flag gives state `blocked`, a null position, and no further call on the next run.
  - Two owners on one aircraft: one address in the `seen` call, both rows updated.
  - Seen away from the origin: one trace call, a `departure` event, `actual_off`, `off_source 'seen'`, status `en_route`. The next run makes no trace call.
  - Take-off with unknown time: status `en_route`, `actual_off` null, one event.
  - In the air: position stored, `estimated_in` is now plus distance left over ground speed, written only when it moves 5 minutes or more and speed is at least 100 kt. No `delay` event, ever.
  - Silent 10 minutes near the destination: trace, an `arrival` event, status `landed`, state `done`.
  - An aircraft that never left the origin stores no position.
  - A time that is `entered` is never replaced.
  - Stops 4 h after planned departure when never seen leaving, and 3 h after the expected arrival when no landing was seen: state `done`, status unchanged.
  - The quota refuses: `stoppedBy` is set and no state changes. A source error on one flight does not stop the others.
  - `source: null`: open tracks become `off`, and the question below still goes out.
  - Two hours after planned arrival with nothing seen or entered: one `update` event with payload `{"question": "flown"}`, `asked_at` set, once only.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** The pace counter is `adsblol.private`, at 0.7 of the source's rule, on top of the `adsblol` counter. A change of track state also touches `flights.updated_at`, so realtime tells the app. Send event code `departure` or `arrival`, never `change`.
- [ ] **Step 4: Run.** `npx supabase db reset && npx supabase test db`, then `deno test -A _shared maintenance`. Expected: PASS.
- [ ] **Step 5: Commit.** `FL-50 Track private flights every five minutes, off by default`

### Task 13: Pushes for a private flight

**Files:**
- Modify: `supabase/functions/_shared/{alerts,alert_copy}.ts`, `supabase/functions/push-sender/handler.ts`
- Test: `_shared/alerts_test.ts`, `_shared/alert_copy_test.ts`, `push-sender/index_test.ts`

Server alerts are in English today, so these are too.

| Alert | Title | Body |
|---|---|---|
| take-off, time known | `N628TS took off` | `Took off from LBG around 2:05 PM. Arrives NCE around 3:30 PM.` |
| take-off, time unknown | `N628TS took off` | `Took off from LBG. Arrives NCE around 3:30 PM.` |
| landing | `N628TS landed` | `Landed at NCE around 3:28 PM.` |
| `private_question` | `Did you take this flight?` | `N628TS from LBG to NCE. Open the app to answer.` |

- [ ] **Step 1: Write the failing tests** for the four texts above. Also: `displayIdent` is not applied to a private flight. `private_question` belongs to `takeoff_landing`. For a private flight, `push-sender` reads no inbound flight, makes no predicted delay and sends nothing to friends.
- [ ] **Step 2: Run.** `deno test -A _shared/alerts_test.ts _shared/alert_copy_test.ts push-sender`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add `owner_id` to `AlertFlight`. `detectAlerts` returns only `private_question` for a payload with `question: "flown"`.
- [ ] **Step 4: Run.** Expected: PASS, existing cases unchanged.
- [ ] **Step 5: Commit.** `FL-50 Take-off, landing and question alerts for private flights`

### Task 14: Documents, whole check, real aircraft

**Files:**
- Modify: `docs/free-providers.md`, `docs/operations.md`, `docs/data-sources.md`, `docs/app-store-checklist.md`, `BOARD.md`; `GOAL.md` only if the owner said yes

- [ ] **Step 1: Run everything.** SQL, `deno test -A`, `deno lint`, the Swift package, Debug builds of iOS and macOS, `check-strings.py`, and the charter's lint on the new Swift files. Expected: no new failure.
- [ ] **Step 2: Read the logs of a full local run.** Expected: no registration, airport or position in any line.
- [ ] **Step 3: Check the privacy manifests** (`PrivacyInfo.xcprivacy`, iOS and macOS) against Apple's current list for a planned route and an aircraft position. Write the finding, and a proposed sentence for the privacy policy, in `docs/app-store-checklist.md`. Publish nothing.
- [ ] **Step 4: Real check, local stack only.** With `PRIVATE_TRACKING=true` and no key, run `detect` on today's traces of about 10 business jets whose flags are 0, picked from the area call. Keep the counts only: flights, take-offs found, landings found. Save no registration. Write the counts in `docs/free-providers.md`. This is a first figure; following flights for several days, as the spec asks, stays open on the card.
- [ ] **Step 5: Write how to turn tracking on** in `docs/operations.md`: adsb.lol's written yes, `ADSBLOL_COMMERCIAL`, `ADSBLOL_KEY`, `PRIVATE_TRACKING`, migrations, functions. Each needs the owner's yes.
- [ ] **Step 6: Update the board.** `board set FL-50 --reste "<what is left: owner's yes for adsb.lol and deploy, several days of real checks, APNs key FL-7>"`, then `board lint`. Commit: `FL-50 Documents and board`.

## Spec coverage

| Spec section | Task |
|---|---|
| Adding the flight | 4, 7 |
| Following it, tracking sees nothing | 4, 8 |
| Alerts | 12, 13 |
| Passport | 3, 5 |
| Privacy 1 to 3 | 1, 2 |
| Privacy 4 and 5 (no path kept, what leaves) | 10, 12, 8 |
| Privacy 6 and 7 (deletion, logs) | 1, 2, 14 |
| Tracking job, cost, sources | 10, 11, 12 |
| Widgets, Live Activity, Watch | 9 |
| Privacy manifests, real check | 14 |
