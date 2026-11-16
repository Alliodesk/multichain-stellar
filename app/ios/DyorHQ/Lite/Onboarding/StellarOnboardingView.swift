// Onboarding (docs/DESIGN-stellar-native.md §2.5): Landing → (More options) → Setting up → First task → Ready. One
// decision per screen, a bottom button that stays where it is while its label changes, entrances that assemble, and the
// app's first real task done inside onboarding. Spacing from `Space`, movement from `Motion`. Internal builds only
// (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// Onboarding, on its landing screen while nobody is signed in (`lite` nil), then the signed-in account's steps.
struct StellarOnboardingView: View {
    @Bindable var model: StellarOnboardingModel
    let lite: LiteSession?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let screen = model.screen(signedIn: lite != nil)
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            switch screen {
            case .landing:
                StellarLandingView(model: model)
                    .transition(.opacity)
            case .settingUp, .firstTask, .ready:
                if let lite {
                    StellarOnboardingSteps(model: model, lite: lite, screen: screen)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .animation(Motion.settle(reduceMotion: reduceMotion), value: screen)
    }
}

// MARK: - Landing

/// The first screen: the wordmark, the hero, the tagline with its one accent word, what DyorHQ does, three stacked
/// doors (Apple, Google, a passkey), More options and the trust line. The hero's pieces spring in one after another
/// (40 ms apart), the tagline rises word by word, the doors come last; the hero follows a drag with parallax and
/// settles from the drag's speed. With Reduce Motion everything fades in and nothing drifts.
struct StellarLandingView: View {
    @Bindable var model: StellarOnboardingModel
    @Environment(Session.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var options = false
    @State private var path: [StellarOnboardingRoute] = []
    @State private var busy: Session.Method?
    @State private var error: String?

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                Image(.wordmark)
                    .renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(.primary)
                    .frame(height: 22)
                    .padding(.top, Space.base)
                    .accessibilityLabel(Text(verbatim: SupportLinks.name))
                    .accessibilityAddTraits(.isHeader)
                StellarHero(appeared: appeared)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: Space.close) {
                    StellarTagline(appeared: appeared)
                    Text("Swap, earn, launch and pay many at once on Stellar. No network fees. No seed phrase.", tableName: "StellarOnboarding", comment: "Onboarding's first screen, under DyorHQ's tagline: what the app does (swap tokens, earn interest, launch coins, send to many addresses in one go) on the Stellar network, that DyorHQ covers every network fee, and that no recovery phrase has to be written down. Stellar and DyorHQ are never translated")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(appeared ? 1 : 0)
                        .offset(y: appeared || reduceMotion ? 0 : 8)
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.wide)
                doors
                    .padding(.horizontal, Space.gutter)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared || reduceMotion ? 0 : 16)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: StellarOnboardingRoute.self) { route in
                switch route {
                case .importKey: StellarImportKeyView { method in model.connected = method }
                case .watch: StellarWatchAddressView()
                case .email: EmailPasswordView(path: .constant([]))
                }
            }
        }
        .stellarOptionsSheet(isPresented: $options) {
            StellarMoreOptions(hasPasskey: passkeysOffered, hasEmail: session.hasPrivy) { choice in
                options = false
                switch choice {
                case .importKey: path.append(.importKey)
                case .watch: path.append(.watch)
                case .email: path.append(.email)
                case .existingPasskey: signIn(.meraPasskey) { try await session.signInWithMera(create: false) }
                }
            }
        }
        .onAppear {
            guard !appeared else { return }
            withAnimation(Motion.settle(reduceMotion: reduceMotion).delay(reduceMotion ? 0 : 0.45)) { appeared = true }
        }
    }

    /// The doors, stacked full width, each 52 points tall (a 44-point target and more), 12 apart; More options and the
    /// trust line below.
    private var doors: some View {
        VStack(spacing: Space.close) {
            if session.hasSocialLogins {
                StellarDoorButton(style: .apple, busy: busy == .apple) {
                    signIn(.apple) { try await session.signInWithApple() }
                }
                StellarDoorButton(style: .google, busy: busy == .google) {
                    signIn(.google) { try await session.signInWithGoogle() }
                }
            }
            if passkeysOffered {
                StellarDoorButton(style: .passkey, busy: busy == .meraPasskey) {
                    signIn(.meraPasskey) { try await session.signInWithMera(create: true) }
                }
            }
            if let error {
                InlineError(message: error).frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                Haptics.tap()
                options = true
            } label: {
                Text("More options", tableName: "StellarOnboarding", comment: "Onboarding's first screen: opens the other ways to sign in (a recovery phrase or secret key, a passkey made before, an email account, watching an address)")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.brand)
            .disabled(busy != nil)
            Label {
                Text("DyorHQ never holds your keys.", tableName: "StellarOnboarding", comment: "Onboarding's first screen, its last line: the user's keys stay on their iPhone or with their sign-in, never with DyorHQ. DyorHQ is never translated")
            } icon: {
                Image(systemName: "lock.shield")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.bottom, Space.tight)
        }
    }

    /// A passkey account needs the build to offer them (`Session.hasMera`) and iOS 18's passkey PRF.
    private var passkeysOffered: Bool {
        guard session.hasMera else { return false }
        if #available(iOS 18, *) { return true }
        return false
    }

    /// One door's sign-in: what it shows while it runs, and why it didn't go through (closing the system's sheet isn't
    /// a failure). Once it goes through, the app's root moves on to Setting up.
    private func signIn(_ method: Session.Method, _ work: @escaping () async throws -> Void) {
        guard busy == nil else { return }
        Haptics.tap()
        busy = method
        error = nil
        Task {
            do {
                try await work()
                model.connected = method
                Haptics.success()
            } catch where isUserCancellation(error) {
                // Backed out of the system's sheet: nothing to say.
            } catch {
                self.error = session.lastError ?? error.localizedDescription
                Haptics.error()
            }
            busy = nil
        }
    }
}

/// Where Landing's More options leads, pushed on its navigation stack.
enum StellarOnboardingRoute: Hashable {
    case importKey, watch, email
}

/// One of Landing's doors: Continue with Apple (the system's black or white), with Google (its "G"), or with a
/// passkey (the brand colour, the app's one accent).
struct StellarDoorButton: View {
    enum Style { case apple, google, passkey }

    let style: Style
    var busy = false
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.tight) {
                if busy {
                    ProgressView().tint(foreground)
                } else {
                    icon
                }
                title.font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                if style == .google {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color(.separator), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(StellarPressStyle())
        .disabled(busy)
    }

    @ViewBuilder private var icon: some View {
        switch style {
        case .apple: Image(systemName: "apple.logo").font(.body.weight(.semibold))
        case .google: Image("GoogleG").resizable().scaledToFit().frame(width: 18, height: 18).accessibilityHidden(true)
        case .passkey: Image(systemName: "person.badge.key.fill").font(.body.weight(.semibold))
        }
    }

    private var title: Text {
        switch style {
        case .apple: Text("Continue with Apple", tableName: "StellarOnboarding", comment: "Onboarding's first screen: signs in with the user's Apple Account (Sign in with Apple). Apple is never translated")
        case .google: Text("Continue with Google", tableName: "StellarOnboarding", comment: "Onboarding's first screen: signs in with the user's Google account. Google is never translated")
        case .passkey: Text("Continue with a passkey", tableName: "StellarOnboarding", comment: "Onboarding's first screen: makes a DyorHQ account protected by a passkey (Face ID or Touch ID), with no recovery phrase to write down")
        }
    }

    private var foreground: Color {
        switch style {
        case .apple: colorScheme == .dark ? .black : .white
        case .google: .primary
        case .passkey: .white
        }
    }

    private var background: Color {
        switch style {
        case .apple: colorScheme == .dark ? .white : .black
        case .google: Color(.systemBackground)
        case .passkey: .brand
        }
    }
}

/// Highlight on touch-down, commit on touch-up: a press dims and settles in a little, critically damped.
struct StellarPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.interactiveSpring(response: 0.2, dampingFraction: 1), value: configuration.isPressed)
    }
}

/// DyorHQ's tagline, "Your All-in-One Crypto App", in English in every language, its one accent word in the brand
/// colour. Its words rise one after another as the screen assembles. VoiceOver reads it once, whole.
struct StellarTagline: View {
    let appeared: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let words = ["Your", "All-in-One", "Crypto", "App"] // not localized: DyorHQ's tagline, English everywhere

    var body: some View {
        StellarWordFlow(spacing: 8) {
            ForEach(Array(Self.words.enumerated()), id: \.offset) { index, word in
                Text(verbatim: word)
                    .foregroundStyle(word == "All-in-One" ? Color.brand : .primary)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared || reduceMotion ? 0 : 14)
                    .animation(Motion.settle(reduceMotion: reduceMotion).delay(reduceMotion ? 0 : 0.5 + Double(index) * 0.06), value: appeared)
            }
        }
        .font(.system(.largeTitle, design: .default, weight: .bold))
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.words.joined(separator: " ")))
        .accessibilityAddTraits(.isHeader)
    }
}

/// Words laid out in centred lines, wrapping where the next doesn't fit: the tagline at every text size.
struct StellarWordFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = lines.reduce(0) { $0 + $1.height } + spacing / 2 * CGFloat(max(0, lines.count - 1))
        let width = lines.map(\.width).max() ?? 0
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.midX - line.width / 2
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += line.height + spacing / 2
        }
    }

    private struct Line { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = [Line()]
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let extra = lines[lines.count - 1].indices.isEmpty ? size.width : size.width + spacing
            if lines[lines.count - 1].width + extra > width, !lines[lines.count - 1].indices.isEmpty {
                lines.append(Line())
            }
            var line = lines[lines.count - 1]
            line.width += line.indices.isEmpty ? size.width : size.width + spacing
            line.height = max(line.height, size.height)
            line.indices.append(index)
            lines[lines.count - 1] = line
        }
        return lines
    }
}

/// Landing's hero: what DyorHQ holds and does on Stellar (XLM, USDC, a launch, Earn, Disperse, Swap) as discs drifting in
/// depth around a centre. Nearer discs are larger, sharper and move more. A drag moves them with it, each by its depth,
/// one to one with the finger; let go, they settle back from the drag's speed with a little bounce. They spring in one
/// after another, 40 ms apart. Decorative: VoiceOver skips it. With Reduce Motion they fade in and stay still.
struct StellarHero: View {
    let appeared: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: CGSize = .zero
    @State private var settling = false

    private struct Disc: Identifiable {
        enum Face { case logo(String), symbol(String, Color) }
        let id: Int
        let face: Face
        /// Where it rests, as a fraction of the hero's width and height from its centre.
        let x: CGFloat, y: CGFloat
        /// 0.4 (far) to 1 (near).
        let depth: CGFloat
        let phase: Double
    }

    private static let discs: [Disc] = [
        Disc(id: 0, face: .logo("logo-XLM"), x: 0, y: -0.02, depth: 1, phase: 0),
        Disc(id: 1, face: .logo("logo-USDC"), x: -0.28, y: -0.24, depth: 0.8, phase: 1.3),
        Disc(id: 2, face: .symbol("flame.fill", .orange), x: 0.3, y: -0.26, depth: 0.65, phase: 2.1),
        Disc(id: 3, face: .symbol("arrow.triangle.branch", .brand), x: 0.32, y: 0.2, depth: 0.85, phase: 3.4),
        Disc(id: 4, face: .symbol("leaf.fill", .positive), x: -0.3, y: 0.22, depth: 0.7, phase: 4.2),
        Disc(id: 5, face: .symbol("arrow.left.arrow.right", .secondary), x: -0.06, y: 0.34, depth: 0.45, phase: 5.0),
        Disc(id: 6, face: .symbol("sparkles", .brand), x: 0.08, y: -0.38, depth: 0.4, phase: 0.7),
    ]

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !appeared)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                ZStack {
                    // A soft glow of the accent behind the centre: the one splash of colour on the canvas.
                    Circle()
                        .fill(RadialGradient(colors: [Color.brand.opacity(0.28), .clear], center: .center, startRadius: 4, endRadius: geo.size.width * 0.45))
                        .frame(width: geo.size.width * 0.9, height: geo.size.width * 0.9)
                        .opacity(appeared ? 1 : 0)
                    ForEach(Self.discs.sorted { $0.depth < $1.depth }) { disc in
                        let size = min(geo.size.width, geo.size.height) * (0.13 + 0.15 * disc.depth)
                        let drift = reduceMotion ? CGSize.zero
                            : CGSize(width: sin(t * 0.35 + disc.phase) * 7 * disc.depth, height: cos(t * 0.28 + disc.phase) * 9 * disc.depth)
                        face(disc, size: size)
                            .blur(radius: (1 - disc.depth) * 1.6)
                            .offset(x: disc.x * geo.size.width + drift.width + drag.width * disc.depth * 0.35,
                                    y: disc.y * geo.size.height + drift.height + drag.height * disc.depth * 0.35)
                            .scaleEffect(appeared || reduceMotion ? 1 : 0.6)
                            .opacity(appeared ? 0.55 + 0.45 * disc.depth : 0)
                            .animation(reduceMotion ? .easeOut(duration: 0.3)
                                : .interpolatingSpring(Spring(response: 0.5, dampingRatio: 0.8)).delay(Double(disc.id) * 0.04), value: appeared)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .contentShape(Rectangle())
            .gesture(parallax)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func face(_ disc: Disc, size: CGFloat) -> some View {
        switch disc.face {
        case .logo(let name):
            Group {
                if let image = UIImage(named: name) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Circle().fill(Color(.tertiarySystemFill))
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.logoRing, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12 * disc.depth), radius: 12 * disc.depth, y: 6 * disc.depth)
        case .symbol(let symbol, let tint):
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(Color(.secondarySystemBackground), in: Circle())
                .overlay(Circle().strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.1 * disc.depth), radius: 10 * disc.depth, y: 5 * disc.depth)
        }
    }

    /// One to one while the finger is down (no easing; a finger that takes hold mid-settle is caught quickly), then a
    /// spring back from the drag's own speed, with the little bounce a thrown gesture earns. Past a third of the hero
    /// the drag resists (`Motion.rubberBand`).
    private var parallax: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let next = CGSize(width: Motion.rubberBand(value.translation.width, dimension: 160),
                                  height: Motion.rubberBand(value.translation.height, dimension: 160))
                if settling {
                    settling = false
                    withAnimation(Motion.grab) { drag = next }
                } else {
                    drag = next
                }
            }
            .onEnded { value in
                settling = true
                let horizontal = abs(value.velocity.width) > abs(value.velocity.height)
                let velocity = horizontal ? Motion.relativeVelocity(value.velocity.width, from: drag.width, to: 0)
                    : Motion.relativeVelocity(value.velocity.height, from: drag.height, to: 0)
                withAnimation(Motion.sheet(velocity: velocity, reduceMotion: reduceMotion)) {
                    drag = .zero
                } completion: {
                    settling = false
                }
            }
    }
}

// MARK: - More options

/// What More options offers.
enum StellarMoreOption: Hashable {
    case importKey, existingPasskey, email, watch
}

/// More options (§2.5): a recovery phrase or secret key, a passkey made before, an email account from before, watching
/// an address.
struct StellarMoreOptions: View {
    let hasPasskey: Bool
    let hasEmail: Bool
    let choose: (StellarMoreOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text("More options", tableName: "StellarOnboarding", comment: "The title of the sheet with the other ways to sign in")
                .font(.title2.weight(.bold))
                .padding(.bottom, Space.tight)
                .accessibilityAddTraits(.isHeader)
            row(.importKey, symbol: "text.word.spacing",
                title: Text("Recovery phrase or secret key", tableName: "StellarOnboarding", comment: "More options: imports a Stellar wallet the user already has, from its recovery phrase (12 or 24 words) or its secret key (S…)"),
                detail: Text("Bring a Stellar wallet you already have.", tableName: "StellarOnboarding", comment: "More options, under Recovery phrase or secret key. Stellar is a network's name, never translated"))
            if hasPasskey {
                row(.existingPasskey, symbol: "person.badge.key",
                    title: Text("I already have a passkey", tableName: "StellarOnboarding", comment: "More options: signs in with a DyorHQ passkey made before (on this or another iPhone)"),
                    detail: Text("Sign in with the passkey you made before.", tableName: "StellarOnboarding", comment: "More options, under I already have a passkey"))
            }
            if hasEmail {
                row(.email, symbol: "envelope",
                    title: Text("Email and password", tableName: "StellarOnboarding", comment: "More options: signs in to an account made with an email and a password in an earlier version"),
                    detail: Text("For accounts made with an email before.", tableName: "StellarOnboarding", comment: "More options, under Email and password: only accounts made that way in an earlier version"))
            }
            row(.watch, symbol: "eye",
                title: Text("Watch an address", tableName: "StellarOnboarding", comment: "More options: follows a Stellar account's balances without signing in or being able to send"),
                detail: Text("Follow a Stellar account without signing in.", tableName: "StellarOnboarding", comment: "More options, under Watch an address. Stellar is a network's name, never translated"))
        }
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.group)
    }

    private func row(_ option: StellarMoreOption, symbol: String, title: Text, detail: Text) -> some View {
        Button {
            Haptics.selection()
            choose(option)
        } label: {
            HStack(spacing: Space.close) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.brand)
                    .frame(width: 40, height: 40)
                    .background(Color.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: Space.hair / 2) {
                    title.font(.body.weight(.semibold)).foregroundStyle(.primary)
                    detail.font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: Space.tight)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, Space.close)
            .padding(.horizontal, Space.close)
            .frame(minHeight: 44)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(StellarPressStyle())
    }
}

/// A sheet that follows the finger (§2.5): pulled down it tracks one to one, pulled up past its top it resists
/// (`Motion.rubberBand`); let go, it is dismissed when it went 40% of its height or was flicked down, and otherwise
/// springs back from the finger's speed. It comes up and goes down along the same line, and a new touch takes it over
/// mid-movement. With Reduce Motion it fades in and out, and never bounces. VoiceOver closes it with Escape (two-finger
/// Z) or its Close button.
struct StellarOptionsSheet<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder let sheet: () -> Sheet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pull: CGFloat = 0
    @State private var height: CGFloat = 400
    @State private var settling = false

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack(alignment: .bottom) {
                    if isPresented {
                        Color.black.opacity(0.32 * Double(max(0, 1 - pull / max(height, 1))))
                            .ignoresSafeArea()
                            .onTapGesture { close(velocity: 0) }
                            .transition(.opacity)
                            .accessibilityHidden(true)
                        panel
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    }
                }
                .animation(Motion.sheet(reduceMotion: reduceMotion), value: isPresented)
            }
    }

    private var panel: some View {
        VStack(spacing: Space.base) {
            HStack {
                Spacer()
                Capsule().fill(Color(.tertiaryLabel)).frame(width: 36, height: 5).accessibilityHidden(true)
                Spacer()
            }
            .overlay(alignment: .trailing) {
                Button { close(velocity: 0) } label: {
                    Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).background(Color(.tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close", comment: "Closes this screen or sheet (a verb)"))
                .padding(.trailing, Space.close)
            }
            .padding(.top, Space.tight)
            sheet()
        }
        .frame(maxWidth: .infinity)
        .background {
            // Down to the screen's edge, under the home indicator, and further below for the rubber band upward.
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
                .fill(Color(.systemGroupedBackground))
                .padding(.bottom, -300)
                .ignoresSafeArea(edges: .bottom)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .offset(y: pull)
        .gesture(drag)
        .accessibilityAction(.escape) { close(velocity: 0) }
        .accessibilityAddTraits(.isModal)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                let moved = value.translation.height
                let next = moved >= 0 ? moved : Motion.rubberBand(moved, dimension: height)
                if settling {
                    settling = false
                    withAnimation(Motion.grab) { pull = next }
                } else {
                    pull = next
                }
            }
            .onEnded { value in
                let speed = value.velocity.height
                if Motion.dismisses(distance: pull, velocity: speed, travel: height) {
                    close(velocity: speed)
                } else {
                    settling = true
                    withAnimation(Motion.sheet(velocity: Motion.relativeVelocity(speed, from: pull, to: 0), reduceMotion: reduceMotion)) {
                        pull = 0
                    } completion: {
                        settling = false
                    }
                }
            }
    }

    /// Down and away along the line it came up, at the finger's speed when it was flicked; a fade with Reduce Motion.
    private func close(velocity: CGFloat) {
        Haptics.tap()
        guard !reduceMotion else {
            isPresented = false
            pull = 0
            return
        }
        withAnimation(Motion.sheet(velocity: Motion.relativeVelocity(velocity, from: pull, to: height), reduceMotion: false)) {
            pull = height + Space.section
        } completion: {
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) {
                isPresented = false
                pull = 0
            }
        }
    }
}

extension View {
    /// Onboarding's More options, as a sheet that follows the finger (`StellarOptionsSheet`).
    func stellarOptionsSheet<Sheet: View>(isPresented: Binding<Bool>, @ViewBuilder sheet: @escaping () -> Sheet) -> some View {
        modifier(StellarOptionsSheet(isPresented: isPresented, sheet: sheet))
    }
}

// MARK: - The account's steps

/// Setting up, First task and Ready, over one bottom button that stays where it is while its label changes.
struct StellarOnboardingSteps: View {
    @Bindable var model: StellarOnboardingModel
    let lite: LiteSession
    let screen: StellarOnboardingModel.Phase
    @Environment(Session.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var claiming = false
    @State private var claimError: String?
    @State private var claimed = false
    @State private var showsConnected = false
    @State private var signingOut = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.group) {
                    switch screen {
                    case .settingUp, .landing: settingUp
                    case .firstTask: firstTask
                    case .ready: ready
                    }
                }
                .padding(.horizontal, Space.gutter)
                .padding(.top, Space.section)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(screen)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                                 removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .scrollBounceBehavior(.basedOnSize)
            .animation(Motion.settle(reduceMotion: reduceMotion), value: screen)
            VStack(spacing: Space.close) {
                if showsConnected, let method = model.connected {
                    StellarConnectedCard(method: method) { withAnimation(Motion.settle(reduceMotion: reduceMotion)) { showsConnected = false } }
                        .entering(from: .bottom, reduceMotion: reduceMotion)
                }
                bottomButton
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.tight)
            .animation(Motion.settle(reduceMotion: reduceMotion), value: showsConnected)
        }
        .background(Color(.systemBackground))
        .task {
            if let owner = session.address { model.began(for: owner) }
            if model.connected != nil {
                showsConnected = true
                Task { try? await Task.sleep(for: .seconds(3)); showsConnected = false }
            }
            await StellarOnboardingModel.drive(lite)
            finishIfReady()
        }
        .onChange(of: lite.state) { _, _ in finishIfReady() }
    }

    // MARK: Setting up

    private var settingUp: some View {
        let rows = StellarOnboardingModel.rows(for: lite)
        return VStack(alignment: .leading, spacing: Space.group) {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text("Setting up your account", tableName: "StellarOnboarding", comment: "Onboarding: the title while the account is created on Stellar")
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Text("It takes a few seconds. You won't be asked to pay anything.", tableName: "StellarOnboarding", comment: "Onboarding, under Setting up your account: how long it takes, and that DyorHQ pays for the account (nothing is charged to the user)")
                    .font(.body).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: Space.base) {
                StellarChecklistRow(state: rows.account, title: Text("Creating your account", tableName: "StellarOnboarding", comment: "Onboarding's setup checklist: the account is being created on the Stellar network"))
                StellarChecklistRow(state: rows.usdc, title: Text("Adding USDC", tableName: "StellarOnboarding", comment: "Onboarding's setup checklist: the account is being enabled to hold USDC. USDC is never translated"))
                StellarChecklistRow(state: rows.fees, title: Text("Fees are on us", tableName: "StellarOnboarding", comment: "Onboarding's setup checklist: DyorHQ covers the network fee of the account's setup, and of every transaction after it"))
            }
            .padding(Space.base)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            if let failure = StellarOnboardingModel.failure(of: lite) {
                VStack(alignment: .leading, spacing: Space.close) {
                    InlineError(message: failure)
                    Button {
                        Haptics.tap()
                        signingOut = true
                        Task { await session.signOut(); signingOut = false }
                    } label: {
                        Text("Sign out", tableName: "StellarOnboarding", comment: "A button: signs the account out of DyorHQ on this iPhone")
                            .font(.body.weight(.semibold)).frame(minHeight: 44)
                    }
                    .foregroundStyle(Color.brand)
                    .disabled(signingOut)
                }
            }
        }
    }

    // MARK: First task

    private var firstTask: some View {
        VStack(alignment: .leading, spacing: Space.group) {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text("Your first task", tableName: "StellarOnboarding", comment: "Onboarding: the title of the step where the user claims free test XLM on Stellar's test network")
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Text("Get test XLM to try swaps, Earn and Disperse. Test XLM has no value.", tableName: "StellarOnboarding", comment: "Onboarding's first task: what the free test XLM is for (trying the app's features) and that it is worth nothing. XLM, Earn and Disperse are never translated")
                    .font(.body).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: Space.tight) {
                Text("XLM balance", tableName: "StellarOnboarding", comment: "Onboarding's first task: the label above the account's XLM balance, which counts up when the test XLM arrives. XLM is never translated")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: StellarFormat.units(lite.xlmBalance ?? 0))
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(lite.xlmBalance ?? 0)))
                    .animation(reduceMotion ? nil : .smooth(duration: 1.2), value: lite.xlmBalance)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .accessibilityLabel(Text(verbatim: "\(StellarFormat.units(lite.xlmBalance ?? 0)) XLM"))
            }
            .padding(Space.base)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityElement(children: .combine)
            if let claimError { InlineError(message: claimError) }
            if !claimed {
                Button {
                    Haptics.tap()
                    model.firstTaskDone()
                } label: {
                    Text("Later", tableName: "StellarOnboarding", comment: "Onboarding's first task: skips claiming the test XLM for now (Home still offers it)")
                        .font(.body.weight(.semibold)).frame(minHeight: 44)
                }
                .foregroundStyle(Color.brand)
                .disabled(claiming)
            }
        }
    }

    // MARK: Ready

    private var ready: some View {
        VStack(alignment: .leading, spacing: Space.group) {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text("You're all set", tableName: "StellarOnboarding", comment: "Onboarding's last step: the title once the account is ready")
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                if let address = lite.address {
                    HStack(spacing: Space.tight) {
                        StellarMark(size: 20)
                        Text(verbatim: address.stellarShort).font(.body.monospaced()).speechSpellsOutCharacters()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("Your Stellar address", tableName: "StellarOnboarding", comment: "VoiceOver, on onboarding's last step: before the account's short Stellar address. Stellar is a network's name, never translated") + Text(verbatim: " \(address.stellarShort)"))
                }
            }
            VStack(alignment: .leading, spacing: Space.base) {
                feature("arrow.left.arrow.right", Text("Swap at the best price across Stellar", tableName: "StellarOnboarding", comment: "Onboarding's last step: one of the things the app does. Stellar is a network's name, never translated"))
                feature("leaf", Text("Earn on what you hold", tableName: "StellarOnboarding", comment: "Onboarding's last step: one of the things the app does (lend on Blend to earn interest)"))
                feature("arrow.triangle.branch", Text("Pay many addresses at once", tableName: "StellarOnboarding", comment: "Onboarding's last step: one of the things the app does (Disperse: send one token to many addresses in one confirmation)"))
                feature("gift", Text("Network fees are on DyorHQ", tableName: "StellarOnboarding", comment: "Onboarding's last step: DyorHQ pays the network fee of every transaction. DyorHQ is never translated"))
            }
        }
    }

    private func feature(_ symbol: String, _ title: Text) -> some View {
        HStack(spacing: Space.close) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.brand)
                .frame(width: 36, height: 36)
                .background(Color.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            title.font(.body)
        }
    }

    // MARK: The bottom button

    @ViewBuilder private var bottomButton: some View {
        switch screen {
        case .settingUp, .landing:
            let failed = StellarOnboardingModel.failure(of: lite) != nil
            PrimaryButton(title: failed ? Text("Try again", tableName: "StellarOnboarding", comment: "Onboarding: tries the account's setup again from where it stopped")
                                        : Text("Setting up…", tableName: "StellarOnboarding", comment: "Onboarding's bottom button while the account is being set up (it can't be tapped yet)"),
                          isBusy: lite.state == .running, isDisabled: !failed) {
                Task { await StellarOnboardingModel.drive(lite) }
            }
        case .firstTask:
            if claimed {
                PrimaryButton(title: Text("Continue", tableName: "StellarOnboarding", comment: "Onboarding's bottom button: goes to the next step")) {
                    model.firstTaskDone()
                }
            } else {
                PrimaryButton(title: Text("Get \(StellarFunding.grant(lite.testXLMAmount ?? "")) test XLM", tableName: "StellarOnboarding", comment: "Onboarding's first task, its button: claims the free test XLM Stellar's test network gives each address once. %@ is the amount (10,000). XLM is never translated"),
                              isBusy: claiming) {
                    claim()
                }
            }
        case .ready:
            PrimaryButton(title: Text("Enter DyorHQ", tableName: "StellarOnboarding", comment: "Onboarding's last button: opens the app's Home. DyorHQ is never translated")) {
                Haptics.success()
                model.finish()
            }
        }
    }

    // MARK: Moving on

    /// Once the session is ready and every row has completed: the first task, or Ready. Announced to VoiceOver.
    private func finishIfReady() {
        guard screen == .settingUp, lite.state == .ready, StellarOnboardingModel.rows(for: lite).allDone else { return }
        Haptics.success()
        AccessibilityNotification.Announcement(liteTr(LocalizedStringResource("Your account is ready.", table: "StellarOnboarding", comment: "VoiceOver announcement when the account's setup has finished"))).post()
        Task {
            // The last row's check draws before the screen moves on (the rows are already done: this only lets it show).
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 150 : 650))
            model.setUpFinished(canClaim: lite.canClaimTestXLM)
        }
    }

    private func claim() {
        guard !claiming else { return }
        claiming = true
        claimError = nil
        Task {
            do {
                try await lite.claimTestXLM()
                claimed = true
                Haptics.success()
                AccessibilityNotification.Announcement(liteTr(LocalizedStringResource("Test XLM received.", table: "StellarOnboarding", comment: "VoiceOver announcement when the free test XLM has arrived in the account. XLM is never translated"))).post()
            } catch {
                claimError = LiteErrorText.describe(error)
                Haptics.error()
            }
            claiming = false
        }
    }
}

/// One row of the setup checklist: a ring while it waits, a spinner while it runs, a check that draws itself when its
/// request returns, an alert when it failed. VoiceOver reads the row and its state as one, and hears it change.
struct StellarChecklistRow: View {
    let state: StellarOnboardingModel.RowState
    let title: Text
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Space.close) {
            ZStack {
                switch state {
                case .pending:
                    Circle().strokeBorder(Color(.tertiaryLabel), lineWidth: 2)
                case .running:
                    ProgressView().controlSize(.small)
                case .done:
                    Image(systemName: "checkmark.circle.fill")
                        .resizable()
                        .foregroundStyle(Color.brand)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
                case .failed:
                    Image(systemName: "exclamationmark.circle.fill").resizable().foregroundStyle(Color.negative)
                }
            }
            .frame(width: 24, height: 24)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .interpolatingSpring(Spring(response: 0.35, dampingRatio: 0.7)), value: state)
            title
                .font(.body.weight(state == .pending ? .regular : .medium))
                .foregroundStyle(state == .pending ? .secondary : .primary)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(stateName))
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var stateName: String {
        switch state {
        case .pending: liteTr(LocalizedStringResource("Waiting", table: "StellarOnboarding", comment: "VoiceOver: a step of the setup checklist that hasn't started"))
        case .running: liteTr(LocalizedStringResource("In progress", table: "StellarOnboarding", comment: "VoiceOver: a step of the setup checklist that is running"))
        case .done: liteTr(LocalizedStringResource("Done", table: "StellarOnboarding", comment: "VoiceOver: a step of the setup checklist that has finished"))
        case .failed: liteTr(LocalizedStringResource("Didn't finish", table: "StellarOnboarding", comment: "VoiceOver: a step of the setup checklist that failed"))
        }
    }
}

/// The small card that comes up when a sign-in connects: "Signed in with Apple". It can be swiped back down, and goes by
/// itself.
struct StellarConnectedCard: View {
    let method: Session.Method
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: Space.close) {
            Image(systemName: "checkmark.seal.fill").foregroundStyle(Color.positive).font(.title3).accessibilityHidden(true)
            Text("Signed in with \(method.title)", tableName: "StellarOnboarding", comment: "Onboarding: a small card when the sign-in has gone through. %@ is the sign-in method (Apple, Google, Passkey, Imported wallet)")
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
        }
        .padding(Space.close)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .swipeDownToDismiss(named: Text("Dismiss", tableName: "StellarOnboarding", comment: "VoiceOver action: hides the Signed in card"), action: dismiss)
        .accessibilityElement(children: .combine)
    }
}
#endif
