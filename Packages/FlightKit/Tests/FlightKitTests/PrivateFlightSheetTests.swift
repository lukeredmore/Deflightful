import Foundation
import Synchronization
import Testing
@testable import FlightKit

/// The Private Flight sheet's model: the times on each airport's clock, what is checked before anything is
/// sent, what is kept when the server refuses, and the same sheet opened on a flight to edit.
@MainActor @Suite struct PrivateFlightSheetTests {
    /// Le Bourget and Farnborough are not in the bundled list, which has the airports with airline service.
    static let extra = [
        Airport(id: "LFPB", iata: "LBG", name: "Paris Le Bourget", city: "Paris", country: "FR", lat: 48.97, lon: 2.44, tz: "Europe/Paris"),
        Airport(id: "EGLF", iata: "FAB", name: "Farnborough", city: "Farnborough", country: "GB", lat: 51.28, lon: -0.78, tz: "Europe/London"),
    ]
    static let directory = AirportDirectory(AirportDirectory.bundled().all + extra)
    static let paris = TimeZone(identifier: "Europe/Paris")!
    static let london = TimeZone(identifier: "Europe/London")!
    static let newYork = TimeZone(identifier: "America/New_York")!

    static func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, in zone: TimeZone, year: Int = 2026) -> Date {
        PastFlightRules.at(year: year, month: month, day: day, hour: hour, minute: minute, in: zone)!
    }

    /// What the date picker writes: the clock as shown, whatever the airport.
    static func picked(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2026) -> Date {
        at(month, day, hour, minute, in: .gmt, year: year)
    }

    static let now = at(12, 25, 12, in: .gmt)

    /// A service that records what it is asked and answers `error`, or a flight.
    final class Service: PrivateFlightService {
        struct Calls { var added: [PrivateFlightDraft] = []; var edited: [(Flight.ID, PrivateFlightDraft)] = []; var error: APIError? }
        let calls: Mutex<Calls>
        init(error: APIError? = nil) { calls = Mutex(Calls(error: error)) }

        var count: Int { calls.withLock { $0.added.count + $0.edited.count } }

        private func answer(_ d: PrivateFlightDraft, id: UUID, error: APIError?) throws(APIError) -> Flight {
            if let error { throw error }
            return Flight(id: id, providerId: "private:\(id)", ident: d.registration, originIcao: d.origin,
                          destinationIcao: d.destination, scheduledOut: d.departure, ownerId: UUID())
        }
        func add(_ draft: PrivateFlightDraft) async throws(APIError) -> Flight {
            let error = calls.withLock { $0.added.append(draft); return $0.error }
            return try answer(draft, id: UUID(), error: error)
        }
        func edit(_ id: Flight.ID, _ draft: PrivateFlightDraft) async throws(APIError) -> Flight {
            let error = calls.withLock { $0.edited.append((id, draft)); return $0.error }
            return try answer(draft, id: id, error: error)
        }
        func perform(_ action: PrivateFlightAction, on id: Flight.ID) async throws(APIError) -> Flight { throw .notFound }
        func track(_ id: Flight.ID) async throws(APIError) -> PrivateTrack? { nil }
    }

    /// An empty sheet, or one filled with a good Paris to London flight on 28 December at 14:05.
    static func model(filled: Bool = true, registration: String = "F-HTYM") -> PrivateFlightSheetModel {
        let m = PrivateFlightSheetModel(registration: registration, airport: directory.lookup, now: now)
        guard filled else { return m }
        m.origin = "LFPB"; m.destination = "EGLF"
        m.departure = picked(12, 28, 14, 5)
        return m
    }

    static func problems(_ m: PrivateFlightSheetModel) -> [PrivateFlightSheetModel.Problem] {
        if case .failure(let i) = m.draft() { i.problems } else { [] }
    }

    // MARK: Times

    @Test func theDepartureIsReadOnTheOriginsClock() throws {
        let m = Self.model()
        #expect(try m.draft().get().departure == Self.at(12, 28, 14, 5, in: Self.paris))
        // The airport changes after the time is picked: still 14:05, now in London.
        m.origin = "EGLF"; m.destination = "LFPB"
        #expect(try m.draft().get().departure == Self.at(12, 28, 14, 5, in: Self.london))
    }

    @Test func theArrivalIsReadOnTheDestinationsClock() throws {
        let m = Self.model()
        #expect(try m.draft().get().arrival == nil)
        m.arrival = Self.picked(12, 28, 14, 20)
        // 14:20 in London is 15:20 in Paris: 75 minutes after leaving.
        #expect(try m.draft().get().arrival == Self.at(12, 28, 14, 20, in: Self.london))
        m.destination = "KTEB"
        #expect(try m.draft().get().arrival == Self.at(12, 28, 14, 20, in: Self.newYork))
    }

    @Test func addingAnArrivalStartsAfterTheDeparture() throws {
        let m = Self.model()
        m.addArrival()
        let d = try m.draft().get()
        #expect(d.arrival == d.departure.addingTimeInterval(2 * 3600))
        m.arrival = nil
        #expect(try m.draft().get().arrival == nil)
    }

    @Test func aNewSheetOpensOnTheNextHourOfThePhone() {
        var phone = Calendar(identifier: .gregorian)
        phone.timeZone = Self.paris
        let m = PrivateFlightSheetModel(airport: Self.directory.lookup, now: Self.at(12, 25, 13, 20, in: Self.paris), calendar: phone)
        #expect(m.departure == Self.picked(12, 25, 14))
        #expect(m.arrival == nil && !m.isEditing && !m.isDirty)
    }

    // MARK: Checks before sending

    @Test func anEmptySheetNamesEveryMissingFieldAndSendsNothing() async {
        let m = Self.model(filled: false, registration: "")
        let s = Service()
        #expect(await m.save(with: s) == nil)
        #expect(s.count == 0)
        #expect(m.errors[.registration] == "Enter the registration, like F-HTYM")
        #expect(m.errors[.origin] != nil && m.errors[.destination] != nil)
        #expect(Self.problems(m) == [.registration, .origin, .destination])
        // Typing in a field takes its error away, and only its own.
        m.registration = "F"
        m.origin = "LFPB"
        #expect(m.errors[.registration] == nil && m.errors[.origin] == nil && m.errors[.destination] != nil)
    }

    @Test(arguments: ["", "F", "F HTYM!", "-HTYM", "FHTYM-", "ABCDEFGHIJK", "é12"])
    func aRegistrationTheServerRefusesIsNotSent(_ text: String) async {
        let m = Self.model(registration: text)
        let s = Service()
        #expect(await m.save(with: s) == nil)
        #expect(s.count == 0 && Array(m.errors.keys) == [.registration])
    }

    @Test(arguments: [("f-htym", "F-HTYM"), (" n628ts ", "N628TS"), ("N 628 TS", "N628TS"), ("ABCDEFGHIJ", "ABCDEFGHIJ")])
    func aRegistrationGoesOutClean(_ typed: String, _ sent: String) throws {
        #expect(try Self.model(registration: typed).draft().get().registration == sent)
    }

    @Test func theTwoAirportsDiffer() async {
        let m = Self.model()
        // The same airport by its other code is still the same.
        m.origin = "LFPG"; m.destination = "CDG"
        let s = Service()
        #expect(await m.save(with: s) == nil)
        #expect(s.count == 0 && m.errors == [.sameAirports: "Choose two different airports"])
        m.destination = "EGLF"
        #expect(m.errors.isEmpty)
    }

    @Test func anAirportOutsideTheListIsNotSent() {
        let m = Self.model()
        m.origin = "ZZZ9"
        #expect(Self.problems(m) == [.origin])
    }

    @Test func theDepartureWindowIsTwelveHoursBackToThirtyDaysAhead() async {
        let m = Self.model()
        // Now is 13:00 on 25 December in Paris.
        m.departure = Self.picked(12, 25, 1)
        #expect(Self.problems(m).isEmpty)
        m.departure = Self.picked(12, 25, 0, 59)
        #expect(Self.problems(m) == [.departure])
        m.departure = Self.picked(1, 24, 13, year: 2027)
        #expect(Self.problems(m).isEmpty)
        m.departure = Self.picked(1, 24, 13, 1, year: 2027)
        let s = Service()
        #expect(await m.save(with: s) == nil)
        #expect(s.count == 0 && m.errors == [.departure: "Departure must be within 30 days"])
    }

    @Test func theArrivalFollowsTheDepartureByADayAtMost() async {
        let m = Self.model(), s = Service()
        // 13:05 in London is 14:05 in Paris: the same instant.
        m.arrival = Self.picked(12, 28, 13, 5)
        #expect(await m.save(with: s) == nil)
        #expect(m.errors == [.arrival: "Arrival must be after departure"])
        m.arrival = Self.picked(12, 28, 13, 6)
        #expect(Self.problems(m).isEmpty && m.errors.isEmpty)
        m.arrival = Self.picked(12, 29, 13, 5)
        #expect(Self.problems(m).isEmpty)
        m.arrival = Self.picked(12, 29, 13, 6)
        #expect(await m.save(with: s) == nil)
        #expect(m.errors == [.longFlight: "Arrival must be within 24 hours of departure"])
        // Moving the departure can put the arrival right: its error goes too.
        m.departure = Self.picked(12, 28, 20)
        #expect(m.errors.isEmpty && s.count == 0)
    }

    // MARK: Sending

    @Test func aGoodFlightIsAddedOnce() async throws {
        let m = Self.model(), s = Service()
        let f = try #require(await m.save(with: s))
        #expect(f.isPrivate && f.ident == "F-HTYM")
        #expect(s.calls.withLock { $0.added } == [PrivateFlightDraft(
            registration: "F-HTYM", origin: "LFPB", destination: "EGLF",
            departure: Self.at(12, 28, 14, 5, in: Self.paris), arrival: nil, aircraftType: nil)])
        #expect(m.saveError == nil && !m.isSaving)
    }

    @Test func anEmptyAircraftTypeIsLeftOut() throws {
        let m = Self.model()
        #expect(try m.draft().get().aircraftType == nil)
        m.aircraftType = "GLF6"
        #expect(try m.draft().get().aircraftType == "GLF6")
        m.aircraftType = ""
        #expect(try m.draft().get().aircraftType == nil)
    }

    @Test func offlineKeepsEveryFieldAndSaysSo() async {
        let m = Self.model(), s = Service(error: .offline)
        m.arrival = Self.picked(12, 28, 14, 20); m.aircraftType = "FA7X"
        let before = m.snapshot
        #expect(await m.save(with: s) == nil)
        #expect(m.snapshot == before && m.isDirty)
        #expect(m.saveError == .offline)
        #expect(m.saveMessage == "You are offline. Your flight is not added yet.")
        // Back online, the same button adds it and the line goes.
        s.calls.withLock { $0.error = nil }
        #expect(await m.save(with: s) != nil)
        #expect(m.saveMessage == nil)
    }

    /// As when following: the banner's Upgrade opens Soma Flight Pro, whose words are the banner's own.
    @Test func thePlanLimitOffersThePaywall() async throws {
        let m = Self.model()
        #expect(await m.save(with: Service(error: .planLimit)) == nil)
        #expect(m.saveMessage == nil)
        var opened = false
        let banner = ErrorBanner(error: try #require(m.saveError), hasContent: false, message: m.saveMessage)
        #expect(banner.planLimitFix == .upgrade)
        guard case .upgrade(let open)? = ErrorBanner.limitAction(showPaywall: { opened = true }) else {
            Issue.record("no Upgrade"); return
        }
        open()
        #expect(opened)
    }

    @Test(arguments: [
        (APIError.privateFlightConflict, "This flight can no longer be changed"),
        (.rateLimited, "Too many requests. Try again in a few minutes."),
        (.providerUnavailable, "Not saved. Try again."),
        (.unauthorized, "Please sign in again."),
        (.notFound, "This flight is no longer in My Flights."),
    ])
    func aRefusalHasItsOwnWords(_ error: APIError, _ words: String) async {
        let m = Self.model()
        #expect(await m.save(with: Service(error: error)) == nil)
        #expect(m.saveMessage == words)
    }

    /// The phone's clock is off: the server's window reads as the departure's own error, not a search's.
    @Test func theServersWindowIsTheDeparturesError() async {
        let m = Self.model()
        #expect(await m.save(with: Service(error: .outOfWindow)) == nil)
        #expect(m.errors == [.departure: "Departure must be within 30 days"] && m.saveError == nil)
    }

    // MARK: Editing

    static func flight(scheduledIn: Date? = nil, estimatedIn: Date? = nil, type: String? = "GLF6") -> Flight {
        Flight(providerId: "private:1", ident: "F-HTYM", originIcao: "LFPB", destinationIcao: "EGLF",
               scheduledOut: at(12, 28, 14, 5, in: paris), scheduledIn: scheduledIn, estimatedIn: estimatedIn,
               aircraftType: type, registration: "F-HTYM", ownerId: UUID())
    }

    @Test func editingFillsTheFieldsAndCallsEdit() async throws {
        let f = Self.flight(scheduledIn: Self.at(12, 28, 14, 20, in: Self.london))
        let m = PrivateFlightSheetModel(flight: f, airport: Self.directory.lookup, now: Self.now), s = Service()
        #expect(m.isEditing && !m.isDirty)
        #expect([m.registration, m.origin, m.destination, m.aircraftType] == ["F-HTYM", "LFPB", "EGLF", "GLF6"])
        #expect(m.departure == Self.picked(12, 28, 14, 5) && m.arrival == Self.picked(12, 28, 14, 20))
        m.departure = Self.picked(12, 28, 13, 30)
        #expect(m.isDirty)
        #expect(await m.save(with: s)?.id == f.id)
        s.calls.withLock { c in
            #expect(c.added.isEmpty && c.edited.map(\.0) == [f.id])
            #expect(c.edited.first?.1 == PrivateFlightDraft(
                registration: "F-HTYM", origin: "LFPB", destination: "EGLF",
                departure: Self.at(12, 28, 13, 30, in: Self.paris), arrival: f.scheduledIn, aircraftType: "GLF6"))
        }
    }

    @Test func anEstimatedArrivalReadsAsEmpty() throws {
        let m = PrivateFlightSheetModel(flight: Self.flight(estimatedIn: Self.at(12, 28, 14, 20, in: Self.london), type: nil),
                                        airport: Self.directory.lookup, now: Self.now)
        #expect(m.arrival == nil && m.aircraftType.isEmpty)
        #expect(try m.draft().get().arrival == nil)
    }

    /// 01:30 comes twice when Paris leaves summer time: an untouched time keeps the instant it had.
    @Test func anUntouchedTimeKeepsItsInstant() throws {
        var f = Self.flight()
        f.scheduledOut = Date(timeIntervalSince1970: 1_792_891_800) // 2026-10-25 01:30 UTC, 02:30 for the second time
        let m = PrivateFlightSheetModel(flight: f, airport: Self.directory.lookup, now: f.scheduledOut!)
        #expect(m.departure == Self.picked(10, 25, 2, 30))
        #expect(try m.draft().get().departure == f.scheduledOut)
    }

    @Test func offlineWhileEditingSaysNotSaved() async {
        let m = PrivateFlightSheetModel(flight: Self.flight(), airport: Self.directory.lookup, now: Self.now)
        #expect(await m.save(with: Service(error: .offline)) == nil)
        #expect(m.saveMessage == "Not saved. You're offline.")
    }

    // MARK: Aircraft

    @Test func theAircraftListIsTheBusinessJets() {
        let all = PrivateFlightSheetModel.aircraft(matching: "", in: .bundled())
        #expect(all.count > 40 && all.allSatisfy { $0.family == .bizjet })
        #expect(all.map(\.name) == all.map(\.name).sorted())
        #expect(PrivateFlightSheetModel.aircraft(matching: "g650", in: .bundled()).map(\.id) == ["GLF6"])
        #expect(PrivateFlightSheetModel.aircraft(matching: " fa7x ", in: .bundled()).map(\.id) == ["FA7X"])
        #expect(PrivateFlightSheetModel.aircraft(matching: "falcon 7", in: .bundled()).map(\.id) == ["FA7X"])
    }
}
