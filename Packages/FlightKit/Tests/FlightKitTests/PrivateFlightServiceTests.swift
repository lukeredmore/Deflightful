import Foundation
import Supabase
import Testing
@testable import FlightKit

/// The app's side of `private-flight`: the bodies it sends, the rows it reads, and the fake that stands in
/// for the server in screenshots and tests.
@Suite struct PrivateFlightServiceTests {
    private let departure = Date(timeIntervalSince1970: 1_800_000_000)

    private func draft(_ registration: String = "F-HTYM", from: String = "LFPG", to: String = "EGLL",
                       arrival: Date? = nil, type: String? = nil, departure: Date? = nil) -> PrivateFlightDraft {
        PrivateFlightDraft(registration: registration, origin: from, destination: to,
                           departure: departure ?? Date.now.addingTimeInterval(3600), arrival: arrival, aircraftType: type)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// An empty fake: nothing followed yet.
    private func service() -> FakeFlightService { FakeFlightService(following: false) }

    // MARK: Request bodies

    @Test func anyListedAirportWorksInTheFake() async throws {
        let flight = try await service().add(draft(from: "LFPB", to: "LFMN"))
        #expect(flight.originIcao == "LFPB" && flight.destinationIcao == "LFMN")
        let other = try await service().add(draft("N628TS", from: "EGGW", to: "KVNY"))
        #expect(other.originIcao == "EGGW" && other.destinationIcao == "KVNY")
    }

    @Test func addBodyHasTheContractFieldsOnly() throws {
        let d = PrivateFlightDraft(registration: "N628TS", origin: "KTEB", destination: "KVNY", departure: departure,
                                   arrival: departure.addingTimeInterval(3 * 3600), aircraftType: "GLF6")
        let body = try object(SupabasePrivateFlightService.addBody(d))
        #expect(Set(body.keys) == ["registration", "origin", "destination", "departure", "arrival", "aircraftType"])
        #expect(body["registration"] as? String == "N628TS")
        #expect(body["origin"] as? String == "KTEB")
        #expect(body["destination"] as? String == "KVNY")
        #expect(body["aircraftType"] as? String == "GLF6")
    }

    @Test func optionalFieldsLeftOutAreNotSent() throws {
        let body = try object(SupabasePrivateFlightService.addBody(draft()))
        #expect(Set(body.keys) == ["registration", "origin", "destination", "departure"])
    }

    @Test func editBodyIsTheSameFieldsWithTheFlightId() throws {
        let id = UUID()
        let body = try object(SupabasePrivateFlightService.editBody(id, draft(arrival: departure, type: "GLF6")))
        #expect(Set(body.keys) == ["flightId", "registration", "origin", "destination", "departure", "arrival", "aircraftType"])
        #expect(body["flightId"] as? String == id.uuidString)
    }

    /// The server takes only ISO 8601 with a zone (`ISO` in private-flight/handler.ts).
    @Test func datesGoOutAsAbsoluteIsoWithAZone() throws {
        let server = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})$/
        let body = try object(SupabasePrivateFlightService.addBody(draft(arrival: departure.addingTimeInterval(7200),
                                                                         departure: departure)))
        let out = try #require(body["departure"] as? String)
        let arr = try #require(body["arrival"] as? String)
        #expect(out.wholeMatch(of: server) != nil)
        #expect(arr.wholeMatch(of: server) != nil)
        #expect(FlightJSON.parse(out) == departure)
        #expect(FlightJSON.parse(arr) == departure.addingTimeInterval(7200))
    }

    @Test func actionBodies() throws {
        let id = UUID()
        let off = try object(SupabasePrivateFlightService.actionBody(.tookOff(departure), on: id))
        #expect(Set(off.keys) == ["flightId", "action", "at"])
        #expect(off["action"] as? String == "took_off")
        #expect(off["flightId"] as? String == id.uuidString)

        let landed = try object(SupabasePrivateFlightService.actionBody(.landed(departure, airport: "LFPB"), on: id))
        #expect(Set(landed.keys) == ["flightId", "action", "at", "airport"])
        #expect(landed["action"] as? String == "landed")
        #expect(landed["airport"] as? String == "LFPB")

        let landedHere = try object(SupabasePrivateFlightService.actionBody(.landed(departure, airport: nil), on: id))
        #expect(Set(landedHere.keys) == ["flightId", "action", "at"])

        let canceled = try object(SupabasePrivateFlightService.actionBody(.canceled, on: id))
        #expect(Set(canceled.keys) == ["flightId", "action"])
        #expect(canceled["action"] as? String == "canceled")
    }

    // MARK: Answers

    @Test func answerDecodesTheFlightAndCreated() throws {
        let json = """
        {"flight":{"id":"11111111-2222-3333-4444-555555555555","provider_id":"p1","ident":"F-HTYM",
         "origin_icao":"LFPG","destination_icao":"EGLL","status":"scheduled","updated_at":"2026-12-25T10:00:00Z",
         "owner_id":"7f0f3c52-6a1c-4f3e-9d0a-0c1a2b3c4d5e"},"created":false}
        """
        let answer = try SupabasePrivateFlightService.decode(Data(json.utf8))
        #expect(answer.isPrivate)
        #expect(answer.ident == "F-HTYM")
    }

    @Test func trackRowDecodes() throws {
        let json = """
        [{"flight_id":"11111111-2222-3333-4444-555555555555","icao24":"3944ef","state":"tracked",
          "off_source":"seen","on_source":"entered","last_seen_at":"2026-12-25T10:05:00.123456+00:00",
          "last_checked_at":null,"asked_at":null}]
        """
        let track = try #require(try SupabasePrivateFlightService.decodeTrack(Data(json.utf8)))
        #expect(track.state == .tracked)
        #expect(track.offSource == .seen)
        #expect(track.onSource == .entered)
        #expect(track.lastSeenAt != nil)
    }

    @Test func unknownTrackStateDecodesAsOff() throws {
        let json = #"[{"flight_id":"11111111-2222-3333-4444-555555555555","state":"quantum","off_source":null}]"#
        let track = try #require(try SupabasePrivateFlightService.decodeTrack(Data(json.utf8)))
        #expect(track.state == .off)
        #expect(track.offSource == nil)
    }

    @Test func noTrackRowIsNil() throws {
        #expect(try SupabasePrivateFlightService.decodeTrack(Data("[]".utf8)) == nil)
    }

    // MARK: Errors

    @Test func tooLateIsTold() {
        let body = Data(#"{"error":{"code":"invalid_request","message":"Too late for this change"}}"#.utf8)
        let error = FunctionsError.httpError(code: 409, data: body)
        #expect(SupabaseBackend.map(error, deviceOnline: true, conflict: APIError.privateFlightTooLate) == APIError.privateFlightTooLate)
        // Without the conflict, a 409 stays what it was for every other function.
        #expect(SupabaseBackend.map(error, deviceOnline: true) == .providerUnavailable)
    }

    @Test func theOtherAnswersKeepTheirMeaning() {
        func map(_ status: Int, _ code: String) -> APIError {
            let body = Data(#"{"error":{"code":"\#(code)","message":"x"}}"#.utf8)
            return SupabaseBackend.map(FunctionsError.httpError(code: status, data: body), deviceOnline: true,
                                       conflict: APIError.privateFlightTooLate)
        }
        #expect(map(400, "out_of_window") == .outOfWindow)
        #expect(map(403, "plan_limit") == .planLimit)
        #expect(map(404, "not_found") == .notFound)
        #expect(map(429, "rate_limited") == .rateLimited)
        #expect(map(429, "monthly_limit") == .privateFlightMonthlyLimit)
        #expect(map(409, "duplicate_flight") == .privateFlightDuplicate)
    }

    // MARK: The fake

    @Test func addMakesTheFlightAppearFollowedAndPrivate() async throws {
        let svc = service()
        let flight = try await svc.add(draft(type: "GLF6"))
        let followed = try await svc.followed()
        #expect(followed.map(\.id) == [flight.id])
        #expect(flight.isPrivate)
        #expect(flight.ident == "F-HTYM")
        #expect(flight.registration == "F-HTYM")
        #expect(flight.operator == nil)
        #expect(flight.aircraftType == "GLF6")
        #expect(flight.originIcao == "LFPG" && flight.destinationIcao == "EGLL")
        #expect(flight.status == .scheduled)
        #expect(try await svc.flight(flight.id) == flight)
    }

    @Test func addCleansTheRegistrationLikeTheServer() async throws {
        let flight = try await service().add(draft("fhtym"))
        #expect(flight.ident == "F-HTYM")
    }

    @Test func addAcceptsIataCodes() async throws {
        let flight = try await service().add(draft(from: "CDG", to: "LHR"))
        #expect(flight.originIcao == "LFPG" && flight.destinationIcao == "EGLL")
        #expect(flight.originIata == "CDG")
    }

    @Test func aGivenArrivalIsTheScheduledOne() async throws {
        let out = Date.now.addingTimeInterval(3600)
        let arrival = out.addingTimeInterval(90 * 60)
        let flight = try await service().add(draft(arrival: arrival, departure: out))
        #expect(flight.scheduledIn == arrival)
        #expect(flight.estimatedIn == nil)
        #expect(flight.scheduledOut == out)
    }

    @Test func noArrivalMakesAnEstimateFromTheDistance() async throws {
        let out = Date.now.addingTimeInterval(3600)
        let flight = try await service().add(draft(from: "LFPG", to: "KJFK", departure: out))
        #expect(flight.scheduledIn == nil)
        // Paris to New York is about 5,837 km: 467 minutes at 750 km/h, plus 20.
        let got = try #require(flight.estimatedIn).timeIntervalSince(out) / 60
        let minutes = 487
        #expect(abs(got - Double(minutes)) <= 2)
    }

    @Test func aFourthFlightIsOverThePlanLimit() async throws {
        let svc = service()
        for tail in ["N111AA", "N222AA", "N333AA"] { _ = try await svc.add(draft(tail)) }
        await #expect(throws: APIError.planLimit) { _ = try await svc.add(draft("N444AA")) }
        #expect(try await svc.followed().count == 3)
    }

    @Test func removingAFlightFreesAPlace() async throws {
        let svc = service()
        var ids: [Flight.ID] = []
        for tail in ["N111AA", "N222AA", "N333AA"] { ids.append(try await svc.add(draft(tail)).id) }
        try await svc.unfollow(ids[0])
        _ = try await svc.add(draft("N444AA"))
    }

    @Test func theSameAircraftWithin2HoursIsTheFlightThereAlready() async throws {
        let svc = service()
        let out = Date.now.addingTimeInterval(3600)
        let first = try await svc.add(draft(departure: out))
        let again = try await svc.add(draft(departure: out.addingTimeInterval(3600)))
        #expect(again.id == first.id)
        #expect(try await svc.followed().count == 1)
    }

    @Test func aDepartureOutsideTheWindowIsOutOfWindow() async throws {
        let svc = service()
        await #expect(throws: APIError.outOfWindow) {
            _ = try await svc.add(draft(departure: .now.addingTimeInterval(31 * 86400)))
        }
        await #expect(throws: APIError.outOfWindow) {
            _ = try await svc.add(draft(departure: .now.addingTimeInterval(-13 * 3600)))
        }
    }

    @Test func monthlyLimitIsTenAircraft() async throws {
        let svc = service()
        for i in 0..<10 {
            let f = try await svc.add(draft("N\(100 + i)AA"))
            try await svc.unfollow(f.id)
        }
        await #expect(throws: APIError.privateFlightMonthlyLimit) { _ = try await svc.add(draft("N999AA")) }
    }

    @Test func editReplacesEveryField() async throws {
        let svc = service()
        let flight = try await svc.add(draft(arrival: .now.addingTimeInterval(7200), type: "GLF6"))
        let edited = try await svc.edit(flight.id, draft("N628TS", from: "KJFK", to: "KBOS"))
        #expect(edited.id == flight.id)
        #expect(edited.ident == "N628TS")
        #expect(edited.originIcao == "KJFK")
        #expect(edited.aircraftType == nil)
        #expect(edited.scheduledIn == nil)
        #expect(edited.estimatedIn != nil)
        #expect(try await svc.followed().first == edited)
    }

    @Test func anEditThatMatchesAnotherFlightIsRefused() async throws {
        let svc = service()
        let out = Date.now.addingTimeInterval(3600)
        _ = try await svc.add(draft("N111AA", departure: out))
        let other = try await svc.add(draft("N222AA", departure: out))
        await #expect(throws: APIError.privateFlightDuplicate) {
            _ = try await svc.edit(other.id, draft("N111AA", departure: out.addingTimeInterval(1800)))
        }
    }

    @Test func tookOffSetsTheTimeAndTheTrack() async throws {
        let svc = service()
        let flight = try await svc.add(draft())
        let at = Date.now.addingTimeInterval(-600)
        let off = try await svc.perform(.tookOff(at), on: flight.id)
        #expect(off.status == .enRoute)
        #expect(off.actualOff == at)
        let track = try #require(await svc.track(flight.id))
        #expect(track.offSource == .entered)
        #expect(track.state != .done)
    }

    @Test func noEditAfterTakeOff() async throws {
        let svc = service()
        let flight = try await svc.add(draft())
        _ = try await svc.perform(.tookOff(.now), on: flight.id)
        await #expect(throws: APIError.privateFlightTooLate) { _ = try await svc.edit(flight.id, draft("N628TS")) }
    }

    @Test func landedSetsTheStatusTheTimeTheAirportAndTheTrack() async throws {
        let svc = service()
        let flight = try await svc.add(draft(from: "KJFK", to: "KBOS"))
        let at = Date.now.addingTimeInterval(-60)
        let landed = try await svc.perform(.landed(at, airport: "KEWR"), on: flight.id)
        #expect(landed.status == .landed)
        #expect(landed.actualOn == at)
        #expect(landed.actualOff == nil)
        #expect(landed.destinationIcao == "KEWR")
        let track = try #require(await svc.track(flight.id))
        #expect(track.onSource == .entered)
        #expect(track.state == .done)
        // Again, to correct it.
        let again = try await svc.perform(.landed(at.addingTimeInterval(-60), airport: nil), on: flight.id)
        #expect(again.actualOn == at.addingTimeInterval(-60))
        #expect(again.destinationIcao == "KEWR")
    }

    @Test func landingBeforeTakeOffIsRefused() async throws {
        let svc = service()
        let flight = try await svc.add(draft())
        let off = Date.now.addingTimeInterval(-600)
        _ = try await svc.perform(.tookOff(off), on: flight.id)
        await #expect(throws: APIError.providerUnavailable) {
            _ = try await svc.perform(.landed(off.addingTimeInterval(-60), airport: nil), on: flight.id)
        }
    }

    @Test func aTimeInTheFutureIsRefused() async throws {
        let svc = service()
        let flight = try await svc.add(draft())
        await #expect(throws: APIError.providerUnavailable) {
            _ = try await svc.perform(.tookOff(.now.addingTimeInterval(3600)), on: flight.id)
        }
    }

    @Test func canceledOnlyBeforeTakeOff() async throws {
        let svc = service()
        let a = try await svc.add(draft("N111AA"))
        let canceled = try await svc.perform(.canceled, on: a.id)
        #expect(canceled.status == .canceled)
        #expect(try await svc.track(a.id)?.state == .done)

        let b = try await svc.add(draft("N222AA"))
        _ = try await svc.perform(.tookOff(.now), on: b.id)
        await #expect(throws: APIError.privateFlightTooLate) { _ = try await svc.perform(.canceled, on: b.id) }
    }

    @Test func nothingOnACanceledFlightButAnEdit() async throws {
        let svc = service()
        let flight = try await svc.add(draft())
        _ = try await svc.perform(.canceled, on: flight.id)
        await #expect(throws: APIError.privateFlightTooLate) { _ = try await svc.perform(.tookOff(.now), on: flight.id) }
        await #expect(throws: APIError.privateFlightTooLate) { _ = try await svc.perform(.landed(.now, airport: nil), on: flight.id) }
    }

    @Test func anAirlineFlightIsNotFoundForTheActions() async throws {
        let svc = FakeFlightService()
        let airline = try #require(await svc.followed().first)
        await #expect(throws: APIError.notFound) { _ = try await svc.perform(.canceled, on: airline.id) }
        await #expect(throws: APIError.notFound) { _ = try await svc.edit(airline.id, draft()) }
        #expect(try await svc.track(airline.id) == nil)
    }

    @Test func aFreshFlightHasAWaitingTrack() async throws {
        let svc = service()
        let flight = try await svc.add(draft())
        let track = try #require(await svc.track(flight.id))
        #expect(track.state == .waiting)
        #expect(track.offSource == nil && track.onSource == nil)
    }

    @Test func theNextErrorFailsTheCall() async throws {
        let svc = service()
        await svc.setNextError(.offline)
        await #expect(throws: APIError.offline) { _ = try await svc.add(draft()) }
        _ = try await svc.add(draft())
    }
}
