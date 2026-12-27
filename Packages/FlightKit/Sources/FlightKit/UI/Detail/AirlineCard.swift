import SwiftUI

/// The airline behind the flight, from the bundled reference data: logo, name and alliance, buttons for
/// its phone, website, X and Facebook (each only when known), then its ATC callsign, ICAO and IATA codes.
/// Draws nothing when the airline is unknown.
struct AirlineCard: View {
    struct Link: Hashable { var title: String; var url: URL }
    struct Code: Hashable { var label: String; var value: String }

    var airline: Airline?
    var bookingCode: String? = nil
    var contacts: AirlineContacts = .bundled
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var copiedPNR = false

    /// The buttons in order; a missing or unsafe value leaves its button out. The reference data holds X
    /// and Facebook as bare handles ("AlaskaAir"); the links are built here on the two sites' https hosts.
    static func buttons(_ a: Airline) -> [Link] {
        var out: [Link] = []
        if let phone = a.phone, let url = phoneURL(phone) { out.append(Link(title: "PHONE", url: url)) }
        if let w = SafeLink.web(a.website) { out.append(Link(title: "WEBSITE", url: w)) }
        if let h = SafeLink.handle(a.x), let url = URL(string: "https://x.com/\(h)") {
            out.append(Link(title: "X", url: url))
        }
        if let h = SafeLink.handle(a.facebook), let url = URL(string: "https://www.facebook.com/\(h)") {
            out.append(Link(title: "FACEBOOK", url: url))
        }
        return out
    }

    /// `tel:` with the digits and a leading "+"; nil for a vanity number ("1-800-UNITED"), whose letters
    /// would dial something else, or one without digits.
    static func phoneURL(_ phone: String) -> URL? {
        guard !phone.contains(where: \.isLetter) else { return nil }
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        guard digits.contains(where: \.isNumber) else { return nil }
        return URL(string: "tel:\(digits)")
    }

    static func normalizedPNR(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Quick booking actions ("CHECK IN", "MANAGE BOOKING") when a non-empty PNR is present.
    /// Uses `AirlineContacts` (`rebook`) when available, falling back to `airline.website`.
    static func bookingActions(_ a: Airline, bookingCode: String?, contacts: AirlineContacts = .bundled) -> [Link] {
        guard normalizedPNR(bookingCode) != nil else { return [] }
        let contact = contacts.contact(a.id) ?? contacts.contact(a.iata)
        guard let url = SafeLink.web(contact?.rebook, stripQuery: false) ?? SafeLink.web(a.website) else {
            return []
        }
        return [
            Link(title: "CHECK IN", url: url),
            Link(title: "MANAGE BOOKING", url: url),
        ]
    }

    static func codes(_ a: Airline) -> [Code] {
        [Code(label: "ATC Callsign", value: a.callsign ?? "--"),
         Code(label: "ICAO", value: a.id),
         Code(label: "IATA", value: a.iata ?? "--")]
    }

    var body: some View {
        if let airline { card(airline) }
    }

    private func card(_ airline: Airline) -> some View {
        DetailCard {
            HStack(spacing: 14) {
                AirlineLogo(airline: airline, code: airline.id, size: 48, decorative: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ui: airline.name).scaledFont(22, weight: .bold).foregroundStyle(Theme.primary)
                    if let alliance = airline.alliance {
                        Text(ui: alliance.title).scaledFont(16, weight: .medium).foregroundStyle(Theme.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
            }
            let links = Self.buttons(airline)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 12),
                                count: typeSize.isAccessibilitySize ? 1 : 2)
            if !links.isEmpty {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(links, id: \.self) { link in
                        linkButton(link.title, accessibilityLabel: link.title == "X" ? "X" : link.title.capitalized) {
                            openURL(link.url)
                        }
                    }
                }
                .scaledPadding(.top, 16)
            }
            if let pnr = Self.normalizedPNR(bookingCode) {
                let actions = Self.bookingActions(airline, bookingCode: pnr, contacts: contacts)
                if !actions.isEmpty {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(actions, id: \.self) { action in
                            linkButton(action.title,
                                       accessibilityLabel: "\(action.title.capitalized), copies booking code \(pnr)") {
                                Clipboard.copy(pnr, sensitive: false)
                                copiedPNR = true
                                openURL(action.url)
                            }
                        }
                    }
                    .scaledPadding(.top, links.isEmpty ? 16 : 12)
                    if copiedPNR {
                        Label("PNR \(pnr) copied", systemImage: "checkmark.circle.fill")
                            .scaledFont(13, weight: .medium)
                            .foregroundStyle(Theme.secondary)
                            .scaledPadding(.top, 8)
                            .accessibilityLabel("Booking code \(pnr) copied to clipboard")
                    }
                }
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                ForEach(Self.codes(airline), id: \.self) { code in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ui: code.label).scaledFont(15, weight: .medium).foregroundStyle(Theme.secondary)
                        // One word callsigns (SOUTHWEST) shrink rather than break mid-word.
                        Text(ui: code.value).scaledFont(18).foregroundStyle(Theme.primary)
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            .scaledPadding(.top, 18)
        }
        .task(id: copiedPNR) {
            guard copiedPNR else { return }
            try? await Task.sleep(for: .seconds(2.5))
            copiedPNR = false
        }
    }

    private func linkButton(_ title: String, accessibilityLabel: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(ui: title)
                .scaledFont(15, weight: .medium)
                .foregroundStyle(Theme.primary)
                .frame(maxWidth: .infinity)
                .scaledPadding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.pill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// The only links the flight sheet opens from data: web pages on http or https (as the data has them) with
/// no query, fragment or credentials, and social handles made of letters, digits, "_" and ".".
enum SafeLink {
    static func web(_ url: URL?, stripQuery: Bool = true) -> URL? {
        guard let url, var c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = c.host, !host.isEmpty else { return nil }
        c.scheme = scheme
        if stripQuery { c.query = nil }
        c.fragment = nil
        c.user = nil
        c.password = nil
        return c.url
    }

    /// The handle in a bare value ("AlaskaAir", "@AlaskaAir") or a profile link ("https://x.com/AlaskaAir").
    static func handle(_ raw: URL?) -> String? {
        guard let raw else { return nil }
        var text = raw.absoluteString
        if raw.scheme != nil || text.contains("/") {
            text = raw.path.split(separator: "/").first.map(String.init) ?? ""
        }
        if text.hasPrefix("@") { text.removeFirst() }
        guard !text.isEmpty, text.count <= 64,
              text.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("A"..."Z").contains($0)
                  || ("0"..."9").contains($0) || $0 == "_" || $0 == "." }),
              text.contains(where: { $0 != "." }) else { return nil }
        return text
    }
}
