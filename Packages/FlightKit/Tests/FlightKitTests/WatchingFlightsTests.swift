import Foundation
import Testing
@testable import FlightKit

@Suite("Watching flights")
struct WatchingFlightsTests {
    private static let now = Date(timeIntervalSince1970: 1_793_000_000)

    private static func flight(
        id: UUID = UUID(), ident: String = "AF84", status: FlightStatus = .scheduled,
        outOffsetHours: Double = 4, inOffsetHours: Double = 10,
        isWatching: Bool = false, travelerName: String? = nil,
        updatedAt: Date = now
    ) -> Flight {
        let out = now.addingTimeInterval(outOffsetHours * 3600)
        let inn = now.addingTimeInterval(inOffsetHours * 3600)
        return Flight(
            id: id, providerId: "prov-\(id.uuidString)", ident: ident, operator: "AFR",
            originIcao: "LFPG", originIata: "CDG", destinationIcao: "KSFO", destinationIata: "SFO",
            scheduledOut: out, scheduledIn: inn,
            actualOut: status == .enRoute || status == .arrived ? out : nil,
            actualIn: status == .arrived ? inn : nil,
            status: status, updatedAt: updatedAt,
            isWatching: isWatching, travelerName: travelerName
        )
    }

    @Test func travelerNameNormalization() {
        #expect(FollowDetails.normalizedTravelerName("") == .some(nil))
        #expect(FollowDetails.normalizedTravelerName("   \n ") == .some(nil))
        #expect(FollowDetails.normalizedTravelerName("  Alex  ") == .some("Alex"))
        #expect(FollowDetails.normalizedTravelerName(String(repeating: "a", count: 80)) == .some(String(repeating: "a", count: 80)))
        #expect(FollowDetails.normalizedTravelerName(String(repeating: "a", count: 81)) == nil)
    }

    @Test func codableBackwardsCompatibilityAndRoundTrip() throws {
        // Legacy JSON without is_watching or traveler_name still decodes cleanly.
        let legacyDetails = try FlightJSON.decoder.decode(FollowDetails.self, from: Data(#"{"seat":"12A"}"#.utf8))
        #expect(legacyDetails.seat == "12A")
        #expect(legacyDetails.isWatching == false)
        #expect(legacyDetails.travelerName == nil)

        let watchedDetails = FollowDetails(seat: "12A", isWatching: true, travelerName: "Alex")
        let decodedDetails = try FlightJSON.decoder.decode(FollowDetails.self, from: FlightJSON.encoder.encode(watchedDetails))
        #expect(decodedDetails == watchedDetails)

        let watchedFlight = Self.flight(isWatching: true, travelerName: "Sam")
        let decodedFlight = try FlightJSON.decoder.decode(Flight.self, from: FlightJSON.encoder.encode(watchedFlight))
        #expect(decodedFlight.isWatching == true)
        #expect(decodedFlight.travelerName == "Sam")

        let watchedPast = PastFlight(
            date: Self.now.addingTimeInterval(-86_400), ident: "AF84",
            originIcao: "LFPG", destinationIcao: "KSFO", distanceKm: 8954,
            isWatching: true, travelerName: "Alex"
        )
        let decodedPast = try FlightJSON.decoder.decode(PastFlight.self, from: FlightJSON.encoder.encode(watchedPast))
        #expect(decodedPast.isWatching == true)
        #expect(decodedPast.travelerName == "Alex")
    }

    @Test @MainActor func myFlightsGroupsSeparatesWatchingSection() {
        let ownAir = Self.flight(ident: "UA1", status: .enRoute, outOffsetHours: -2, inOffsetHours: 3)
        let ownSoon = Self.flight(ident: "AF84", status: .scheduled, outOffsetHours: 5, inOffsetHours: 15)
        let watchedAir = Self.flight(ident: "BA286", status: .enRoute, outOffsetHours: -1, inOffsetHours: 4, isWatching: true, travelerName: "Alex")
        let watchedSoon = Self.flight(ident: "DL401", status: .scheduled, outOffsetHours: 3, inOffsetHours: 9, isWatching: true, travelerName: "Sam")
        let watchedOver = Self.flight(ident: "LH455", status: .arrived, outOffsetHours: -8, inOffsetHours: -3, isWatching: true)

        let groups = MyFlightsView.groups(
            live: [ownAir, watchedAir],
            upcoming: [watchedSoon, ownSoon, watchedOver],
            planned: [],
            lookup: { _ in nil },
            now: Self.now
        )

        #expect(groups.map(\.title) == ["In the Air", "Upcoming", "Watching"])
        let ids: (String) -> [String] = { title in
            groups.first { $0.title == title }?.rows.map(\.id) ?? []
        }
        #expect(ids("In the Air") == [ownAir.id.uuidString])
        #expect(ids("Upcoming") == [ownSoon.id.uuidString])
        #expect(ids("Watching") == [watchedAir.id.uuidString, watchedSoon.id.uuidString])
    }

    @Test @MainActor func realtimeUpdatePreservesWatchingMetadata() async throws {
        let svc = FakeFlightService(now: Self.now)
        let store = MyFlightsStore(flights: svc)
        await store.load()
        let first = try #require(store.flights.first)

        // Mark as watching with a traveler name.
        let err = await store.setWatching(first, true)
        #expect(err == nil)
        store.updateFollowMeta(first.id, isWatching: true, travelerName: "Alex")
        #expect(store.flight(first.id)?.isWatching == true)
        #expect(store.flight(first.id)?.travelerName == "Alex")

        // Simulate a Realtime push from `public.flights` (which lacks is_watching / traveler_name).
        store.startUpdates()
        var pushed = first
        pushed.isWatching = false
        pushed.travelerName = nil
        pushed.gateOrigin = "G42"
        pushed.updatedAt = first.updatedAt.addingTimeInterval(120)
        await svc.push(pushed)
        try await Task.sleep(for: .milliseconds(50))

        let updated = try #require(store.flight(first.id))
        #expect(updated.gateOrigin == "G42")
        #expect(updated.isWatching == true)
        #expect(updated.travelerName == "Alex")
    }

    @Test @MainActor func passportExcludesWatchedFlightsFromStatsAndExposesThemSeparately() async {
        let history = StubHistoryService(rows: [
            PastFlight(date: Self.now.addingTimeInterval(-10 * 86_400), ident: "AF84",
                       originIcao: "LFPG", destinationIcao: "KSFO", airline: "AFR", distanceKm: 8954),
            PastFlight(date: Self.now.addingTimeInterval(-5 * 86_400), ident: "UA1",
                       originIcao: "KSFO", destinationIcao: "KJFK", airline: "UAL", distanceKm: 4150,
                       isWatching: true, travelerName: "Alex"),
        ])
        let store = PassportStore(history: history)
        await store.load()

        #expect(store.flights.count == 1)
        #expect(store.flights.first?.ident == "AF84")
        #expect(store.stats.flights == 1)
        #expect(store.stats.distanceKm == 8954)
        #expect(store.watchedFlights.count == 1)
        #expect(store.watchedFlights.first?.ident == "UA1")
        #expect(store.watchedFlights.first?.travelerName == "Alex")

        // A freshly landed watched flight via showLanded stays out of Passport totals too.
        let landedWatched = Self.flight(ident: "BA286", status: .arrived, outOffsetHours: -10, inOffsetHours: -2,
                                        isWatching: true, travelerName: "Sam")
        store.showLanded([landedWatched], now: Self.now)
        #expect(store.flights.count == 1)
        #expect(store.watchedFlights.count == 2)
    }

    @Test @MainActor func bookingDetailsModelValidatesWatchingAndTravelerName() {
        let base = FollowDetails(seatClass: .economy, isWatching: true)
        let ok = BookingDetailsModel.validated(code: "", seat: "", travelerName: "  Alex  ", draft: base)
        guard case .success(let saved) = ok else { Issue.record("Expected valid details"); return }
        #expect(saved.isWatching == true)
        #expect(saved.travelerName == "Alex")

        let tooLong = BookingDetailsModel.validated(code: "", seat: "", travelerName: String(repeating: "x", count: 81), draft: base)
        guard case .failure(let errors) = tooLong else { Issue.record("Expected error for >80 chars"); return }
        #expect(errors.travelerName == DetailFacts.travelerNameError)

        // Switching back to My Flight clears travelerName.
        let own = FollowDetails(isWatching: false, travelerName: "Alex")
        let cleared = BookingDetailsModel.validated(code: "", seat: "", travelerName: "Alex", draft: own)
        guard case .success(let ownSaved) = cleared else { Issue.record("Expected valid own details"); return }
        #expect(ownSaved.isWatching == false)
        #expect(ownSaved.travelerName == nil)
    }

    @Test @MainActor func pastFlightEditorModelHandlesWatchingAndTravelerName() {
        let model = PastFlightEditorModel(airport: { _ in nil }, today: Self.now.addingTimeInterval(-86_400))
        model.origin = "KSFO"
        model.destination = "KJFK"
        model.isWatching = true
        model.travelerName = "  Jordan  "

        let built = model.flight(now: Self.now, reference: .bundled())
        guard case .success(let pf) = built else { Issue.record("Expected valid past flight"); return }
        #expect(pf.isWatching == true)
        #expect(pf.travelerName == "Jordan")

        model.isWatching = false
        let builtOwn = model.flight(now: Self.now, reference: .bundled())
        guard case .success(let ownPf) = builtOwn else { Issue.record("Expected valid own past flight"); return }
        #expect(ownPf.isWatching == false)
        #expect(ownPf.travelerName == nil)
    }

    @Test func landedFlightsCopiesWatchingMetadata() {
        let f = Self.flight(status: .arrived, outOffsetHours: -10, inOffsetHours: -2, isWatching: true, travelerName: "Alex")
        let pf = LandedFlights.pastFlight(f, airport: { _ in nil })
        #expect(pf.isWatching == true)
        #expect(pf.travelerName == "Alex")
    }

    @Test func supabaseMappingEncodesAndDecodesWatchingFields() throws {
        let followedJson = Data("""
        [{
          "is_watching": true,
          "traveler_name": "Alex",
          "flights": {
            "id": "11111111-1111-4111-8111-111111111111",
            "provider_id": "p1",
            "ident": "AF84",
            "origin_icao": "LFPG",
            "destination_icao": "KSFO",
            "status": "scheduled",
            "updated_at": "2026-10-23T15:42:00Z"
          }
        }]
        """.utf8)
        let decoded = try SupabaseFlightService.decodeFollowed(followedJson)
        #expect(decoded.count == 1)
        #expect(decoded[0].isWatching == true)
        #expect(decoded[0].travelerName == "Alex")

        let patch = SupabaseFlightService.DetailsPatch(details: FollowDetails(isWatching: true, travelerName: "Alex"))
        let patchJson = try JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Any]
        #expect(patchJson?["is_watching"] as? Bool == true)
        #expect(patchJson?["traveler_name"] as? String == "Alex")

        let detailsJson = Data(#"[{"is_watching":true,"traveler_name":"Sam"}]"#.utf8)
        let decodedDetails = try SupabaseFlightService.decodeDetails(detailsJson)
        #expect(decodedDetails?.isWatching == true)
        #expect(decodedDetails?.travelerName == "Sam")

        let past = PastFlight(date: Self.now, ident: "AF84", originIcao: "LFPG", destinationIcao: "KSFO",
                              distanceKm: 8954, isWatching: true, travelerName: "Alex")
        let write = SupabaseHistoryService.Write(flight: past, insert: true)
        let writeJson = try JSONSerialization.jsonObject(with: FlightJSON.encoder.encode(write)) as? [String: Any]
        #expect(writeJson?["is_watching"] as? Bool == true)
        #expect(writeJson?["traveler_name"] as? String == "Alex")
    }

    @Test @MainActor func detailStoreNotifiesOnDetailsSaved() async throws {
        let svc = FakeFlightService(now: Self.now)
        let first = try #require(try await svc.followed().first)
        let store = FlightDetailStore(id: first.id, flights: svc, airports: FakeAirportService(now: Self.now))
        var saved: (Flight.ID, FollowDetails)?
        store.onDetailsSaved = { id, details in saved = (id, details) }
        await store.load()

        let ok = await store.saveDetails(FollowDetails(isWatching: true, travelerName: "Alex"))
        #expect(ok == true)
        #expect(saved?.0 == first.id)
        #expect(saved?.1.isWatching == true)
        #expect(saved?.1.travelerName == "Alex")
    }

    @Test @MainActor func detailStoreLoadExtrasExcludesWatchedHistory() async throws {
        let svc = FakeFlightService(now: Self.now)
        let f = try #require(try await svc.followed().first)
        let history = StubHistoryService(rows: [
            PastFlight(date: Self.now.addingTimeInterval(-20 * 86_400), ident: f.ident,
                       originIcao: f.originIcao, destinationIcao: f.destinationIcao,
                       registration: f.registration, distanceKm: 5000,
                       isWatching: true, travelerName: "Alex"),
        ])
        let store = FlightDetailStore(id: f.id, flights: svc, airports: FakeAirportService(now: Self.now), history: history)
        await store.load()
        await store.loadExtras(now: Self.now)

        #expect(store.routeHistory == nil)
        #expect(store.tailVisit == nil)
    }
}

private actor StubHistoryService: HistoryService {
    var rows: [PastFlight]
    init(rows: [PastFlight]) { self.rows = rows }
    func pastFlights() async throws(APIError) -> [PastFlight] { rows }
    func export(_ format: ExportFormat) async throws(APIError) -> Data { Data() }
    func add(_ flight: PastFlight) async throws(APIError) -> PastFlight { rows.append(flight); return flight }
    func addAll(_ flights: [PastFlight]) async throws(APIError) -> [PastFlight] { rows += flights; return flights }
    func update(_ flight: PastFlight) async throws(APIError) -> PastFlight { flight }
    func delete(_ id: PastFlight.ID) async throws(APIError) { rows.removeAll { $0.id == id } }
}
