import DyorKit
import DyorLite
import SwiftUI
import UIKit

/// Alliodesk's brand line and the places to reach it: the site, the Help Center (the docs), the X profile and the support
/// inbox. The name, the addresses and the handle are never translated.
enum SupportLinks {
    static let name = "Alliodesk" // not localized: the app's name
    /// The brand line, in English in every language (the catalog keeps it untranslated: the owner decides).
    static var tagline: String {
        tr(LocalizedStringResource("Your all-in-one crypto app.", comment: "Alliodesk's tagline. Kept in English in every language: ask the owner before translating it."))
    }
    static let site = URL(string: "https://alliodesk.com")!
    /// The docs home (dyorhq.gitbook.io/docs, until the docs have a domain of their own).
    static let helpCenter = DocsLinks.home.url
    static let terms = URL(string: "https://alliodesk.com/terms")!
    static let privacy = URL(string: "https://alliodesk.com/privacy")!
    static let supportEmail = "team@alliodesk.com"
    /// The X profile keeps its handle until the owner renames it.
    static let xHandle = "@DyorHQ_"
    static let x: URL? = URL(string: "https://x.com/DyorHQ_")

    /// A mail link with the subject and the app / device details support asks for. The subject and the details are for
    /// the support team and stay in English; the body is the user's to write, so its prompts are in the app's language.
    static func mail(subject: String, body: String = "") -> URL? {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        // not localized: for the support team
        let details = "\n\n—\nAlliodesk iOS \(version) (\(build)) · iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)"
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = supportEmail
        components.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body + details)]
        return components.url
    }
}

/// Get Help: the docs to learn from, how to reach support and where the community lives, in the grouped-rows shape of
/// the reference app (Help Center, Getting Started, Risk Disclosures, Contracts & Addresses; Contact Support, Report a
/// Bug; X). Opened from the side menu as a full-screen page.
struct GetHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { GetHelpContent().padding(16) }
            .background(Color.brandCanvas)
            .navigationTitle(tr("Support"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Haptics.tap(); dismiss() } label: { Image(systemName: "xmark").fontWeight(.semibold) }
                        .accessibilityLabel(Text("Close", comment: "Closes this screen or sheet (a verb)"))
                }
            }
        }
    }
}

/// The support rows themselves, so Profile can push them inside its own navigation.
struct GetHelpContent: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // The docs, opened in Safari like the Terms and Privacy links. Contracts & Addresses lists the v2 contracts
            // this build calls (`LaunchpadAddresses.monadMainnet`, `MomentsAddresses.monadMainnet`) and the retired ones:
            // `check-launchpad-addresses.py --release` (by hand since build 34) refuses until the published page does.
            group("Learn") {
                HelpRow(symbol: "book", title: "Help Center") { openURL(SupportLinks.helpCenter) }
                HelpRow(symbol: "flag", title: "Getting Started") { openURL(DocsLinks.quickstart.url) }
                HelpRow(symbol: "exclamationmark.triangle", title: "Risk Disclosures") { openURL(DocsLinks.riskDisclosures.url) }
                HelpRow(symbol: "checkmark.seal", title: "Contracts & Addresses") { openURL(DocsLinks.contractsAndAddresses.url) }
            }
            group("Get Help") {
                // not localized: the subjects are for the support team
                HelpRow(symbol: "envelope", title: "Contact Support", detail: SupportLinks.supportEmail) { mail(subject: "Alliodesk support") }
                HelpRow(symbol: "ladybug", title: "Report a Bug") {
                    mail(subject: "Alliodesk bug report", body: tr("What happened:\n\nWhat I expected:\n\nSteps to reproduce:\n")) // not localized: the subject
                }
            }
            if let x = SupportLinks.x {
                group("Community") {
                    HelpRow(symbol: "at", title: Text(verbatim: "X"), detail: Text(verbatim: SupportLinks.xHandle)) { openURL(x) }
                }
            }
            group("About") {
                HelpRow(symbol: "globe", title: Text(verbatim: "alliodesk.com")) { openURL(SupportLinks.site) }
                HelpRow(symbol: "doc.text", title: Text("Terms of Use"), detail: Text(verbatim: "alliodesk.com/terms")) { openURL(SupportLinks.terms) }
                HelpRow(symbol: "hand.raised", title: Text("Privacy Policy"), detail: Text(verbatim: "alliodesk.com/privacy")) { openURL(SupportLinks.privacy) }
            }
            Paragraph("Self-custodial: support can never reach your keys or funds. Never share a recovery phrase with anyone.")
                .font(.brand(.footnote))
                .foregroundStyle(Color.brandInkSecondary)
                .padding(.horizontal, 4)
        }
    }

    private func group<Content: View>(_ title: LocalizedStringKey, @ViewBuilder rows: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.brand(.subheadline)).foregroundStyle(Color.brandInkSecondary).padding(.horizontal, 4)
            rows()
        }
    }

    private func mail(subject: String, body: String = "") {
        guard let url = SupportLinks.mail(subject: subject, body: body) else { return }
        openURL(url)
    }

}

/// One support row: a symbol on a tinted square, a title, a chevron, and under the title only a fact to reach it by (the
/// support address, the X handle, a page's address), never a description. A name or an address that is never translated
/// (X, alliodesk.com) is given as a `Text(verbatim:)`.
private struct HelpRow: View {
    let symbol: String
    private let title: Text
    private let detail: Text?
    let action: () -> Void

    init(symbol: String, title: LocalizedStringKey, action: @escaping () -> Void) {
        self.init(symbol: symbol, title: Text(title), detail: nil, action: action)
    }

    init(symbol: String, title: Text, action: @escaping () -> Void) {
        self.init(symbol: symbol, title: title, detail: nil, action: action)
    }

    @_disfavoredOverload
    init<S: StringProtocol>(symbol: String, title: LocalizedStringKey, detail: S, action: @escaping () -> Void) {
        self.init(symbol: symbol, title: Text(title), detail: Text(verbatim: String(detail)), action: action)
    }

    init(symbol: String, title: Text, detail: Text?, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.action = action
    }

    var body: some View {
        Button { Haptics.tap(); action() } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.brand)
                    .frame(width: 40, height: 40)
                    .background(Color.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.brand(.body, weight: .semibold)).foregroundStyle(Color.brandInk)
                    if let detail { detail.font(.brand(.caption)).foregroundStyle(Color.brandInkSecondary) }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.brandInkSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .background(Color.brandCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detail.map { title + Text(verbatim: ". ") + $0 } ?? title)
    }
}
