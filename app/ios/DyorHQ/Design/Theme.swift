import DyorKit
import LocalAuthentication
import SwiftUI
import UIKit

/// User-controlled appearance and trading preferences. Persisted to `UserDefaults` so a choice survives launches,
/// and observed so the whole app restyles the moment it changes (the Appearance sheet, notifications, defaults).
@Observable
@MainActor
final class AppSettings {
    var appearance: AppearanceMode { didSet { store(appearance.rawValue, "settings.appearance"); appearance.apply() } }
    var notificationsEnabled: Bool { didSet { store(notificationsEnabled, "settings.notifications") } }
    /// Notify on completed swaps and on order fills the app sees while it runs (a preference; delivery needs the system
    /// permission).
    var notifyFills: Bool { didSet { store(notifyFills, "settings.notifyFills") } }
    var notifyPriceAlerts: Bool { didSet { store(notifyPriceAlerts, "settings.notifyPrice") } }
    /// Notify when an open Perps position's margin usage reaches 80% or 90%, or its mark comes within 10% of the
    /// liquidation price (`PerpRiskLevel`), on any screen while the app is open. On by default. Like every switch here it
    /// is saved only when changed (`didSet`), never by `init`, so it can't make a new install look like an earlier one
    /// before App Lock's default is decided (rule R4).
    var notifyMargin: Bool { didSet { store(notifyMargin, "settings.notifyMargin") } }
    /// Require Face ID / Touch ID before signing a transaction — a device-side second factor for a self-custodial
    /// wallet, enforced in the confirmation sheet. On by default for a new install (`appLockDefault`), and after this
    /// device's data is erased (`Session.eraseLocalData`). This device's own: it isn't mirrored to the backend (not in
    /// `snapshot`), so a change isn't reported (`onChange`), which would mark the settings changed and keep a restore out.
    var requireBiometrics: Bool { didSet { defaults.set(requireBiometrics, forKey: "settings.biometrics") } }
    /// Default leverage the perps ticket opens on.
    var defaultLeverage: Double { didSet { store(defaultLeverage, "settings.leverage") } }
    /// Max slippage for market orders and swaps, in basis points.
    var slippageBps: Int { didSet { store(slippageBps, "settings.slippageBps") } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "settings.appearance") ?? "") ?? .system
        notificationsEnabled = defaults.object(forKey: "settings.notifications") as? Bool ?? true
        notifyFills = defaults.object(forKey: "settings.notifyFills") as? Bool ?? true
        notifyPriceAlerts = defaults.object(forKey: "settings.notifyPrice") as? Bool ?? false
        notifyMargin = defaults.object(forKey: "settings.notifyMargin") as? Bool ?? true
        requireBiometrics = defaults.object(forKey: "settings.biometrics") as? Bool ?? Self.appLockDefault(defaults)
        defaultLeverage = defaults.object(forKey: "settings.leverage") as? Double ?? TradingDefaults.leverage
        slippageBps = defaults.object(forKey: "settings.slippageBps") as? Int ?? TradingDefaults.slippageBps
    }

    /// Whether App Lock asks for Face ID before `account` signs. Never for a passkey (Mera) account: its passkey is the
    /// lock, and a locked session already asks for it where the signature is needed, so App Lock never stacks a second
    /// Face ID on top of a passkey prompt.
    func appLockApplies(to account: Session.Account?) -> Bool {
        requireBiometrics && account?.method != .meraPasskey
    }

    private func store(_ value: Any, _ key: String) { defaults.set(value, forKey: key); AppSettings.onChange?() }

    /// App Lock where no choice was ever saved (security audit 2026-09-26, IOSK-4), decided once and saved so it never
    /// flips later: ON for a new install on a device that can verify its owner, so a phone picked up unlocked can't sign
    /// without Face ID or the passcode. An install from before this default — told apart by what earlier runs left in
    /// UserDefaults — keeps the OFF it has always had. A device with no passcode starts OFF too: App Lock fails closed
    /// there, and it would block every signature until one is set.
    private static func appLockDefault(_ defaults: UserDefaults) -> Bool {
        let earlierRun = ["settings.", "session.", "mera.", "localWallet.", "venueTokens.", "activityLog.", "notifications.",
                          "knownTokens.", "priceAlerts.", "bridge.", "perp."]
        let isEarlierInstall = defaults.dictionaryRepresentation().keys.contains { key in earlierRun.contains { key.hasPrefix($0) } }
        let on = !isEarlierInstall && BiometricGate.canAuthenticateOwner
        defaults.set(on, forKey: "settings.biometrics")
        return on
    }

    /// Mirrors settings to the backend (installed by the app environment).
    nonisolated(unsafe) static var onChange: (() -> Void)?

    /// The settings as a JSON object, for the backend copy (no keys, no addresses).
    var snapshot: [String: Any] {
        ["appearance": appearance.rawValue, "notificationsEnabled": notificationsEnabled, "notifyFills": notifyFills,
         "notifyPriceAlerts": notifyPriceAlerts, "notifyMargin": notifyMargin, "defaultLeverage": defaultLeverage, "slippageBps": slippageBps]
    }

    /// Applies a backend copy of the settings (a fresh device after sign-in). The copy is checked first
    /// (`BackendRestore.settings`): unknown or mistyped keys are ignored, and a slippage or leverage the Trading
    /// Preferences screen couldn't have set restores as the default, so a tampered row can't loosen a ticket.
    func apply(snapshot: [String: Any]) {
        let restored = BackendRestore.settings(from: snapshot, appearances: Set(AppearanceMode.allCases.map(\.rawValue)))
        if let raw = restored.appearance, let mode = AppearanceMode(rawValue: raw) { appearance = mode }
        if let v = restored.notificationsEnabled { notificationsEnabled = v }
        if let v = restored.notifyFills { notifyFills = v }
        if let v = restored.notifyPriceAlerts { notifyPriceAlerts = v }
        if let v = restored.notifyMargin { notifyMargin = v }
        if let v = restored.defaultLeverage { defaultLeverage = v }
        if let v = restored.slippageBps { slippageBps = v }
    }
}

/// Face ID / Touch ID gate used before signing when the user turns on the app lock.
enum BiometricGate {
    /// What the device's owner check asks for (`BiometricPromptKind`): the prompt's name and its icon both come from it,
    /// so the icon never depends on translated text.
    typealias PromptKind = BiometricPromptKind

    /// Whether the device can do biometric auth at all (so we don't offer a toggle that can never work).
    static var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    /// "Face ID", "Touch ID", or a generic name for the copy in Security, in the app's language.
    static var typeName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        let kind = PromptKind(biometricsAvailable: true, biometry: context.biometryType)
        return kind == .passcode ? tr("Biometrics") : kind.name
    }

    /// What this device's passkey prompt asks for: Face ID, Touch ID or Optic ID, and the passcode when no biometrics
    /// are enrolled (a passkey then takes the device passcode). Read once per launch.
    static let promptKind: PromptKind = {
        let context = LAContext()
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return PromptKind(biometricsAvailable: available, biometry: context.biometryType)
    }()

    /// The prompt's name in copy like "Confirm with Face ID" and "Face ID required: …": Apple's names as they are, and
    /// "Passcode" in the app's language.
    static var promptName: String { promptKind.name }

    /// The SF Symbol for the prompt, from its kind: never from its name, which is translated.
    static var promptSymbol: String { promptKind.symbol }

    /// Whether the device can verify its owner at all — biometrics or the device passcode.
    static var canAuthenticateOwner: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    /// Verifies the device owner before a sensitive action: Face ID / Touch ID, falling back to the device passcode
    /// (after a biometric lockout, or when no biometrics are enrolled). FAILS CLOSED — if the owner can't be verified
    /// at all (no passcode set) or verification fails, it returns false and the action must not proceed. `reason` is
    /// written in the code ("Confirm order"), and iOS shows it in the prompt in the app's language.
    @MainActor
    static func authenticate(reason: LocalizedStringResource) async -> Bool {
        await authenticate(reason: tr(reason))
    }

    /// The same check for a reason that is already in the app's language (a `tr("…")`), shown as it is. It is generic
    /// and disfavoured, so a reason written as a literal still takes the one above and is looked up as a key: a plain
    /// `String` overload, even disfavoured, would take every literal and show it untranslated.
    @MainActor
    @_disfavoredOverload
    static func authenticate<S: StringProtocol>(reason verbatim: S) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        let reason = String(verbatim)
        BiometricPrompt.shared.showing += 1
        defer { BiometricPrompt.shared.showing -= 1 }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    /// Whether an `authenticate` prompt is on screen: its system UI makes the scene `.inactive`, and the privacy cover
    /// stays off behind it (RootView), as it does behind a passkey prompt. Observable.
    @MainActor
    static var isPrompting: Bool { BiometricPrompt.shared.showing > 0 }
}

/// The `BiometricGate` prompts on screen, observed through `BiometricGate.isPrompting`.
@Observable
@MainActor
final class BiometricPrompt {
    static let shared = BiometricPrompt()
    fileprivate(set) var showing = 0
}

/// Light / Dark / System, the same three choices Apple's own apps offer.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    /// The scheme this mode actually renders as right now: the choice itself, or what the system is currently set to.
    /// A sheet keeps the scheme it was presented with, so the Appearance sheet styles itself from this.
    @MainActor
    var resolved: ColorScheme {
        if let colorScheme { return colorScheme }
        // The scene's own traits, not a window's: a window carries the override we just set, and its trait collection
        // only catches up on the next layout pass, so reading it here would hand back the scheme we are leaving.
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// Restyles every window right now. `preferredColorScheme` on the root view only reaches the window itself, so a
    /// sheet or full-screen cover that is already on screen — Profile, and the Appearance sheet above it — keeps the
    /// old scheme until it is dismissed. Setting the window's own style restyles the presented hierarchy with it, so
    /// the switch is visible the instant it is tapped. A presentation drawn dark whatever the appearance (the side
    /// menu's Midnight panel, `presentationAlwaysDark`) stays dark.
    @MainActor
    func apply() {
        let style = interfaceStyle
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = style
                // A presented sheet or full-screen cover carries its own override once SwiftUI has set one, which
                // would shadow the window; clear it down the chain so the whole stack follows.
                var presented = window.rootViewController
                while let controller = presented {
                    controller.overrideUserInterfaceStyle = Self.alwaysDark.contains(controller) ? .dark : style
                    presented = controller.presentedViewController
                }
            }
        }
    }

    /// The presentations drawn dark whatever the appearance, while they are on screen (`PresentationStyle`).
    @MainActor static let alwaysDark = NSHashTable<UIViewController>.weakObjects()

    /// The mode's name on the Appearance sheet and in Profile, in the app's language.
    var label: String {
        switch self {
        case .system: tr(LocalizedStringResource("System", comment: "Follows the device's own setting: on Appearance its light or dark look, on the Language screen and menu its language [tight]"))
        case .light: tr(LocalizedStringResource("Light", comment: "Appearance: the light look [tight]"))
        case .dark: tr(LocalizedStringResource("Dark", comment: "Appearance: the dark look [tight]"))
        }
    }
    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
}

extension Color {
    /// A dynamic color that resolves per the active interface style, so a hue can be tuned separately for
    /// light and dark without an asset-catalog entry.
    init(light: Color, dark: Color) {
        self = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }

    /// The hairline around every coin logo: it edges a white logo (WBTC, cbBTC, WETH) on a light card and a near-black
    /// one (HYPE, USDe, LBTC) on a dark card, and is stronger under Increase Contrast. Drawn in the brand's inks (Midnight
    /// on light, Sky on dark) so it sits in the palette. It resolves through the traits, so it follows the in-app
    /// appearance too.
    static let logoRing = Color(uiColor: UIColor { traits in
        let strong = traits.accessibilityContrast == .high
        return traits.userInterfaceStyle == .dark ? UIColor(rgb: 0xBFDFFF, alpha: strong ? 0.34 : 0.16)
                                                  : UIColor(rgb: 0x0C1C35, alpha: strong ? 0.24 : 0.10)
    })

    // Allocation hues: one ramp of the brand's blues (Signal Blue, Midnight and a lifted blue on light; Sky, a mid blue
    // and Surface on dark), each distinct from its neighbour and from the card. They are identity, not status: never
    // reused for up/down, which stay Positive/Negative, and every segment is named beside its figure.
    static let allocationSpot = Color(light: Color(rgb: 0x214DD8), dark: Color(rgb: 0xBFDFFF))
    static let allocationPerps = Color(light: Color(rgb: 0x0C1C35), dark: Color(rgb: 0x6F95EC))
    static let allocationLaunchpad = Color(light: Color(rgb: 0x5A82EA), dark: Color(rgb: 0xE7F2FF))
    static let allocationMoments = Color(light: Color(rgb: 0x3A63D9), dark: Color(rgb: 0x93B8F4))
    /// Glyphs on a filled allocation hue: white on the deep light steps, Midnight on the pale ones (4.5:1 or better).
    static let onAllocationSpot = Color(light: .white, dark: Color(rgb: 0x0C1C35))
    static let onAllocationPerps = Color(light: .white, dark: Color(rgb: 0x0C1C35))
    static let onAllocationLaunchpad = Color(rgb: 0x0C1C35)

    /// A fixed sRGB colour from 0xRRGGBB.
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}

private extension UIColor {
    /// A fixed sRGB colour from 0xRRGGBB.
    convenience init(rgb: UInt32, alpha: CGFloat) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }
}

/// Sets the style of the sheet or full-screen cover this view is in, on the presentation's own controller: the
/// appearance the app is set to, or dark whatever it is set to (the side menu's Midnight panel, with its light status
/// bar). `preferredColorScheme` can't be used for the dark panel: SwiftUI keeps the full-screen cover's controller for
/// the next cover presented from the same view (Portfolio, News, Get Help, Profile, opened from the menu), with the
/// panel's dark still set on it, and a root preference of "System" never clears it. So the panel sets its dark here and
/// gives it back once it is gone, and every screen the menu opens sets the app's own style as it appears.
private struct PresentationStyle: UIViewControllerRepresentable {
    enum Mode: Equatable {
        /// The app's appearance (`AppSettings.appearance`).
        case app(AppearanceMode)
        /// Dark while on screen; the app's appearance once gone.
        case dark(restoring: AppearanceMode)
    }

    let mode: Mode

    func makeUIViewController(context: Context) -> Setter { Setter(mode: mode) }

    func updateUIViewController(_ setter: Setter, context: Context) {
        setter.mode = mode
        setter.setStyle()
    }

    final class Setter: UIViewController {
        var mode: Mode
        /// The presentation's controller, once found.
        private weak var presentation: UIViewController?

        init(mode: Mode) {
            self.mode = mode
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            self.view = view
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            setStyle()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            setStyle()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            guard case .dark(let restoring) = mode, let presentation else { return }
            AppearanceMode.alwaysDark.remove(presentation)
            presentation.overrideUserInterfaceStyle = restoring.interfaceStyle
        }

        /// The topmost controller this one is contained in, when that is a presented one (never the window's root).
        private var presentedRoot: UIViewController? {
            var controller: UIViewController = self
            while let parent = controller.parent { controller = parent }
            return controller !== self && controller.presentingViewController != nil ? controller : nil
        }

        func setStyle() {
            guard let root = presentedRoot else { return }
            presentation = root
            switch mode {
            case .app(let appearance):
                AppearanceMode.alwaysDark.remove(root)
                root.overrideUserInterfaceStyle = appearance.interfaceStyle
            case .dark:
                AppearanceMode.alwaysDark.add(root)
                root.overrideUserInterfaceStyle = .dark
            }
        }
    }
}

/// The app's appearance on the presentation a screen is shown in (`PresentationStyle`).
private struct FollowsAppAppearance: ViewModifier {
    @Environment(AppSettings.self) private var settings

    func body(content: Content) -> some View {
        content.background(PresentationStyle(mode: .app(settings.appearance)))
    }
}

/// Dark on the presentation a screen is shown in, whatever the appearance (`PresentationStyle`).
private struct AlwaysDarkPresentation: ViewModifier {
    @Environment(AppSettings.self) private var settings

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, .dark)
            .background(PresentationStyle(mode: .dark(restoring: settings.appearance)))
    }
}

extension View {
    /// The full-screen cover or sheet this screen is presented in follows the app's appearance (System, Light or Dark),
    /// whatever the cover presented before it from the same view set (the side menu's dark panel).
    func presentationFollowsAppAppearance() -> some View { modifier(FollowsAppAppearance()) }

    /// The full-screen cover or sheet this screen is presented in is dark whatever the app's appearance, status bar
    /// included, and gives the app's appearance back once it is gone (the side menu).
    func presentationAlwaysDark() -> some View { modifier(AlwaysDarkPresentation()) }
}
