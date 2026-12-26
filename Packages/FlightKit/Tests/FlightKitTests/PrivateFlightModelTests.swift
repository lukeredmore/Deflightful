import Foundation
import Testing
@testable import FlightKit

/// A private flight (an owner, the registration in `ident`, no operator) is told apart from an airline
/// one, and never reads an airline from its ident.
@MainActor @Suite struct PrivateFlightModelTests {
    private let owner = "7f0f3c52-6a1c-4f3e-9d0a-0c1a2b3c4d5e"

    private func json(ident: String, withOwner: Bool) -> Data {
        """
        {"id":"11111111-2222-3333-4444-555555555555","provider_id":"p1","ident":"\(ident)",
         "origin_icao":"KTEB","destination_icao":"KVNY","status":"scheduled",
         "updated_at":"2026-12-25T10:00:00Z"\(withOwner ? ",\"owner_id\":\"\(owner)\"" : "")}
        """.data(using: .utf8)!
    }

    private func decode(_ data: Data) throws -> Flight {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return try d.decode(Flight.self, from: data)
    }

    @Test func ownerIdMakesAFlightPrivate() throws {
        let priv = try decode(json(ident: "N628TS", withOwner: true))
        let airline = try decode(json(ident: "N628TS", withOwner: false))
        #expect(priv.isPrivate)
        #expect(priv.ownerId == UUID(uuidString: owner))
        #expect(!airline.isPrivate)
        #expect(airline.ownerId == nil)
    }

    @Test func displayIdentKeepsARegistrationWhole() throws {
        let priv = try decode(json(ident: "N628TS", withOwner: true))
        #expect(priv.displayIdent == "N628TS")
        let airline = try decode(json(ident: "AF84", withOwner: false))
        #expect(airline.displayIdent == "AF 84")
    }

    @Test func ownerIdSurvivesTheOfflineCache() throws {
        let f = Flight(providerId: "p", ident: "N628TS", originIcao: "KTEB", destinationIcao: "KVNY",
                       updatedAt: Date(timeIntervalSince1970: 1_793_000_000), ownerId: UUID(uuidString: owner))
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase; e.dateEncodingStrategy = .iso8601
        let data = try e.encode(f)
        #expect(String(decoding: data, as: UTF8.self).contains("owner_id"))
        #expect(try decode(data).ownerId == f.ownerId)
        let plain = Flight(providerId: "p", ident: "AF84", originIcao: "LFPG", destinationIcao: "KSFO")
        #expect(try !String(decoding: e.encode(plain), as: UTF8.self).contains("owner_id"))
    }

    @Test func noAirlineForAPrivateFlight() throws {
        let ref = ReferenceData.bundled()
        let priv = Flight(providerId: "p", ident: "N628TS", operator: "AFR", originIcao: "KTEB",
                          destinationIcao: "KVNY", ownerId: UUID())
        #expect(ref.airline(for: priv) == nil)
        let af = Flight(providerId: "p", ident: "AF84", operator: "AFR", originIcao: "LFPG", destinationIcao: "KSFO")
        #expect(ref.airline(for: af) != nil)
        let byIdent = Flight(providerId: "p", ident: "AF84", originIcao: "LFPG", destinationIcao: "KSFO")
        #expect(ref.airline(for: byIdent) != nil)
    }

    @Test func registrationLooksLikeOne() {
        #expect(PastFlightRules.looksLikeRegistration("f-htym"))
        #expect(PastFlightRules.looksLikeRegistration("N628TS"))
        #expect(PastFlightRules.looksLikeRegistration("N1"))
        #expect(PastFlightRules.looksLikeRegistration("D-ABCD"))
        #expect(!PastFlightRules.looksLikeRegistration("AF84"))
        #expect(!PastFlightRules.looksLikeRegistration("SFO-CDG"))
        #expect(!PastFlightRules.looksLikeRegistration("N0123"))
        #expect(!PastFlightRules.looksLikeRegistration(""))
    }

    private func landedPrivate() -> Flight {
        let out = Date(timeIntervalSince1970: 1_793_000_000)
        return Flight(providerId: "p", ident: "N628TS", operator: nil, originIcao: "KTEB", destinationIcao: "KVNY",
                      scheduledOut: out, scheduledIn: out.addingTimeInterval(5 * 3600),
                      actualOut: out.addingTimeInterval(1200), actualOff: out.addingTimeInterval(1500),
                      actualOn: out.addingTimeInterval(5 * 3600 + 3000), actualIn: out.addingTimeInterval(5 * 3600 + 3600),
                      aircraftType: "GLF6", registration: "N628TS", status: .arrived, ownerId: UUID())
    }

    @Test func localPassportRowLooksLikeTheServersOne() {
        let row = LandedFlights.pastFlight(landedPrivate(), airport: { _ in nil })
        #expect(row.ident == "")
        #expect(row.airline == nil)
        #expect(row.delayMinutes == 0)
        #expect(row.arrivalDelayMinutes == nil)
        #expect(row.departureDelayMinutes == nil)
        #expect(row.registration == "N628TS")
        #expect(row.isPrivate)
    }

    @Test func localRowIsReplacedByTheArchivedOne() {
        let f = landedPrivate()
        let local = LandedFlights.pastFlight(f, airport: { _ in nil })
        // The server's row, from the archive SQL: its own id, the actual departure, ident '', no airline.
        var server = PastFlight(id: UUID(), date: f.actualOut!, ident: "", originIcao: "KTEB", destinationIcao: "KVNY",
                                airline: nil, aircraftType: "GLF6", registration: "N628TS", distanceKm: 3900,
                                blockMinutes: 280, delayMinutes: 0, source: .archive)
        #expect(LandedFlights.same(local, server))
        #expect(LandedFlights.same(server, local))
        server.registration = "N999ZZ"
        #expect(!LandedFlights.same(local, server))
    }

    @Test func noAirlineKeyWithoutAirline() {
        let f = PastFlight(date: .now, ident: "N628TS", originIcao: "KTEB", destinationIcao: "KVNY", distanceKm: 100)
        #expect(DelayReport.airlineKey(f) == "")
        let landed = PastFlight(date: .now, ident: "", originIcao: "KTEB", destinationIcao: "KVNY", distanceKm: 100,
                                arrivalDelayMinutes: 30)
        let report = DelayReport.compute([landed], year: nil)
        #expect(report.airlines.isEmpty)
        #expect(report.airlineLosses.isEmpty)
    }
}

/// The archived Passport row of a private flight has no ident: it is found by registration, route and time.
@MainActor @Suite struct PrivateFlightOwnRowTests {
    static let morning = Date(timeIntervalSince1970: 1_793_000_000)
    static let tail = "N628TS"

    static func flight(from: String = "KSFO", to: String = "KJFK", at: Date = morning, tail: String = tail,
                       priv: Bool = true) -> Flight {
        Flight(providerId: "p", ident: priv ? tail : "AF84", originIcao: from, destinationIcao: to, scheduledOut: at,
               scheduledIn: at.addingTimeInterval(5 * 3600), registration: tail, status: .arrived,
               ownerId: priv ? UUID() : nil)
    }

    /// The row the server archives, built from the SQL: ident '', no airline, no delays, registration kept.
    static func archived(from: String = "KSFO", to: String = "KJFK", at: Date = morning, tail: String = tail) -> PastFlight {
        PastFlight(id: UUID(), date: at, ident: "", originIcao: from, destinationIcao: to, airline: nil,
                   aircraftType: "GLF6", registration: tail, distanceKm: 4150, blockMinutes: 300, delayMinutes: 0,
                   source: .archive)
    }

    @Test func archivedRowOfAPrivateFlight() {
        let f = Self.flight()
        #expect(LandedFlights.isArchivedRow(Self.archived(), of: f))
        #expect(LandedFlights.isArchivedRow(Self.archived(at: Self.morning.addingTimeInterval(-300)), of: f))
        #expect(LandedFlights.isArchivedRow(Self.archived(tail: "n628ts"), of: f))
        // The same plane back the same day, another plane, a day later: other flights.
        #expect(!LandedFlights.isArchivedRow(Self.archived(from: "KJFK", to: "KSFO"), of: f))
        #expect(!LandedFlights.isArchivedRow(Self.archived(tail: "N1"), of: f))
        #expect(!LandedFlights.isArchivedRow(Self.archived(at: Self.morning.addingTimeInterval(86_400)), of: f))
    }

    @Test func archivedRowOfAnAirlineFlightKeepsTheNumberRule() {
        let f = Self.flight(priv: false)
        var row = Self.archived()
        row.ident = "af84"
        #expect(LandedFlights.isArchivedRow(row, of: f))
        row.date = Self.morning.addingTimeInterval(20 * 3600)
        #expect(LandedFlights.isArchivedRow(row, of: f))
        row.ident = "AF85"
        #expect(!LandedFlights.isArchivedRow(row, of: f))
        // A row without a number is not an airline flight's row.
        #expect(!LandedFlights.isArchivedRow(Self.archived(), of: f))
    }

    @Test func routeHistoryDoesNotCountTheFlightsOwnArchivedRow() {
        let own = Self.archived()
        let f = Self.flight()
        #expect(RouteHistory.compute([own], origin: "KSFO", destination: "KJFK", excluding: f) == nil)
    }

    @Test func routeHistoryCountsASameDayReturnOnTheSamePlane() {
        let f = Self.flight()
        let back = Self.archived(from: "KJFK", to: "KSFO", at: Self.morning.addingTimeInterval(8 * 3600))
        let h = RouteHistory.compute([Self.archived(), back], origin: "KSFO", destination: "KJFK", excluding: f)
        #expect(h?.flights == 1)
        #expect(h?.recent.first?.id == back.id)
    }

    @Test func tailVisitsDoesNotCountTheFlightsOwnArchivedRow() {
        let f = Self.flight()
        // The archive stores the actual departure, a little before the scheduled one the screen holds.
        let own = Self.archived(at: Self.morning.addingTimeInterval(-300))
        let older = Self.archived(at: Self.morning.addingTimeInterval(-30 * 86_400))
        #expect(TailVisits.ordinal(f, past: [own, older]) == 2)
        #expect(TailVisits.ordinal(f, past: [own]) == nil)
    }

    private static let airports: [String: Airport] = Dictionary(uniqueKeysWithValues: [("KSFO", "SFO"), ("KJFK", "JFK")].map {
        ($0.0, Airport(id: $0.0, iata: $0.1, name: $0.1, city: $0.1, country: "US", lat: 0, lon: 0, tz: "UTC"))
    })

    private func airportCounts(past: [PastFlight], followed: [Flight]) -> [String: Int] {
        let items = FrequentlyUsed.compute(past: past, followed: followed, reference: .bundled(),
                                           lookup: { Self.airports[$0] })
        var out: [String: Int] = [:]
        for case .airport(let a, let n) in items { out[a.id] = n }
        return out
    }

    @Test func frequentlyUsedSkipsAFollowedFlightAlreadyInThePassport() {
        let counts = airportCounts(past: [Self.archived()], followed: [Self.flight()])
        #expect(counts["KSFO"] == 1)
    }

    @Test func frequentlyUsedKeepsASameDayReturn() {
        let back = Self.flight(from: "KJFK", to: "KSFO", at: Self.morning.addingTimeInterval(8 * 3600))
        let counts = airportCounts(past: [Self.archived()], followed: [back])
        #expect(counts["KSFO"] == 2)
    }

    @Test func passportShowsTheFlightOnceWhenTheServerRowArrives() async {
        struct History: HistoryService {
            let rows: [PastFlight]
            func pastFlights() async throws(APIError) -> [PastFlight] { rows }
            func export(_ format: ExportFormat) async throws(APIError) -> Data { Data() }
            func delete(_ id: PastFlight.ID) async throws(APIError) {}
        }
        let f = Self.flight()
        let server = Self.archived(at: Self.morning.addingTimeInterval(90))
        let store = PassportStore(history: History(rows: [server]), airports: PreviewData.airport)
        await store.load()
        store.showLanded([f], now: Self.morning.addingTimeInterval(86_400))
        #expect(store.flights.count == 1)
        #expect(store.flights.first?.id == server.id)
    }
}
