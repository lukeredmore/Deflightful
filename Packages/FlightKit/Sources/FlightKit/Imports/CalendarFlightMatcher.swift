import Foundation
import FlightImportKit

/// A calendar event as the matcher reads it: plain values, so the rules are tested without EventKit.
public struct CalendarEventSnapshot: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var location: String
    public var notes: String
    public var url: URL?
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// The event's own zone; nil for a floating event (read in the device's zone).
    public var timeZone: TimeZone?
    public var calendarId: String
    public var calendarTitle: String

    public init(id: String, title: String, location: String = "", notes: String = "", url: URL? = nil, start: Date,
                end: Date, isAllDay: Bool = false, timeZone: TimeZone? = nil, calendarId: String = "cal",
                calendarTitle: String = "Calendar") {
        self.id = id; self.title = title; self.location = location; self.notes = notes; self.url = url
        self.start = start; self.end = end; self.isAllDay = isAllDay; self.timeZone = timeZone
        self.calendarId = calendarId; self.calendarTitle = calendarTitle
    }
}

/// Finds the flights among calendar events: the ones airlines, booking sites and mail apps add ("Flight
/// to Paris (AF 84)"), and the ones people write themselves ("AF 84", "SFO → CDG", "Vol AF84 CDG-SFO").
/// An event counts when it names a flight number with a sign it is a flight (the word, a plane, an
/// airport pair or an airport as its place), or an airport pair with the word. The app's own synced
/// events are skipped. Pure.
public enum CalendarFlightMatcher {
    public enum Strength: Int, Sendable, Hashable, Comparable {
        /// A sign it is a flight but a part missing (no airports, or no number).
        case likely
        /// A flight number and both airports.
        case strong

        public static func < (a: Strength, b: Strength) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Match: Sendable, Hashable, Identifiable {
        public var event: CalendarEventSnapshot
        public var flight: ImportedFlight
        public var strength: Strength
        public var id: String { event.id }
    }

    /// The flights in `events`, in start order.
    /// - Parameters:
    ///   - ownCalendarId: the calendar Settings > Calendar writes to, skipped whole.
    ///   - isAirport: whether three capitals name an airport.
    ///   - isAirline: whether an airline code is a known carrier (rejects room/building codes like "YVR26").
    ///   - airport: an airport by code, for the zone the departure day is read in.
    public static func matches(_ events: [CalendarEventSnapshot], ownCalendarId: String? = nil,
                               isAirport: (String) -> Bool,
                               isAirline: (String) -> Bool = { ReferenceData.bundled().airline($0) != nil },
                               airport: (String) -> Airport? = { _ in nil },
                               deviceZone: TimeZone = .current) -> [Match] {
        let matched = events.sorted { $0.start < $1.start }.compactMap { e in
            isOwn(e, ownCalendarId: ownCalendarId) ? nil
                : match(e, isAirport: isAirport, isAirline: isAirline, airport: airport, deviceZone: deviceZone)
        }
        let bidirectional = Set(matched.enumerated().compactMap { i, m in
            m.flight.ident == nil && (m.event.title.contains("↔") || m.event.location.contains("↔") || m.event.notes.contains("↔")) ? i : nil
        })
        let redundant = FlightImportPlan.redundantSummaryIndices(in: matched.map(\.flight), airport: airport,
                                                                 bidirectional: bidirectional)
        return matched.enumerated().compactMap { redundant.contains($0.offset) ? nil : $0.element }
    }

    /// An event Soma Flight wrote (Settings > Calendar): its link, its notes' last line, or its calendar.
    public static func isOwn(_ e: CalendarEventSnapshot, ownCalendarId: String?) -> Bool {
        if let own = ownCalendarId, e.calendarId == own { return true }
        if e.url?.scheme?.lowercased() == "somaflight" { return true }
        return e.notes.contains("Kept up to date by Soma Flight.")
    }

    nonisolated(unsafe) static let flightWord =
        /(?i)(?:^|[^a-z])(flight|flights|vol|flug|vuelo|volo|voo|boarding|embarquement|départ|depart|departure)(?:[^a-z]|$)|✈|🛫|🛬/
    nonisolated(unsafe) static let routeArrow =
        /(?:^|[^A-Za-z0-9])([A-Z]{3,4})\s*(?:→|↔|->|=>|–|\u{2014}|-|>|›|»|✈︎|✈|\/|\s(?i:to|à|a|nach|para)\s)\s*([A-Z]{3,4})(?![A-Za-z0-9])/
    nonisolated(unsafe) static let routeArrowNext =
        /\s*(?:→|↔|->|=>|–|\u{2014}|-|>|›|»|✈︎|✈|\/|\s(?i:to|à|a|nach|para)\s)\s*([A-Z]{3,4})(?![A-Za-z0-9])/

    static func match(_ e: CalendarEventSnapshot, isAirport: (String) -> Bool,
                      isAirline: (String) -> Bool = { ReferenceData.bundled().airline($0) != nil },
                      airport: (String) -> Airport?,
                      deviceZone: TimeZone) -> Match? {
        let notes = String(e.notes.prefix(4000))
        let fields: [(name: String, text: String)] = [("title", e.title), ("place", e.location), ("notes", notes)]
        let hasWord = fields.contains { $0.text.firstMatch(of: flightWord) != nil }

        var evidence: [String] = []
        // The flight number: title/place first; only scan long notes if they can still produce a match.
        var number: (airline: String, number: String, field: String)?
        for f in fields.prefix(2) {
            if let n = FlightNumberText.all(in: f.text).first(where: { isAirline($0.airline) }) {
                number = (n.airline, n.number, f.name)
                break
            }
        }
        var route: (from: String, to: String, field: String)?
        if number != nil || hasWord {
            for f in fields {
                if let pair = arrowedPair(f.text, isAirport: isAirport) ?? bracketedPair(f.text, isAirport: isAirport) {
                    route = (pair.0, pair.1, f.name)
                    break
                }
            }
        } else if !notes.isEmpty {
            // Without a flight word or title/place number, notes must carry both a route and a number.
            for f in fields {
                if let pair = arrowedPair(f.text, isAirport: isAirport) ?? bracketedPair(f.text, isAirport: isAirport) {
                    route = (pair.0, pair.1, f.name)
                    break
                }
            }
            guard route != nil else { return nil }
        } else {
            return nil
        }

        if number == nil, !notes.isEmpty, hasWord || route != nil,
           let n = FlightNumberText.all(in: notes).first(where: { isAirline($0.airline) }) {
            number = (n.airline, n.number, "notes")
        }

        let placeCode = route == nil ? singleCode(e.location, isAirport: isAirport) : nil

        if let number {
            // A number in the notes alone is too weak without the word or a route ("Room B2 12").
            // A 3-letter carrier code that also names an airport ("JFK14") needs a flight word or explicit route.
            let airportCollision = number.airline.count == 3 && isAirport(number.airline)
            let sign = hasWord || route != nil || (!airportCollision && placeCode != nil)
            guard sign, number.field != "notes" || hasWord || route != nil else { return nil }
        } else {
            guard hasWord, route != nil else { return nil }
        }

        let origin = route?.from ?? placeCode
        // Infer destination only after the event passes the flight guard so city/cue scans skip non-flights.
        let inferredDest = route == nil ? inferredDestination(title: e.title, notes: notes, origin: origin, isAirport: isAirport) : nil
        let destination = route?.to ?? inferredDest

        let originZone = origin.flatMap(airport)?.timeZone
        let zone = e.isAllDay ? deviceZone : (originZone ?? e.timeZone ?? deviceZone)
        var flight = ImportedFlight(airline: number?.airline, number: number?.number, origin: origin,
                                    destination: destination, day: LocalDay(e.start, in: zone))
        if !e.isAllDay {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = zone
            let c = cal.dateComponents([.hour, .minute], from: e.start)
            flight.departureTime = LocalTime(hour: c.hour ?? 0, minute: c.minute ?? 0)
            flight.departure = e.start
            let arrivalZone = destination.flatMap(airport)?.timeZone ?? zone
            flight.arrivalDay = LocalDay(e.end, in: arrivalZone)
            var arrivalCal = Calendar(identifier: .gregorian)
            arrivalCal.timeZone = arrivalZone
            let a = arrivalCal.dateComponents([.hour, .minute], from: e.end)
            flight.arrivalTime = LocalTime(hour: a.hour ?? 0, minute: a.minute ?? 0)
        }
        if let ref = TextReader.bookingReference(in: notes) { flight.bookingReference = ref }
        if let seat = TextReader.seat(in: notes + "\n" + e.title) { flight.seat = seat }

        evidence.append("\u{201C}\(clip(e.title))\u{201D} in \(e.calendarTitle)")
        if let number { evidence.append("Flight number \(number.airline) \(number.number) in the \(number.field)") }
        if let route { evidence.append("Route \(route.from) \u{2192} \(route.to) in the \(route.field)") }
        else {
            if let placeCode { evidence.append("Airport \(placeCode) as the place") }
            if let inferredDest { evidence.append("Destination \(inferredDest) from title/notes") }
        }
        flight.evidence = evidence
        let strength: Strength = number != nil && origin != nil && destination != nil ? .strong : .likely
        return Match(event: e, flight: flight, strength: strength)
    }

    static func clip(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 60 ? String(t.prefix(59)) + "\u{2026}" : t
    }

    /// "SFO → CDG", "SFO-CDG", "SFO to CDG", "CDG/SFO", or chained "SEA → PHL → AVP".
    static func arrowedPair(_ text: String, isAirport: (String) -> Bool) -> (String, String)? {
        for m in text.matches(of: routeArrow) {
            let a = String(m.1)
            var b = String(m.2)
            guard a != b, isAirport(a), isAirport(b) else { continue }
            var cursor = m.range.upperBound
            while let next = text[cursor...].prefixMatch(of: routeArrowNext) {
                let c = String(next.1)
                guard isAirport(c), c != a else { break }
                b = c
                cursor = next.range.upperBound
            }
            return (a, b)
        }
        return nil
    }

    /// "San Francisco (SFO) to Paris (CDG)": the first and last bracketed codes when distinct.
    static func bracketedPair(_ text: String, isAirport: (String) -> Bool) -> (String, String)? {
        let codes = text.matches(of: /\(([A-Z]{3,4})\)/).map { String($0.1) }.filter(isAirport)
        guard codes.count >= 2, codes[0] != codes[1] else { return nil }
        return (codes[0], codes.last! != codes[0] ? codes.last! : codes[1])
    }

    /// "San Francisco SFO", "SFO Terminal 2", "(SFO)": the one code in a place (ignoring bare English words like "NEW").
    static func singleCode(_ text: String, isAirport: (String) -> Bool) -> String? {
        let codes = text.matches(of: /(?:^|[^A-Za-z0-9])(?:\(([A-Z]{3,4})\)|([A-Z]{3,4}))(?![A-Za-z0-9])/).compactMap { m -> String? in
            if let bracketed = m.1 {
                let code = String(bracketed)
                return isAirport(code) ? code : nil
            }
            guard let bare = m.2 else { return nil }
            let code = String(bare)
            return isAirport(code) && !EmailFlightReader.notAirports.contains(code) ? code : nil
        }
        return Set(codes).count == 1 ? codes[0] : nil
    }

    // Cue word is case-insensitive, but the airport code itself must be uppercase so prose ("to New York", "to the") never matches.
    nonisolated(unsafe) static let destinationCodeCue =
        /(?:^|[^A-Za-z])(?i:to|vers|nach|para|à|arrive|arrives|arriving|arrival|dest|destination)\s*[:\-]?\s*(?:\(([A-Z]{3,4})\)|([A-Z]{3,4}))(?![A-Za-z0-9])/
    nonisolated(unsafe) static let destinationPhraseCue =
        /(?i:(?:^|[^a-z])(?:to|vers|nach|para|à)\s+)/

    static let cityToIata: [String: String] = buildCityToIata()

    private static func buildCityToIata() -> [String: String] {
        var map: [String: String] = [:]
        let book = PlaceBook.bundled()
        for place in book.places where place.kind == .city || place.kind == .near {
            guard let code = place.codes.first?.uppercased(), !code.isEmpty else { continue }
            for raw in [place.name] + place.aliases {
                let folded = SearchText.fold(raw)
                if !folded.isEmpty, map[folded] == nil { map[folded] = code }
            }
        }
        var busyRank: [String: Int] = [:]
        for (idx, code) in book.busy.enumerated() { busyRank[code.uppercased()] = idx }
        var byCity: [String: [String]] = [:]
        for airport in AirportDirectory.bundled().all {
            guard let iata = airport.iata?.uppercased(), !iata.isEmpty else { continue }
            let folded = SearchText.fold(airport.city)
            guard !folded.isEmpty, map[folded] == nil else { continue }
            byCity[folded, default: []].append(iata)
        }
        for (city, codes) in byCity {
            map[city] = codes.min { (busyRank[$0] ?? Int.max) < (busyRank[$1] ?? Int.max) }
        }
        let suffixes = [
            " international airport", " regional airport", " municipal airport", " national airport",
            " metropolitan airport", " airport", " international", " intl", " airfield", " field",
        ]
        var byName: [String: [String]] = [:]
        for airport in AirportDirectory.bundled().all {
            guard let iata = airport.iata?.uppercased(), !iata.isEmpty else { continue }
            var folded = SearchText.fold(airport.name)
            for suffix in suffixes where folded.hasSuffix(suffix) {
                folded = String(folded.dropLast(suffix.count))
                break
            }
            guard folded.count >= 4, map[folded] == nil else { continue }
            byName[folded, default: []].append(iata)
        }
        for (name, codes) in byName {
            map[name] = codes.min { (busyRank[$0] ?? Int.max) < (busyRank[$1] ?? Int.max) }
        }
        return map
    }

    static func destinationCode(in text: String, origin: String?, isAirport: (String) -> Bool) -> String? {
        for m in text.matches(of: destinationCodeCue) {
            if let bracketed = m.1 {
                let code = String(bracketed)
                if code != origin, isAirport(code) { return code }
            } else if let bare = m.2 {
                let code = String(bare)
                if code != origin, isAirport(code), !EmailFlightReader.notAirports.contains(code) { return code }
            }
        }
        return nil
    }

    static func titleCityDestination(_ title: String, origin: String?, isAirport: (String) -> Bool) -> String? {
        guard let cue = title.firstMatch(of: destinationPhraseCue) else { return nil }
        var tail = String(title[cue.range.upperBound...])
        if let flight = FlightNumberText.all(in: tail).first {
            tail = String(tail[..<flight.range.lowerBound])
        }
        if let sep = tail.firstIndex(where: { "([·|,–—".contains($0) }) {
            tail = String(tail[..<sep])
        }
        let folded = SearchText.fold(tail)
        guard !folded.isEmpty, let code = cityToIata[folded], code != origin, isAirport(code) else { return nil }
        return code
    }

    static func inferredDestination(title: String, notes: String, origin: String?, isAirport: (String) -> Bool) -> String? {
        if let code = destinationCode(in: notes, origin: origin, isAirport: isAirport) { return code }
        // Match full city names in the title before code cues so "to SAN FRANCISCO" / "to NEW YORK" resolve as cities, not SAN/NEW.
        if let city = titleCityDestination(title, origin: origin, isAirport: isAirport) { return city }
        if let code = destinationCode(in: title, origin: origin, isAirport: isAirport) { return code }
        if let code = singleCode(title, isAirport: isAirport), code != origin { return code }
        return nil
    }
}
