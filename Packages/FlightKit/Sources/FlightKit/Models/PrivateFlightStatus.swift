import Foundation

/// The one line that says what is known of a private flight: what a receiver saw, what the traveller said, or
/// why there is nothing yet.
public enum PrivateFlightStatus {
    /// Tracking opens this long before the planned departure.
    static let window: TimeInterval = 3600
    /// Silent for this long, the aircraft is "last seen" rather than live.
    static let silence: TimeInterval = 15 * 60

    /// The line, nil when the usual live line applies: a canceled flight, one heard a moment ago, or one whose
    /// track is not read yet. A time from a receiver says "around", a time the traveller typed does not.
    ///
    /// - Parameters:
    ///   - origin: the departure airport's zone, for the take-off and the last signal.
    ///   - destination: the arrival airport's zone, for the landing.
    public static func line(_ flight: Flight, track: PrivateTrack?, now: Date, origin: TimeZone,
                            destination: TimeZone, clock: TimeStyle) -> String? {
        guard flight.isPrivate, let track else { return nil }
        switch flight.status {
        case .canceled, .diverted: return nil
        case .landed, .arrived:
            guard let on = flight.actualOn, let source = track.onSource else { return nil }
            let time = Format.clock(on, destination, clock)
            return source == .seen ? Format.words("Landed around \(time)") : Format.words("Landed at \(time)")
        case .scheduled, .departed, .enRoute, .unknown: break
        }
        switch track.state {
        case .off: return Format.words("Live tracking is unavailable")
        case .blocked: return Format.words("This aircraft is not tracked live")
        case .waiting, .searching, .tracked, .done: break
        }
        let left = flight.actualOff != nil || flight.status == .enRoute
        if !left, let out = flight.scheduledOut, out.timeIntervalSince(now) > window {
            return Format.words("Tracking starts 1 hour before departure")
        }
        // A take-off said after the last signal is the later news.
        let saidSince = flight.actualOff.map { off in track.lastSeenAt.map { off > $0 } ?? true } ?? false
        if let seen = track.lastSeenAt, !saidSince, now.timeIntervalSince(seen) >= silence {
            let time = Format.clock(seen, origin, clock)
            return Format.words("Last seen \(time)")
        }
        if let off = flight.actualOff, let source = track.offSource {
            let time = Format.clock(off, origin, clock)
            return source == .seen ? Format.words("Took off around \(time)") : Format.words("Took off at \(time)")
        }
        return left || track.lastSeenAt != nil ? nil : Format.words("Not seen yet")
    }
}
