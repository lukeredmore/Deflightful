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
        #expect(Page.actions(Self.flight(.enRoute, off: Self.at(14, 5)), now: Self.at(14, 30)) == [.landed])
        #expect(Page.actions(Self.flight(.landed, off: Self.at(14, 5), on: Self.at(15, 0)), now: Self.at(16, 30)) == [.landed])
        #expect(Page.actions(Self.flight(.canceled), now: Self.at(14, 30)).isEmpty)
        #expect(Page.actions(Self.flight(.arrived), now: Self.at(14, 30)).isEmpty)
        // Nothing to do on a flight from the Passport or an airline one.
        #expect(Page.actions(Self.past().asFlight, now: Self.at(14, 30)).isEmpty)
        var airline = Self.flight(); airline.ownerId = nil
        #expect(Page.actions(airline, now: Self.at(14, 30)).isEmpty)
    }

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

    static func store(_ id: Flight.ID, _ flights: FakeFlightService, asked: Asked = Asked()) -> FlightDetailStore {
        FlightDetailStore(id: id, flights: flights, airports: FakeAirportService(), insights: Insights(asked: asked),
                          security: Security(asked: asked), gates: Gates(asked: asked), faa: FAA(asked: asked),
                          privateFlights: flights)
    }

    @Test func aPrivateFlightAsksForNoAirlineData() async throws {
        let flights = FakeFlightService(following: false), asked = Asked()
        let f = try await flights.add(Self.draft(from: "KSFO", to: "KLAX"))
        let s = Self.store(f.id, flights, asked: asked)
        await s.load()
        await s.loadExtras()
        #expect(s.track?.state == .waiting)
        #expect(asked.all.isEmpty)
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
