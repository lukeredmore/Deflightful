import Foundation
import Synchronization
import Testing
@testable import FlightKit

/// The private flight's page: its one status line, what the traveller can say about it, what it never shows,
/// and what its store never asks for.
@MainActor @Suite struct PrivateFlightPageTests {
    static let paris = TimeZone(identifier: "Europe/Paris")!
    static let london = TimeZone(identifier: "Europe/London")!

    /// 25 December 2026 at `h:m` in `tz`.
    static func at(_ h: Int, _ m: Int, _ tz: TimeZone = paris) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: h, minute: m))!
    }

    /// Paris 14:00 to London, landing planned at 15:10 London time.
    static func flight(_ status: FlightStatus = .scheduled, off: Date? = nil, on: Date? = nil) -> Flight {
        Flight(providerId: "private:1", ident: "N628TS", originIcao: "LFPB", destinationIcao: "EGLF",
               scheduledOut: at(14, 0), scheduledIn: at(15, 10, london), actualOff: off, actualOn: on,
               aircraftType: "GLF6", registration: "N628TS", status: status, ownerId: UUID())
    }

    static func line(_ f: Flight, _ track: PrivateTrack?, now: Date, clock: TimeStyle = .h24) -> String? {
        PrivateFlightStatus.line(f, track: track, now: now, origin: paris, destination: london, clock: clock)
    }

    // MARK: The status line

    @Test func noTrackingSource() {
        #expect(Self.line(Self.flight(), PrivateTrack(state: .off), now: Self.at(9, 0)) == "Live tracking is unavailable")
        #expect(Self.line(Self.flight(), PrivateTrack(state: .off), now: Self.at(13, 30)) == "Live tracking is unavailable")
    }

    @Test func beforeTheWindow() {
        let t = PrivateTrack(state: .waiting)
        #expect(Self.line(Self.flight(), t, now: Self.at(12, 59)) == "Tracking starts 1 hour before departure")
        // At one hour exactly the window opens.
        #expect(Self.line(Self.flight(), t, now: Self.at(13, 0)) == "Not seen yet")
    }

    @Test func inTheWindowNotSeen() {
        #expect(Self.line(Self.flight(), PrivateTrack(state: .searching), now: Self.at(13, 30)) == "Not seen yet")
    }

    @Test func takeOffSeenOrEntered() {
        let f = Self.flight(.enRoute, off: Self.at(14, 5))
        #expect(Self.line(f, PrivateTrack(state: .tracked, offSource: .seen, lastSeenAt: Self.at(14, 10)), now: Self.at(14, 12))
                == "Took off around 14:05")
        #expect(Self.line(f, PrivateTrack(state: .searching, offSource: .entered), now: Self.at(14, 30)) == "Took off at 14:05")
        #expect(Self.line(f, PrivateTrack(state: .searching, offSource: .entered), now: Self.at(14, 30), clock: .h12)?
            .contains("2:05") == true)
    }

    @Test func noSignalForFifteenMinutes() {
        let f = Self.flight(.enRoute, off: Self.at(14, 5))
        let t = PrivateTrack(state: .tracked, offSource: .seen, lastSeenAt: Self.at(14, 52))
        #expect(Self.line(f, t, now: Self.at(15, 6)) == "Took off around 14:05")
        #expect(Self.line(f, t, now: Self.at(15, 7)) == "Last seen 14:52")
    }

    /// The aircraft was last heard at the gate, then its passenger said it left: that is the later news.
    @Test func aTakeOffAfterTheLastSignalWins() {
        let f = Self.flight(.enRoute, off: Self.at(14, 5))
        let t = PrivateTrack(state: .tracked, offSource: .entered, lastSeenAt: Self.at(14, 0))
        #expect(Self.line(f, t, now: Self.at(14, 40)) == "Took off at 14:05")
    }

    @Test func landingReadsOnTheArrivalClock() {
        let f = Self.flight(.landed, off: Self.at(14, 5), on: Self.at(16, 10, Self.london))
        #expect(Self.line(f, PrivateTrack(state: .done, onSource: .seen), now: Self.at(18, 0)) == "Landed around 16:10")
        #expect(Self.line(f, PrivateTrack(state: .done, onSource: .entered), now: Self.at(18, 0)) == "Landed at 16:10")
    }

    @Test func blockedAircraft() {
        #expect(Self.line(Self.flight(), PrivateTrack(state: .blocked), now: Self.at(13, 30)) == "This aircraft is not tracked live")
        #expect(Self.line(Self.flight(), PrivateTrack(state: .blocked), now: Self.at(9, 0)) == "This aircraft is not tracked live")
    }

    @Test func landedWinsOverBlockedAndOff() {
        let f = Self.flight(.landed, on: Self.at(16, 10, Self.london))
        for state in [PrivateTrack.State.blocked, .off] {
            #expect(Self.line(f, PrivateTrack(state: state, onSource: .entered), now: Self.at(18, 0)) == "Landed at 16:10")
        }
    }

    @Test func theUsualLineOtherwise() {
        // Canceled, in the air with a recent signal and no take-off time, not read yet, an airline flight.
        #expect(Self.line(Self.flight(.canceled), PrivateTrack(state: .done), now: Self.at(13, 30)) == nil)
        #expect(Self.line(Self.flight(.enRoute), PrivateTrack(state: .tracked, lastSeenAt: Self.at(14, 28)), now: Self.at(14, 30)) == nil)
        #expect(Self.line(Self.flight(), nil, now: Self.at(13, 30)) == nil)
        // A landing whose source is not known is not called seen or entered.
        #expect(Self.line(Self.flight(.landed, on: Self.at(16, 10)), nil, now: Self.at(18, 0)) == nil)
        var airline = Self.flight(); airline.ownerId = nil
        #expect(Self.line(airline, PrivateTrack(state: .off), now: Self.at(13, 30)) == nil)
    }

    // MARK: Hidden sections

    @Test func hidesWhatHasNoRealValue() {
        let hidden: Set<PrivateFlightPage.Section> = [.connections, .cancellationKit, .security, .brief, .forecast, .inbound,
                                                      .airline, .updatesSource, .share, .gates, .boardingPass, .boardingGroup]
        let shown: Set<PrivateFlightPage.Section> = [.aircraft, .timetable, .notes, .sun, .window, .landmarks, .destination]
        for s in hidden { #expect(PrivateFlightPage.hides(s)) }
        for s in shown { #expect(!PrivateFlightPage.hides(s)) }
        #expect(hidden.union(shown) == Set(PrivateFlightPage.Section.allCases))
    }

    // MARK: Actions

    @Test func actionsFollowTheFlight() {
        typealias Page = PrivateFlightPage
        // More than 12 hours before departure the server refuses a time: only "Flight canceled" is left.
        #expect(Page.actions(Self.flight(), now: Self.at(1, 59)) == [.canceled])
        #expect(Page.actions(Self.flight(), now: Self.at(2, 1)) == [.tookOff, .landed, .canceled])
        #expect(Page.actions(Self.flight(.enRoute, off: Self.at(14, 5)), now: Self.at(14, 30)) == [.landed, .tookOff])
        #expect(Page.actions(Self.flight(.landed, off: Self.at(14, 5), on: Self.at(15, 0)), now: Self.at(16, 30)) == [.landed])
        #expect(Page.actions(Self.flight(.canceled), now: Self.at(14, 30)).isEmpty)
        #expect(Page.actions(Self.flight(.arrived), now: Self.at(14, 30)).isEmpty)
        // Nothing to do on a flight from the Passport or an airline one.
        #expect(Page.actions(Self.past().asFlight, now: Self.at(14, 30)).isEmpty)
        var airline = Self.flight(); airline.ownerId = nil
        #expect(Page.actions(airline, now: Self.at(14, 30)).isEmpty)
    }

    /// Said once, the same button corrects: it never says "I landed" on a flight that has landed.
    @Test func whatWasSaidCanBeCorrected() {
        typealias Page = PrivateFlightPage
        let now = Self.at(16, 30), off = Self.at(14, 5), on = Self.at(16, 0)
        let before = Self.flight(), air = Self.flight(.enRoute, off: off), down = Self.flight(.landed, off: off, on: on)
        #expect(Page.title(.tookOff, before) == "I took off" && Page.title(.landed, before) == "I landed")
        #expect(Page.title(.tookOff, air) == "Correct take-off" && Page.title(.landed, air) == "I landed")
        #expect(Page.title(.landed, down) == "Correct landing")
        // Seen in the air with no take-off time: there is nothing to correct yet.
        #expect(Page.title(.tookOff, Self.flight(.enRoute)) == "I took off")
        #expect(Page.start(.tookOff, before, now: now) == now && Page.start(.landed, air, now: now) == now)
        #expect(Page.start(.tookOff, air, now: now) == off && Page.start(.landed, down, now: now) == on)
    }

    /// One filled button at most, and it says something new: a correction is never the main one.
    @Test func aCorrectionIsNeverTheMainButton() {
        typealias Page = PrivateFlightPage
        let off = Self.at(14, 5)
        #expect(Page.main(Self.flight(), now: Self.at(14, 0)) == .tookOff)
        #expect(Page.main(Self.flight(.enRoute, off: off), now: Self.at(16, 0)) == .landed)
        #expect(Page.main(Self.flight(.landed, off: off, on: Self.at(16, 0)), now: Self.at(16, 30)) == nil)
        #expect(Page.main(Self.flight(.canceled), now: Self.at(14, 0)) == nil)
        // Only cancelling is possible: nothing is filled.
        #expect(Page.main(Self.flight(), now: Self.at(1, 0)) == nil)
    }

    /// The page's clock ticks once a minute: just after "I took off" it still reads a time before the take-off.
    @Test func theLandingIsOfferedAsSoonAsItIsInTheAir() {
        typealias Page = PrivateFlightPage
        let off = Self.at(14, 5).addingTimeInterval(40), tick = Self.at(14, 5)
        let air = Self.flight(.enRoute, off: off)
        #expect(Page.actions(air, now: tick) == [.landed, .tookOff])
        #expect(Page.main(air, now: tick) == .landed)
        #expect(Page.times(.landed, air, now: tick) == off...off)
        #expect(Page.times(.landed, air, now: Self.at(16, 0)) == off...Self.at(16, 0))
    }

    // MARK: The typed time

    static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    static let denver = TimeZone(identifier: "America/Denver")!

    /// 16:10 is what the clock on the wall said: another airport changes the instant, not the clock.
    @Test func thePickedClockStaysWhenTheAirportChanges() {
        let now = Self.at(18, 0, Self.losAngeles)
        var time = PrivateFlightClock(start: now)
        let range = Self.at(9, 0, Self.losAngeles)...now
        time.pick(PrivateFlightClock.clock(Self.at(16, 10, Self.losAngeles), in: Self.losAngeles))
        #expect(time.instant(in: Self.losAngeles, range) == Self.at(16, 10, Self.losAngeles))
        #expect(time.instant(in: Self.denver, range) == Self.at(16, 10, Self.denver))
        #expect(time.shown(in: Self.denver, range) == time.shown(in: Self.losAngeles, range))
    }

    @Test func anUntouchedTimeStaysTheSameInstant() {
        // Seconds included: "now" is not rounded.
        let now = Self.at(18, 0, Self.losAngeles).addingTimeInterval(42)
        let time = PrivateFlightClock(start: now)
        let range = Self.at(9, 0, Self.losAngeles)...now
        #expect(time.instant(in: Self.losAngeles, range) == now && time.instant(in: Self.denver, range) == now)
        #expect(time.shown(in: Self.denver, range) == Self.at(19, 0, .gmt))
    }

    /// What is saved is what is shown: a clock not reached yet at the new airport shows its latest possible time.
    @Test func aTimeOutOfReachIsShownAsSaved() {
        let now = Self.at(18, 0, Self.denver)
        var time = PrivateFlightClock(start: now)
        let range = Self.at(9, 0, Self.denver)...now
        time.pick(Self.at(17, 30, .gmt))
        // 17:30 in Los Angeles is half an hour from now.
        #expect(time.instant(in: Self.losAngeles, range) == now)
        #expect(time.shown(in: Self.losAngeles, range) == Self.at(17, 0, .gmt))
        #expect(time.instant(in: Self.denver, range) == Self.at(17, 30, Self.denver))
    }

    @Test func aFlightNoLongerFollowedSaysSo() {
        #expect(PrivateFlightPage.refusal(.notFound) == "This flight is no longer in My Flights.")
        #expect(PrivateFlightPage.refusal(.offline) == "Not saved. You're offline.")
        #expect(PrivateFlightPage.refusal(.privateFlightTooLate) == "This flight can no longer be changed")
    }

    // MARK: The map

    /// Nobody knows where the plane is: the globe keeps the route framed as before departure, and draws no plane.
    @Test func theMapKeepsTheRouteWithNoPosition() throws {
        let lookup = PastFlightDirectory.shared.airport
        func f(_ status: FlightStatus, off: Date? = nil, on: Date? = nil) -> Flight {
            Flight(id: Self.mapID, providerId: "private:1", ident: "N1AA", originIcao: "KSFO", destinationIcao: "KLAX",
                   scheduledOut: Self.at(14, 0), actualOff: off, actualOn: on, status: status, ownerId: Self.mapID)
        }
        let before = try #require(GlobeContent.route(for: f(.scheduled), lookup: lookup))
        for later in [f(.enRoute, off: Self.at(14, 5)), f(.landed, off: Self.at(14, 5), on: Self.at(15, 0))] {
            #expect(GlobeContent.route(for: later, lookup: lookup) == before)
            #expect(GlobeContent.plane(for: later, lookup: lookup, online: true, now: Self.at(14, 6)) == nil)
        }
    }
    static let mapID = UUID()

    @Test func editUntilTakeOff() {
        #expect(PrivateFlightPage.canEdit(Self.flight()))
        #expect(!PrivateFlightPage.canEdit(Self.flight(.enRoute)))
        #expect(!PrivateFlightPage.canEdit(Self.flight(.enRoute, off: Self.at(14, 5))))
        #expect(!PrivateFlightPage.canEdit(Self.flight(.landed)))
        #expect(!PrivateFlightPage.canEdit(Self.flight(.canceled)))
    }

    @Test func typedTimesStayInTheServersLimits() {
        let now = Self.at(16, 0)
        #expect(PrivateFlightPage.times(.tookOff, Self.flight(), now: now) == Self.at(2, 0)...now)
        #expect(PrivateFlightPage.times(.landed, Self.flight(.enRoute, off: Self.at(14, 5)), now: now) == Self.at(14, 5)...now)
        #expect(PrivateFlightPage.times(.tookOff, Self.flight(), now: Self.at(1, 0)) == nil)
        #expect(PrivateFlightPage.times(.canceled, Self.flight(), now: now) == nil)
    }

    // MARK: Times and words

    /// The runway times are the only actual times a private flight has.
    @Test func bestTimesAreTheRunwayTimes() {
        let f = Self.flight(.landed, off: Self.at(14, 5), on: Self.at(16, 0))
        #expect(DetailFacts.bestOut(f) == Self.at(14, 5))
        #expect(DetailFacts.bestIn(f) == Self.at(16, 0))
    }

    @Test func anEstimatedArrivalSaysSo() {
        var f = Self.flight()
        f.scheduledIn = nil; f.estimatedIn = Self.at(15, 10)
        #expect(PrivateFlightPage.timeWord(f, arriving: true, track: nil) == "Estimated")
        #expect(PrivateFlightPage.timeWord(Self.flight(), arriving: true, track: nil) == "Scheduled")
        // Neither exact nor around while nobody knows who said it: the track is not read yet, or never was.
        let unread = Self.flight(.landed, off: Self.at(14, 5), on: Self.at(16, 0))
        for track in [nil, PrivateTrack(state: .tracked)] {
            #expect(PrivateFlightPage.timeWord(unread, arriving: false, track: track) == "Took off")
            #expect(PrivateFlightPage.timeWord(unread, arriving: true, track: track) == "Landed")
        }
        // A receiver's time keeps its "around" under the big figure too.
        let flown = Self.flight(.landed, off: Self.at(14, 5), on: Self.at(16, 0))
        let track = PrivateTrack(state: .done, offSource: .seen, onSource: .entered)
        #expect(PrivateFlightPage.timeWord(flown, arriving: false, track: track) == "Around")
        #expect(PrivateFlightPage.timeWord(flown, arriving: true, track: track) == "Actual")
    }

    /// A plan is not a schedule: 40 minutes after it is neither late nor coloured.
    @Test func neverLate() {
        var f = Self.flight(.enRoute, off: Self.at(14, 40))
        f.estimatedIn = Self.at(17, 0)
        #expect(f.arrivalDelay == nil && f.departureDelay == nil)
        #expect(FlightStatusSummary.make(for: f, now: Self.at(15, 0)).text == "In the air")
        #expect(MyFlightRow.timeTone(f, time: DetailFacts.bestOut(f), scheduled: f.scheduledOut) == nil)
    }

    @Test func theHeroSaysNothingForAnAirline() {
        func hero(_ f: Flight, _ t: PrivateTrack?, now: Date) -> HeroFacts {
            PrivateFlightPage.hero(f, track: t, origin: nil, destination: nil, unit: .km, clock: .h24, now: now)
        }
        let before = hero(Self.flight(), PrivateTrack(state: .waiting), now: Self.at(12, 0))
        #expect(before.headline == "Departs in 2h 00m" && before.note == "Tracking starts 1 hour before departure")
        #expect(!before.showsGrid && before.isSlightlyLate)
        // Past the planned time with nothing said: not "Departing now" for hours.
        #expect(hero(Self.flight(), nil, now: Self.at(17, 0)).headline == "Scheduled")
        #expect(hero(Self.flight(.enRoute), nil, now: Self.at(23, 0)).headline == "In the air")
        let canceled = hero(Self.flight(.canceled), nil, now: Self.at(12, 0))
        #expect(canceled.headline == "Canceled" && canceled.note == nil && canceled.progress == nil)
        // Landed is said once.
        let on = Self.at(16, 10)
        let landed = hero(Self.flight(.landed, off: Self.at(14, 5), on: on), PrivateTrack(state: .done, onSource: .entered), now: on)
        #expect(landed.headline.hasPrefix("Landed at") && landed.note == nil && landed.subline == "2h 05m")
        // No take-off known: no length made up from the plan.
        #expect(hero(Self.flight(.landed, on: on), PrivateTrack(state: .done, onSource: .entered), now: on).subline == nil)
    }

    @Test func theTimetableHasNoGate() {
        let rows = Timetable.rows(Self.flight(.landed, off: Self.at(14, 5), on: Self.at(16, 10)),
                                  track: PrivateTrack(state: .done, offSource: .seen, onSource: .entered))
        #expect(rows.map(\.title) == ["Take Off", "Land", "Air Time"])
        #expect(rows.map(\.otherLabel) == ["Around", "Actual", "Around"])
        #expect(rows.allSatisfy { $0.offset == nil && $0.level == nil })
        #expect(rows[2].other == "2h 05m")
        // No track: neither the times nor the length between them is called exact.
        let unread = Timetable.rows(Self.flight(.landed, off: Self.at(14, 5), on: Self.at(16, 10)), track: nil)
        #expect(unread.map(\.otherLabel) == ["Took off", "Landed", "Around"])
    }

    @Test func updatesNameNoGate() {
        let e = FlightEvent(flightId: UUID(), kind: .departure, payload: [:], receivedAt: .now)
        #expect(DetailFacts.eventText(e, isPrivate: true) == "Took off")
        #expect(DetailFacts.eventText(e) == "Left the gate")
        let a = FlightEvent(flightId: UUID(), kind: .arrival, payload: [:], receivedAt: .now)
        #expect(DetailFacts.eventText(a, isPrivate: true) == "Landed")
    }

    // MARK: The registration and the row

    /// "N12345" reads as flight 2345 of "N1": it stays whole.
    @Test func theRegistrationStaysWhole() {
        var f = Self.flight(); f.ident = "N12345"; f.registration = "N12345"
        #expect(DetailFacts.headerLine(f, origin: nil).hasPrefix("N12345"))
        let row = MyFlightRow.spoken(f, origin: nil, destination: nil, countdown: ("1", "MIN"),
                                     status: FlightStatusSummary.make(for: f, now: .now))
        #expect(row.hasPrefix("N12345,"))
        #expect(MyFlightsView.stopFollowingLabel(f) == "Stop Following N12345")
        #expect(!DetailFacts.caption(f).contains("N1 "))
    }

    /// The row has no track, so it does not know who said a runway time: it never reads as exact.
    @Test func theRowSaysAround() {
        let f = Self.flight(.landed, off: Self.at(14, 5), on: Self.at(16, 10))
        #expect(PrivateFlightPage.isAround(f, arriving: false) && PrivateFlightPage.isAround(f, arriving: true))
        #expect(!PrivateFlightPage.isAround(Self.flight(), arriving: false))
        #expect(!PrivateFlightPage.isAround(Self.flight(.enRoute, off: Self.at(14, 5)), arriving: true))
        var airline = f; airline.ownerId = nil
        #expect(!PrivateFlightPage.isAround(airline, arriving: true))
        #expect(FlightRowEnd.clock(Self.at(14, 5), Self.paris, .h24, around: true) == "around 14:05")
        #expect(FlightRowEnd.clock(Self.at(14, 5), Self.paris, .h24) == "14:05")
        let spoken = MyFlightRow.spoken(f, origin: nil, destination: nil, countdown: ("", "LANDED"),
                                        status: FlightStatusSummary.make(for: f, now: .now))
        #expect(spoken.contains("LBG around") || spoken.contains("LFPB around"))
        #expect(spoken.contains("EGLF around"))
    }

    /// The account's text messages are about airline flights: nothing is asked for a private one.
    @Test func noTextMessages() {
        #expect(!FlightScreen.loadsTexts(Self.flight()) && !FlightScreen.loadsTexts(nil))
        var airline = Self.flight(); airline.ownerId = nil
        #expect(FlightScreen.loadsTexts(airline))
    }

    // MARK: A private flight of the Passport

    static func past(air: Int? = 65, block: Int? = nil) -> PastFlight {
        PastFlight(id: UUID(), date: at(14, 0), ident: "", originIcao: "LFPB", destinationIcao: "EGLF", airline: nil,
                   aircraftType: "GLF6", registration: "N628TS", distanceKm: 340, blockMinutes: block, airMinutes: air)
    }

    @Test func aPassportPrivateFlightStaysPrivateOnItsPage() {
        let f = Self.past().asFlight
        #expect(f.isPrivate && f.ownerId == nil)
        #expect(f.displayIdent == "N628TS")
        #expect(ReferenceData.bundled().airline(for: f) == nil)
        // Only the planned departure and the air time were kept: no actual time is made up.
        #expect(f.actualOut == nil && f.actualOff == nil && f.actualOn == nil)
        #expect(PrivateFlightPage.timeWord(f, arriving: true, track: nil) == "Estimated")
        #expect(DetailFacts.bestIn(f) == Self.at(15, 5))
        #expect(!PrivateFlightPage.canEdit(f))

        var airline = Self.past(block: 80); airline.ident = "AF84"
        #expect(!airline.asFlight.isPrivate && airline.asFlight.actualIn != nil)
    }

    // MARK: The store

    /// Counts every paid or airline-only question.
    final class Asked: Sendable {
        let log = Mutex<[String]>([])
        func add(_ s: String) { log.withLock { $0.append(s) } }
        var all: [String] { log.withLock { $0 } }
    }
    struct Insights: InsightsService {
        let asked: Asked
        func arrivalForecast(ident: String) async throws(APIError) -> ArrivalForecast? { asked.add("forecast"); return nil }
        func inbound(_ id: Flight.ID) async throws(APIError) -> [InboundLeg] { asked.add("inbound"); return [] }
    }
    struct Security: SecurityWaitService {
        let asked: Asked
        func securityWait(airport: String) async throws(APIError) -> SecurityWait? { asked.add("security"); return nil }
    }
    struct Gates: GateHistoryService {
        let asked: Asked
        func gateHistory(ident: String, origin: String, operator: String?, day: String) async throws(APIError) -> GateHistory {
            asked.add("gates"); throw .notFound
        }
    }
    struct FAA: FAAService {
        let asked: Asked
        func programs(airport: String) async throws(APIError) -> AirportPrograms? { asked.add("faa"); return nil }
        func notams(airport: String) async throws(APIError) -> NotamReport? { asked.add("faa"); return nil }
    }

    static func draft(from: String = "KJFK", to: String = "KSFO", in seconds: TimeInterval = 3600) -> PrivateFlightDraft {
        PrivateFlightDraft(registration: "N628TS", origin: from, destination: to, departure: .now.addingTimeInterval(seconds))
    }

    struct Airports: AirportService {
        let asked: Asked, real = FakeAirportService()
        func airport(_ code: String) async throws(APIError) -> Airport { try await real.airport(code) }
        func board(_ code: String, _ kind: BoardKind) async throws(APIError) -> AirportBoard { try await real.board(code, kind) }
        func stats(_ code: String) async throws(APIError) -> (fetchedAt: Date, stale: Bool, departures: DelayStats, arrivals: DelayStats) {
            asked.add("stats"); return try await real.stats(code)
        }
        func weather(_ code: String) async throws(APIError) -> (fetchedAt: Date, stale: Bool, weather: Weather) {
            try await real.weather(code)
        }
    }
    /// The private flights of `real`, with a track that cannot be read once `track` is set, and `refusal` as the
    /// answer to every action.
    final class Flaky: PrivateFlightService {
        let real: FakeFlightService
        let trackDown = Mutex(false), refusal = Mutex<APIError?>(nil)
        init(_ real: FakeFlightService) { self.real = real }
        func add(_ d: PrivateFlightDraft) async throws(APIError) -> Flight { try await real.add(d) }
        func edit(_ id: Flight.ID, _ d: PrivateFlightDraft) async throws(APIError) -> Flight { try await real.edit(id, d) }
        func perform(_ a: PrivateFlightAction, on id: Flight.ID) async throws(APIError) -> Flight {
            if let e = refusal.withLock({ $0 }) { throw e }
            return try await real.perform(a, on: id)
        }
        func track(_ id: Flight.ID) async throws(APIError) -> PrivateTrack? {
            if trackDown.withLock({ $0 }) { throw .offline }
            return try await real.track(id)
        }
    }

    static func store(_ id: Flight.ID, _ flights: FakeFlightService, asked: Asked = Asked(),
                      privateFlights: (any PrivateFlightService)? = nil) -> FlightDetailStore {
        FlightDetailStore(id: id, flights: flights, airports: Airports(asked: asked), insights: Insights(asked: asked),
                          security: Security(asked: asked), gates: Gates(asked: asked), faa: FAA(asked: asked),
                          privateFlights: privateFlights ?? flights)
    }

    /// What was just typed is known to be typed, even when the track cannot be read again.
    @Test func anActionKnowsItsOwnSource() async throws {
        let flights = FakeFlightService(following: false)
        let service = Flaky(flights)
        let f = try await flights.add(Self.draft())
        let s = Self.store(f.id, flights, privateFlights: service)
        await s.load()
        service.trackDown.withLock { $0 = true }
        #expect(await s.perform(.tookOff(.now)) == nil)
        #expect(s.track?.offSource == .entered)
        #expect(await s.perform(.landed(.now, airport: nil)) == nil)
        #expect(s.track?.onSource == .entered && s.track?.offSource == .entered)
        // Nothing was read before the first action either.
        let blank = Self.store(f.id, flights, privateFlights: service)
        await blank.load()
        #expect(blank.track == nil)
        #expect(await blank.perform(.landed(.now, airport: nil)) == nil)
        #expect(blank.track?.onSource == .entered && blank.track?.offSource == nil)
    }

    /// What was known of the other aircraft says nothing about this one.
    @Test func anotherAircraftForgetsTheTrack() async throws {
        let flights = FakeFlightService(following: false)
        let service = Flaky(flights)
        let f = try await flights.add(Self.draft())
        let s = Self.store(f.id, flights, privateFlights: service)
        await s.load()
        service.trackDown.withLock { $0 = true }
        var other = Self.draft(); other.registration = "N1AB"
        await s.adopt(try await flights.edit(f.id, other))
        #expect(s.track == nil)
    }

    /// Too late: the flight moved on without this page, which shows where it is now.
    @Test func tooLateReloadsThePage() async throws {
        let flights = FakeFlightService(following: false)
        let service = Flaky(flights)
        let f = try await flights.add(Self.draft())
        let s = Self.store(f.id, flights, privateFlights: service)
        await s.load()
        _ = try await flights.perform(.canceled, on: f.id)
        service.refusal.withLock { $0 = .privateFlightTooLate }
        #expect(await s.perform(.tookOff(.now)) == .privateFlightTooLate)
        #expect(s.flight?.status == .canceled)
    }

    /// Without a typed arrival the trip keeps its planned length from the take-off, however often it is corrected.
    @Test func theEstimatedArrivalFollowsTheTakeOff() async throws {
        let flights = FakeFlightService(following: false)
        let f = try await flights.add(Self.draft())
        let planned = try #require(f.estimatedIn).timeIntervalSince(try #require(f.scheduledOut))
        for ago in [600.0, 1200, 300] {
            let off = Date.now.addingTimeInterval(-ago)
            let left = try await flights.perform(.tookOff(off), on: f.id)
            #expect(abs(try #require(left.estimatedIn).timeIntervalSince(off) - planned) < 1)
        }
        // A typed arrival is the traveller's: it stays.
        var typed = Self.draft(in: 1800); typed.registration = "N2CD"; typed.arrival = typed.departure.addingTimeInterval(7200)
        let g = try await flights.add(typed)
        let left = try await flights.perform(.tookOff(.now), on: g.id)
        #expect(left.scheduledIn == typed.arrival && left.estimatedIn == nil)
    }

    @Test func aPrivateFlightAsksForNoAirlineData() async throws {
        let flights = FakeFlightService(following: false), asked = Asked()
        let f = try await flights.add(Self.draft(from: "KSFO", to: "KLAX"))
        let s = Self.store(f.id, flights, asked: asked)
        await s.load()
        await s.loadExtras()
        #expect(s.track?.state == .waiting)
        #expect(asked.all.isEmpty)
        // The airport's average delay is made of airline flights.
        #expect(s.originStats == nil && s.destinationStats == nil)
        #expect(s.originWeather != nil)
        #expect(s.delayPrediction(now: .now) == nil && s.gatePrediction == nil)
    }

    /// The position job is the only one to ask a source: the page reads the stored flight and its track again.
    @Test func thePageKeepsReadingTheTrack() async throws {
        let flights = FakeFlightService(following: false)
        let f = try await flights.add(Self.draft())
        let s = Self.store(f.id, flights)
        await s.load()
        _ = try await flights.perform(.tookOff(.now), on: f.id)
        await s.refreshPosition()
        #expect(s.flight?.status == .enRoute)
        #expect(s.track?.offSource == .entered)
        #expect(await flights.positionRequests.isEmpty)
    }

    @Test func anActionShowsAtOnce() async throws {
        let flights = FakeFlightService(following: false)
        let f = try await flights.add(Self.draft())
        let s = Self.store(f.id, flights)
        await s.load()
        #expect(await s.perform(.tookOff(.now)) == nil)
        #expect(s.flight?.actualOff != nil && s.track?.offSource == .entered)
        #expect(await s.perform(.landed(.now, airport: "KLAX")) == nil)
        #expect(s.flight?.status == .landed && s.track?.onSource == .entered)
        // Landed elsewhere: the page follows.
        #expect(s.destination?.id == "KLAX")
    }

    @Test func aRefusedActionChangesNothing() async throws {
        let flights = FakeFlightService(following: false)
        let f = try await flights.add(Self.draft())
        let s = Self.store(f.id, flights)
        await s.load()
        await flights.setNextError(.offline)
        #expect(await s.perform(.canceled) == .offline)
        #expect(s.flight?.status == .scheduled)
    }

    @Test func anEditReloadsTheRoute() async throws {
        let flights = FakeFlightService(following: false)
        let f = try await flights.add(Self.draft())
        let s = Self.store(f.id, flights)
        await s.load()
        let edited = try await flights.edit(f.id, Self.draft(from: "KJFK", to: "KLAX"))
        await s.adopt(edited)
        #expect(s.flight?.destinationIcao == "KLAX" && s.destination?.id == "KLAX")
    }
}
