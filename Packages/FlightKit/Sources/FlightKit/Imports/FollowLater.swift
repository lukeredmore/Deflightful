import Foundation
import Observation
import FlightImportKit

/// Upcoming flights from an import that are too far ahead to look up yet (a lookup reaches two days
/// ahead): kept on this device, per account, and followed by `ImportFollower` once they come within
/// reach. Nothing is sent anywhere while they wait.
@MainActor @Observable
public final class FollowLaterQueue {
    public private(set) var items: [UpcomingFlight] = []
    @ObservationIgnored public var onRemove: ((UpcomingFlight) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var key: String

    static let keyPrefix = "imports.followLater"

    /// - Parameter defaults: where the list is kept; nil keeps it in memory (fakes, tests).
    public init(owner: UUID?, defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        key = Self.key(owner)
        items = Self.read(defaults, key)
    }

    /// Switches to the list of the account signed in now.
    public func adopt(owner: UUID?) {
        let next = Self.key(owner)
        guard next != key else { return }
        key = next
        items = Self.read(defaults, key)
    }

    public func add(_ flights: [UpcomingFlight]) {
        guard !flights.isEmpty else { return }
        var seen = Set(items.map(\.id))
        let additions = flights.filter { seen.insert($0.id).inserted }
        guard !additions.isEmpty else { return }
        // Publish one sorted list. Keep the saved copy when another import repeats a flight.
        items = (items + additions).sorted { $0.day < $1.day }
        save()
    }

    public func remove(_ id: UpcomingFlight.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: index)
        save()
        onRemove?(removed)
    }

    /// Fills missing `origin` or `destination` on queued flights from a matching candidate.
    public func backfill(_ candidates: [ImportedFlight], airport: (String) -> Airport?, reference: ReferenceData) {
        guard !candidates.isEmpty, items.contains(where: { $0.origin == nil || $0.destination == nil }) else { return }
        var byKey: [String: ImportedFlight] = [:]
        for c in candidates {
            guard let ident = c.ident, !ident.isEmpty else { continue }
            let key = FlightImportPlan.followKey(ident, c.day, reference: reference)
            if byKey[key] == nil { byKey[key] = c }
        }
        var changed = false
        for i in items.indices where items[i].origin == nil || items[i].destination == nil {
            let key = FlightImportPlan.followKey(items[i].ident, items[i].day, reference: reference)
            guard let match = byKey[key] else { continue }
            if items[i].origin == nil, let o = match.origin {
                items[i].origin = airport(o)?.id ?? o
                changed = true
            }
            if items[i].destination == nil, let d = match.destination {
                items[i].destination = airport(d)?.id ?? d
                changed = true
            }
        }
        if changed { save() }
    }

    private static func key(_ owner: UUID?) -> String {
        "\(keyPrefix).\(owner?.uuidString.lowercased() ?? "none")"
    }

    private static func read(_ defaults: UserDefaults?, _ key: String) -> [UpcomingFlight] {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode([UpcomingFlight].self, from: $0) } ?? []
    }

    private func save() {
        guard let defaults else { return }
        if items.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: key)
        }
    }
}

/// User-configurable lookahead for auto-following imported upcoming flights.
public enum FollowAheadSettings {
    public static let key = "imports.followAheadDays"
    public static let defaultDays = 2
    public static let options = [2, 14, 30, 90, 180, 365]

    public static func days(in defaults: UserDefaults = .standard) -> Int {
        let v = defaults.integer(forKey: key)
        return v >= defaultDays ? v : defaultDays
    }

    public static func label(_ days: Int) -> String { "\(days) Days" }
}

/// Follows an imported upcoming flight: looks it up by number on its day, picks the one with its
/// airports and day, follows it and notes its seat and booking code. Too far ahead, it waits.
public enum ImportFollower {
    public enum Outcome: Sendable, Equatable {
        case followed(Flight)
        /// More than `reach` days ahead: kept to follow later.
        case later
        /// The lookup found no such flight.
        case notFound
        /// Its day has passed without it being followed.
        case gone
        /// The lookup or the follow failed (offline, a limit); worth another try.
        case failed(APIError)
    }

    /// How far ahead a lookup reaches (configurable in Settings > Follow Ahead; defaults to 2 days).
    public static var reach: Int { FollowAheadSettings.days() }

    /// Days from today (the device's) to the flight's day.
    static func daysAhead(_ u: UpcomingFlight, now: Date, zone: TimeZone) -> Int {
        LocalDay(now, in: zone).days(to: u.day)
    }

    /// The flight `u` is among `found`: same airline (IATA or ICAO) and number, its day at the origin, and
    /// its airports when `u` names them.
    static func pick(_ u: UpcomingFlight, in found: [Flight], reference: ReferenceData,
                     airport: (String) -> Airport?) -> Flight? {
        let want = FlightImportPlan.followKey(u.ident, u.day, reference: reference)
        let sameFlight = found.filter { f in
            guard let out = f.scheduledOut ?? f.estimatedOut ?? f.actualOut else { return false }
            let zone = airport(f.originIcao)?.timeZone ?? .gmt
            guard FlightImportPlan.followKey(f.ident, LocalDay(out, in: zone), reference: reference) == want else { return false }
            if let o = u.origin, !same(o, f.originIcao, f.originIata, airport) { return false }
            return true
        }
        if let exact = sameFlight.first(where: { f in
            guard let d = u.destination else { return true }
            return same(d, f.destinationIcao, f.destinationIata, airport)
        }) {
            return exact
        }
        // If destination was guessed from a multi-airport city (e.g., ORD vs MDW), allow the unique matching flight.
        return sameFlight.count == 1 ? sameFlight[0] : nil
    }

    private static func same(_ code: String, _ icao: String, _ iata: String?, _ airport: (String) -> Airport?) -> Bool {
        let c = code.uppercased()
        return c == icao.uppercased() || c == iata?.uppercased() || airport(c)?.id == icao.uppercased()
    }

    /// Follows `u` when within reach, with alerts on, and fills its noted details.
    public static func follow(_ u: UpcomingFlight, flights: any FlightService, reference: ReferenceData,
                              airport: (String) -> Airport?, now: Date = .now, zone: TimeZone = .current,
                              reach: Int = ImportFollower.reach) async -> Outcome {
        let ahead = daysAhead(u, now: now, zone: zone)
        if ahead > reach { return .later }
        if ahead < -1 { return .gone }
        let date = PastFlightRules.noon(year: u.day.year, month: u.day.month, day: u.day.day, in: zone) ?? now
        let found: [Flight]
        do {
            found = try await flights.lookup(.ident(u.ident, date: date))
        } catch {
            switch error {
            case .notFound: return .notFound
            // The window's edge falls on another day at the origin: try again tomorrow.
            case .outOfWindow: return .later
            default: return .failed(error)
            }
        }
        guard let flight = pick(u, in: found, reference: reference, airport: airport) else { return .notFound }
        do {
            try await flights.follow(flight.id, notify: true)
        } catch {
            return .failed(error)
        }
        if u.details != .empty, let normalized = u.details.normalized() {
            // A nicety: the follow stands if the details do not store.
            try? await flights.saveFollowDetails(flight.id, normalized)
        }
        return .followed(flight)
    }
}
