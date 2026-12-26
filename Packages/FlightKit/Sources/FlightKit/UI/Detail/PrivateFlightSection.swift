import SwiftUI

// MARK: - Rules and words

/// What a private flight's page shows, says and offers. No SwiftUI state here, so the tests read it as is.
enum PrivateFlightPage {
    /// The parts of the flight page that depend on who flies the plane.
    enum Section: CaseIterable, Sendable {
        case connections, cancellationKit, security, brief, forecast, inbound, airline, updatesSource, share, gates
        case boardingPass, boardingGroup
        case aircraft, timetable, notes, sun, window, landmarks, destination
    }

    /// True for a part that has no real value without an airline, a gate or a published schedule.
    static func hides(_ section: Section) -> Bool {
        switch section {
        case .connections, .cancellationKit, .security, .brief, .forecast, .inbound, .airline, .updatesSource, .share,
             .gates, .boardingPass, .boardingGroup: true
        case .aircraft, .timetable, .notes, .sun, .window, .landmarks, .destination: false
        }
    }

    // MARK: What the traveller can say

    enum Action: String, Identifiable, Sendable {
        case tookOff, landed, canceled
        var id: String { rawValue }

        var title: String {
            switch self {
            case .tookOff: "I took off"
            case .landed: "I landed"
            case .canceled: "Flight canceled"
            }
        }
    }

    /// The server takes no time earlier than this before the planned departure (`act_on_private_flight`).
    static let earliest: TimeInterval = 12 * 3600

    /// True until the flight leaves or is over: what the server lets the traveller edit or cancel.
    static func canEdit(_ f: Flight) -> Bool {
        f.isPrivate && f.actualOff == nil && [.scheduled, .departed, .unknown].contains(f.status)
    }

    /// What is left to say, the most likely first. After take-off only the landing, which can be said again to
    /// correct it; nothing once the flight is canceled or in the Passport.
    static func actions(_ f: Flight, now: Date) -> [Action] {
        guard f.isPrivate else { return [] }
        let all: [Action] = canEdit(f) ? [.tookOff, .landed, .canceled]
            : f.status == .enRoute || f.status == .landed ? [.landed] : []
        return all.filter { $0 == .canceled || times($0, f, now: now) != nil }
    }

    /// The times the server takes: not in the future, not more than 12 hours before the planned departure, and a
    /// landing not before its take-off. nil when there is none yet.
    static func times(_ action: Action, _ f: Flight, now: Date) -> ClosedRange<Date>? {
        var from = (f.scheduledOut ?? now).addingTimeInterval(-earliest)
        switch action {
        case .canceled: return nil
        case .tookOff: break
        case .landed: if let off = f.actualOff { from = max(from, off) }
        }
        return from <= now ? from...now : nil
    }

    // MARK: Words

    /// The arrival comes from the distance or the ground speed: nobody typed it and nobody saw it.
    static func isArrivalEstimated(_ f: Flight) -> Bool {
        f.isPrivate && f.actualIn == nil && f.actualOn == nil && f.estimatedIn != nil
    }

    /// The word under a time: "Around" from a receiver, "Actual" once it happened, "Estimated" for an arrival
    /// worked out, else "Scheduled".
    static func timeWord(_ f: Flight, arriving: Bool, track: PrivateTrack?) -> String {
        let happened = arriving ? f.actualIn ?? f.actualOn : f.actualOut ?? f.actualOff
        if happened != nil { return (arriving ? track?.onSource : track?.offSource) == .seen ? "Around" : "Actual" }
        return arriving && isArrivalEstimated(f) ? "Estimated" : "Scheduled"
    }

    /// The hero card: the time left or how it ended, then the status line. No gate, no delay colour, no airline.
    static func hero(_ f: Flight, track: PrivateTrack?, origin: Airport?, destination: Airport?, unit: DistanceUnit,
                     clock: TimeStyle, now: Date) -> HeroFacts {
        let line = PrivateFlightStatus.line(f, track: track, now: now, origin: origin?.timeZone ?? .gmt,
                                            destination: destination?.timeZone ?? .gmt, clock: clock)
        let over = f.status == .landed || f.status == .arrived
        // A plan or an estimate that went by says nothing: no "Departing now" for hours.
        let next = f.status == .enRoute || f.status == .departed ? DetailFacts.bestIn(f) : DetailFacts.bestOut(f)
        let ahead = next.map { $0.timeIntervalSince(now) >= 60 } ?? false
        let headline: String = switch f.status {
        case .landed, .arrived: line ?? Format.words("Landed")
        case .departed, .enRoute: ahead ? DetailFacts.countdown(f, destination: destination, now: now) : Format.words("In the air")
        case .scheduled, .unknown: ahead ? DetailFacts.countdown(f, destination: destination, now: now) : Format.words("Scheduled")
        case .canceled, .diverted: DetailFacts.countdown(f, destination: destination, now: now)
        }
        var trip: [String] = []
        if over {
            if let minutes = DetailFacts.tripMinutes(f) { trip.append(DetailFacts.span(minutes: minutes)) }
            if let km = DetailFacts.distanceKm(origin: origin, destination: destination) { trip.append(TravelFacts.distance(km, unit)) }
        }
        let progress: Double? = switch f.status {
        case .canceled, .diverted: nil
        case .landed, .arrived: 1
        case .departed, .enRoute: f.progress(at: now)
        case .scheduled, .unknown: 0
        }
        return HeroFacts(headline: headline, subline: trip.isEmpty ? nil : trip.joined(separator: " · "),
                         note: over ? nil : line, level: f.status == .canceled ? .canceled : .onTime, progress: progress,
                         showsGrid: false,
                         // Plain rather than green: nothing says it is on time.
                         isSlightlyLate: f.status != .canceled)
    }
}

// MARK: - Section

/// Under a private flight's hero: what the traveller can say when tracking sees nothing, and Edit until take-off.
struct PrivateFlightSection: View {
    var store: FlightDetailStore
    var flight: Flight
    var now: Date
    @State private var saying: PrivateFlightPage.Action?
    @State private var confirmingCancel = false
    @State private var editing = false
    @State private var isSending = false
    @State private var failure: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let actions = PrivateFlightPage.actions(flight, now: now)
        let canEdit = PrivateFlightPage.canEdit(flight)
        VStack(spacing: Theme.Space.xs) {
            ForEach(actions.filter { $0 == main(actions) }) { button($0, .filled) }
            row { ForEach(actions.filter { $0 != main(actions) && $0 != .canceled }) { button($0, .tinted) }
                if canEdit {
                    Button { editing = true } label: { label("Edit") }
                        .loadingButton(isLoading: false)
                }
            }
            if actions.contains(.canceled) {
                Button { confirmingCancel = true } label: { label(PrivateFlightPage.Action.canceled.title) }
                    .loadingButton(isLoading: isSending)
                    .accessibilityIdentifier("private.canceled")
            }
        }
        .sheet(item: $saying) { action in
            PrivateFlightTimeSheet(store: store, flight: flight, action: action, now: now)
        }
        .sheet(isPresented: $editing) {
            PrivateFlightSheet(service: store.privateFlights, flight: flight) { saved in
                editing = false
                Task { await store.adopt(saved) }
            }
        }
        .confirmDestructive(isPresented: $confirmingCancel, title: "Mark this flight as canceled?",
                            message: "This can't be undone.",
                            actionTitle: PrivateFlightPage.Action.canceled.title) { cancel() }
        .failureAlert($failure) { cancel() }
    }

    /// The likeliest thing to say next: one filled button at most, none while only canceling is possible, nor for a
    /// landing already said.
    private func main(_ actions: [PrivateFlightPage.Action]) -> PrivateFlightPage.Action? {
        flight.status == .landed ? nil : actions.first { $0 != .canceled }
    }

    private func button(_ action: PrivateFlightPage.Action, _ variant: LoadingButtonStyle.Variant) -> some View {
        Button { saying = action } label: { label(action.title) }
            .loadingButton(isLoading: false, variant: variant)
            .accessibilityIdentifier("private.\(action.rawValue)")
    }

    private func label(_ text: String) -> some View { Text(ui: text).frame(maxWidth: .infinity) }

    /// Side by side, or one under the other when the words are large.
    private func row<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(spacing: Theme.Space.xs))
        return layout { content() }
    }

    private func cancel() {
        guard !isSending else { return }
        isSending = true
        Task {
            let error = await store.perform(.canceled)
            isSending = false
            failure = error?.saveMessage
        }
    }
}

/// "I took off" or "I landed": the time, now unless changed, on the airport's own clock; for a landing, the airport.
struct PrivateFlightTimeSheet: View {
    var store: FlightDetailStore
    var flight: Flight
    var action: PrivateFlightPage.Action
    var now: Date
    @State private var time: Date
    @State private var airport: String
    @State private var picking = false
    @State private var isSaving = false
    @State private var error: APIError?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @Environment(\.requestSignIn) private var requestSignIn

    init(store: FlightDetailStore, flight: Flight, action: PrivateFlightPage.Action, now: Date) {
        self.store = store; self.flight = flight; self.action = action; self.now = now
        // Said again, a landing starts from what was said.
        _time = State(initialValue: (action == .landed ? flight.actualOn : nil) ?? now)
        _airport = State(initialValue: flight.destinationIcao)
    }

    private var landing: Bool { action == .landed }

    private var place: Airport? {
        landing ? PastFlightDirectory.shared.airport(airport) : store.origin ?? PastFlightDirectory.shared.airport(flight.originIcao)
    }

    var body: some View {
        page
            .sheet(isPresented: $picking) {
                AirportPickerSheet(title: "Arrival airport", allowsUnlisted: false) { airport = $0 }
            }
            .interactiveDismissDisabled(isSaving)
    }

    @ViewBuilder private var page: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            Text(ui: action.title).scaledFont(15, weight: .semibold).accessibilityAddTraits(.isHeader)
            form
            HStack {
                Spacer()
                CancelButton().keyboardShortcut(.cancelAction)
                Button("Save", action: save).loadingButton(isLoading: isSaving, variant: .filled)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .scaledPadding(.all, 20)
        .frame(width: 360)
        .background(Theme.background)
        #else
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.md) {
                    form
                    Button(action: save) { Text("Save").frame(maxWidth: .infinity) }
                        .loadingButton(isLoading: isSaving, variant: .filled)
                }
                .scaledPadding(.horizontal, 16).scaledPadding(.vertical, 8)
            }
            .background(Theme.background)
            .navigationTitle(Text(ui: action.title))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { CancelButton() } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.background)
        .presentationCornerRadius(Theme.sheetRadius)
        #endif
    }

    private var form: some View {
        let zone = place?.timeZone ?? .gmt
        var local = calendar
        local.timeZone = zone
        let label = landing ? "Arrival, local time" : "Departure, local time"
        return VStack(alignment: .leading, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: 6) {
                Text(ui: label).scaledFont(13, weight: .semibold).foregroundStyle(Theme.secondary).accessibilityHidden(true)
                DatePicker(selection: $time, in: PrivateFlightPage.times(action, flight, now: now) ?? now...now,
                           displayedComponents: [.date, .hourAndMinute]) { Text(ui: label) }
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.timeZone, zone)
                    .environment(\.calendar, local)
                    .accessibilityLabel(Text(ui: label))
            }
            if landing {
                PickerPill(text: [place?.iata ?? airport, place?.city].compactMap { $0 }.joined(separator: "  "),
                           placeholder: "Arrival airport") { picking = true }
                    .accessibilityLabel("Arrival airport")
                    .accessibilityValue(Text(verbatim: place?.name ?? airport))
            }
            if let error {
                // Save, under it, tries again.
                ErrorBanner(error: error, hasContent: false, message: error.saveMessage,
                            signIn: requestSignIn.map { open in { open() } })
            }
        }
        .disabled(isSaving)
    }

    private func save() {
        guard !isSaving else { return }
        // The picker keeps whole minutes: a take-off at 14:05:30 and a landing at 14:05 are still in order.
        let range = PrivateFlightPage.times(action, flight, now: .now)
        let at = range.map { min(max(time, $0.lowerBound), $0.upperBound) } ?? time
        error = nil
        isSaving = true
        Task {
            let failure = await store.perform(landing ? .landed(at, airport: airport == flight.destinationIcao ? nil : airport)
                                                  : .tookOff(at))
            isSaving = false
            if let failure {
                error = failure
                AccessibilityNotification.Announcement(UIText.localized(failure.saveMessage)).post()
            } else {
                dismiss()
            }
        }
    }
}
