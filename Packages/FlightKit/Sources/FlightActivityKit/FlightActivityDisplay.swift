import Foundation

/// What the Live Activity shows, worked out from the static attributes and the latest state. The views
/// only lay it out; the wording and the delay rule match the app's flight card.
public struct FlightActivityDisplay: Sendable, Hashable {
    public var attributes: FlightActivityAttributes
    public var state: FlightActivityAttributes.ContentState
    /// "6:25 PM" rather than "18:25": the app's clock setting, read by the extension from the App Group.
    public var twelveHour: Bool
    /// When the card is drawn. With it, a flight in the air moves on by time from its last state (the
    /// extension passes the render time, so a card with no news since take-off still advances); nil keeps
    /// the state's own progress.
    public var now: Date?
    /// The system marked the card outdated (`context.isStale`): no news came in the expected time, so the
    /// colours go grey and a line says the times may be old (E14).
    public var isStale: Bool

    public init(_ attributes: FlightActivityAttributes, _ state: FlightActivityAttributes.ContentState,
                twelveHour: Bool = false, now: Date? = nil, isStale: Bool = false) {
        self.attributes = attributes; self.state = state; self.twelveHour = twelveHour; self.now = now
        self.isStale = isStale
    }

    /// The line an outdated card shows; nil while it is current or once the flight is over.
    public var staleNote: String? {
        isStale && !isOver ? "Not updated lately. Open Soma Flight for the latest." : nil
    }

    /// Nothing more will come: the state is final, or a private flight is down (it has no gate to reach).
    public var isOver: Bool { state.isFinal || (isPrivate && state.status == .landed) }

    public var isAirborne: Bool { state.status == .enRoute }
    /// Past the take-off: delays are measured on the arrival, and the island shows the arrival time.
    public var isPastDeparture: Bool { [.departed, .enRoute, .landed, .arrived, .diverted].contains(state.status) }

    /// A private flight: its registration for a name, no airline, no gate, and a plan rather than a schedule.
    public var isPrivate: Bool { attributes.isPrivate == true }

    /// nil for a private flight: a traveller's plan is not something to be late against.
    public var departureDelay: Duration? { isPrivate ? nil : Self.delay(attributes.scheduledOut, state.estimatedOut) }
    public var arrivalDelay: Duration? { isPrivate ? nil : Self.delay(attributes.scheduledIn, state.estimatedIn) }

    private static func delay(_ scheduled: Date?, _ best: Date?) -> Duration? {
        guard let scheduled, let best else { return nil }
        return .seconds(best.timeIntervalSince(scheduled))
    }

    /// The flight card's rule: departure delay before take-off, arrival delay after.
    public var level: DelayLevel {
        let delay: Duration? = switch state.status {
        case .landed, .arrived, .departed, .enRoute: arrivalDelay
        default: departureDelay
        }
        return DelayLevel.for(delay: delay, status: state.status)
    }

    /// "On Time", "25m Late", "In the Air", "In the Air, 1h 5m Late", "Landed", "Canceled".
    public var statusText: String {
        switch state.status {
        case .canceled: return "Canceled"
        case .diverted: return "Diverted"
        case .landed: return "Landed"
        case .arrived: return isPrivate ? "Landed" : "Arrived"
        case .departed: return isPrivate ? "In the Air" : "Left the gate"
        case .enRoute:
            if let late = lateMinutes(arrivalDelay) { return "In the Air, \(late) Late" }
            return "In the Air"
        case .scheduled, .unknown:
            if let late = lateMinutes(departureDelay) { return "\(late) Late" }
            return isPrivate || state.estimatedOut == nil ? "Scheduled" : "On Time"
        }
    }

    /// Short form for the island's compact trailing side when there is no time to show.
    public var shortStatus: String {
        switch state.status {
        case .canceled: "Canceled"
        case .diverted: "Diverted"
        case .landed: "Landed"
        case .arrived: "Arrived"
        default: "--:--"
        }
    }

    private func lateMinutes(_ d: Duration?) -> String? {
        guard let d else { return nil }
        let m = DelayLevel.wholeMinutes(d)
        return m >= 15 ? Self.duration(minutes: m) : nil
    }

    /// "2h 37m", "50m", "2h" in English, "2h 37min" in French: `Duration` formatted in narrow hour and
    /// minute units, in the language the app's strings are shown in (`uiLocale`), so the figure never mixes
    /// languages with the words around it (A1).
    public static func duration(minutes total: Int) -> String {
        Duration.seconds(Int64(abs(total)) * 60)
            .formatted(.units(allowed: [.hours, .minutes], width: .narrow, zeroValueUnits: .hide).locale(uiLocale))
    }

    /// The locale the app's own text is shown in: the main bundle's first localization (the catalog language
    /// iOS picked), keeping the device's region when its language matches. Tests run in English.
    public static var uiLocale: Locale {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let current = Locale.current
        if current.language.languageCode?.identifier == Locale(identifier: language).language.languageCode?.identifier {
            return current
        }
        return Locale(identifier: language)
    }

    /// "AA 2178", "B6 717", "EJM 444": airline code, space, number. A private flight's registration stays whole:
    /// "N628TS".
    public static func ident(_ raw: String, isPrivate: Bool = false) -> String {
        if isPrivate { return raw }
        let chars = Array(raw)
        guard chars.count > 2 else { return raw }
        let split = chars[2].isLetter ? 3 : 2
        guard split < chars.count else { return raw }
        return String(chars[..<split]) + " " + String(chars[split...])
    }

    public var ident: String { Self.ident(attributes.ident, isPrivate: isPrivate) }

    public var originZone: TimeZone { attributes.originTimeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt }
    public var destinationZone: TimeZone { attributes.destinationTimeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt }

    /// "18:25", or "6:25 PM" with `twelveHour`, local time at the airport. English only, like the rest of
    /// v1: AM and PM are not localized.
    public static func clock(_ date: Date?, _ tz: TimeZone, twelveHour: Bool = false) -> String {
        guard let date else { return "--:--" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.hour, .minute], from: date)
        let h = c.hour ?? 0, m = c.minute ?? 0
        guard twelveHour else { return String(format: "%02d:%02d", h, m) }
        return String(format: "%d:%02d %@", h % 12 == 0 ? 12 : h % 12, m, h < 12 ? "AM" : "PM")
    }

    private func airportTime(_ date: Date?, _ zone: String?) -> String {
        let tz = zone.flatMap(TimeZone.init(identifier:))
        return Self.clock(date, tz ?? .gmt, twelveHour: twelveHour) + (tz == nil && date != nil ? " UTC" : "")
    }
    /// "18:25"; for a private flight "around 18:25" once it left, "est. 18:25" for an arrival worked out, and empty
    /// for a time nobody gave.
    public var departureTime: String { departureCertainty.mark(departureClock) }
    public var arrivalTime: String { arrivalCertainty.mark(arrivalClock) }

    /// The times alone, for a place that writes `TimeCertainty.word` beside them.
    public var departureClock: String { endClock(departureDate, attributes.originTimeZone) }
    public var arrivalClock: String { endClock(arrivalDate, attributes.destinationTimeZone) }

    private func endClock(_ date: Date?, _ zone: String?) -> String {
        isPrivate && date == nil ? "" : airportTime(date, zone)
    }

    /// The best departure. Once a private flight left, only its take-off: its plan would pass for what happened.
    var departureDate: Date? {
        guard isPrivate else { return state.estimatedOut }
        return state.actualOff ?? (isPastDeparture ? nil : state.estimatedOut)
    }

    /// The best arrival. Once a private flight is down, only its landing.
    var arrivalDate: Date? {
        guard isPrivate else { return state.estimatedIn }
        return state.actualOn ?? (state.status == .landed || state.status == .arrived ? nil : state.estimatedIn)
    }

    /// How sure a private flight's time is. A runway time may come from a receiver or from the traveller, and
    /// nobody here knows which.
    public enum TimeCertainty: Sendable, Hashable {
        case plain, around, estimated

        /// The word under a time.
        public var word: String? {
            switch self {
            case .plain: nil
            case .around: UIText.localized("Around")
            case .estimated: UIText.localized("Estimated")
            }
        }

        func mark(_ time: String) -> String {
            switch self {
            case .plain: time
            case .around: String(localized: "around \(time)", bundle: .main)
            case .estimated: String(localized: "est. \(time)", bundle: .main)
            }
        }
    }

    public var departureCertainty: TimeCertainty { isPrivate && state.actualOff != nil ? .around : .plain }
    public var arrivalCertainty: TimeCertainty {
        guard isPrivate else { return .plain }
        if state.actualOn != nil { return .around }
        return Self.isEstimatedArrival(arrivalDate, planned: attributes.scheduledIn) ? .estimated : .plain
    }

    /// The one rule for a private flight not down yet, here and in the app: an arrival off the traveller's plan by a
    /// minute or more, or with no plan, was worked out from the distance or the speed.
    public static func isEstimatedArrival(_ best: Date?, planned: Date?) -> Bool {
        guard let best else { return false }
        return planned.map { abs(best.timeIntervalSince($0)) >= 60 } ?? true
    }

    /// The schedule, when the best time moved off it by a minute or more (shown struck through).
    public var scheduledDeparture: String? { moved(attributes.scheduledOut, state.estimatedOut, originZone) }
    public var scheduledArrival: String? { moved(attributes.scheduledIn, state.estimatedIn, destinationZone) }

    private func moved(_ scheduled: Date?, _ best: Date?, _ tz: TimeZone) -> String? {
        guard !isPrivate, let scheduled, let best, abs(best.timeIntervalSince(scheduled)) >= 60 else { return nil }
        return Self.clock(scheduled, tz, twelveHour: twelveHour)
    }

    /// "+1" when the flight lands on a later local date than it leaves ("-1" across the date line the
    /// other way), nil on the same day or when a time is missing.
    public var arrivalDayMark: String? {
        guard let out = departureDate ?? state.estimatedOut, let inn = arrivalDate else { return nil }
        func day(_ d: Date, _ tz: TimeZone) -> DateComponents {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            return cal.dateComponents([.year, .month, .day], from: d)
        }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        guard let a = utc.date(from: day(out, originZone)), let b = utc.date(from: day(inn, destinationZone)),
              let diff = utc.dateComponents([.day], from: a, to: b).day, diff != 0 else { return nil }
        return diff > 0 ? "+\(diff)" : "\(diff)"
    }

    /// What VoiceOver reads for an end of the trip: "Departs SFO 13:08, scheduled 12:18, gate F11".
    public func spokenEnd(departure: Bool) -> String {
        let code = departure ? attributes.originIata : attributes.destinationIata
        if isPrivate { return privateSentence(departure: departure, place: code) }
        let time = departure ? departureTime : arrivalTime
        var parts = ["\(departure ? "Departs" : "Arrives") \(code) \(time)"]
        if !departure, let mark = arrivalDayMark { parts[0] += " (\(mark) day)" }
        if let s = departure ? scheduledDeparture : scheduledArrival { parts.append("scheduled \(s)") }
        let gate = departure ? state.gateOrigin : state.gateDestination
        if let gate { parts.append("gate \(gate)") }
        return parts.joined(separator: ", ")
    }

    /// An end of a private flight for VoiceOver, as one sentence in one language: "Left LBG around 18:47.",
    /// "Arrives FAB at 19:42, estimated.", "Landed at FAB." when nobody gave the time.
    public func privateSentence(departure: Bool, place: String) -> String {
        if departure {
            let time = departureClock
            if time.isEmpty { return String(localized: "Left \(place).", bundle: .main) }
            return departureCertainty == .around ? String(localized: "Left \(place) around \(time).", bundle: .main)
                : String(localized: "Departs \(place) at \(time).", bundle: .main)
        }
        var time = arrivalClock
        if let mark = arrivalDayMark { time += " (" + String(localized: "\(mark) day", bundle: .main) + ")" }
        let down = state.status == .landed || state.status == .arrived
        if arrivalClock.isEmpty {
            return down ? String(localized: "Landed at \(place).", bundle: .main) : place
        }
        return switch arrivalCertainty {
        case .around: String(localized: "Landed at \(place) around \(time).", bundle: .main)
        case .estimated: String(localized: "Arrives \(place) at \(time), estimated.", bundle: .main)
        case .plain: String(localized: "Arrives \(place) at \(time).", bundle: .main)
        }
    }

    /// An end under the lock screen's map: "LBG 18:42", the code alone while a private flight's time is not known.
    public func footer(departure: Bool) -> String {
        [departure ? attributes.originIata : attributes.destinationIata, departure ? departureTime : arrivalTime]
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// What VoiceOver reads for the island's compact and minimal forms. The compact island shows a bare countdown: only
    /// here does it say that a private flight's arrival is estimated.
    public var spokenSummary: String {
        if isPrivate {
            var parts = [ident, UIText.localized(statusText)]
            if countsToAnEstimate { parts.append(String(localized: "estimated arrival \(arrivalClock)", bundle: .main)) }
            parts.append(String(localized: "progress \(Int((progress * 100).rounded())) percent", bundle: .main))
            return parts.joined(separator: ", ")
        }
        return "\(ident), \(statusText), progress \(Int((progress * 100).rounded())) percent"
    }

    public var originGate: String { "Gate \(state.gateOrigin ?? "--")" }
    public var destinationGate: String { "Gate \(state.gateDestination ?? "--")" }

    /// The time the island's compact side shows: departure before take-off, arrival after.
    public var compactTime: String {
        if isOver || state.status == .diverted { return shortStatus }
        return isPastDeparture ? arrivalTime : departureTime
    }

    /// Progress drawn on the bar: the state's, kept at 0 before take-off and 1 once down. In the air with
    /// `now`, the share of the best times elapsed when that is further on (never back, never past 1).
    public var progress: Double {
        switch state.status {
        case .landed, .arrived: return 1
        case .scheduled, .unknown, .canceled: return 0
        default: break
        }
        guard isAirborne, let now, let out = departureDate ?? state.estimatedOut, let inn = state.estimatedIn, inn > out else {
            return state.progress
        }
        return max(state.progress, min(1, max(0, now.timeIntervalSince(out) / inn.timeIntervalSince(out))))
    }
}
