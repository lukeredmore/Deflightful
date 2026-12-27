import Foundation
import Testing
@testable import FlightActivityKit

/// What Siri, Shortcuts and the Control Center say about the next flight, from the widget snapshot.
@Suite struct FlightAnswerTests {
    static let now = ISO8601DateFormatter().date(from: "2026-11-06T12:00:00Z")!

    @Test func nothingFollowedSaysSo() {
        #expect(FlightAnswer.nextFlight(.empty(at: Self.now), at: Self.now, twelveHour: false) == FlightAnswer.nothingFollowed)
    }

    @Test func theNextFlightIsTheOneInTheAir() {
        let text = FlightAnswer.nextFlight(.preview(now: Self.now), at: Self.now, twelveHour: false)
        #expect(text.hasPrefix("AF 84 to San Francisco is in the air and arrives at the gate at "))
        #expect(text.hasSuffix(", 20m late, at terminal I, gate G91."))
    }

    @Test func aScheduledFlightGivesItsDepartureDelayAndGate() {
        let f = WidgetSnapshot.preview(now: Self.now).flights[1]
        let text = FlightAnswer.sentence(f, at: Self.now, twelveHour: false)
        #expect(text.hasPrefix("UA 1527 to Austin departs at "))
        #expect(text.hasSuffix(", 25m late, from terminal 3, gate F11."))
    }

    @Test func canceledAndUnknownTimesSayLess() {
        var f = WidgetSnapshot.preview(now: Self.now).flights[3]
        #expect(!FlightAnswer.sentence(f, at: Self.now, twelveHour: false).contains(","))
        f.status = .canceled
        #expect(FlightAnswer.sentence(f, at: Self.now, twelveHour: false) == "BA 287 to San Francisco is canceled.")
    }

    @Test func searchLinksRoundTrip() {
        let url = FlightLink.searchURL(query: " UA 1527 ")
        #expect(url.absoluteString == "somaflight://search?q=UA%201527")
        #expect(FlightLink.searchQuery(from: url) == "UA 1527")
        #expect(FlightLink.searchQuery(from: FlightLink.searchURL(query: "")) == "")
        #expect(FlightLink.searchQuery(from: FlightLink.url(for: UUID())) == nil)
        #expect(FlightLink.flightID(from: url) == nil)
    }

    // MARK: Private flight

    /// N628TS, Paris 14:00 to London, planned to land at 14:10 London time.
    static let out = ISO8601DateFormatter().date(from: "2026-12-25T13:00:00Z")!
    static func jet(_ status: FlightStatus = .scheduled, off: Double? = nil, on: Double? = nil, estimated: Bool = false) -> WidgetFlight {
        let inn = out.addingTimeInterval(70 * 60)
        let left = off.map { out.addingTimeInterval($0 * 60) }, down = on.map { out.addingTimeInterval($0 * 60) }
        return WidgetFlight(id: UUID(), ident: "N628TS", origin: WidgetAirport(code: "LBG", city: "Paris", timeZone: "Europe/Paris"),
                            destination: WidgetAirport(code: "FAB", city: "London", timeZone: "Europe/London"),
                            scheduledOut: out, scheduledIn: estimated ? nil : inn, bestOut: left ?? out, bestIn: down ?? inn,
                            status: status, isPrivate: true, actualOff: left, actualOn: down)
    }

    static func say(_ f: WidgetFlight, at minutes: Double) -> String {
        FlightAnswer.sentence(f, at: out.addingTimeInterval(minutes * 60), twelveHour: false)
    }

    @Test func aPrivateFlightIsNeverLateNorAtAGate() {
        #expect(Self.say(Self.jet(), at: -60) == "N628TS to London departs at 14:00.")
        #expect(Self.say(Self.jet(), at: 30) == "N628TS to London was planned for 14:00.")
        #expect(Self.say(Self.jet(.enRoute, off: 5), at: 20) == "N628TS to London is in the air and should land at 14:10.")
        #expect(Self.say(Self.jet(.enRoute, off: 5, estimated: true), at: 20)
                == "N628TS to London is in the air, with an estimated arrival at 14:10.")
        #expect(Self.say(Self.jet(.enRoute, off: 5), at: 90) == "N628TS to London is in the air.")
        #expect(Self.say(Self.jet(.landed, off: 5, on: 80), at: 90) == "N628TS landed in London around 14:20.")
        #expect(Self.say(Self.jet(.landed), at: 90) == "N628TS landed in London.")
        #expect(Self.say(Self.jet(.canceled), at: 0) == "N628TS to London is canceled.")
    }
}
