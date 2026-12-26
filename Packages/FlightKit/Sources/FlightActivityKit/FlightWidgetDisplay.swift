import Foundation

/// What a widget shows for one flight at one moment of its timeline. The wording follows the app: the
/// countdown column of My Flights, the status words of the Live Activity (`FlightActivityDisplay`, which
/// this wraps) and the flight sheet's time colours (late in red, early or on time in green).
public struct FlightWidgetDisplay: Sendable, Hashable {
    public var flight: WidgetFlight
    /// The moment drawn: the timeline entry's date.
    public var date: Date
    public var twelveHour: Bool

    public init(_ flight: WidgetFlight, at date: Date, twelveHour: Bool = false) {
        self.flight = flight; self.date = date; self.twelveHour = twelveHour
    }

    /// The Live Activity's display of the same flight, with the progress at `date`.
    public var activity: FlightActivityDisplay {
        let attributes = FlightActivityAttributes(
            flightId: flight.id, ident: flight.ident, originIata: flight.origin.code,
            destinationIata: flight.destination.code, scheduledOut: flight.scheduledOut,
            scheduledIn: flight.scheduledIn, originTimeZone: flight.origin.timeZone,
            destinationTimeZone: flight.destination.timeZone, isPrivate: flight.isPrivate)
        let state = FlightActivityAttributes.ContentState(
            status: flight.status, gateOrigin: flight.gateOrigin, gateDestination: flight.gateDestination,
            estimatedOut: flight.bestOut, estimatedIn: flight.bestIn, progress: flight.progress(at: date),
            actualOff: flight.actualOff, actualOn: flight.actualOn)
        return FlightActivityDisplay(attributes, state, twelveHour: twelveHour)
    }

    /// A private flight: no airline, no gate, no schedule to be late against.
    public var isPrivate: Bool { flight.isPrivate == true }

    /// "AF 84"; the registration of a private flight, "N628TS".
    public var ident: String { FlightActivityDisplay.ident(flight.ident, isPrivate: isPrivate) }
    /// "CDG → SFO".
    public var routeCodes: String { "\(flight.origin.code) → \(flight.destination.code)" }
    /// "Paris to San Francisco", as My Flights writes a route.
    public var routeCities: String { "\(flight.origin.name) to \(flight.destination.name)" }

    /// Past the take-off as last seen: the arrival leads (time, gate, delay).
    public var isPastDeparture: Bool { activity.isPastDeparture }
    public var isAirborne: Bool { flight.isAirborne }
    /// Progress at `date`, 0...1.
    public var progress: Double { activity.progress }
    public var level: DelayLevel { activity.level }

    // MARK: Countdown

    /// My Flights' countdown column at `date`: time to the gate departure ("1" "DAY", "5" "HRS", "40"
    /// "MIN"), time left in the air ("2h" "LEFT", "40m" "LEFT"), or a word alone ("LANDED", "CANCELED",
    /// "DIVERTED", "DEPARTING" past its departure time while still at the gate, "ARRIVING" past its
    /// arrival time while still in the air, "SCHEDULED" / "IN AIR" when the time is unknown). Whole units,
    /// rounded down. Past its plan, a private flight is only "SCHEDULED" or "IN AIR", as in My Flights.
    public var countdown: (value: String, unit: String) {
        switch flight.status {
        case .canceled: return ("", "CANCELED")
        case .diverted: return ("", "DIVERTED")
        case .landed, .arrived: return ("", "LANDED")
        case .departed, .enRoute:
            guard let end = flight.bestIn else { return ("", flight.status == .departed && !isPrivate ? "DEPARTED" : "IN AIR") }
            let m = Int(end.timeIntervalSince(date) / 60)
            guard m >= 1 else { return ("", isPrivate ? "IN AIR" : "ARRIVING") }
            return (m >= 60 ? "\(m / 60)h" : "\(m)m", "LEFT")
        case .scheduled, .unknown:
            guard let out = flight.bestOut else { return ("", "SCHEDULED") }
            let s = out.timeIntervalSince(date)
            guard s >= 60 else { return ("", isPrivate ? "SCHEDULED" : "DEPARTING") }
            if s >= 86_400 {
                let d = Int(s / 86_400)
                return ("\(d)", d == 1 ? "DAY" : "DAYS")
            }
            if s >= 3600 {
                let h = Int(s / 3600)
                return ("\(h)", h == 1 ? "HR" : "HRS")
            }
            return ("\(Int(s / 60))", "MIN")
        }
    }

    /// The countdown in one short token for the round lock screen widget: "3d", "5h", "40m", "2h"; nil
    /// when the countdown is a word alone.
    public var shortCountdown: String? {
        let c = countdown
        guard !c.value.isEmpty else { return nil }
        switch c.unit {
        case "DAY", "DAYS": return "\(c.value)d"
        case "HR", "HRS": return "\(c.value)h"
        case "MIN": return "\(c.value)m"
        default: return c.value
        }
    }

    // MARK: Times

    /// How a time is coloured on the flight sheet: late in amber then red, early or on time in green, plain
    /// under 15 min late or while only the schedule is known.
    public enum Tone: Sendable, Hashable { case neutral, onTime, late, veryLate }

    public static func tone(_ minutes: Int?) -> Tone {
        guard let minutes, !DelayLevel.isSlight(.seconds(minutes * 60)) else { return .neutral }
        switch DelayLevel.for(delay: .seconds(minutes * 60), status: .scheduled) {
        case .veryLate: return .veryLate
        case .late: return .late
        default: return .onTime
        }
    }

    public var departureTone: Tone { isPrivate ? .neutral : Self.tone(flight.departureDelayMinutes) }
    public var arrivalTone: Tone { isPrivate ? .neutral : Self.tone(flight.arrivalDelayMinutes) }

    public var departureTime: String { activity.departureTime }
    public var arrivalTime: String { activity.arrivalTime }
    /// The schedule, struck through beside the time, once the best time moved off it.
    public var scheduledDeparture: String? { activity.scheduledDeparture }
    public var scheduledArrival: String? { activity.scheduledArrival }
    /// "+1" when it lands on a later local date.
    public var arrivalDayMark: String? { activity.arrivalDayMark }

    /// The time that leads: the departure before take-off, the arrival after.
    public var headlineTime: String { isPastDeparture ? arrivalTime : departureTime }
    /// The word before it. A private flight's time once down is its landing.
    public var headlineWord: String {
        guard isPastDeparture else { return "Departs" }
        return isPrivate && [.landed, .arrived].contains(flight.status) ? "Landed" : "Arrives"
    }
    public var headlineTone: Tone { isPastDeparture ? arrivalTone : departureTone }

    /// The flight sheet's word for a time's offset: "25m Late", "1h 5m Late", "4m Early", "On Time"; nil
    /// while only the schedule is known.
    public static func offsetWord(_ minutes: Int?) -> String? {
        guard let minutes else { return nil }
        if minutes >= 1 { return "\(FlightActivityDisplay.duration(minutes: minutes)) Late" }
        if minutes <= -1 { return "\(FlightActivityDisplay.duration(minutes: -minutes)) Early" }
        return "On Time"
    }

    /// "Fri, Oct 30": the day it leaves, in the origin's zone.
    public var day: String? {
        guard let out = flight.bestOut ?? flight.scheduledOut else { return nil }
        var style = Date.FormatStyle(locale: FlightActivityDisplay.uiLocale, timeZone: flight.origin.zone)
        style = style.weekday(.abbreviated).month(.abbreviated).day()
        return out.formatted(style)
    }

    // MARK: Gate

    /// The gate that matters now: the departure gate before take-off, the arrival gate after. A private flight has
    /// neither gate nor terminal.
    public var gate: String? { isPrivate ? nil : isPastDeparture ? flight.gateDestination : flight.gateOrigin }
    public var terminal: String? { isPrivate ? nil : isPastDeparture ? flight.terminalDestination : flight.terminalOrigin }

    // MARK: Lines

    /// What happened to the flight, in words, for the line under the route: "Departs 18:25 · 25m Late",
    /// "Arrives 14:05 · 2h left", "Landed 14:05", "Canceled".
    public var statusLine: String {
        if isPrivate, let line = privateLine {
            let c = countdown
            return isPastDeparture && flight.actualOn == nil && !c.value.isEmpty
                ? line + " · " + String(localized: "\(c.value) left", bundle: .main) : line
        }
        switch flight.status {
        case .canceled: return "Canceled"
        case .diverted: return "Diverted"
        case .landed: return "Landed"
        case .arrived: return "Arrived \(arrivalTime)"
        case .departed: return "Left the gate · \(arrivalTime)"
        case .enRoute:
            let c = countdown
            let left = c.value.isEmpty ? c.unit.capitalized : "\(c.value) left"
            return "Arrives \(arrivalTime) · \(left)"
        case .scheduled, .unknown:
            let word = Self.offsetWord(flight.departureDelayMinutes) ?? "Scheduled"
            return "Departs \(departureTime) · \(word)"
        }
    }

    /// What a private flight's plan or landing says: "Departs 14:00", "Arrives est. 15:10", "In the Air" past that,
    /// "Landed around 16:10"; nil once canceled or diverted.
    private var privateLine: String? {
        switch flight.status {
        case .canceled, .diverted: return nil
        case .landed, .arrived:
            guard flight.actualOn != nil else { return UIText.localized("Landed") }
            return String(localized: "Landed around \(activity.arrivalClock)", bundle: .main)
        case .departed, .enRoute:
            guard !countdown.value.isEmpty else { return UIText.localized("In the Air") }
            return String(localized: "Arrives \(arrivalTime)", bundle: .main)
        case .scheduled, .unknown: return String(localized: "Departs \(departureTime)", bundle: .main)
        }
    }

    /// The watch face's corner, along the bezel: "AF 84 · 18:25". A private flight's landing time is left out: cut
    /// short there, it could lose its "around" or its end.
    public var cornerText: String {
        let landed = [.landed, .arrived].contains(flight.status)
        let time = isPrivate && (landed || headlineTime.isEmpty) ? UIText.localized(landed ? "Landed" : "In the Air") : headlineTime
        return "\(ident) · \(time)"
    }

    /// The lock screen's one line: "AF 84 · Gate G91 · 25m late". The gate shows once known; the last
    /// part is the delay that matters now, or how the flight ended. A private flight has neither gate nor delay:
    /// "N628TS · Departs 14:00".
    public var inlineText: String {
        var parts = [ident]
        if let gate { parts.append("Gate \(gate)") }
        let tail: String? = switch flight.status {
        case .canceled: "Canceled"
        case .diverted: "Diverted"
        case .landed, .arrived: "Landed"
        case _ where isPrivate: privateLine
        default: Self.offsetWord(isPastDeparture ? flight.arrivalDelayMinutes : flight.departureDelayMinutes)?.lowercased()
        }
        if let tail { parts.append(tail) }
        return parts.joined(separator: " · ")
    }

    /// What VoiceOver reads for the whole widget.
    public var spokenSummary: String {
        if isPrivate {
            // Each part in the language of the app: no English around a translated line.
            var parts = [ident, String(localized: "From \(flight.origin.name) to \(flight.destination.name)", bundle: .main),
                         UIText.localized(statusLine).replacingOccurrences(of: " · ", with: ", ")]
            if !isPastDeparture, flight.status != .canceled, let left = ringActivity.minutesToDeparture, left > 0 {
                parts.append(String(localized: "Departs in \(FlightActivityDisplay.duration(minutes: left))", bundle: .main))
            }
            return parts.joined(separator: ", ")
        }
        let c = countdown
        let count = c.value.isEmpty ? c.unit.capitalized : "\(c.value) \(c.unit.lowercased())"
        return "\(ident), \(routeCities), \(count), \(statusLine.replacingOccurrences(of: " · ", with: ", "))"
    }
}
