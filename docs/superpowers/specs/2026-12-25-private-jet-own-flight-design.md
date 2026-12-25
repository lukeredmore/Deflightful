# Private jets: my own flight

Date: 2026-12-25. Board: FL-50. Status: draft, waiting for the owner's review.

## Why

Soma Flight finds a flight by its airline number. A private jet has no number a traveller knows, so today a private flight can only be typed into the Passport after the fact. This piece lets a traveller add a private flight they are about to take, follow it live, and find it in the Passport after landing.

Scope chosen by the owner: the traveller's **own** flight. Sharing it with friends or by link comes later. Following any jet is not wanted.

**Fit with GOAL.md.** The goal does not mention private flights. This work serves "it tells you what is happening to your flight" and "a record of every flight you take", but it comes after the App Store blockers (FL-1, FL-3, FL-6) and does not delay them. Proposed line for GOAL.md, to add only with the owner's agreement: "Private flights: a traveller can follow and keep a private flight they are on. It is visible to them alone."

## What was checked

Tested against adsb.lol on 2026-12-25 with an airliner, about ten calls. No private jet was tested.

- `/v2/reg/F-HTVE` finds the aircraft. `/v2/reg/FHTVE` finds nothing, so **the hyphen matters**. The path our code uses, `/registration/`, is now a deprecated alias of `/reg/`.
- `/v2/hex/a,b` answers for two aircraft in one call. This decides the cost: one call can cover many flights.
- `/1/trace/full/<hex>` gives the aircraft's trace for the day with times to the second. The answer is gzip data.
- The trace never said "ground", at Orly or elsewhere. At Orly it stopped at 134 kt and a barometric altitude of -175 ft. Near another airport it was lost at 15,375 ft. **Detection cannot rely on "ground" or on altitude alone, and some landings will not be seen.**
- Limits: 500 requests a day without a key, 1,000 with a free key, 7,200 for people who feed the network.
- Licence: adsb.lol's own API description says the API and data are ODbL. ODbL allows commercial use with attribution and share-alike.
- Each aircraft carries flags in the readsb format: `dbFlags & 8` means the aircraft is on the LADD list (its owner asked the FAA to limit its display), `& 4` means a temporary PIA address.

## What the traveller sees

Texts below are the English source. French ships with them. Final wording passes the design charter.

### Adding the flight

Search gets one row, "Private flight". It also appears when the typed text looks like a registration (`N628TS`, `F-HTYM`) and matches no flight number. It opens a sheet:

| Field | Rule |
|---|---|
| Registration | Required. 2 to 10 letters, digits or hyphens, stored in capitals, hyphen kept |
| From, To | Required, from our airport list, and different |
| Departure | Required, date and time in the departure airport's zone, from 12 hours ago to 30 days ahead |
| Arrival | Optional, in the arrival airport's zone. Empty means an estimate |
| Aircraft | Optional, from the 42 bundled business jet types. Filled by the source when it knows |

The button reads "Add my flight". One line above it reads "Only for a flight you are on. Only you can see it."

The flight counts toward the free plan's three followed flights, like any other. The same registration within two hours of the same departure opens the existing flight.

### Following it

It sits in My Flights with the registration where the flight number goes and the generic plane mark. Its page shows route, times, map, aircraft, notes and weather. It never shows a gate, terminal, belt, airline, check-in, delay prediction, alternate flights, connection risk or share button, because none of these has a real value for a private flight.

One status line says what is known:

| Situation | Line |
|---|---|
| Before the window | Tracking starts 1 hour before departure |
| In the window, not seen | Not seen yet |
| Seen leaving | Took off around 14:05 |
| In the air, signal recent | the usual live line |
| In the air, no signal for 15 minutes | Last seen 14:52 |
| Seen landing | Landed around 16:10 |
| Aircraft on the LADD or PIA list | This aircraft is not tracked live |
| No tracking source configured | Live tracking is unavailable |

"Around" stays on every time that comes from receivers. A time typed by the traveller has no "around".

An arrival without a typed time is labelled "Estimated". In the air it is worked out again from distance left and ground speed.

### When tracking sees nothing

This will be common: small airfields have few receivers. The page always offers "I took off", "I landed" and "Flight canceled", each with an editable time. The traveller can edit the route, times and registration until take-off, since operators often swap aircraft. A new registration restarts tracking.

If nothing was seen or entered two hours after the planned arrival, one notification asks "Did you take this flight?". Without an answer within 72 hours, the flight leaves My Flights with no Passport entry, as an airline flight never seen leaving does today.

### Alerts

A push and a Live Activity update for take-off and landing, plus the question above. No delay alerts: a traveller's plan is not a published schedule. A time the traveller types sends no push. Real pushes still wait for the APNs key (FL-7).

### Passport

An hour after landing the flight moves to the Passport as a private flight: no flight number, no airline, with registration, aircraft type, distance and air time when both runway times are known. Block time stays empty. Delay stays empty, so the flight does not enter the delay figures. It counts on the "Private flights" line of the Passport card.

## Privacy

This is the main risk. A tail, a route and a time say where a person is.

1. **Owner only.** Today any signed-in user can read every row of `flights` and `flight_events`. A private flight row is readable by its owner alone, including through realtime.
2. **Refused elsewhere as unknown.** Every server function that takes a flight ID answers "not found" when a private flight belongs to someone else. A database trigger also refuses a follow by anyone but the owner.
3. **Not in friends or sharing.** Friends' flights, friends' alerts and share links leave it out. The totals a traveller already shares with friends keep counting private flights once they are in the Passport, as today.
4. **No path kept.** We store only the latest position. A trace is read in memory for the planned window, then dropped. Points outside the window are ignored.
5. **What leaves our server.** The registration or aircraft address goes to the tracking source, with nothing about the user. No private flight goes to the text model or to insights.
6. **Deletion.** Removing the flight deletes its row at once. Deleting the account deletes all of them. An archived flight's live row goes a week later with the existing cleanup.
7. **Logs** carry the flight ID, never the registration or the route.

**A limit we cannot remove.** We cannot prove that a person is on the aircraft they type. Someone could enter another person's jet. These rules reduce the harm: route and time must be known in advance, tracking covers one window and stops at landing, a flight that did not leave from the stated airport shows no position, no past movement is ever shown, and an account can add 10 private flights per 30 days. Aircraft whose owners asked for limited display are not tracked live (decision 1).

## How it is built

### Storage: reuse `flights`, with an owner

| Approach | For | Against |
|---|---|---|
| **A. `flights.owner_id`, null for airline flights (chosen)** | Following, realtime, Live Activity, pushes, widgets and archive work as they are | Every reader must respect the owner |
| B. A separate `private_flights` table | Isolated by design | A second copy of following, alerts, Live Activity, widgets and archive |
| C. On the phone only | Nothing on the server | No tracking or alert while the app is closed |

A is chosen because the readers are few and can be listed: `flight-page`, `flight-insights`, `faa-status`, `alternate-flights`, `share-flight`, `follow-flight`, `flight-position`, `push-sender`, `flight-lookup`, `maintenance`, and the SQL functions of friends, shares, polling and archive.

Migration:

- `flights.owner_id uuid null references auth.users on delete cascade`. `provider_id` is `private:<uuid>`. `ident` holds the registration, so titles, pushes and widgets need no new field. `operator` stays null.
- `flights_read` becomes `owner_id is null or owner_id = auth.uid()`. `flight_events_read` follows its flight.
- A trigger on `user_flights` refuses a private flight for another user.
- `private_flight_tracks`, one row per private flight: aircraft address, last check, last seen, tracking state (`waiting`, `searching`, `tracked`, `blocked`, `done`), and the source of each runway time (`seen` or `entered`). Readable by the owner, written by the server only.
- `poll_candidates`, `friend_flights` and `friend_alert_watchers` leave private flights out.
- `create_private_flight` checks the plan limit through `try_follow` and creates everything in one transaction.
- `archive_landed_flights` writes an empty `ident`, a null airline and no delay for a private flight. It files a flight seen or said to have left even if the landing was never seen, without air time.
- New functions are revoked from public, anon and authenticated.

### Server functions

`private-flight` (signed in): create, edit before take-off, and the actions `took_off`, `landed`, `canceled`. Removing uses the existing unfollow. The server checks every field again and works out the estimated arrival when none is given.

One shared helper loads a flight for a user and hides other people's private flights. Every function above that takes a flight ID uses it.

`flight-position` returns the stored position for a private flight and calls no source. The job below is the only caller, so tracking has one cost.

### Tracking job

`maintenance?mode=private`, every 5 minutes. It makes no call when no flight is in its window.

**Window.** From 1 hour before departure until landing. It stops 4 hours after planned departure if the aircraft was never seen leaving, and 3 hours after the expected arrival if the landing was not seen.

**Each run:**

1. For a flight with no aircraft address, look it up by registration, hyphen kept. A silent aircraft answers nothing, so this repeats each run.
2. Ask for all known addresses in one call, up to 50 per call.
3. If a flight has a LADD or PIA flag, mark it `blocked`, store no position and stop.
4. Read the trace only when the state may have changed: first seen away from the departure airport, or silent for 10 minutes after being near the arrival airport.
5. Store the change through `process_alert`, so events and pushes work as for airline flights. That function emits departure and arrival only for those event codes, so the job sends `departure` and `arrival`, not `change`.

**Take-off.** "Near" means within 10 km of the airport. The aircraft was near the departure airport inside the window, then more than 20 km away. The time is the first moving point after the last ground point, or after the last silence of 5 minutes or more. An aircraft arriving to pick up its passengers moves toward the airport and does not count. If the first sighting is within 100 km and moving away, the flight is in the air with no take-off time. Any other sighting is ignored and shows no position.

**Landing.** After take-off, the aircraft is near the arrival airport and either reports the ground, or was slower than 200 kt and then silent for 10 minutes. The time is the first ground point, or the last point heard. A signal lost farther away is not a landing.

**Another airport.** If the aircraft comes to rest elsewhere, nothing is decided for the traveller. A fuel stop and a diversion look the same. The page keeps "Last seen", and "I landed" lets them pick the airport.

The rules are pure functions over a list of points, so they are tested without a network.

### Cost

One call covers up to 50 flights, so positions cost at most 288 calls a day whatever the number of flights. Lookups by registration and two or three traces per flight come on top: about 5 to 25 calls a flight. With the free key and 700 calls a day reserved for this job, that is roughly 15 to 80 private flights a day. The count goes through the existing quota table. When it runs out, flights keep their last state and the manual buttons work. Whether `/v2/reg/` also accepts a list is to be tested during the build; it would raise the lower figure.

### Sources

| Source | Use | State |
|---|---|---|
| adsb.lol | First choice | Off until `ADSBLOL_COMMERCIAL=true`. Its API description states ODbL. The repo's rule is to have their written yes first |
| adsb.fi | Development only | Personal use only, never in the public app |
| FlightAware AeroAPI | Paid option | Looks up by registration, may hide blocked aircraft, from $100 a month. Not part of this piece |

Without a source, adding, manual times and the Passport still work. The first release can ship that way.

ODbL needs a visible credit on the Acknowledgements screen. We store no database of positions, which limits what share-alike could cover; the owner confirms this reading before public release.

### App

- `Flight` gains `isPrivate`, read from `owner_id`. Code that reads an airline from the first two characters of an ident (logos, `DelayReport.airlineKey`) skips private flights. This closes the wrong airline case left open in FL-49.
- `FlightService` gains create, edit and the three actions, in the real and in-memory services.
- One new sheet, `PrivateFlightSheet`, reuses the airport and aircraft pickers of the manual Passport editor.
- The flight page, row, widgets, Live Activity and Watch hide airline-only parts through `isPrivate`.
- iPhone, iPad and Mac can add a private flight. Watch and widgets display it. The web version is out of scope.
- Adding needs a connection. Offline, the sheet keeps what was typed and says so.

The App Store privacy manifests are checked before release: a planned private route may need no new category, but this must be confirmed, along with one sentence in the privacy policy.

## Tests

- **SQL:** a second user reads no private flight, event or track; cannot follow it; friends functions omit it; the archive writes empty ident, null airline, no delay; never-seen flights leave no entry; airline flights behave as before.
- **Functions:** each function taking a flight ID answers "not found" to a non-owner; field checks; limits; edit refused after take-off.
- **Detection,** on recorded and built traces: normal flight, pickup leg before departure, gap at take-off, signal lost high, landing without "ground", overflight of the arrival airport, fuel stop, wrong airport, blocked aircraft, midnight UTC.
- **Swift:** registration rules, status line for each situation, hidden sections, both languages, largest text size, VoiceOver.
- **Real check:** follow several real private aircraft without a LADD or PIA flag for a few days in development, and write down how many take-offs and landings are seen. This number decides how the feature is described in the App Store. Nothing about the aircraft is published.

## Order of work

1. Privacy base: owner, access rules, helper, tests. Nothing else starts before it passes.
2. Adding, manual times, Passport. Useful with no source and no cost.
3. Tracking job and alerts, off by default.
4. Real check, then the owner's decision to turn tracking on.

No Supabase cloud change, key or deploy happens without the owner's explicit yes.

## Out of scope

Sharing and friends, following a jet one is not on, past movements of an aircraft, helicopters, fixed base operator details, several legs in one entry, CO2 for private flights, web version, AeroAPI.

## Decisions for the owner

1. **Aircraft on the LADD or PIA list: no live tracking (recommended).** It respects the aircraft owner's request and limits misuse. The cost is real: many business jets are on it, and their passengers get manual times only. The alternative is to show them, which the source allows technically.
2. **GOAL.md:** add the proposed line, yes or no.
3. **adsb.lol:** ask them for a written yes before public release, as the repo's rule says. The owner sends the message.
