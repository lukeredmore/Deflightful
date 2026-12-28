import Foundation

public enum PastFlightStatus: String, Codable, Sendable, Hashable {
    case completed, canceled, diverted
}

/// Where a past flight comes from: archived from a followed flight, added by hand, or imported from a file.
/// Only manual and imported flights can be edited; every past flight, archived ones too, can be deleted.
public enum PastFlightSource: String, Codable, Sendable, Hashable {
    case archive, manual
    case `import`
}

public struct PastFlight: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var date: Date
    public var ident: String
    public var originIcao: String
    public var destinationIcao: String
    public var airline: String?
    public var aircraftType: String?
    public var registration: String?
    public var seat: String?
    public var distanceKm: Int
    public var blockMinutes: Int?
    public var delayMinutes: Int
    public var status: PastFlightStatus
    /// IANA zone of the origin airport. The core buckets years by local departure date; nil falls back to UTC.
    public var originTz: String?
    public var seatClass: SeatClass?
    public var reason: TripReason?
    public var bookingCode: String?
    public var notes: String?
    /// ISO 3166-1 alpha-2 of the two airports; nil when the airport is unknown.
    public var originCountry: String?
    public var destinationCountry: String?
    /// Wheels up to wheels down; nil when the times are not known.
    public var airMinutes: Int?
    /// Where the traveller says they sat; nil leaves it to the seat number.
    public var seatPosition: SeatPosition?
    /// Where the row comes from; nil (payloads older than the column, the seed) reads as archived.
    public var source: PastFlightSource?
    /// Arrival delay in minutes, signed (negative: early): actual minus scheduled arrival, gate times when
    /// both are known, else runway times. nil when the actual arrival is not known. Rows written before the
    /// column carry it in `delayMinutes` alone (see `DelayReport.arrivalDelay`).
    public var arrivalDelayMinutes: Int?
    /// Departure delay in minutes, signed: actual minus scheduled departure, gate times when both are known,
    /// else runway times. nil when the actual departure is not known.
    public var departureDelayMinutes: Int?
    /// True when the user watched someone else take this flight (kept out of Passport stats).
    public var isWatching: Bool
    /// Optional name of the person flying (plain user-typed text).
    public var travelerName: String?

    /// A private flight: logged with neither a flight number nor an airline (a business jet, a charter,
    /// a friend's plane).
    public var isPrivate: Bool { ident.isEmpty && (airline ?? "").isEmpty }

    /// True for the flights the traveller added or imported: those they may edit and delete.
    public var isEditable: Bool { source == .manual || source == .import }

    public init(
        id: UUID = UUID(), date: Date, ident: String, originIcao: String, destinationIcao: String,
        airline: String? = nil, aircraftType: String? = nil, registration: String? = nil, seat: String? = nil,
        distanceKm: Int, blockMinutes: Int? = nil, delayMinutes: Int = 0, status: PastFlightStatus = .completed,
        originTz: String? = nil, seatClass: SeatClass? = nil, reason: TripReason? = nil,
        bookingCode: String? = nil, notes: String? = nil, originCountry: String? = nil,
        destinationCountry: String? = nil, airMinutes: Int? = nil, seatPosition: SeatPosition? = nil,
        source: PastFlightSource? = nil, arrivalDelayMinutes: Int? = nil, departureDelayMinutes: Int? = nil,
        isWatching: Bool = false, travelerName: String? = nil
    ) {
        self.id = id; self.date = date; self.ident = ident
        self.originIcao = originIcao; self.destinationIcao = destinationIcao
        self.airline = airline; self.aircraftType = aircraftType; self.registration = registration; self.seat = seat
        self.distanceKm = distanceKm; self.blockMinutes = blockMinutes
        self.delayMinutes = delayMinutes; self.status = status; self.originTz = originTz
        self.seatClass = seatClass; self.reason = reason; self.bookingCode = bookingCode; self.notes = notes
        self.originCountry = originCountry; self.destinationCountry = destinationCountry; self.airMinutes = airMinutes
        self.seatPosition = seatPosition; self.source = source
        self.arrivalDelayMinutes = arrivalDelayMinutes; self.departureDelayMinutes = departureDelayMinutes
        self.isWatching = isWatching; self.travelerName = travelerName
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, ident, originIcao, destinationIcao, airline, aircraftType, registration, seat
        case distanceKm, blockMinutes, delayMinutes, status, originTz, seatClass, reason, bookingCode, notes
        case originCountry, destinationCountry, airMinutes, seatPosition, source
        case arrivalDelayMinutes, departureDelayMinutes, isWatching, travelerName
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        date = try c.decode(Date.self, forKey: .date)
        ident = try c.decode(String.self, forKey: .ident)
        originIcao = try c.decode(String.self, forKey: .originIcao)
        destinationIcao = try c.decode(String.self, forKey: .destinationIcao)
        airline = try c.decodeIfPresent(String.self, forKey: .airline)
        aircraftType = try c.decodeIfPresent(String.self, forKey: .aircraftType)
        registration = try c.decodeIfPresent(String.self, forKey: .registration)
        seat = try c.decodeIfPresent(String.self, forKey: .seat)
        distanceKm = try c.decode(Int.self, forKey: .distanceKm)
        blockMinutes = try c.decodeIfPresent(Int.self, forKey: .blockMinutes)
        delayMinutes = try c.decode(Int.self, forKey: .delayMinutes)
        status = try c.decode(PastFlightStatus.self, forKey: .status)
        originTz = try c.decodeIfPresent(String.self, forKey: .originTz)
        seatClass = try c.decodeIfPresent(SeatClass.self, forKey: .seatClass)
        reason = try c.decodeIfPresent(TripReason.self, forKey: .reason)
        bookingCode = try c.decodeIfPresent(String.self, forKey: .bookingCode)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        originCountry = try c.decodeIfPresent(String.self, forKey: .originCountry)
        destinationCountry = try c.decodeIfPresent(String.self, forKey: .destinationCountry)
        airMinutes = try c.decodeIfPresent(Int.self, forKey: .airMinutes)
        seatPosition = try c.decodeIfPresent(SeatPosition.self, forKey: .seatPosition)
        source = try c.decodeIfPresent(PastFlightSource.self, forKey: .source)
        arrivalDelayMinutes = try c.decodeIfPresent(Int.self, forKey: .arrivalDelayMinutes)
        departureDelayMinutes = try c.decodeIfPresent(Int.self, forKey: .departureDelayMinutes)
        isWatching = try c.decodeIfPresent(Bool.self, forKey: .isWatching) ?? false
        travelerName = try c.decodeIfPresent(String.self, forKey: .travelerName)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encode(ident, forKey: .ident)
        try c.encode(originIcao, forKey: .originIcao)
        try c.encode(destinationIcao, forKey: .destinationIcao)
        try c.encodeIfPresent(airline, forKey: .airline)
        try c.encodeIfPresent(aircraftType, forKey: .aircraftType)
        try c.encodeIfPresent(registration, forKey: .registration)
        try c.encodeIfPresent(seat, forKey: .seat)
        try c.encode(distanceKm, forKey: .distanceKm)
        try c.encodeIfPresent(blockMinutes, forKey: .blockMinutes)
        try c.encode(delayMinutes, forKey: .delayMinutes)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(originTz, forKey: .originTz)
        try c.encodeIfPresent(seatClass, forKey: .seatClass)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(bookingCode, forKey: .bookingCode)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(originCountry, forKey: .originCountry)
        try c.encodeIfPresent(destinationCountry, forKey: .destinationCountry)
        try c.encodeIfPresent(airMinutes, forKey: .airMinutes)
        try c.encodeIfPresent(seatPosition, forKey: .seatPosition)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(arrivalDelayMinutes, forKey: .arrivalDelayMinutes)
        try c.encodeIfPresent(departureDelayMinutes, forKey: .departureDelayMinutes)
        if isWatching { try c.encode(true, forKey: .isWatching) }
        try c.encodeIfPresent(travelerName, forKey: .travelerName)
    }
}
