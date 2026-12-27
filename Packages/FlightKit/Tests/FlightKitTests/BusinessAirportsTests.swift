import Foundation
import Testing
@testable import FlightKit

/// The airports private jets use (no scheduled service) sit in the bundled list beside the airline ones,
/// are found by code and by city, and never push an airline airport down.
@Suite struct BusinessAirportsTests {
    static let dir = AirportDirectory.bundled()
    static let suggester = SearchSuggester.bundled()

    static func ids(_ text: String) -> [String] {
        SearchSuggesterTests.airportIDs(suggester.suggest(text, known: [], recent: []))
    }

    @Test(arguments: ["LFPB", "EGLF", "KVNY", "LFMD", "LFPN", "EGKB", "KSDL", "LSGS"])
    func businessAirportsAreListed(_ icao: String) {
        #expect(Self.dir.airport(icao)?.id == icao)
    }

    @Test func theirTimeZonesAreRight() {
        #expect(Self.dir.airport("LFPB")?.timeZone.identifier == "Europe/Paris")
        #expect(Self.dir.airport("KVNY")?.timeZone.identifier == "America/Los_Angeles")
        #expect(Self.dir.airport("EGLF")?.timeZone.identifier == "Europe/London")
        #expect(Self.dir.airport("KSDL")?.timeZone.identifier == "America/Phoenix")
    }

    @Test func theyAreFoundByIATACodeToo() {
        #expect(Self.dir.airport("LBG")?.id == "LFPB")
        #expect(Self.dir.airport("vny")?.id == "KVNY")
        #expect(Self.dir.airport("FAB")?.id == "EGLF")
    }

    @Test(arguments: [("LFPB", "LFPB"), ("LBG", "LFPB"), ("van nuys", "KVNY"), ("cannes", "LFMD"), ("farnborough", "EGLF"),
                      ("toussus", "LFPN"), ("scottsdale", "KSDL"), ("sion", "LSGS"), ("biggin hill", "EGKB"),
                      ("le bourget", "LFPB")])
    func searchFindsThem(_ text: String, _ icao: String) {
        #expect(Self.ids(text).contains(icao))
    }

    @Test func anExactCodeComesFirst() {
        #expect(Self.ids("LFPB").first == "LFPB")
        #expect(Self.ids("VNY").first == "KVNY")
    }

    @Test func airlineAirportsStillRankFirst() {
        #expect(Self.ids("paris").prefix(2) == ["LFPG", "LFPO"])
        #expect(Self.ids("london").first == "EGLL")
        // Typing a business airport's own name brings it up, after any airline airport of the same match.
        #expect(Self.ids("le bourget").first == "LFPB")
        let all = Self.ids("paris")
        #expect(!all.isEmpty && all.prefix(2) == ["LFPG", "LFPO"])
    }

    @Test func noCodeIsListedTwice() {
        let all = Self.dir.all
        #expect(Set(all.map(\.id)).count == all.count)
        let iatas = all.compactMap(\.iata)
        #expect(Set(iatas).count == iatas.count)
    }

    /// In a city with both kinds, typing the city lists every airline airport before any business one.
    @Test func inEveryCityAirlineAirportsComeBeforeBusinessOnes() {
        let sizes = AirportSizes.bundled
        let all = Self.dir.all
        var checked = 0
        for city in Set(all.map(\.city)).sorted() {
            let here = all.filter { $0.city == city }
            guard here.contains(where: { sizes.isBusiness($0.id) }), here.contains(where: { !sizes.isBusiness($0.id) }) else { continue }
            checked += 1
            let found = Self.ids(city).filter { id in here.contains { $0.id == id } }
            let firstBusiness = found.firstIndex(where: sizes.isBusiness)
            let lastAirline = found.lastIndex(where: { !sizes.isBusiness($0) })
            if let firstBusiness, let lastAirline { #expect(firstBusiness > lastAirline, "\(city): \(found)") }
        }
        #expect(checked > 100)
    }

    @Test func businessAirportsAreMarkedAndAirlineOnesAreNot() {
        #expect(AirportSizes.bundled.isBusiness("LFPB"))
        #expect(AirportSizes.bundled.isBusiness("kvny"))
        #expect(!AirportSizes.bundled.isBusiness("LFPG"))
    }

    /// The private sheet's airport picker.
    @Test(arguments: [("bourget", "LFPB"), ("farnborough", "EGLF"), ("LBG", "LFPB"), ("van nuys", "KVNY"), ("scottsdale", "KSDL")])
    @MainActor func thePrivateSheetPickerFindsThem(_ text: String, _ icao: String) {
        #expect(PastFlightEditorModel.airports(matching: text).map(\.id).contains(icao))
    }

    /// Airline airports the first seed missed (their ident was not their ICAO code) rank as plain airports.
    @Test func airlineAirportsOfTheSecondSeedAreNotBusiness() {
        for icao in ["BGQO", "DNPM", "KAPF", "VNPR", "YSWS", "VANM", "VDTI"] {
            #expect(Self.dir.airport(icao) != nil, "\(icao)")
            #expect(!AirportSizes.bundled.isBusiness(icao), "\(icao)")
        }
        #expect(AirportSizes.bundled.isBusiness("KVNY"))
    }

    /// Fictional and closed rows are left out.
    @Test func closedAndFictionalRowsAreLeftOut() {
        #expect(Self.dir.airport("XXXX") == nil)
        #expect(Self.dir.airport("UKON") == nil)
        #expect(Self.dir.airport("VVLT") == nil)
        #expect(!Self.dir.all.contains { $0.name.localizedCaseInsensitiveContains("closed") })
    }
}
