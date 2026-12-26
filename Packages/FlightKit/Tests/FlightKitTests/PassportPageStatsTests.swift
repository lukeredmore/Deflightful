import Foundation
import FlightCore
import Testing
@testable import FlightKit

private struct ListHistory: HistoryService {
    var past: [FlightKit.PastFlight]
    func pastFlights() async throws(APIError) -> [FlightKit.PastFlight] { past }
    func export(_ format: ExportFormat) async throws(APIError) -> Data { Data() }
}

/// The figures added to the Delay Report and to Aircraft stats on 2026-12-26.
@Suite @MainActor struct PassportPageStatsTests {
    private typealias T = DelayReportTests

    // MARK: Late arrivals by period

    @Test func yearsNewestFirst() {
        let r = DelayReport.compute([T.flight("UA1", arr: 5), T.flight("UA2", arr: -5), T.flight("UA3", arr: 9, day: 365),
                                     T.flight("UA4", arr: nil, day: 800)], year: nil)
        // 2026 has no arrival time: no row, not 0%.
        #expect(r.periods.map(\.number) == [2025, 2024])
        #expect(r.periods.map(\.share) == [.init(late: 1, of: 1), .init(late: 1, of: 2)])
    }

    @Test func monthsOfAChosenYearInOrder() {
        let r = DelayReport.compute([T.flight("UA1", arr: 5, day: 40), T.flight("UA2", arr: 0), T.flight("UA3", arr: 9, day: 365)],
                                    year: 2024)
        #expect(r.periods.map(\.number) == [6, 7])
    }

    @Test func monthIsLocalToTheOrigin() {
        // 1 July 03:00 UTC is still 30 June in San Francisco.
        let r = DelayReport.compute([T.flight("UA1", arr: 5, day: 0), {
            var f = T.flight("UA2", arr: 5); f.date = T.day(30, 3); return f
        }()], year: 2024)
        #expect(r.periods.map(\.number) == [6])
    }

    // MARK: Made up in the air

    @Test func lateDeparturesThatLandedOnTime() throws {
        let r = DelayReport.compute([
            T.flight("UA1", arr: 0, dep: 20), T.flight("UA2", arr: -10, dep: 30), T.flight("UA3", arr: 12, dep: 15),
            T.flight("UA4", arr: 5, dep: 0), T.flight("UA5", arr: nil, dep: 9),
            T.flight("UA6", arr: nil, dep: 9, status: .diverted),
        ], year: nil)
        let up = try #require(r.recovery)
        #expect(up.share == .init(late: 2, of: 3))
        #expect(up.averageMinutes == 30)
        #expect(up.best.flight.ident == "UA2" && up.best.minutes == 40)
    }

    @Test func tooFewLateDeparturesOrNoneCaughtUp() {
        #expect(DelayReport.compute([T.flight("UA1", arr: 0, dep: 20), T.flight("UA2", arr: 0, dep: 20)], year: nil).recovery == nil)
        #expect(DelayReport.compute((0..<3).map { T.flight("UA\($0)", arr: 9, dep: 20) }, year: nil).recovery == nil)
    }

    // MARK: Records

    @Test func earliestArrivalAndLongestRun() {
        let minutes = [-4, 0, 7, -30, 0, -2, 3]
        let flights = minutes.enumerated().map { T.flight("UA\($0)", arr: $1, day: $0) }
        // Given out of order: the run follows the dates.
        let r = DelayReport.compute(flights.reversed() + [T.flight("UA9", arr: nil, day: 4)], year: nil)
        #expect(r.earliest?.flight.ident == "UA3" && r.earliest?.minutes == 30)
        #expect(r.longestRun == 3)
        let late = DelayReport.compute([T.flight("UA1", arr: 7)], year: nil)
        #expect(late.earliest == nil && late.longestRun == 0)
    }

    @Test func recordNamesTheFlight() {
        let reference = ReferenceData.bundled()
        func name(_ f: FlightKit.PastFlight) -> String { DelayFacts.name(f, reference: reference) }
        #expect(name(T.flight("AF84", arr: 0)) == "AF 84")
        #expect(name(T.flight("", arr: 0, airline: "AFR")) == reference.airline("AFR")?.name)
        #expect(name(T.flight("", arr: 0, airline: "")) == "Private")
    }

    // MARK: Aircraft

    private func store(_ flights: [FlightKit.PastFlight]) async -> PassportStore {
        let s = PassportStore(history: ListHistory(past: flights))
        await s.load()
        return s
    }

    @Test func newTypesAreTheFirstFlightOnEach() async {
        let s = await store([
            T.flight("UA1", arr: 0, type: "B77W", day: 0), T.flight("UA2", arr: 0, type: "a359", day: 10),
            T.flight("UA3", arr: 0, type: "B77W", day: 400), T.flight("UA4", arr: 0, type: "B38M", day: 380),
            T.flight("UA5", arr: nil, status: .canceled, type: "A388", day: 390), T.flight("UA6", arr: 0, day: 395),
        ])
        #expect(s.newTypes.map(\.icaoType) == ["B38M", "A359", "B77W"])
        s.year = 2025
        #expect(s.newTypes.map(\.icaoType) == ["B38M"])
    }

    @Test func makersFoldTheTailIntoOther() {
        func share(_ k: String, _ n: UInt32) -> FlightCore.Share { FlightCore.Share(key: k, flights: n, percent: 0) }
        let five = AircraftStatsCopy.makers([share("Airbus", 5), share("Boeing", 3), share("Embraer", 1), share("ATR", 1)])
        #expect(five.map(\.label) == ["Airbus", "Boeing", "Other"])
        #expect(five.map(\.count) == [5, 3, 2])
        #expect(five.map(\.percent) == [50, 30, 20])
        #expect(AircraftStatsCopy.makers([share("Airbus", 5), share("Boeing", 3), share("ATR", 1)]).map(\.label)
                == ["Airbus", "Boeing", "ATR"])
        #expect(AircraftStatsCopy.makers([share("Airbus", 5)]).isEmpty)
    }
}
