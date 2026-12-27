import Foundation

extension DelayReport {
    /// The late arrivals of one year.
    public struct YearShare: Equatable, Sendable, Identifiable {
        public var year: Int
        public var share: Share
        public var id: Int { year }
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

    /// Newest first. A year without a known arrival time has no row. Not cut by month: with a flight or two a
    /// month, every share would read 0 or 100%.
    static func years(_ kept: [PastFlight]) -> [YearShare] {
        var counts: [Int: Share] = [:]
        for f in kept {
            guard let m = arrivalDelay(f) else { continue }
            var share = counts[f.localYear] ?? Share(late: 0, of: 0)
            share.of += 1
            if m > 0 { share.late += 1 }
            counts[f.localYear] = share
        }
        return counts.map { YearShare(year: $0.key, share: $0.value) }.sorted { $0.year > $1.year }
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
