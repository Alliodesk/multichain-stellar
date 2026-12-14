import DyorKit
#if STELLAR_LITE
import DyorLite
#endif
import SwiftUI

/// The app's section menu, opened from the three-line button on Home. A full-screen Midnight panel in both appearances
/// (the brand's dark lockup: Sky mark, white name): a close control and the lockup on top, the signed-in profile (tap to
/// open it), then one row per section of Alliodesk — Home, Spot, Perps, Launch, Moments, News, Portfolio, Get Help.
struct SideMenuView: View {
    @Environment(Router.self) private var router
    @Environment(Session.self) private var session
    @Environment(SocialSession.self) private var social
    @Environment(\.dismiss) private var dismiss
    #if STELLAR_LITE
    /// The account's Stellar session: on Stellar the profile row's address is its wallet's.
    @Environment(\.stellarSession) private var stellar
    #endif

    var body: some View {
        ZStack(alignment: .top) {
            // Midnight: the panel is drawn in the dark scheme whatever the app's appearance (below).
            Color.brandCanvas.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    header
                    profileRow
                    VStack(spacing: 10) {
                        #if STELLAR_LITE
                        ForEach(MenuItem.stellarItems) { item in
                            MenuRow(item: item, isCurrent: isCurrent(item)) { open(item) }
                        }
                        #else
                        ForEach(MenuItem.allCases) { item in
                            MenuRow(item: item, isCurrent: isCurrent(item)) { open(item) }
                        }
                        #endif
                    }
                    #if STELLAR_LITE
                    networkFooter
                    #else
                    footer
                    #endif
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        // The brand's dark panel in light and dark alike: every brand colour, and the lockup's dark variant, resolve dark
        // here, and the status bar follows the panel. Set on the cover's own controller, never with
        // `preferredColorScheme`, whose dark would stay on the next screen the menu opens (`presentationAlwaysDark`).
        .presentationAlwaysDark()
    }

    private var header: some View {
        ZStack {
            // The dark lockup, from the asset catalog's dark variant (Sky mark, white name), never redrawn.
            Image(.wordmark)
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(height: 28)
                .accessibilityLabel(Text(verbatim: SupportLinks.name))
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button { Haptics.tap(); dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.brandInk)
                        .frame(width: 40, height: 40)
                        .background(Color.brandCard, in: Circle())
                }
                .accessibilityLabel("Close menu")
                Spacer()
            }
        }
        .padding(.top, 8)
    }

    private var profileRow: some View {
        Button {
            Haptics.tap()
            dismiss()
            presentAfterDismissal { router.presented = .profile }
        } label: {
            HStack(spacing: 14) {
                if let account = session.account, account.method == .watchOnly {
                    ZStack {
                        Circle().fill(Color.brandCard).frame(width: 56, height: 56)
                        Image(systemName: "eye").font(.title2).foregroundStyle(Color.brandInkSecondary)
                    }
                } else {
                    #if STELLAR_LITE
                    StellarAvatar(uri: identity.avatar, initials: identity.initials, size: 56)
                    #else
                    Avatar(url: avatarURL, initials: initials, size: 56)
                    #endif
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName).font(.brand(.title3, weight: .semibold)).foregroundStyle(Color.brandInk).lineLimit(1)
                    Text(secondaryLine).font(.brand(.subheadline)).foregroundStyle(Color.brandInkSecondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.brandInkSecondary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if STELLAR_LITE
        // "Profile, @handle", else "Profile, GABC…WXYZ": the account's public name, never its email.
        .accessibilityLabel(Text(verbatim: identity.profileButtonLabel))
        #else
        .accessibilityLabel("Profile")
        #endif
    }

    private var footer: some View {
        Paragraph("Alliodesk \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") · Monad mainnet")
            .font(.brand(.caption))
            .foregroundStyle(Color.brandInkSecondary)
            .padding(.top, 8)
    }
    #if STELLAR_LITE

    /// The footer names the network, the menu's only mention of it.
    @ViewBuilder private var networkFooter: some View {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        Group {
            if StellarChain.isTestnet {
                Paragraph(LocalizedStringResource("Alliodesk \(version) · Stellar testnet", table: "Lite", comment: "The side menu's footer on Stellar's test network. %@ is the app's version (1.1)"))
            } else {
                Paragraph(verbatim: "Alliodesk \(version) · \(StellarChain.name)")
            }
        }
        .font(.brand(.caption))
        .foregroundStyle(Color.brandInkSecondary)
        .padding(.top, 8)
    }
    #endif

    private var displayName: String {
        #if STELLAR_LITE
        // The account's public @handle, else its short Stellar address (`StellarIdentity`): never the sign-in's email.
        if let handle = identity.handle { return "@\(handle)" }
        return shortAddress ?? tr("Not signed in")
        #else
        if let name = social.profile?.display_name, !name.isEmpty { return name }
        if let handle = social.profile?.handle, !handle.isEmpty { return "@\(handle)" }
        if let label = session.account?.label, !label.isEmpty { return label }
        return session.address?.short ?? tr("Not signed in")
        #endif
    }

    /// The email or handle under the name; when the name is already the address, how the wallet is signed in.
    private var secondaryLine: String {
        guard let account = session.account else { return tr("Sign in to trade") }
        #if STELLAR_LITE
        // Under the @handle, the short Stellar address; under the address, how the account is signed in. Never the email.
        let short = shortAddress ?? ""
        if account.method == .watchOnly { return tr("Watching \(short)") }
        if displayName == short { return tr("Signed in with \(account.method.nameInSentence)") }
        return short
        #else
        if account.method == .watchOnly { return tr("Watching \(account.address.short)") }
        if let label = account.label, !label.isEmpty, label != displayName { return label }
        if let handle = social.profile?.handle, !handle.isEmpty, "@\(handle)" != displayName { return "@\(handle)" }
        if displayName == account.address.short { return tr("Signed in with \(account.method.nameInSentence)") }
        return account.address.short
        #endif
    }
    #if STELLAR_LITE

    /// The account's short address in the profile row: its Stellar wallet's, the only address the app shows.
    private var shortAddress: String? {
        if let stellar = session.account?.stellar { return stellar.stellarShort }
        guard let owner = session.address, let wallet = StellarAccountID.wallet(of: owner, session: stellar) else { return nil }
        return wallet.short
    }

    /// The account's public face on Stellar: its handle and photo, else its short address, as Profile shows it.
    private var identity: StellarIdentity {
        StellarIdentity.signedIn(session.account, session: stellar)
    }
    #else

    private var avatarURL: URL? {
        guard let raw = social.profile?.avatar_url, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    private var initials: String {
        let source = social.profile?.display_name ?? social.profile?.handle ?? session.account?.label ?? ""
        let letters = source.split(whereSeparator: { $0 == " " || $0 == "@" }).prefix(2).compactMap { $0.first }
        return letters.isEmpty ? "" : String(letters).uppercased()
    }
    #endif

    private func isCurrent(_ item: MenuItem) -> Bool {
        #if STELLAR_LITE
        // The "Now" badge follows Stellar's tab, and on its Earn tab, Spot and Earn follow its Swap | Earn switch.
        return router.isCurrentOnStellar(item)
        #endif
        switch item {
        case .home: return router.tab == .home
        case .spot: return router.tab == .trade && router.tradeMode == .swap
        case .perps: return router.tab == .trade && router.tradeMode == .perps
        case .launch: return router.tab == .launch
        case .moments: return router.tab == .moments
        case .portfolio, .news, .help: return false
        #if STELLAR_LITE
        case .earn, .disperse: return false
        #endif
        }
    }

    /// Whether `item` opens a cover of its own (Portfolio, News, Get Help, and Stellar's Disperse) rather than a tab.
    static func presentsScreen(_ item: MenuItem) -> Bool {
        #if STELLAR_LITE
        if item == .disperse { return true }
        #endif
        return item == .portfolio || item == .news || item == .help
    }

    private func open(_ item: MenuItem) {
        Haptics.selection()
        dismiss()
        if Self.presentsScreen(item) {
            presentAfterDismissal { router.open(item) }
        } else {
            Task { @MainActor in router.open(item) }
        }
    }

    /// Presents a cover once the menu's has finished dismissing, or SwiftUI drops the second presentation.
    private func presentAfterDismissal(_ present: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            present()
        }
    }
}

/// One menu row on the Midnight panel: a Sky symbol on a Sky-tinted tile, the section name in Paper, a chevron. The
/// current section is marked.
private struct MenuRow: View {
    let item: MenuItem
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: item.symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.brand)
                    .frame(width: 36, height: 36)
                    .background(Color.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(item.title).font(.brand(.body, weight: .semibold)).foregroundStyle(Color.brandInk)
                Spacer()
                if isCurrent {
                    Text("Now", comment: "What is current: the side menu's badge on the section on screen now, and in the TP/SL sheet the label of the trigger set now [tight]")
                        .font(.brand(.caption2, weight: .bold)).foregroundStyle(Color.brand)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Color.brand.opacity(0.12), in: Capsule())
                }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.brandInkSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color.brandCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }
}
