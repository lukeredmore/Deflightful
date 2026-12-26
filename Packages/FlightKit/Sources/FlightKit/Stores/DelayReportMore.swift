import Foundation

extension DelayReport {
    /// The late arrivals of one year, or of one month (1 to 12) of the chosen year.
    public struct Period: Equatable, Sendable, Identifiable {
        public var number: Int
        public var share: Share
        public var id: Int { number }
    }

    /// Flights that left late and still landed on time or early.
    public struct Recovery: Equatable, Sendable {
        /// Those flights, over the late departures whose arrival time is known.
        public var share: Share
        /// Mean minutes won back between departure and arrival, rounded half up.
        public var averageMinutes: Int
        /// The flight that won back the most, and how much.
        public var best: Late
    }

    /// Fewer late departures than this say nothing about catching up.
    static let recoveryFloor = 3

    /// Per year, newest first; per month in order when `year` is chosen. A period without a known arrival
    /// time has no row.
    static func periods(_ kept: [PastFlight], year: Int?) -> [Period] {
        var counts: [Int: Share] = [:]
        for f in kept {
            guard let m = arrivalDelay(f) else { continue }
            counts[year == nil ? f.localYear : f.localMonth, default: Share(late: 0, of: 0)].of += 1
            if m > 0 { counts[year == nil ? f.localYear : f.localMonth]?.late += 1 }
        }
        let rows = counts.map { Period(number: $0.key, share: $0.value) }
        return year == nil ? rows.sorted { $0.number > $1.number } : rows.sorted { $0.number < $1.number }
    }

    /// nil under `recoveryFloor` late departures, and when none of them caught up.
    static func recovery(_ kept: [PastFlight]) -> Recovery? {
        var of = 0
        var won: [Late] = []
        for f in kept {
            guard let left = f.departureDelayMinutes, left > 0, let landed = arrivalDelay(f) else { continue }
            of += 1
            if landed <= 0 { won.append(Late(flight: f, minutes: left - landed)) }
        }
        guard of >= recoveryFloor, let best = won.max(by: { ($0.minutes, $0.flight.date) < ($1.minutes, $1.flight.date) })
        else { return nil }
        let total = won.reduce(0) { $0 + $1.minutes }
        return Recovery(share: Share(late: won.count, of: of),
                        averageMinutes: (2 * total + won.count) / (2 * won.count), best: best)
    }

    /// The flight that landed furthest ahead of schedule, and by how much; the latest one on a tie.
    static func earliest(_ kept: [PastFlight]) -> Late? {
        kept.compactMap { f in arrivalDelay(f).flatMap { $0 < 0 ? Late(flight: f, minutes: -$0) : nil } }
            .max { ($0.minutes, $0.flight.date) < ($1.minutes, $1.flight.date) }
    }

    /// The most flights in a row that landed on time or early, by date. A flight without a known arrival
    /// time neither counts nor ends the run.
    static func longestRun(_ kept: [PastFlight]) -> Int {
        var best = 0, run = 0
        for f in kept.sorted(by: { $0.date < $1.date }) {
            guard let m = arrivalDelay(f) else { continue }
            run = m > 0 ? 0 : run + 1
            best = max(best, run)
        }
        return best
    }
}
