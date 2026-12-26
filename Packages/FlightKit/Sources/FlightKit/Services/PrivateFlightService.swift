import Foundation

/// What the traveller types for a private flight: the aircraft, the route and the times. Airports are ICAO
/// codes (the backend takes IATA too).
public struct PrivateFlightDraft: Sendable, Equatable {
    public var registration: String
    public var origin: String
    public var destination: String
    public var departure: Date
    /// Left out, the backend estimates it from the distance.
    public var arrival: Date?
    public var aircraftType: String?

    public init(registration: String, origin: String, destination: String, departure: Date,
                arrival: Date? = nil, aircraftType: String? = nil) {
        self.registration = registration; self.origin = origin; self.destination = destination
        self.departure = departure; self.arrival = arrival; self.aircraftType = aircraftType
    }
}

/// What the tracking job knows about a private flight's aircraft (a row of `private_flight_tracks`, which only
/// the owner reads). Only the latest state: never a path.
public struct PrivateTrack: Decodable, Sendable, Equatable {
    public enum State: String, Decodable, Sendable {
        case off, waiting, searching, tracked, blocked, done

        /// A state a newer backend adds reads as `off`: nothing is promised.
        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = State(rawValue: raw) ?? .off
        }
    }

    /// Whether a runway time was seen by a receiver or entered by the traveller.
    public enum Source: String, Decodable, Sendable { case seen, entered }

    public var state: State
    public var offSource: Source?
    public var onSource: Source?
    public var lastSeenAt: Date?

    public init(state: State, offSource: Source? = nil, onSource: Source? = nil, lastSeenAt: Date? = nil) {
        self.state = state; self.offSource = offSource; self.onSource = onSource; self.lastSeenAt = lastSeenAt
    }

    private enum CodingKeys: String, CodingKey { case state, offSource, onSource, lastSeenAt }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(State.self, forKey: .state)
        // A source that is not one of the two is unknown, not an error.
        offSource = (try? c.decodeIfPresent(Source.self, forKey: .offSource)) ?? nil
        onSource = (try? c.decodeIfPresent(Source.self, forKey: .onSource)) ?? nil
        lastSeenAt = try c.decodeIfPresent(Date.self, forKey: .lastSeenAt)
    }
}

/// What the traveller says about a flight in the air or about to leave. The times are theirs.
public enum PrivateFlightAction: Sendable, Equatable {
    case tookOff(Date)
    /// `airport` (ICAO or IATA) changes the destination to where the aircraft landed.
    case landed(Date, airport: String?)
    case canceled
}

extension APIError {
    // What `private-flight` refuses, in the words the screens show (catalog keys).

    /// `409 invalid_request`: it is too late for the change, the flight has left or is over.
    public static let privateFlightTooLate = APIError.rejected("This flight can no longer be changed")
    /// `409 duplicate_flight`: an edit would make the flight the same as another one of the traveller's.
    public static let privateFlightDuplicate = APIError.rejected("You already have this flight")
    /// `429 monthly_limit`: 10 aircraft added in 30 days.
    public static let privateFlightMonthlyLimit = APIError.rejected("You have added 10 private flights in 30 days")
}

/// The traveller's own private flights (`private-flight`): add, edit, say it took off, landed or was canceled.
/// Every call answers the flight as stored. Removing one is `FlightService.unfollow`.
///
/// Errors: `.outOfWindow` (a departure from 12 hours back to 30 days ahead only), `.planLimit` (the free plan's
/// three follows), `.rateLimited` (too many calls), `.notFound` (not the traveller's flight), and
/// `.privateFlightTooLate`, `.privateFlightDuplicate` and `.privateFlightMonthlyLimit`.
public protocol PrivateFlightService: Sendable {
    /// Adds and follows the flight. A flight with the same aircraft within 2 hours of the departure is the one
    /// answered, unchanged.
    func add(_ draft: PrivateFlightDraft) async throws(APIError) -> Flight
    /// Replaces every field, until take-off: a field left out of `draft` is cleared.
    func edit(_ id: Flight.ID, _ draft: PrivateFlightDraft) async throws(APIError) -> Flight
    func perform(_ action: PrivateFlightAction, on id: Flight.ID) async throws(APIError) -> Flight
    /// What the tracking job knows; nil when there is no row (an airline flight, or none yet).
    func track(_ id: Flight.ID) async throws(APIError) -> PrivateTrack?
}

/// Builds with no backend for private flights (none in the live environment unless a builder sets it).
public struct UnavailablePrivateFlightService: PrivateFlightService {
    public init() {}
    public func add(_ draft: PrivateFlightDraft) async throws(APIError) -> Flight { throw .providerUnavailable }
    public func edit(_ id: Flight.ID, _ draft: PrivateFlightDraft) async throws(APIError) -> Flight { throw .providerUnavailable }
    public func perform(_ action: PrivateFlightAction, on id: Flight.ID) async throws(APIError) -> Flight { throw .providerUnavailable }
    public func track(_ id: Flight.ID) async throws(APIError) -> PrivateTrack? { nil }
}
