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
    }

    /// The sheet over the page. The page holds it, not the section: the section sits in a lazy stack, which drops
    /// it, and any sheet it presents, when the keyboard of an airport list lays the page out again.
    enum Sheet: Identifiable, Hashable, Sendable {
        case say(Action), edit
        var id: Self { self }
    }

    /// The button's words, and its sheet's title: what was already said is corrected.
    static func title(_ action: Action, _ f: Flight) -> String {
        switch action {
        case .tookOff: f.actualOff == nil ? "I took off" : "Correct take-off"
        case .landed: f.actualOn == nil ? "I landed" : "Correct landing"
        case .canceled: "Flight canceled"
        }
    }

    /// The time a sheet opens on: what is known already, else now.
    static func start(_ action: Action, _ f: Flight, now: Date) -> Date {
        (action == .landed ? f.actualOn : f.actualOff) ?? now
    }

    /// Why a change did not go through.
    static func refusal(_ error: APIError) -> String {
        error == .notFound ? "This flight is no longer in My Flights." : error.saveMessage
    }

    /// The server takes no time earlier than this before the planned departure (`act_on_private_flight`).
    static let earliest: TimeInterval = 12 * 3600

    /// True until the flight leaves or is over: what the server lets the traveller edit or cancel.
    static func canEdit(_ f: Flight) -> Bool {
        f.isPrivate && f.actualOff == nil && [.scheduled, .departed, .unknown].contains(f.status)
    }

    /// What is left to say, the most likely first. In the air, the landing or another take-off time; once landed,
    /// another landing; nothing once the flight is canceled or in the Passport.
    static func actions(_ f: Flight, now: Date) -> [Action] {
        guard f.isPrivate else { return [] }
        let all: [Action] = canEdit(f) ? [.tookOff, .landed, .canceled]
            : f.status == .enRoute ? [.landed, .tookOff] : f.status == .landed ? [.landed] : []
        return all.filter { $0 == .canceled || times($0, f, now: now) != nil }
    }

    /// The one filled button: the likeliest thing not said yet. None while only canceling or correcting is possible.
    static func main(_ f: Flight, now: Date) -> Action? {
        actions(f, now: now).first {
            switch $0 {
            case .tookOff: f.actualOff == nil
            case .landed: f.actualOn == nil
            case .canceled: false
            }
        }
    }

    /// The times the server takes: not in the future, not more than 12 hours before the planned departure, and a
    /// landing not before its take-off. nil when there is none yet. The page's `now` ticks once a minute, so it can
    /// be older than a take-off just said: the landing's own `now` never is.
    static func times(_ action: Action, _ f: Flight, now: Date) -> ClosedRange<Date>? {
        var from = (f.scheduledOut ?? now).addingTimeInterval(-earliest), to = now
        switch action {
        case .canceled: return nil
        case .tookOff: break
        case .landed: if let off = f.actualOff { from = max(from, off); to = max(to, off) }
        }
        return from <= to ? from...to : nil
    }

    // MARK: Words

    /// The arrival comes from the distance or the ground speed: nobody typed it and nobody saw it. The same rule as
    /// the widgets' and the Live Activity's, so an estimate within a minute of the plan reads as the plan.
    /// A Passport flight has only its air time: still estimated once landed, where a card shows no time at all.
    static func isArrivalEstimated(_ f: Flight) -> Bool {
        f.isPrivate && f.actualIn == nil && f.actualOn == nil
            && FlightActivityDisplay.isEstimatedArrival(f.estimatedIn, planned: f.scheduledIn)
    }

    /// A runway time where the track is not at hand, as on a row: it may come from a receiver, so it is not exact.
    static func isAround(_ f: Flight, arriving: Bool) -> Bool {
        f.isPrivate && (arriving ? f.actualIn == nil && f.actualOn != nil : f.actualOut == nil && f.actualOff != nil)
    }

    /// The word under a time: "Around" from a receiver, "Actual" from the traveller, only what happened while the
    /// source is unknown, "Estimated" for an arrival worked out, else "Scheduled".
    static func timeWord(_ f: Flight, arriving: Bool, track: PrivateTrack?) -> String {
        let happened = arriving ? f.actualIn ?? f.actualOn : f.actualOut ?? f.actualOff
        if happened != nil {
            switch arriving ? track?.onSource : track?.offSource {
            case .seen: return "Around"
            case .entered: return "Actual"
            case nil: return arriving ? "Landed" : "Took off"
            }
        }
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

/// The time picked in the time sheet: the clock on the airport's wall, held as if it were GMT, as in
/// `PrivateFlightSheetModel`. 16:10 stays 16:10 when the airport changes; a time not touched stays the same instant.
struct PrivateFlightClock {
    let start: Date
    private(set) var picked: Date?

    init(start: Date) { self.start = start }

    /// `date` as the clock in `zone` shows it, held in GMT.
    static func clock(_ date: Date, in zone: TimeZone) -> Date { PrivateFlightSheetModel.clock(date, in: zone) }

    mutating func pick(_ clock: Date) { picked = clock }

    /// The instant meant at `zone`, inside the times the server takes. The picker keeps whole minutes: a take-off at
    /// 14:05:30 and a landing at 14:05 are still in order.
    func instant(in zone: TimeZone, _ range: ClosedRange<Date>) -> Date {
        let meant = picked.map { PrivateFlightSheetModel.move($0, from: .gmt, to: zone) } ?? start
        return min(max(meant, range.lowerBound), range.upperBound)
    }

    /// The clock to show: that of the instant a save sends.
    func shown(in zone: TimeZone, _ range: ClosedRange<Date>) -> Date { Self.clock(instant(in: zone, range), in: zone) }
}

// MARK: - Section

/// Under a private flight's hero: what the traveller can say when tracking sees nothing, and Edit until take-off.
struct PrivateFlightSection: View {
    var store: FlightDetailStore
    var flight: Flight
    var now: Date
    @Binding var sheet: PrivateFlightPage.Sheet?
    @State private var confirmingCancel = false
    @State private var isSending = false
    @State private var failure: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let actions = PrivateFlightPage.actions(flight, now: now)
        let canEdit = PrivateFlightPage.canEdit(flight)
        let main = PrivateFlightPage.main(flight, now: now)
        let others = actions.filter { $0 != main && $0 != .canceled }
        VStack(spacing: Theme.Space.xs) {
            if let main { button(main, .filled) }
            if canEdit || !others.isEmpty {
                row {
                    ForEach(others) { button($0, .tinted) }
                    if canEdit {
                        Button { sheet = .edit } label: { label("Edit") }
                            .loadingButton(isLoading: false)
                    }
                }
            }
            if actions.contains(.canceled) {
                Button { confirmingCancel = true } label: { label(PrivateFlightPage.title(.canceled, flight)) }
                    .loadingButton(isLoading: isSending)
                    .accessibilityIdentifier("private.canceled")
            }
        }
        .confirmDestructive(isPresented: $confirmingCancel, title: "Mark this flight as canceled?",
                            message: "This can't be undone.",
                            actionTitle: PrivateFlightPage.title(.canceled, flight)) { cancel() }
        .failureAlert($failure) { cancel() }
    }

    private func button(_ action: PrivateFlightPage.Action, _ variant: LoadingButtonStyle.Variant) -> some View {
        Button { sheet = .say(action) } label: { label(PrivateFlightPage.title(action, flight)) }
            .loadingButton(isLoading: false, variant: variant)
            .accessibilityIdentifier("private.\(action.rawValue)")
    }

    /// On two lines rather than cut when the words are large ("Corriger l'atterrissage").
    private func label(_ text: String) -> some View {
        let large = typeSize.isAccessibilitySize
        return Text(ui: text).lineLimit(large ? 2 : 1).multilineTextAlignment(.center)
            .padding(.vertical, large ? Theme.Space.xs : 0)
            .frame(maxWidth: .infinity)
    }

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
            failure = error.map(PrivateFlightPage.refusal)
        }
    }
}

extension View {
    /// The sheets `PrivateFlightSection` opens, for the root of the page.
    func privateFlightPageSheet(_ sheet: Binding<PrivateFlightPage.Sheet?>, store: FlightDetailStore) -> some View {
        // Closed on a refusal, the flight may have moved on meanwhile.
        self.sheet(item: sheet, onDismiss: { Task { await store.refreshPosition() } }) { open in
            if let flight = store.flight {
                switch open {
                case .say(let action): PrivateFlightTimeSheet(store: store, flight: flight, action: action, now: .now)
                case .edit:
                    PrivateFlightSheet(service: store.privateFlights, flight: flight) { saved in
                        sheet.wrappedValue = nil
                        Task { await store.adopt(saved) }
                    }
                }
            }
        }
    }
}

/// "I took off" or "I landed", or the correction of either: the time, now or what was said unless changed, on the
/// airport's own clock; for a landing, the airport.
struct PrivateFlightTimeSheet: View {
    var store: FlightDetailStore
    var flight: Flight
    var action: PrivateFlightPage.Action
    var now: Date
    /// As it was when the sheet opened: the flight changes under it when the save goes through.
    @State private var title: String
    @State private var time: PrivateFlightClock
    @State private var airport: String
    @State private var picking = false
    @State private var isSaving = false
    @State private var error: APIError?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @Environment(\.requestSignIn) private var requestSignIn
    @Environment(\.dynamicTypeSize) private var typeSize

    init(store: FlightDetailStore, flight: Flight, action: PrivateFlightPage.Action, now: Date) {
        self.store = store; self.flight = flight; self.action = action; self.now = now
        _title = State(initialValue: PrivateFlightPage.title(action, flight))
        _time = State(initialValue: PrivateFlightClock(start: PrivateFlightPage.start(action, flight, now: now)))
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
            Text(ui: title).scaledFont(15, weight: .semibold).accessibilityAddTraits(.isHeader)
            form
            HStack {
                Spacer()
                CancelButton().keyboardShortcut(.cancelAction)
                Button("Save", action: save).loadingButton(isLoading: isSaving, variant: .filled)
                    .disabled(place == nil)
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
                        .disabled(place == nil)
                }
                .scaledPadding(.horizontal, 16).scaledPadding(.vertical, 8)
            }
            .background(Theme.background)
            .navigationTitle(Text(ui: title))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { CancelButton() } }
        }
        // Large words need the whole height: at half of it, Save would be cut.
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationBackground(Theme.background)
        .presentationCornerRadius(Theme.sheetRadius)
        #endif
    }

    private var range: ClosedRange<Date> { PrivateFlightPage.times(action, flight, now: now) ?? now...now }

    private var form: some View {
        let label = landing ? "Arrival, local time" : "Departure, local time"
        return VStack(alignment: .leading, spacing: Theme.Space.md) {
            // No airport, no clock to read the time on: nothing is picked nor saved until there is one.
            if let zone = place?.timeZone {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ui: label).scaledFont(13, weight: .semibold).foregroundStyle(Theme.secondary).accessibilityHidden(true)
                    picker(label, zone)
                }
            }
            if landing {
                PickerPill(text: [place?.iata ?? airport, place?.city].compactMap { $0 }.joined(separator: "  "),
                           placeholder: "Arrival airport") { picking = true }
                    .accessibilityLabel("Arrival airport")
                    .accessibilityValue(Text(verbatim: place?.name ?? airport))
            }
            if let error {
                // Save, under it, tries again.
                ErrorBanner(error: error, hasContent: false, message: PrivateFlightPage.refusal(error),
                            signIn: requestSignIn.map { open in { open() } })
            }
        }
        .disabled(isSaving)
    }

    /// The clock is held in GMT, so the picker shows GMT.
    private func picker(_ label: String, _ zone: TimeZone) -> some View {
        var gmt = calendar
        gmt.timeZone = .gmt
        let from = PrivateFlightClock.clock(range.lowerBound, in: zone), to = PrivateFlightClock.clock(range.upperBound, in: zone)
        // An hour that comes twice, when summer time ends, can put the later clock first.
        return DatePicker(selection: Binding(get: { time.shown(in: zone, range) }, set: { time.pick($0) }),
                          in: min(from, to)...max(from, to), displayedComponents: [.date, .hourAndMinute]) { Text(ui: label) }
            .labelsHidden()
            .datePickerStyle(.compact)
            .environment(\.timeZone, .gmt)
            .environment(\.calendar, gmt)
            .accessibilityLabel(Text(ui: label))
    }

    private func save() {
        guard !isSaving, let zone = place?.timeZone else { return }
        let at = time.instant(in: zone, range)
        error = nil
        isSaving = true
        Task {
            let failure = await store.perform(landing ? .landed(at, airport: airport == flight.destinationIcao ? nil : airport)
                                                  : .tookOff(at))
            isSaving = false
            if let failure {
                error = failure
                AccessibilityNotification.Announcement(UIText.localized(PrivateFlightPage.refusal(failure))).post()
            } else {
                dismiss()
            }
        }
    }
}
