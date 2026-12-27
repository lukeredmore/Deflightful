import Foundation
import Testing
@testable import FlightKit

/// Calendar sync: the event a flight becomes, and the sync's create, update, move, dedupe and remove
/// rules on a fake event store.
@Suite @MainActor struct CalendarSyncTests {
    typealias R = ReminderTests

    // MARK: Builder

    @Test func aFlightBecomesOneEventFromDepartureToArrival() throws {
        let f = R.af84()
        let d = try #require(CalendarEventBuilder.draft(for: f, origin: R.cdg, destination: R.sfo,
                                                        details: FollowDetails(seat: "32A", bookingCode: "ABC123")))
        #expect(d.title == "AF 84 Paris to San Francisco")
        #expect(d.location == "Paris Charles de Gaulle (CDG)")
        #expect(d.latitude == 49.0 && d.longitude == 2.55)
        #expect(d.start == R.date("2026-11-03T22:30:00Z"))
        #expect(d.end == R.date("2026-11-04T09:30:00Z"))
        #expect(d.timeZone.identifier == "Europe/Paris")
        #expect(d.url.absoluteString == "somaflight://flight/0f8fad5b-d9cb-469f-a165-70867728950e")
        #expect(d.notes == """
            Departs CDG at 23:30 Paris time, terminal 2E, gate K36.
            Arrives SFO at 01:30 San Francisco time.
            Seat 32A. Booking code ABC123.
            Kept up to date by Soma Flight.
            """)
        let dashes = CharacterSet(charactersIn: "\u{2013}\u{2014}")
        #expect((d.title + d.notes).rangeOfCharacter(from: dashes) == nil)
    }

    @Test func theEventFollowsTheBestTimesAndTheStatus() throws {
        var f = R.af84(estimated: "2026-11-03T23:00:00Z")
        f.estimatedIn = R.date("2026-11-04T10:05:00Z")
        f.status = .canceled
        let d = try #require(CalendarEventBuilder.draft(for: f, origin: R.cdg, destination: R.sfo, details: nil, clock: .h12))
        #expect(d.start == R.date("2026-11-03T23:00:00Z"))
        #expect(d.end == R.date("2026-11-04T10:05:00Z"))
        #expect(d.title == "Canceled: AF 84 Paris to San Francisco")
        #expect(d.notes.hasPrefix("This flight is canceled.\nDeparts CDG at 12:00 AM Paris time"))
        #expect(!d.notes.contains("Seat"))
    }

    @Test func unknownAirportsAndMissingTimes() throws {
        var f = R.af84()
        f.scheduledIn = nil
        let d = try #require(CalendarEventBuilder.draft(for: f, origin: nil, destination: nil, details: nil))
        #expect(d.title == "AF 84 CDG to SFO")
        #expect(d.location == "CDG")
        #expect(d.latitude == nil)
        #expect(d.end == d.start.addingTimeInterval(3600))
        f.scheduledOut = nil
        #expect(CalendarEventBuilder.draft(for: f, origin: R.cdg, destination: R.sfo, details: nil) == nil)
    }

    @Test func aPrivateFlightsEventHasNoAirlineFacts() throws {
        var f = R.jet()
        let details = FollowDetails(seat: "1A", bookingCode: "ABC123")
        func draft() throws -> CalendarEventDraft {
            try #require(CalendarEventBuilder.draft(for: f, origin: R.cdg, destination: R.sfo, details: details))
        }
        #expect(try draft().title == "N628TS Paris to San Francisco")
        #expect(try draft().notes == """
            Departs CDG at 14:00 Paris time.
            Arrives SFO at 16:00 San Francisco time.
            Kept up to date by Soma Flight.
            """)
        f.estimatedIn = f.scheduledIn; f.scheduledIn = nil
        #expect(try draft().notes.contains("Arrives SFO at 16:00 San Francisco time, estimated."))
        // The runway times, which may come from a receiver.
        f.status = .landed
        f.actualOff = R.date("2026-11-03T13:20:00Z"); f.actualOn = R.date("2026-11-04T00:30:00Z")
        let down = try draft()
        #expect(down.start == f.actualOff && down.end == f.actualOn)
        #expect(down.notes.hasPrefix("Left CDG around 14:20 Paris time.\nLanded at SFO around 16:30 San Francisco time."))
        f.status = .canceled
        #expect(try draft().title == "Canceled: N628TS Paris to San Francisco")
        #expect(try draft().notes.hasPrefix("This flight is canceled.\n"))
    }

    // MARK: Sync

    static func sync(_ store: FakeCalendarStore, defaults: UserDefaults? = nil,
                     details: @escaping @Sendable (Flight.ID) async -> FollowDetails? = { _ in nil }) -> CalendarSync {
        CalendarSync(store: store, lookup: R.lookup, details: details, clock: { .h24 }, defaults: defaults)
    }

    @Test func turningItOnAsksMakesTheCalendarAndAddsEveryFlight() async throws {
        let store = FakeCalendarStore()
        let s = Self.sync(store)
        await s.sync([R.af84(), R.domestic()])
        #expect(store.events.isEmpty, "nothing before the switch")
        await s.setEnabled(true)
        await s.sync([R.af84(), R.domestic()])
        #expect(s.access == .full && s.isEnabled)
        let made = try #require(store.all.first { $0.title == "Soma Flight" })
        #expect(s.calendarId == made.id && s.appCalendarId == made.id)
        #expect(store.events.count == 2 && store.creates == 2)
        #expect(store.events.values.allSatisfy { $0.calendarId == made.id })
        // The same list again writes nothing.
        await s.sync([R.af84(), R.domestic()])
        #expect(store.creates == 2 && store.updates == 0)
    }

    @Test func aChangeUpdatesTheSameEventAndUnfollowRemovesIt() async throws {
        let store = FakeCalendarStore()
        let s = Self.sync(store)
        await s.setEnabled(true)
        let f = R.af84(), g = R.domestic()
        await s.sync([f, g])
        var moved = f
        moved.gateOrigin = "L22"
        moved.estimatedOut = R.date("2026-11-03T23:10:00Z")
        await s.sync([moved, g])
        #expect(store.creates == 2 && store.updates == 1)
        let event = try #require(store.events.values.first { $0.draft.url == FlightLink.url(for: f.id) })
        #expect(event.draft.notes.contains("gate L22"))
        #expect(event.draft.start == R.date("2026-11-03T23:10:00Z"))
        var canceled = moved
        canceled.status = .canceled
        await s.sync([canceled, g])
        #expect(store.events.values.contains { $0.draft.title == "Canceled: AF 84 Paris to San Francisco" })
        #expect(store.events.count == 2 && store.creates == 2)
        await s.sync([g])
        #expect(store.events.count == 1 && store.removals == 1)
        #expect(s.eventCount == 1)
    }

    @Test func aRelaunchNeverDuplicatesAndADeletedEventComesBackOnce() async throws {
        let defaults = try #require(UserDefaults(suiteName: "calendar-\(UUID().uuidString)"))
        let store = FakeCalendarStore()
        let first = Self.sync(store, defaults: defaults)
        await first.setEnabled(true)
        await first.sync([R.af84(), R.domestic()])
        // A new launch reads the kept identifiers.
        let again = Self.sync(store, defaults: defaults)
        #expect(again.isEnabled)
        await again.sync([R.af84(), R.domestic()])
        #expect(store.creates == 2 && store.updates == 0)
        // Deleted in the Calendar app: the next sync adds it again, once.
        let id = try #require(store.events.first { $0.value.draft.url == FlightLink.url(for: R.af84().id) }?.key)
        store.deleteEvent(id)
        await again.sync([R.af84(), R.domestic()])
        await again.sync([R.af84(), R.domestic()])
        #expect(store.creates == 3 && store.events.count == 2)
    }

    @Test func choosingAnotherCalendarMovesTheEvents() async {
        let store = FakeCalendarStore()
        let s = Self.sync(store)
        await s.setEnabled(true)
        await s.sync([R.af84()])
        s.choose(calendar: "work")
        await s.sync([R.af84()])
        #expect(store.events.count == 1 && store.creates == 1 && store.updates == 1)
        #expect(store.events.values.first?.calendarId == "work")
    }

    @Test func turningItOffRemovesEveryEvent() async {
        let store = FakeCalendarStore()
        let s = Self.sync(store)
        await s.setEnabled(true)
        await s.sync([R.af84(), R.domestic()])
        await s.setEnabled(false)
        await s.sync([R.af84(), R.domestic()])
        #expect(store.events.isEmpty && store.removals == 2)
        #expect(!s.isEnabled && s.eventCount == 0)
    }

    @Test func refusedAccessLeavesItOffAndTouchesNothing() async {
        let store = FakeCalendarStore(grant: .denied)
        let s = Self.sync(store)
        await s.setEnabled(true)
        await s.sync([R.af84()])
        #expect(s.access == .denied && !s.isEnabled)
        #expect(store.events.isEmpty && store.all.count == 2)
        let writeOnly = FakeCalendarStore(grant: .writeOnly)
        let w = Self.sync(writeOnly)
        await w.setEnabled(true)
        #expect(w.access == .writeOnly && !w.isEnabled)
    }

    @Test func aDeletedCalendarIsReportedAndAPickFixesIt() async throws {
        let store = FakeCalendarStore()
        let s = Self.sync(store)
        await s.setEnabled(true)
        await s.sync([R.af84()])
        store.deleteCalendar(try #require(s.calendarId))
        await s.sync([R.af84()])
        #expect(s.calendarMissing)
        s.choose(calendar: "home")
        await s.sync([R.af84()])
        #expect(!s.calendarMissing)
        #expect(store.events.values.map(\.calendarId) == ["home"])
    }

    @Test func seatAndBookingCodeAreAskedOnceInAWhile() async throws {
        let store = FakeCalendarStore()
        let calls = CalendarCallCounter()
        let s = Self.sync(store) { _ in
            await calls.bump()
            return FollowDetails(seat: "12A", bookingCode: "XYZ789")
        }
        await s.setEnabled(true)
        await s.sync([R.af84()])
        await s.sync([R.af84()])
        #expect(await calls.value == 1)
        #expect(store.events.values.first?.draft.notes.contains("Seat 12A. Booking code XYZ789.") == true)
    }

    @Test func theHomeFeedsTheList() async throws {
        let env = try await AppEnvironment.fake()
        let home = HomeModel(env: env)
        let store = FakeCalendarStore()
        let s = CalendarSync(store: store, lookup: env.lookup, clock: { .h24 }, defaults: nil)
        home.attachCalendar(s)
        await s.setEnabled(true)
        await home.load()
        await s.idle()
        let dated = home.followed.filter { $0.scheduledOut != nil || $0.estimatedOut != nil || $0.actualOut != nil }
        #expect(store.events.count == dated.count)
        #expect(!dated.isEmpty)
    }

    // MARK: Auto-Import (Read-Side)

    @Test func stateDecodesLegacyJSONAndAutoImportRespectsAccess() async throws {
        let suite = "calendar-legacy-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let legacyJSON = #"{"enabled":true,"calendarId":"home","events":{}}"#
        defaults.set(Data(legacyJSON.utf8), forKey: CalendarSync.defaultsKey)

        let granted = Self.sync(FakeCalendarStore(), defaults: defaults)
        #expect(granted.isEnabled)
        #expect(!granted.isAutoImportEnabled)
        #expect(granted.dismissedEventIds.isEmpty)

        await granted.setAutoImportEnabled(true)
        #expect(granted.access == .full && granted.isAutoImportEnabled)
        let relaunched = Self.sync(FakeCalendarStore(), defaults: defaults)
        #expect(relaunched.isAutoImportEnabled)
        await relaunched.setAutoImportEnabled(false)
        #expect(!relaunched.isAutoImportEnabled)

        let denied = Self.sync(FakeCalendarStore(grant: .denied))
        await denied.setAutoImportEnabled(true)
        #expect(denied.access == .denied && !denied.isAutoImportEnabled)

        let writeOnly = Self.sync(FakeCalendarStore(grant: .writeOnly))
        await writeOnly.setAutoImportEnabled(true)
        #expect(writeOnly.access == .writeOnly && !writeOnly.isAutoImportEnabled)
    }

    @Test func autoImportQueuesStrongUpcomingMatchesAndSkipsLikelyOwnAndPast() async throws {
        let env = try await AppEnvironment.fake()
        let home = HomeModel(env: env)
        let now = R.date("2026-10-01T12:00:00Z")
        let store = FakeCalendarStore(access: .full)
        let sync = CalendarSync(store: store, lookup: env.lookup, clock: { .h24 }, defaults: nil)
        home.attachCalendar(sync)
        await sync.setEnabled(true)
        await sync.setAutoImportEnabled(true)

        let appCalId = try #require(sync.appCalendarId)
        store.external = [
            // Strong upcoming match -> queued
            CalendarEventSnapshot(id: "strong-upcoming", title: "Flight AF 84 CDG -> SFO",
                                  start: R.date("2026-11-15T10:00:00Z"), end: R.date("2026-11-15T21:00:00Z")),
            // Likely match (missing destination) -> skipped
            CalendarEventSnapshot(id: "likely-upcoming", title: "Flight UA 990",
                                  location: "SFO",
                                  start: R.date("2026-11-16T10:00:00Z"), end: R.date("2026-11-16T14:00:00Z")),
            // Own Soma Flight event -> skipped
            CalendarEventSnapshot(id: "own-event", title: "LH 400 FRA to JFK",
                                  url: URL(string: "somaflight://flight/\(UUID().uuidString)"),
                                  start: R.date("2026-11-17T10:00:00Z"), end: R.date("2026-11-17T18:00:00Z"),
                                  calendarId: appCalId),
            // Past event -> skipped
            CalendarEventSnapshot(id: "past-event", title: "Flight BA 178 JFK -> LHR",
                                  start: R.date("2026-09-15T10:00:00Z"), end: R.date("2026-09-15T22:00:00Z")),
        ]

        await home.syncCalendarImports(now: now)
        #expect(home.followLater.items.map(\.ident) == ["AF84"])
    }

    @Test func removingOrUnfollowingDismissesEventAndPreventsReimport() async throws {
        let suite = "calendar-dismiss-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let env = try await AppEnvironment.fake()
        let home = HomeModel(env: env)
        await home.load()

        let now = R.date("2026-10-01T12:00:00Z")
        let store = FakeCalendarStore(access: .full)
        let sync = CalendarSync(store: store, lookup: env.lookup, clock: { .h24 }, defaults: defaults)
        home.attachCalendar(sync)
        await sync.setAutoImportEnabled(true)

        store.external = [
            CalendarEventSnapshot(id: "ev-remove-planned", title: "Flight AF 84 CDG -> SFO",
                                  start: R.date("2026-11-20T10:00:00Z"), end: R.date("2026-11-20T21:00:00Z")),
        ]

        await home.syncCalendarImports(now: now)
        let queued = try #require(home.followLater.items.first { $0.ident == "AF84" })
        home.followLater.remove(queued.id)
        #expect(sync.dismissedEventIds.contains("ev-remove-planned"))

        await home.syncCalendarImports(now: now)
        #expect(!home.followLater.items.contains { $0.ident == "AF84" })

        // Unfollowing a followed flight also dismisses its recorded source event.
        let followed = try #require(home.followed.first)
        let followedKey = try #require(PlannedFlight.followKey(followed, reference: env.reference, airport: env.lookup))
        sync.recordImportedEvent(id: "ev-unfollowed", forFollowKey: followedKey)
        home.unfollowWithUndo(followed)
        await home.commitPendingUnfollows()
        #expect(sync.dismissedEventIds.contains("ev-unfollowed"))
    }
}

actor CalendarCallCounter {
    private(set) var value = 0
    func bump() { value += 1 }
}
