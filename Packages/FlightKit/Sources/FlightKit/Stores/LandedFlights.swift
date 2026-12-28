import Foundation
import CoreLocation

/// When a followed flight is over, and the history row it becomes. An hour after it reached the gate (or
/// was due to, for a canceled one) it leaves My Flights and shows in Passport straight away; the server's
/// hourly archive (`archive_landed_flights`, same hour) then stores the real row, which takes its place.
public enum LandedFlights {
    /// How long a finished flight stays in My Flights after its arrival.
    public static let grace: TimeInterval = 60 * 60

    /// True once `f` has arrived, landed, been canceled or diverted, and its arrival (actual, else
    /// estimated, else scheduled) is more than `grace` ago. A finished flight with no arrival time at all
    /// stays, as it does on the server.
    public static func isOver(_ f: Flight, now: Date) -> Bool {
        let finished: Set<FlightStatus> = [.arrived, .landed, .canceled, .diverted]
        let end: Date? = f.actualIn ?? f.actualOn ?? f.estimatedIn ?? f.scheduledIn
        guard finished.contains(f.status), let end else { return false }
        return end.addingTimeInterval(grace) < now
    }

    /// `f` as the archive would store it: departure time, airline, aircraft, distance between the
    /// airports, block and air times, delays. Read only (`source` archive), its id the flight's.
    public static func pastFlight(_ f: Flight, airport: (String) -> Airport?) -> PastFlight {
        let from = airport(f.originIcao), to = airport(f.destinationIcao)
        let flown = f.status != .canceled
        let left: Date? = f.actualOut ?? f.scheduledOut ?? f.estimatedOut
        let came: Date? = f.actualIn ?? f.actualOn ?? f.estimatedIn ?? f.scheduledIn
        let date = left ?? came ?? f.updatedAt
        let distance = from.flatMap { a in to.map { b in
            Int(distanceKm(CLLocationCoordinate2D(latitude: a.lat, longitude: a.lon),
                           CLLocationCoordinate2D(latitude: b.lat, longitude: b.lon)).rounded())
        } } ?? 0
        let block = flown ? minutes(f.actualOut, f.actualIn).flatMap { $0 > 0 ? $0 : nil } : nil
        let air = flown ? minutes(f.actualOff, f.actualOn).flatMap { $0 > 0 ? $0 : nil } : nil
        let arrival = flown ? (minutes(f.scheduledIn, f.actualIn) ?? minutes(f.scheduledOn, f.actualOn)) : nil
        let departure = flown ? (minutes(f.scheduledOut, f.actualOut) ?? minutes(f.scheduledOff, f.actualOff)) : nil
        let status: PastFlightStatus = switch f.status {
        case .canceled: .canceled
        case .diverted: .diverted
        default: .completed
        }
        // A private flight is archived with no number, airline or delay, only its registration kept.
        let priv = f.isPrivate
        return PastFlight(id: f.id, date: date, ident: priv ? "" : f.ident, originIcao: f.originIcao,
                          destinationIcao: f.destinationIcao, airline: priv ? nil : f.operator, aircraftType: f.aircraftType,
                          registration: f.registration, distanceKm: distance, blockMinutes: block,
                          delayMinutes: status == .completed && !priv ? max(0, arrival ?? 0) : 0, status: status,
                          originTz: from?.tz, originCountry: from?.country, destinationCountry: to?.country,
                          airMinutes: air, source: .archive,
                          arrivalDelayMinutes: status == .completed && !priv ? arrival : nil,
                          departureDelayMinutes: priv ? nil : departure,
                          isWatching: f.isWatching, travelerName: f.travelerName)
    }

    /// True when `a` and `b` are the same flight: same number (for a private flight, which has none: same
    /// registration), same airports, leaving within 12 hours of each other. How a landed row finds the
    /// archived one that replaces it.
    public static func same(_ a: PastFlight, _ b: PastFlight) -> Bool {
        let sameNumber = key(a.ident) == key(b.ident)
        let sameAircraft = !a.ident.isEmpty || key(a.registration ?? "") == key(b.registration ?? "")
        let sameRoute = a.originIcao == b.originIcao && a.destinationIcao == b.destinationIcao
        return sameNumber && sameAircraft && sameRoute && abs(a.date.timeIntervalSince(b.date)) < 12 * 60 * 60
    }

    /// True when `row` is the Passport row of `flight` itself. An airline flight: same number, leaving within
    /// a day of `when` (default: its departure). A private flight, whose row has no number: same
    /// registration, same origin and destination (so a return the same day on the same plane is another
    /// flight), leaving within 12 hours.
    public static func isArchivedRow(_ row: PastFlight, of flight: Flight, at when: Date? = nil) -> Bool {
        guard let time = when ?? flight.actualOut ?? flight.scheduledOut ?? flight.estimatedOut else { return false }
        let gap = abs(row.date.timeIntervalSince(time))
        guard flight.isPrivate else { return key(row.ident) == key(flight.ident) && gap < 86_400 }
        guard row.ident.isEmpty, let tail = flight.registration, !tail.isEmpty else { return false }
        return key(row.registration ?? "") == key(tail)
            && row.originIcao.uppercased() == flight.originIcao.uppercased()
            && row.destinationIcao.uppercased() == flight.destinationIcao.uppercased()
            && gap < 12 * 60 * 60
    }

    private static func key(_ ident: String) -> String {
        ident.uppercased().filter { !$0.isWhitespace }
    }

    private static func minutes(_ from: Date?, _ to: Date?) -> Int? {
        guard let from, let to else { return nil }
        return Int((to.timeIntervalSince(from) / 60).rounded())
    }
}
