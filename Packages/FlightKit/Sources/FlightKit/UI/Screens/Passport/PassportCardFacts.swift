import SwiftUI
import FlightCore

/// One line under a Passport card's headline figures: "Favorite seat", "20D, 2 flights".
struct CardFact: Identifiable, Equatable {
    /// Steady across years, so a line's figure rolls instead of the line being replaced.
    var id: String
    /// The catalog's English key; the view localizes it.
    var label: String
    /// Ready to show, in the app's language.
    var value: String
}

/// The lines of the Passport's three cards: two at most, the rest is on the page each card opens. A line whose
/// figure is not known is left out, never shown as 0, and a favourite needs two flights: one is no habit.
enum PassportCardFacts {
    /// A count that makes a favourite.
    private static let habit = 2

    // MARK: Passport

    /// Private flights take the longest flight's place: no other screen counts them.
    static func passport(_ d: PassportDetail, privateFlights: PrivateFlights, units: DistanceUnit,
                         airport: (String) -> Airport?) -> [CardFact] {
        var out: [CardFact] = []
        if !d.countries.isEmpty {
            out.append(CardFact(id: "countries", label: "Countries", value: PassportFacts.count(d.countries.count)))
        }
        if privateFlights.count > 0 {
            let count = PassportFacts.count(privateFlights.count)
            out.append(CardFact(id: "private", label: "Private flights", value: privateFlights.minutes > 0
                ? "\(count), \(Format.minutes(privateFlights.minutes))" : count))
        } else if d.flights >= habit, let f = d.longestByDistance, f.distanceKm > 0 {
            let route = route(f.originIcao, f.destinationIcao, airport: airport)
            out.append(CardFact(id: "longest", label: "Longest flight",
                                value: "\(route), \(TravelFacts.distance(Int(f.distanceKm), units))"))
        }
        return out
    }

    // MARK: Delays

    /// On time is the report's own view: early, or up to 14 minutes late, over the flights with a known
    /// arrival. The card's headline counts every minute.
    static func delays(_ r: DelayReport, airline: (String) -> Airline?) -> [CardFact] {
        var out: [CardFact] = []
        if r.withTimes > 0 {
            let onTime = DelayReport.Share(late: r.count(.early) + r.count(.onTime), of: r.withTimes)
            out.append(CardFact(id: "onTime", label: "On time", value: "\(onTime.percent)%"))
        }
        if let worst = r.worst {
            // An import can keep an airline without its flight number.
            let ident = if worst.flight.ident.isEmpty, let key = worst.flight.airline, !key.isEmpty {
                airline(key)?.name ?? key
            } else {
                UIText.localized(Format.ident(worst.flight))
            }
            out.append(CardFact(id: "worst", label: "Worst delay", value: "\(ident), \(Format.minutes(worst.minutes))"))
        }
        return out
    }

    // MARK: Aircraft

    static func aircraft(_ a: AircraftStats) -> [CardFact] {
        var out: [CardFact] = []
        if let most = a.mostFlown, most.minutes > 0 {
            out.append(CardFact(id: "time", label: "Time on this type", value: Format.minutes(Int(most.minutes))))
        }
        if let seat = a.favouriteSeat, seat.flights >= habit {
            out.append(CardFact(id: "seat", label: "Favorite seat", value: "\(seat.seat), \(flights(seat.flights))"))
        }
        return out
    }

    // MARK: Words

    /// The labels and phrases above, as the catalog keys them, for the test that each has its French.
    static let catalogKeys = [
        "Countries", "Longest flight", "Private flights", "On time", "Worst delay", "Private",
        "Time on this type", "Favorite seat", "%lld flights",
    ]

    /// What VoiceOver reads after a card's headline: "On time, 80%. Worst delay, LH 7995, 1h 31m".
    static func spoken(_ facts: [CardFact]) -> String {
        facts.map { "\(UIText.localized($0.label)), \($0.value)" }.joined(separator: ". ")
    }

    /// A card's VoiceOver value: its headline, then its lines.
    static func spoken(headline: String, _ facts: [CardFact]) -> String {
        facts.isEmpty ? headline : "\(headline). \(spoken(facts))"
    }

    /// "SFO → CDG", each side by its IATA code when known.
    private static func route(_ from: String, _ to: String, airport: (String) -> Airport?) -> String {
        "\(PassportLists.code(from, lookup: airport)) \u{2192} \(PassportLists.code(to, lookup: airport))"
    }

    private static func flights(_ n: UInt32) -> String { YearInReviewFacts.times(Int(n)) }
}

/// A card's lines under a hairline: label on the left, value on the right, or under its label when the two
/// do not fit on one line. At accessibility text sizes both may wrap instead of being cut.
struct CardFactList: View {
    var facts: [CardFact]
    /// The values' colour.
    var ink: Color
    /// The labels' colour.
    var soft: Color

    var body: some View {
        if !facts.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(soft.opacity(0.25)).frame(height: 1)
                    .scaledPadding(.bottom, 12)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(facts) { row($0) }
                }
            }
            .scaledPadding(.top, 16)
        }
    }

    private func row(_ fact: CardFact) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                label(fact)
                Spacer(minLength: 12)
                value(fact)
            }
            VStack(alignment: .leading, spacing: 1) {
                label(fact)
                value(fact).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ fact: CardFact) -> some View {
        Text(ui: fact.label).scaledFont(15).foregroundStyle(soft).lineLimitUnlessLargeText(1)
    }

    private func value(_ fact: CardFact) -> some View {
        Text(verbatim: fact.value)
            .scaledFont(15, weight: .semibold)
            .monospacedDigit()
            .rollingDigits()
            .foregroundStyle(ink)
            .lineLimitUnlessLargeText(1)
    }
}
