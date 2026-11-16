// The app's root (docs/DESIGN-stellar-native.md §2.6): onboarding, or the account's Stellar tabs. Nothing of Monad is
// shown, and nothing here starts a request to a Monad endpoint. Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import SwiftUI
import UIKit

/// The app: a launch screen while the session is read, onboarding while nobody is signed in or the account isn't set
/// up on this iPhone (and until its onboarding is finished), then the Stellar tabs with the covers above them. The
/// account's Stellar session is made once per account (`StellarSessions`) and handed to onboarding and the tabs alike.
struct StellarAppRoot: View {
    @Environment(Session.self) private var session
    @Environment(AppEnvironment.self) private var env
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var sessions = StellarSessions()
    @State private var onboarding = StellarOnboardingModel()

    var body: some View {
        Group {
            switch session.state {
            case .loading:
                StellarLaunchView()
            case .signedOut:
                // A passkey account just deleted: what's left to do about the passkey, then onboarding (RootView's rule).
                if let done = session.passkeyDeletion {
                    AccountDeletedView(done: done) { session.passkeyDeletion = nil }
                } else if let notice = session.deletionNotice {
                    DeletionNoticeView(message: notice) { session.deletionNotice = nil }
                } else {
                    StellarOnboardingView(model: onboarding, lite: nil)
                        .transition(.opacity)
                }
            case .signedIn(let account):
                signedIn(account)
            }
        }
        .animation(.default, value: session.state)
        .animation(.default, value: onboarding.holding)
        .overlay(alignment: .bottom) { linkNotice }
        .animation(.default, value: router.linkNotice)
        // A tapped banner's screen opens once the app may navigate: the account it names signed in, its Stellar screens
        // on (not onboarding), and no review, approved action or prompt on screen (RootView's `NotificationRouteGate`).
        // Signed out, or for another account, it is dropped.
        .onChange(of: bannerGateInput, initial: true) { _, _ in applyBannerGate() }
        .preferredColorScheme(settings.appearance.colorScheme)
        .environment(\.locale, env.language.locale)
        .onChange(of: env.language.locale, initial: true) { _, locale in LiteL10n.locale = locale }
        // The privacy cover for the app-switcher snapshot (RootView's rule): covered whenever the scene isn't active,
        // except behind the owner's own prompts (a passkey sheet, App Lock's Face ID).
        .onChange(of: privacyCovered, initial: true) { _, covered in PrivacyShield.update(covered: covered) }
        .task { session.start(); settings.appearance.apply() }
        .onChange(of: session.address) { _, address in
            // Another account, or nobody: the session kept for the last one goes, what it had open goes with it (Profile,
            // from which it signed out, never opens over the next account), and onboarding starts over.
            router.resetStellar()
            if let current = sessions.current, current.owner != address { sessions.drop() }
            if address == nil {
                sessions.drop()
                onboarding.reset()
                router.keepStellar(nil)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                // A passkey session ends when the user leaves (RootView's rule); so does a key the setup didn't take.
                session.mera.endWhenIdle()
                StellarPasskeyHandoff.shared.drop()
                sessions.current?.session.appDidEnterBackground()
            case .active:
                session.mera.enteredForeground()
                settings.appearance.apply()
                sessions.current?.session.appDidBecomeActive()
            default: break
            }
        }
    }

    @ViewBuilder
    private func signedIn(_ account: Session.Account) -> some View {
        if let lite = sessions.session(for: account, app: session, settings: settings) {
            if onboarding.shows(for: account) {
                StellarOnboardingView(model: onboarding, lite: lite)
                    .transition(.opacity)
                    .onAppear { router.keepStellar(nil) }
            } else {
                StellarShellView(lite: lite)
                    .transition(.opacity)
            }
        } else if let blocked = StellarSessions.blocked(account) {
            StellarBlockedView(blocked: blocked)
        }
    }

    /// Everything the banner gate decides on, as one value to observe.
    private struct BannerGateInput: Hashable {
        var route: NotificationTap?
        var phase: MomentLinkGate.Phase
        var signedIn: Address?
        var deletionScreen: Bool
        var busy: Bool
    }

    private var bannerGateInput: BannerGateInput {
        let phase: MomentLinkGate.Phase
        switch session.state {
        case .loading: phase = .loading
        case .signedOut: phase = .signedOut
        case .signedIn: phase = .signedIn
        }
        // A review on screen (`holdsTappedBanners`), an approved action still running, a Face ID or passkey prompt, or
        // onboarding still on (the Stellar screens aren't there yet) holds it.
        let busy = session.mera.runningActions > 0 || router.linkHolds > 0 || BiometricGate.isPrompting || session.mera.isPrompting
            || (phase == .signedIn && !router.stellarAvailable)
        return BannerGateInput(route: router.pendingNotificationRoute, phase: phase, signedIn: session.address,
                               deletionScreen: session.passkeyDeletion != nil || session.deletionNotice != nil, busy: busy)
    }

    private func applyBannerGate() {
        let input = bannerGateInput
        guard let route = input.route else { return }
        switch NotificationRouteGate.decide(phase: input.phase, updateRequired: false, deletionScreen: input.deletionScreen,
                                            busy: input.busy, account: route.account, signedIn: input.signedIn) {
        case .deliver: router.deliverPendingNotificationRoute()
        case .drop: router.pendingNotificationRoute = nil
        case .hold: break
        }
    }

    private var privacyCovered: Bool {
        !(scenePhase == .active || (scenePhase == .inactive && (session.mera.isPrompting || BiometricGate.isPrompting)))
    }

    @ViewBuilder private var linkNotice: some View {
        if let notice = router.linkNotice {
            Paragraph(notice)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, Space.group)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task { try? await Task.sleep(for: .seconds(2.5)); router.linkNotice = nil }
        }
    }
}

/// The signed-in app: the Stellar tabs, the covers above them (the side menu, Profile, Portfolio, Get Help, the
/// notification center) and what the shared Stellar pieces can ask of the screens around them (`StellarActions`).
struct StellarShellView: View {
    let lite: LiteSession
    @Environment(Session.self) private var session
    @Environment(AppEnvironment.self) private var env
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        StellarRootView(session: lite)
            .fullScreenCover(isPresented: $router.menuOpen) { SideMenuView() }
            .fullScreenCover(item: $router.presented) { screen in
                switch screen {
                case .portfolio: StellarPortfolioView()
                case .news, .help: GetHelpView()
                case .profile: ProfileView(presented: true)
                case .notifications: NotificationCenterView()
                }
            }
            .environment(\.stellarSession, lite)
            .environment(\.stellarActions, actions)
            .onAppear {
                router.keepStellar(lite)
                NotificationHub.shared.bind(owner: session.address)
            }
    }

    private var actions: StellarActions {
        StellarActions(addFunds: { addFunds() },
                       swap: { [router] sell, buy in router.openStellarSwap(sell: sell, buy: buy) },
                       signIn: { [lite] in try await lite.signIn() },
                       retry: { [lite] in await lite.refreshHome() })
    }

    /// Receive, over whatever asked for it: presented by the screen presented last (`StellarPresenter`), since SwiftUI
    /// drops a sheet asked of a view that is already presenting one. It gets the app's environment.
    private func addFunds() {
        let receive = StellarReceiveSheet()
            .environment(env)
            .environment(session)
            .environment(settings)
            .environment(env.language)
            .environment(env.perplTrading)
            .environment(env.social)
            .environment(router)
            .environment(\.locale, env.language.locale)
            .environment(\.stellarSession, lite)
            .environment(\.stellarActions, actions)
            .tint(.brand)
        StellarPresenter.present(UIHostingController(rootView: receive))
    }
}

/// What shows while the session is read at launch: the wordmark on the canvas, as the launch screen draws it.
struct StellarLaunchView: View {
    var body: some View {
        Image(.wordmark)
            .renderingMode(.template).resizable().scaledToFit()
            .foregroundStyle(.primary)
            .frame(maxWidth: 200)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
            .accessibilityLabel(Text(verbatim: SupportLinks.name))
    }
}

/// An account this build can't use yet, and why, with the way out: signing in again or importing again derives its
/// Stellar key on this iPhone.
struct StellarBlockedView: View {
    let blocked: StellarSessions.Blocked
    @Environment(Session.self) private var session
    @State private var signingOut = false

    var body: some View {
        VStack(spacing: Space.group) {
            Spacer()
            Image(systemName: "key.horizontal").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(message).font(.body).multilineTextAlignment(.center).padding(.horizontal, Space.gutter)
            Spacer()
            PrimaryButton(title: Text("Sign out", tableName: "StellarOnboarding", comment: "A button: signs the account out of DyorHQ on this iPhone"), isBusy: signingOut) {
                signingOut = true
                Task { await session.signOut(); signingOut = false }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.base)
        }
    }

    private var message: String {
        switch blocked {
        case .signInAgain:
            liteTr(LocalizedStringResource("Sign out, then sign in again with your email and password to use this account on Stellar.", table: "StellarOnboarding", comment: "An account that signed in with email and password before this version: signing in again creates its Stellar key on this iPhone. Stellar is a network's name, never translated"))
        case .importAgain:
            liteTr(LocalizedStringResource("Sign out, then import your recovery phrase again to use this wallet on Stellar.", table: "StellarOnboarding", comment: "A wallet imported before this version: importing its recovery phrase again creates its Stellar key on this iPhone. Stellar is a network's name, never translated"))
        case .notConfigured:
            liteTr(LocalizedStringResource("This build isn't set up for Stellar.", table: "StellarOnboarding", comment: "A developer build without the address of DyorHQ's Stellar service. Stellar is a network's name, never translated"))
        }
    }
}

/// The signed-in account's Stellar session, as `StellarSessions` keeps it, for the app's sign-out and erase of this
/// device (Session.swift): they sign it out before `LiteKeyBootstrap.forget` erases what Stellar kept.
@MainActor
enum StellarLiveSession {
    private static var held: (owner: Address, session: AnyObject, signOut: () async -> Void)?

    /// `StellarSessions` keeps `session` for `owner`; nil when it keeps none.
    static func hold(_ session: LiteSession?, owner: Address?) {
        guard let session, let owner else { held = nil; return }
        hold(session, owner: owner) { await session.signOut() }
    }

    /// Keeps `session` for `owner`, signed out with `signOut` (`LiteSession.signOut()` in the app, a test's own in tests).
    static func hold(_ session: AnyObject, owner: Address, signOut: @escaping () async -> Void) {
        held = (owner, session, signOut)
    }

    /// Whether `session` is the one kept: false once the app's sign-out has taken it (`signOut(owner:)`).
    static func holds(_ session: AnyObject) -> Bool {
        held?.session === session
    }

    /// Signs `owner`'s Stellar session out: its refresh token family revoked, its saved session and figures erased
    /// (`LiteSession.signOut()`). Waits at most `limit` for the server; the rest goes on behind. Nothing for a session
    /// kept for another account, or none.
    static func signOut(owner: Address, limit: Duration = .seconds(3)) async {
        guard let held, held.owner == owner else { return }
        self.held = nil
        let (ended, end) = AsyncStream<Void>.makeStream()
        Task { await held.signOut(); end.finish() }
        let timer = Task { try? await Task.sleep(for: limit); end.finish() }
        for await _ in ended {}
        timer.cancel()
    }
}

/// Presents a Stellar screen over whatever is on screen: the sheet or cover presented last, else the app's root.
@MainActor
enum StellarPresenter {
    /// The screen presented last in the app's key window, which a new presentation goes over; nil without a window.
    static var top: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = scenes.lazy.compactMap(\.keyWindow).first?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    static func present(_ controller: UIViewController) {
        top?.present(controller, animated: true)
    }
}

extension EnvironmentValues {
    /// The signed-in account's Stellar session, for the Stellar screens and the covers that show Stellar's own (Profile's
    /// Stellar account and Wallet): `StellarShellView` sets it.
    @Entry var stellarSession: LiteSession? = nil
}
#endif
