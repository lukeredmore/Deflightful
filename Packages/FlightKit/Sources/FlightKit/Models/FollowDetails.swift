import Foundation

public enum SeatClass: String, Codable, Sendable, CaseIterable {
    case economy
    case premiumEconomy = "premium_economy"
    case business
    case first
    case `private`

    public var title: String {
        switch self {
        case .economy: "Economy"
        case .premiumEconomy: "Premium Economy"
        case .business: "Business"
        case .first: "First"
        case .private: "Private"
        }
    }
}

public enum TripReason: String, Codable, Sendable, CaseIterable {
    case personal, business, crew

    public var title: String {
        switch self {
        case .personal: "Personal"
        case .business: "Business"
        case .crew: "Crew"
        }
    }
}

/// Where the traveller sat: a cabin seat, or a cockpit seat for crew. Picked on the booking sheet; wins over
/// the position the core reads from the seat number and the cabin layout.
public enum SeatPosition: String, Codable, Sendable, CaseIterable {
    case aisle, middle, window, pilot, captain, jumpseat

    public var title: String {
        switch self {
        case .aisle: "Aisle"
        case .middle: "Middle"
        case .window: "Window"
        case .pilot: "Pilot"
        case .captain: "Captain"
        case .jumpseat: "Jumpseat"
        }
    }

    /// Cockpit positions, which need no seat number.
    public var isCockpit: Bool { self == .pilot || self == .captain || self == .jumpseat }
}

/// What the traveller notes on a followed flight: the `user_flights` fields they can write.
public struct FollowDetails: Codable, Sendable, Hashable {
    public var seatClass: SeatClass?
    public var seat: String?
    public var reason: TripReason?
    public var bookingCode: String?
    public var notes: String?
    public var seatPosition: SeatPosition?
    /// True when the user is tracking someone else's flight rather than taking it themselves.
    public var isWatching: Bool
    /// Optional name of the person flying (plain user-typed text, no contacts access).
    public var travelerName: String?

    public init(seatClass: SeatClass? = nil, seat: String? = nil, reason: TripReason? = nil,
                bookingCode: String? = nil, notes: String? = nil, seatPosition: SeatPosition? = nil,
                isWatching: Bool = false, travelerName: String? = nil) {
        self.seatClass = seatClass; self.seat = seat; self.reason = reason
        self.bookingCode = bookingCode; self.notes = notes; self.seatPosition = seatPosition
        self.isWatching = isWatching; self.travelerName = travelerName
    }

    private enum CodingKeys: String, CodingKey {
        case seatClass, seat, reason, bookingCode, notes, seatPosition, isWatching, travelerName
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seatClass = try c.decodeIfPresent(SeatClass.self, forKey: .seatClass)
        seat = try c.decodeIfPresent(String.self, forKey: .seat)
        reason = try c.decodeIfPresent(TripReason.self, forKey: .reason)
        bookingCode = try c.decodeIfPresent(String.self, forKey: .bookingCode)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        seatPosition = try c.decodeIfPresent(SeatPosition.self, forKey: .seatPosition)
        isWatching = try c.decodeIfPresent(Bool.self, forKey: .isWatching) ?? false
        travelerName = try c.decodeIfPresent(String.self, forKey: .travelerName)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(seatClass, forKey: .seatClass)
        try c.encodeIfPresent(seat, forKey: .seat)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(bookingCode, forKey: .bookingCode)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(seatPosition, forKey: .seatPosition)
        if isWatching { try c.encode(true, forKey: .isWatching) }
        try c.encodeIfPresent(travelerName, forKey: .travelerName)
    }

    public static let empty = FollowDetails()

    public static let maxNotes = 2000
    public static let maxTravelerName = 80

    /// Trimmed, upper-cased seat. `.some(nil)` for empty input (clear the field), nil when it is not a
    /// seat ("12A": one to three digits and a letter A to K).
    public static func normalizedSeat(_ s: String) -> String?? {
        // "12 A" and "12a" as some exports and boarding passes write them.
        normalized(s.filter { !$0.isWhitespace }, pattern: /[0-9]{1,3}[A-K]/)
    }

    /// Trimmed, upper-cased booking code of five to eight letters and digits. `.some(nil)` for empty
    /// input, nil when invalid.
    public static func normalizedBookingCode(_ s: String) -> String?? {
        normalized(s, pattern: /[A-Z0-9]{5,8}/)
    }

    /// Trimmed notes, nil when empty or longer than 2000 characters. Characters are Unicode scalars, as
    /// Postgres `char_length` counts them (a family emoji is 5 scalars, not 1).
    public static func normalizedNotes(_ s: String) -> String?? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .some(nil) }
        return t.unicodeScalars.count <= maxNotes ? .some(t) : nil
    }

    /// Trimmed traveler name, `.some(nil)` when empty, nil when longer than 80 Unicode scalars.
    public static func normalizedTravelerName(_ s: String) -> String?? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .some(nil) }
        return t.unicodeScalars.count <= maxTravelerName ? .some(t) : nil
    }

    private static func normalized(_ s: String, pattern: Regex<Substring>) -> String?? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if t.isEmpty { return .some(nil) }
        return t.wholeMatch(of: pattern) != nil ? .some(t) : nil
    }
}
