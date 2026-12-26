import Foundation

/// What Siri, Shortcuts and the Control Center say about a followed flight, from the snapshot the app keeps
/// in the App Group: no network, so it answers offline and never sends anything anywhere. Times are local to
/// their airport, in the user's clock style.
public enum FlightAnswer {
    /// Said when nothing is followed (or nobody is signed in).
    public static let nothingFollowed = "You're not following any flights. Open Soma Flight to add one."

    /// "UA 1527 to Austin departs at 18:25, 25m late, from terminal 3, gate F11." for the next flight.
    public static func nextFlight(_ snapshot: WidgetSnapshot, at date: Date, twelveHour: Bool) -> String {
        guard let next = snapshot.flights(at: date).first else { return nothingFollowed }
        return sentence(next, at: date, twelveHour: twelveHour)
    }

    /// One flight in a sentence: where it is and what changed.
    public static func sentence(_ flight: WidgetFlight, at date: Date, twelveHour: Bool) -> String {
        let d = FlightWidgetDisplay(flight, at: date, twelveHour: twelveHour)
        if d.isPrivate { return privateSentence(d) }
        let to = flight.destination.name
        switch flight.status {
        case .canceled:
            return "\(d.ident) to \(to) is canceled."
        case .diverted:
            return "\(d.ident) to \(to) was diverted."
        case .landed:
            return "\(d.ident) landed in \(to)" + place(nil, flight.gateDestination) + "."
        case .arrived:
            return "\(d.ident) arrived in \(to) at \(d.arrivalTime)" + place(nil, flight.gateDestination) + "."
        case .departed:
            return "\(d.ident) to \(to) left the gate. Gate arrival \(d.arrivalTime)."
        case .enRoute:
            return "\(d.ident) to \(to) is in the air and arrives at the gate at \(d.arrivalTime)"
                + delay(flight.arrivalDelayMinutes) + place(flight.terminalDestination, flight.gateDestination) + "."
        case .scheduled, .unknown:
            return "\(d.ident) to \(to) departs at \(d.departureTime)"
                + delay(flight.departureDelayMinutes) + place(flight.terminalOrigin, flight.gateOrigin, from: true) + "."
        }
    }

    /// A private flight in a sentence: no delay, no gate, and a landing time that is never exact.
    private static func privateSentence(_ d: FlightWidgetDisplay) -> String {
        let id = d.ident, to = d.flight.destination.name, card = d.activity
        // A plan or an estimate that went by says nothing of what happens.
        let ahead = !d.countdown.value.isEmpty
        switch d.flight.status {
        case .canceled: return String(localized: "\(id) to \(to) is canceled.", bundle: .main)
        case .diverted: return String(localized: "\(id) to \(to) was diverted.", bundle: .main)
        case .landed, .arrived:
            return d.flight.actualOn == nil ? String(localized: "\(id) landed in \(to).", bundle: .main)
                : String(localized: "\(id) landed in \(to) around \(card.arrivalClock).", bundle: .main)
        case .departed, .enRoute:
            guard ahead else { return String(localized: "\(id) to \(to) is in the air.", bundle: .main) }
            return card.arrivalCertainty == .estimated
                ? String(localized: "\(id) to \(to) is in the air, with an estimated arrival at \(card.arrivalClock).", bundle: .main)
                : String(localized: "\(id) to \(to) is in the air and should land at \(card.arrivalClock).", bundle: .main)
        case .scheduled, .unknown:
            return ahead ? String(localized: "\(id) to \(to) departs at \(card.departureClock).", bundle: .main)
                : String(localized: "\(id) to \(to) was planned for \(card.departureClock).", bundle: .main)
        }
    }

    /// ", 25m late" or ", on time"; nothing while only the schedule is known.
    static func delay(_ minutes: Int?) -> String {
        FlightWidgetDisplay.offsetWord(minutes).map { ", " + $0.lowercased() } ?? ""
    }

    /// ", from terminal 3, gate F11"; nothing when neither is known.
    static func place(_ terminal: String?, _ gate: String?, from: Bool = false) -> String {
        var parts: [String] = []
        if let terminal, !terminal.isEmpty { parts.append("terminal \(terminal)") }
        if let gate, !gate.isEmpty { parts.append("gate \(gate)") }
        guard !parts.isEmpty else { return "" }
        return ", " + (from ? "from " : "at ") + parts.joined(separator: ", ")
    }
}
