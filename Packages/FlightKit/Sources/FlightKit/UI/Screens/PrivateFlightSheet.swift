import SwiftUI

/// What the Private Flight sheet holds while open: the aircraft, the route and the times. Everything the server
/// would refuse is checked here first, with an error per field; a refusal keeps what was typed and says why.
@MainActor @Observable
final class PrivateFlightSheetModel {
    /// The fields that can be in error, in the order they show.
    enum Problem: Hashable, CaseIterable {
        case registration, origin, destination, sameAirports, departure, arrival, longFlight

        /// The line shown under the field.
        var message: String {
            switch self {
            case .registration: "Enter the registration, like F-HTYM"
            case .origin: "Choose the departure airport"
            case .destination: "Choose the arrival airport"
            case .sameAirports: "Choose two different airports"
            case .departure: "Departure must be within 30 days"
            case .arrival: "Arrival must be after departure"
            case .longFlight: "Arrival must be within 24 hours of departure"
            }
        }
    }

    struct Invalid: Error, Equatable { var problems: [Problem] }

    /// Everything the user can change, compared against `initial`.
    struct Snapshot: Equatable {
        var registration: String, origin: String, destination: String
        var departure: Date, arrival: Date?, aircraftType: String
    }

    /// The server's limits (`private-flight/handler.ts`).
    static let past: TimeInterval = 12 * 3600
    static let ahead: TimeInterval = 30 * 86_400
    static let longest: TimeInterval = 24 * 3600

    /// The flight being edited; nil when adding one.
    let original: Flight?
    var registration: String { didSet { clear(.registration) } }
    /// ICAO codes from the bundled list, "" until picked.
    var origin: String { didSet { clear(.origin, .sameAirports, .departure, .arrival, .longFlight); followArrival() } }
    var destination: String { didSet { clear(.destination, .sameAirports, .arrival, .longFlight); followArrival() } }
    /// The clock as picked, held as if it were GMT: 14:05 stays 14:05 when the airport changes, and `draft()`
    /// reads it in the airport's zone. The pickers show it in GMT.
    var departure: Date { didSet { clear(.departure, .arrival, .longFlight); followArrival() } }
    /// The same for the arrival, on the destination's clock; nil leaves the estimate to the server.
    var arrival: Date? { didSet { clear(.arrival, .longFlight) } }
    /// An ICAO type, "" for none.
    var aircraftType: String
    private(set) var errors: [Problem: String] = [:]
    /// Why the last save did not go through.
    private(set) var saveError: APIError?
    private(set) var isSaving = false
    /// Counts the saves that did not go through; a tap while one is on its way is not one.
    private(set) var refusals = 0
    /// The arrival `addArrival()` suggested: it follows the route and the departure until the traveller sets another.
    private var suggestedArrival: Date?
    private let airport: (String) -> Airport?
    private let now: Date
    private var initial: Snapshot!

    /// - Parameters:
    ///   - flight: the private flight to edit; nil to add one.
    ///   - registration: what the search field held, when adding.
    ///   - airport: the bundled airports, by ICAO or IATA.
    ///   - calendar: the phone's, for the hour a new flight starts on.
    init(flight: Flight? = nil, registration: String = "", airport: @escaping (String) -> Airport?, now: Date,
         calendar: Calendar = .current) {
        original = flight
        self.airport = airport
        self.now = now
        self.registration = flight.map { $0.registration ?? $0.ident }
            ?? registration.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        origin = flight?.originIcao ?? ""
        destination = flight?.destinationIcao ?? ""
        if let out = flight?.scheduledOut {
            departure = Self.clock(out, in: airport(flight?.originIcao ?? "")?.timeZone ?? .gmt)
        } else {
            let hour = calendar.dateInterval(of: .hour, for: now)?.end ?? now
            departure = Self.clock(hour, in: calendar.timeZone)
        }
        // An arrival only the server worked out (`estimatedIn`) is not one the traveller typed.
        arrival = flight?.scheduledIn.map { Self.clock($0, in: airport(flight?.destinationIcao ?? "")?.timeZone ?? .gmt) }
        aircraftType = flight?.aircraftType ?? ""
        initial = snapshot
    }

    var isEditing: Bool { original != nil }

    var snapshot: Snapshot {
        Snapshot(registration: registration, origin: origin, destination: destination, departure: departure,
                 arrival: arrival, aircraftType: aircraftType)
    }

    /// True once a field differs from what the sheet opened with: Cancel and a swipe down ask first.
    var isDirty: Bool { snapshot != initial }

    private func clear(_ problems: Problem...) {
        for p in problems where errors[p] != nil { errors[p] = nil }
    }

    // MARK: Clocks

    /// `date` as the clock in `zone` shows it, held in GMT.
    nonisolated static func clock(_ date: Date, in zone: TimeZone) -> Date { move(date, from: zone, to: .gmt) }

    /// The instant whose clock in `to` shows what `date` shows in `from`, to the minute.
    nonisolated static func move(_ date: Date, from: TimeZone, to: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = from
        let parts = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        cal.timeZone = to
        return cal.date(from: parts) ?? date
    }

    /// The instant a picked clock means at `airport`. An untouched time of the flight being edited keeps its
    /// own: a clock hour that comes twice, when summer time ends, would otherwise move by an hour.
    private func instant(_ picked: Date, at airport: Airport, was clock: Date?, _ code: String?, _ date: Date?) -> Date {
        if let date, clock == picked, code == airport.id { return date }
        return Self.move(picked, from: .gmt, to: airport.timeZone)
    }

    /// Starts the optional arrival two hours after the departure, on the destination's clock.
    func addArrival() {
        let later: TimeInterval = 2 * 3600
        var suggested = departure.addingTimeInterval(later)
        if let from = airport(origin), let to = airport(destination) {
            suggested = Self.clock(Self.move(departure, from: .gmt, to: from.timeZone).addingTimeInterval(later), in: to.timeZone)
        }
        suggestedArrival = suggested
        arrival = suggested
    }

    private func followArrival() {
        if let arrival, arrival == suggestedArrival { addArrival() }
    }

    // MARK: Saving

    /// The registration as sent: capitals, no spaces, 2 to 10 letters, digits or hyphens, none at the ends.
    static func registration(_ s: String) -> String? {
        let t = s.filter { !$0.isWhitespace }.uppercased()
        return t.wholeMatch(of: /[A-Z0-9][A-Z0-9-]{0,8}[A-Z0-9]/) != nil ? t : nil
    }

    /// The flight the fields describe, or what does not read, in field order.
    func draft() -> Result<PrivateFlightDraft, Invalid> {
        var problems: Set<Problem> = []
        let tail = Self.registration(registration)
        if tail == nil { problems.insert(.registration) }
        let from = airport(origin), to = airport(destination)
        if from == nil { problems.insert(.origin) }
        if to == nil { problems.insert(.destination) }
        if let from, let to, from.id == to.id { problems.insert(.sameAirports) }
        // A clock means nothing without its airport's zone: its error waits for the airport.
        var out: Date?, landing: Date?
        if let from {
            let at = instant(departure, at: from, was: initial.departure, original?.originIcao, original?.scheduledOut)
            out = at
            if !(-Self.past...Self.ahead).contains(at.timeIntervalSince(now)) { problems.insert(.departure) }
        }
        if let arrival, let to, let out {
            let at = instant(arrival, at: to, was: initial.arrival, original?.destinationIcao, original?.scheduledIn)
            landing = at
            if at <= out { problems.insert(.arrival) } else if at.timeIntervalSince(out) > Self.longest { problems.insert(.longFlight) }
        }
        guard problems.isEmpty, let tail, let from, let to, let out else {
            return .failure(Invalid(problems: Problem.allCases.filter(problems.contains)))
        }
        return .success(PrivateFlightDraft(registration: tail, origin: from.id, destination: to.id, departure: out,
                                           arrival: landing, aircraftType: aircraftType.isEmpty ? nil : aircraftType))
    }

    /// Adds or edits the flight: the flight as stored, or nil with the errors set and every field kept.
    func save(with service: any PrivateFlightService) async -> Flight? {
        guard !isSaving else { return nil }
        saveError = nil
        let draft: PrivateFlightDraft
        switch self.draft() {
        case .failure(let invalid):
            errors = Dictionary(uniqueKeysWithValues: invalid.problems.map { ($0, $0.message) })
            refusals += 1
            return nil
        case .success(let d): draft = d
        }
        errors = [:]
        isSaving = true
        defer { isSaving = false }
        do throws(APIError) {
            if let original { return try await service.edit(original.id, draft) }
            return try await service.add(draft)
        } catch .outOfWindow {
            // The phone's clock and the server's differ: the departure is what to change.
            errors[.departure] = Problem.departure.message
        } catch {
            saveError = error
        }
        refusals += 1
        return nil
    }

    /// The words for `saveError`; nil without one, and for the plan's limit, whose words `ErrorBanner` has.
    var saveMessage: String? {
        switch saveError {
        case nil, .planLimit: nil
        case .offline where !isEditing: "You are offline. Your flight is not added yet."
        case .notFound: "This flight is no longer in My Flights."
        case .some(let e): e.saveMessage
        }
    }

    // MARK: Aircraft

    /// The bundled business jets by name, or those whose name or ICAO code holds `text`.
    static func aircraft(matching text: String, in reference: ReferenceData) -> [AircraftType] {
        let q = SearchText.fold(text).trimmingCharacters(in: .whitespaces)
        return reference.types
            .filter { $0.family == .bizjet && (q.isEmpty || $0.id.lowercased() == q || SearchText.fold($0.name).contains(q)) }
            .sorted { $0.name < $1.name }
    }
}

public extension View {
    /// The Private Flight sheet over this view while `registration` is not nil: what the search field held, or
    /// "". `onSaved` gets the flight added; setting `registration` to nil closes the sheet.
    func privateFlightSheet(_ registration: Binding<String?>, service: any PrivateFlightService,
                            onSaved: @escaping (Flight) -> Void) -> some View {
        sheet(item: Binding(get: { registration.wrappedValue.map(PrivateFlightStart.init) },
                            set: { registration.wrappedValue = $0?.id })) { start in
            PrivateFlightSheet(service: service, registration: start.id, onSaved: onSaved)
        }
    }
}

/// `privateFlightSheet`'s item: the registration to start from.
private struct PrivateFlightStart: Identifiable { var id: String }

/// Add a private flight, or edit one: the registration, the route, the departure, then the optional arrival and
/// aircraft. The presenter closes it from `onSaved`.
struct PrivateFlightSheet: View {
    var service: any PrivateFlightService
    var onSaved: (Flight) -> Void
    @State private var model: PrivateFlightSheetModel
    @State private var picking: Picking?
    @FocusState private var focus: Field?
    @Environment(\.reference) private var reference
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.requestSignIn) private var requestSignIn

    enum Picking: String, Identifiable { case origin, destination, aircraft; var id: String { rawValue } }
    enum Field: Hashable { case registration }
    private enum Anchor: Hashable { case registration, route, departure, arrival, banner }

    init(service: any PrivateFlightService, flight: Flight? = nil, registration: String = "", now: Date = .now,
         onSaved: @escaping (Flight) -> Void) {
        self.init(service: service, model: PrivateFlightSheetModel(flight: flight, registration: registration,
                                                                   airport: PastFlightDirectory.shared.lookup, now: now),
                  onSaved: onSaved)
    }

    init(service: any PrivateFlightService, model: PrivateFlightSheetModel, onSaved: @escaping (Flight) -> Void) {
        self.service = service; self.onSaved = onSaved
        _model = State(initialValue: model)
    }

    var body: some View {
        page
            .guardsUnsavedChanges(isDirty: model.isDirty, isSaving: model.isSaving)
            .sheet(item: $picking) { picker($0) }
            // The free plan's limit offers Upgrade, over this sheet.
            .paywallHost()
            .onAppear { if model.registration.isEmpty { focus = .registration } }
    }

    @ViewBuilder private var page: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            Text("Private flight").scaledFont(15, weight: .semibold).accessibilityAddTraits(.isHeader)
                .scaledPadding(.horizontal, 20).scaledPadding(.top, 16)
            scroller { form.scaledPadding(.all, 20) }
            HStack {
                Spacer()
                CancelButton().keyboardShortcut(.cancelAction)
                Button(action: submit) { Text(ui: action) }
                    .loadingButton(isLoading: model.isSaving, variant: .filled)
                    .keyboardShortcut(.defaultAction)
            }
            .scaledPadding(.horizontal, 20)
            .scaledPadding(.bottom, 16)
        }
        .frame(width: 440, height: 560)
        .background(Theme.background)
        #else
        NavigationStack {
            scroller {
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    form
                    Button(action: submit) { Text(ui: action).frame(maxWidth: .infinity) }
                        .loadingButton(isLoading: model.isSaving, variant: .filled)
                }
                .scaledPadding(.horizontal, 16).scaledPadding(.top, 8).scaledPadding(.bottom, 24)
            }
            .background(Theme.background)
            .navigationTitle("Private flight")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { CancelButton() } }
        }
        .presentationDetents([.large])
        .presentationBackground(Theme.background)
        .presentationCornerRadius(Theme.sheetRadius)
        #endif
    }

    private var action: String { model.isEditing ? "Save" : "Add my flight" }

    private func submit() {
        focus = nil
        Task {
            if let flight = await model.save(with: service) { onSaved(flight) }
        }
    }

    /// The scroll view, which moves to what a refused save is about and reads it out for VoiceOver.
    private func scroller<C: View>(@ViewBuilder _ inner: () -> C) -> some View {
        let body = inner()
        return ScrollViewReader { proxy in
            ScrollView { body }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.refusals) {
                    let first = PrivateFlightSheetModel.Problem.allCases.first { model.errors[$0] != nil }
                    let target: Anchor = switch first {
                    case .registration: .registration
                    case .origin, .destination, .sameAirports: .route
                    case .departure: .departure
                    case .arrival, .longFlight: .arrival
                    case nil: .banner
                    }
                    withAnimation(.snappy) { proxy.scrollTo(target) }
                    // The registration field reads its own error out.
                    guard first != .registration else { return }
                    let message = first.flatMap { model.errors[$0] } ?? model.saveMessage
                        ?? model.saveError?.message(hasContent: false)
                    if let message { AccessibilityNotification.Announcement(UIText.localized(message)).post() }
                }
        }
    }

    @ViewBuilder private func picker(_ which: Picking) -> some View {
        switch which {
        case .origin: AirportPickerSheet(title: "From", allowsUnlisted: false) { model.origin = $0 }
        case .destination: AirportPickerSheet(title: "To", allowsUnlisted: false) { model.destination = $0 }
        case .aircraft: AircraftPickerSheet { model.aircraftType = $0 }
        }
    }

    // MARK: Fields

    private var form: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: Theme.Space.md) {
            FormField("Registration", text: $model.registration, prompt: "F-HTYM", error: model.errors[.registration],
                      keyboard: .ascii, capitalization: .characters, autocorrect: false, submitLabel: .done,
                      focus: $focus, field: .registration)
                .id(Anchor.registration)

            VStack(alignment: .leading, spacing: 0) {
                // Side by side, or one under the other when the words are large.
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
                    airport(model.origin, "From", .origin)
                    airport(model.destination, "To", .destination)
                }
                errorLine(.origin)
                errorLine(.destination)
                errorLine(.sameAirports)
            }
            .id(Anchor.route)

            VStack(alignment: .leading, spacing: 0) {
                time("Departure, local time", $model.departure)
                errorLine(.departure)
            }
            .id(Anchor.departure)

            VStack(alignment: .leading, spacing: 0) {
                if model.arrival != nil {
                    HStack(alignment: .bottom) {
                        // Not `Binding($model.arrival)`: it unwraps by force, and the picker reads it once more
                        // after the arrival is removed (nor may it write one back then).
                        time("Arrival, local time", Binding(get: { model.arrival ?? model.departure },
                                                            set: { if model.arrival != nil { model.arrival = $0 } }))
                        Spacer(minLength: 0)
                        Button { model.arrival = nil } label: {
                            Image(systemName: "xmark.circle.fill")
                                .scaledFont(17)
                                .foregroundStyle(Theme.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove arrival")
                    }
                } else {
                    PickerPill(text: nil, placeholder: "Arrival (optional)") { model.addArrival() }
                }
                errorLine(.arrival)
                errorLine(.longFlight)
            }
            .id(Anchor.arrival)

            PickerPill(text: aircraftName, placeholder: "Aircraft (optional)") { picking = .aircraft }
                .accessibilityLabel("Aircraft (optional)")
                .accessibilityValue(Text(verbatim: aircraftName ?? UIText.localized("Not set")))

            if let error = model.saveError {
                // A Retry would repeat the button under it: only the plan's limit, once lifted, sends again.
                ErrorBanner(error: error, hasContent: false, message: model.saveMessage,
                            retry: error == .planLimit ? { submit() } : nil,
                            signIn: requestSignIn.map { open in { open() } })
                    .id(Anchor.banner)
            }
            if !model.isEditing {
                Text("Only for a flight you are on. Only you can see it.")
                    .scaledFont(13)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(model.isSaving)
    }

    private var aircraftName: String? {
        model.aircraftType.isEmpty ? nil : reference.type(model.aircraftType)?.name ?? model.aircraftType
    }

    private func airport(_ code: String, _ placeholder: String, _ which: Picking) -> some View {
        let a = PastFlightDirectory.shared.airport(code)
        let text = code.isEmpty ? nil : [a?.iata ?? code, a?.city].compactMap { $0 }.joined(separator: "  ")
        return PickerPill(text: text, placeholder: placeholder) { picking = which }
            .accessibilityLabel(Text(ui: placeholder))
            .accessibilityValue(Text(verbatim: a?.name ?? (code.isEmpty ? UIText.localized("Not set") : code)))
    }

    /// A day and an hour on the airport's own clock: the model holds that clock in GMT, so the picker shows GMT.
    private func time(_ label: String, _ value: Binding<Date>) -> some View {
        var gmt = calendar
        gmt.timeZone = .gmt
        return VStack(alignment: .leading, spacing: 6) {
            Text(ui: label).scaledFont(13, weight: .semibold).foregroundStyle(Theme.secondary).accessibilityHidden(true)
            DatePicker(selection: value, displayedComponents: [.date, .hourAndMinute]) { Text(ui: label) }
                .labelsHidden()
                .datePickerStyle(.compact)
                .environment(\.timeZone, .gmt)
                .environment(\.calendar, gmt)
                .accessibilityLabel(Text(ui: label))
        }
    }

    @ViewBuilder private func errorLine(_ problem: PrivateFlightSheetModel.Problem) -> some View {
        if let error = model.errors[problem] {
            Label { Text(ui: error) } icon: { Image(systemName: "exclamationmark.circle.fill") }
                .scaledFont(13, weight: .medium)
                .foregroundStyle(Theme.veryLateText)
                .fixedSize(horizontal: false, vertical: true)
                .scaledPadding(.top, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Error: \(UIText.localized(error))")
        }
    }
}

/// Picks a business jet from the bundled list by name or code, or clears it.
private struct AircraftPickerSheet: View {
    var onPick: (String) -> Void
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.reference) private var reference

    var body: some View {
        PickerList(title: "Aircraft", prompt: "Name or code", text: $text, onCancel: { dismiss() }) {
            PickerRow(title: "Not set", subtitle: nil) { onPick(""); dismiss() }
            ForEach(PrivateFlightSheetModel.aircraft(matching: text, in: reference)) { t in
                PickerRow(title: t.name, subtitle: nil) { onPick(t.id); dismiss() }
            }
        }
    }
}

#if DEBUG
#Preview("Private flight") {
    PrivateFlightSheet(service: UnavailablePrivateFlightService(), registration: "F-HTYM") { _ in }
        .preferredColorScheme(.dark)
}
#Preview("Private flight, large text") {
    PrivateFlightSheet(service: UnavailablePrivateFlightService()) { _ in }
        .environment(\.dynamicTypeSize, .accessibility5)
}
#endif
