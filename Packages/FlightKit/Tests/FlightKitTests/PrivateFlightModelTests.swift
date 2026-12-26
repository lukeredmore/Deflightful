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
        var server = local
        server.id = UUID()
        server.date = local.date.addingTimeInterval(60)
        #expect(LandedFlights.same(local, server))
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
