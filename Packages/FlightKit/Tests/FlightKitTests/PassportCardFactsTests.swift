import Foundation
import SwiftUI
import Testing
@testable import FlightKit

/// A history that answers with fixed flights.
private struct ListHistory: HistoryService {
    var past: [PastFlight]
    func pastFlights() async throws(APIError) -> [PastFlight] { past }
    func export(_ format: ExportFormat) async throws(APIError) -> Data { Data() }
}

private let reference = ReferenceData.bundled()

/// Flight `day` days after 2026-01-01T12:00Z.
private func flight(_ day: Int, _ ident: String = "UA990", _ from: String = "KSFO", _ to: String = "LFPG",
                    airline: String? = "UAL", km: Int = 8_950, minutes: Int? = nil,
                    status: PastFlightStatus = .completed) -> PastFlight {
    PastFlight(date: Date(timeIntervalSince1970: 1_767_268_800 + Double(day) * 86_400), ident: ident,
               originIcao: from, destinationIcao: to, airline: airline, distanceKm: km, blockMinutes: minutes,
               status: status)
}

private func privateFlight(_ day: Int, minutes: Int?, status: PastFlightStatus = .completed) -> PastFlight {
    flight(day, "", "KTEB", "KPBI", airline: nil, km: 1_620, minutes: minutes, status: status)
}

@MainActor private func store(_ flights: [PastFlight]) async -> PassportStore {
    let s = PassportStore(history: ListHistory(past: flights))
    await s.load()
    return s
}

@MainActor private func passport(_ s: PassportStore, units: DistanceUnit = .km) -> [CardFact] {
    PassportCardFacts.passport(s.detail, privateFlights: s.privateFlights, units: units,
                               airport: PassportStore.bundledAirports)
}

private extension [CardFact] {
    subscript(_ id: String) -> String? { first { $0.id == id }?.value }
    var ids: [String] { map(\.id) }
}

/// The lines under the headline figures of the Passport's three cards.
@Suite @MainActor struct PassportCardFactsTests {
    // MARK: Passport card

    private static let full = [flight(1), flight(20), flight(40, "UA100", "KSFO", "KJFK", km: 4_150)]

    @Test func passportFactsOfAFullHistory() async {
        let facts = passport(await store(Self.full))
        #expect(facts.ids == ["countries", "longest"])
        #expect(facts["countries"] == "2")
        #expect(facts["longest"] == "SFO \u{2192} CDG, 8,950 km")
    }

    @Test func passportFactsInMiles() async {
        #expect(passport(await store(Self.full), units: .mi)["longest"]?.hasSuffix("5,561 mi") == true)
    }

    @Test func oneFlightHasNoRanking() async {
        #expect(passport(await store([flight(1)])).ids == ["countries"])
    }

    @Test func unknownAirportShowsItsCode() async {
        let facts = passport(await store([flight(1, "UA1", "ZZZZ", "KSFO"), flight(9, "UA1", "ZZZZ", "KSFO")]))
        #expect(facts["longest"]?.hasPrefix("ZZZZ \u{2192} SFO") == true)
        #expect(facts["countries"] == "1")
    }

    @Test func emptyHistoryHasNoFact() async {
        #expect(passport(await store([])).isEmpty)
    }

    @Test func privateFlightsAddUp() async {
        let s = await store([privateFlight(1, minutes: 200), privateFlight(2, minutes: nil),
                             privateFlight(3, minutes: 120, status: .canceled), flight(4, minutes: 640)])
        #expect(s.privateFlights == PrivateFlights(count: 2, minutes: 200))
        #expect(passport(s)["private"] == "2, 3h 20m")
        #expect(passport(s)["longest"] == nil)
    }

    @Test func privateFlightWithoutTimeShowsTheCount() async {
        #expect(passport(await store([privateFlight(1, minutes: nil)]))["private"] == "1")
    }

    @Test func privateFlightsFollowTheYear() async {
        let s = await store([privateFlight(-200, minutes: 60), flight(4)])
        #expect(s.privateFlights.count == 1)
        s.year = 2026
        #expect(s.privateFlights.count == 0)
        #expect(passport(s)["private"] == nil)
        s.year = 2025
        #expect(s.privateFlights.count == 1)
        s.year = nil
        #expect(s.privateFlights.count == 1)
    }

    // MARK: Delays card

    /// A flight that landed `late` minutes after schedule; nil when nobody knows.
    private func landed(_ late: Int?, _ ident: String = "UA990", airline: String? = "UAL",
                        status: PastFlightStatus = .completed) -> PastFlight {
        var f = flight(1, ident, airline: airline, status: status)
        f.arrivalDelayMinutes = late
        return f
    }

    private func delays(_ flights: [PastFlight]) -> [CardFact] {
        PassportCardFacts.delays(DelayReport.compute(flights, year: nil), airline: { reference.airline($0) })
    }

    @Test func onTimeStopsAt14Minutes() {
        let facts = delays([landed(-5), landed(14), landed(15), landed(nil), landed(nil, status: .canceled),
                            landed(nil, status: .diverted)])
        #expect(facts["onTime"] == "67%")
        #expect(facts.ids == ["onTime", "worst"])
    }

    @Test func worstDelay() {
        #expect(delays([landed(192, "AF84", airline: "AFR"), landed(20)])["worst"] == "AF 84, 3h 12m")
        #expect(delays([landed(300, "", airline: nil), landed(20)])["worst"] == "Private, 5h")
    }

    /// An import keeps the airline of a flight whose number it cannot read: the line names the airline.
    @Test func worstDelayWithoutNumberNamesTheAirline() throws {
        let airFrance = try #require(reference.airline("AFR")).name
        #expect(delays([landed(192, "", airline: "AFR")])["worst"] == "\(airFrance), 3h 12m")
    }

    @Test func nothingLate() {
        let facts = delays([landed(0)])
        #expect(facts.ids == ["onTime"])
        #expect(facts["onTime"] == "100%")
    }

    // MARK: Aircraft card

    private func aboard(_ day: Int, _ type: String = "B77W", reg: String? = nil, seat: String? = nil,
                        at position: SeatPosition? = nil, in seatClass: SeatClass? = nil, km: Int = 8_950,
                        minutes: Int? = nil) -> PastFlight {
        var f = flight(day, km: km, minutes: minutes)
        f.aircraftType = type; f.registration = reg; f.seat = seat; f.seatPosition = position; f.seatClass = seatClass
        return f
    }

    @Test func aircraftFactsOfAFullHistory() async {
        let s = await store([
            aboard(1, reg: "F-GSQA", seat: "23A", at: .window, in: .economy, minutes: 640),
            aboard(9, reg: "F-GSQA", seat: "23A", at: .window, in: .economy, minutes: 640),
            aboard(20, "A320", at: .aisle, km: 900, minutes: 90),
        ])
        let facts = PassportCardFacts.aircraft(s.aircraft)
        #expect(facts.ids == ["time", "seat"])
        #expect(facts["time"] == "21h 20m")
        #expect(facts["seat"] == "23A, 2 flights")
    }

    @Test func bareAircraftHasNoFact() async {
        let s = await store([aboard(1, km: 0)])
        #expect(PassportCardFacts.aircraft(s.aircraft).isEmpty)
    }

    // MARK: Words and drawing

    @Test func theCatalogHasTheFrenchLines() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Apps/Shared/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let strings = json["strings"] as! [String: Any]
        #expect(!PassportCardFacts.catalogKeys.isEmpty)
        for key in PassportCardFacts.catalogKeys {
            let entry = strings[key] as? [String: Any]
            let fr = ((entry?["localizations"] as? [String: Any])?["fr"] as? [String: Any])?["stringUnit"] as? [String: Any]
            #expect((fr?["value"] as? String)?.isEmpty == false, "no French line for \(key)")
        }
    }

    private static let two = [CardFact(id: "countries", label: "Countries", value: "2"),
                              CardFact(id: "seat", label: "Favorite seat", value: "23A, 2 flights")]

    @Test func spokenReadsLabelThenValue() {
        #expect(PassportCardFacts.spoken(Self.two) == "Countries, 2. Favorite seat, 23A, 2 flights")
    }

    #if os(macOS)
    private func height(_ view: some View) throws -> Int {
        try #require(ImageRenderer(content: view.frame(width: 361)).cgImage).height
    }

    /// The detail pages and the shared pictures draw `face(row: false)`: they never show the lines.
    @Test func factsStayOffTheSharedFace() throws {
        func passport(_ facts: [CardFact]) -> PassportCard { PassportCard(stats: .empty, units: Units(), facts: facts) }
        func delays(_ facts: [CardFact]) -> DelaysCard { DelaysCard(report: .empty, facts: facts) }
        func aircraft(_ facts: [CardFact]) -> AircraftCard { AircraftCard(typeCode: "B77W", count: 2, facts: facts) }
        #expect(try height(passport(Self.two).face(row: false)) == height(passport([]).face(row: false)))
        #expect(try height(delays(Self.two).face(row: false)) == height(delays([]).face(row: false)))
        #expect(try height(aircraft(Self.two).face(row: false)) == height(aircraft([]).face(row: false)))
        #expect(try height(passport(Self.two).face()) > height(passport([]).face()))
        #expect(try height(delays(Self.two).face()) > height(delays([]).face()))
        #expect(try height(aircraft(Self.two).face()) > height(aircraft([]).face()))
    }
    #endif
}
