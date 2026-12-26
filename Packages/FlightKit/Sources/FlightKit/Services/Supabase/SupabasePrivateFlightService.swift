import Foundation

/// Private flights through the `private-flight` edge function (add, edit, actions) and the owner's
/// `private_flight_tracks` row. The bodies and the answers are plain statics, which the tests run.
public final class SupabasePrivateFlightService: PrivateFlightService {
    private let backend: SupabaseBackend

    public init(backend: SupabaseBackend) { self.backend = backend }

    // MARK: Bodies

    /// A time the server reads: ISO 8601 with its zone (here UTC, `Z`), whole seconds.
    private static func iso(_ date: Date) -> String { date.formatted(.iso8601) }

    private static func fields(_ d: PrivateFlightDraft) -> [String: Any] {
        var json: [String: Any] = [
            "registration": d.registration, "origin": d.origin, "destination": d.destination,
            "departure": iso(d.departure),
        ]
        if let arrival = d.arrival { json["arrival"] = iso(arrival) }
        if let type = d.aircraftType { json["aircraftType"] = type }
        return json
    }

    static func addBody(_ d: PrivateFlightDraft) -> Data { SupabaseBackend.json(fields(d)) }

    /// The same fields with `flightId`: an edit replaces all of them, so a field left out is cleared.
    static func editBody(_ id: Flight.ID, _ d: PrivateFlightDraft) -> Data {
        var json = fields(d)
        json["flightId"] = id.uuidString
        return SupabaseBackend.json(json)
    }

    static func actionBody(_ action: PrivateFlightAction, on id: Flight.ID) -> Data {
        var json: [String: Any] = ["flightId": id.uuidString]
        switch action {
        case .tookOff(let at):
            json["action"] = "took_off"; json["at"] = iso(at)
        case .landed(let at, let airport):
            json["action"] = "landed"; json["at"] = iso(at)
            if let airport { json["airport"] = airport }
        case .canceled:
            json["action"] = "canceled"
        }
        return SupabaseBackend.json(json)
    }

    // MARK: Answers

    private struct Answer: Decodable { var flight: Flight }

    /// `{ flight }`, with `created` on creation (the flight is the same either way).
    static func decode(_ data: Data) throws -> Flight {
        try FlightJSON.decoder.decode(Answer.self, from: data).flight
    }

    static func decodeTrack(_ data: Data) throws -> PrivateTrack? {
        try FlightJSON.decoder.decode([PrivateTrack].self, from: data).first
    }

    // MARK: PrivateFlightService

    public func add(_ draft: PrivateFlightDraft) async throws(APIError) -> Flight {
        try await backend.call("private-flight", method: .post, body: Self.addBody(draft),
                               conflict: .privateFlightConflict, decode: Self.decode)
    }

    public func edit(_ id: Flight.ID, _ draft: PrivateFlightDraft) async throws(APIError) -> Flight {
        try await backend.call("private-flight", method: .patch, body: Self.editBody(id, draft),
                               conflict: .privateFlightConflict, decode: Self.decode)
    }

    public func perform(_ action: PrivateFlightAction, on id: Flight.ID) async throws(APIError) -> Flight {
        try await backend.call("private-flight", method: .post, body: Self.actionBody(action, on: id),
                               conflict: .privateFlightConflict, decode: Self.decode)
    }

    public func track(_ id: Flight.ID) async throws(APIError) -> PrivateTrack? {
        let key = id.uuidString
        let data = try await backend.rows { $0.from("private_flight_tracks").select().eq("flight_id", value: key).limit(1) }
        do { return try Self.decodeTrack(data) } catch { throw SupabaseBackend.map(error) }
    }
}
