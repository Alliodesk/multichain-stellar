// Landing's backdrop: the looping onboarding video (`OnboardingBackground.current`) drawn full-bleed where the match
// cut puts it (`OnboardingHeroGeometry`), moving with Landing's column when it scrolls; Midnight's veil, a top shade, a
// band under the tagline and the lower scrim over it; the film's first frame until the player has drawn it, and its
// still wherever the video doesn't play (Reduce Motion, Low Power Mode, a video that won't load). Muted (the file has no
// sound, and the audio session is left alone), never keeps the screen awake, and plays only while Landing is on screen,
// uncovered, in an active scene; a pushed form or More options pauses it where it is. Decorative: VoiceOver skips it.
// The hero lockup over it (`OnboardingHeroLockup`) follows the film's logo timeline from the player's own time.
// Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import AVFoundation
import Combine
import SwiftUI
import UIKit

/// The video, veil, shades and scrim behind Landing's content, out to the screen's edges. `covered`: a form is pushed
/// or More options is open, so the video rests. `fadesIn`: Landing came on from the launch screen, so the backdrop fades
/// in under the lockup that is already in place. `content`: where Landing's column puts the parts the shades follow.
/// `loop`: the player, Landing's own, so its lockup can follow the film's time.
struct StellarLandingBackdrop: View {
    let covered: Bool
    let fadesIn: Bool
    let content: Content
    let loop: StellarLandingLoop

    /// Where Landing's column is, for the parts of the backdrop that follow it. Positions are in the column's
    /// coordinates (the safe area's, before scrolling).
    struct Content: Equatable {
        /// The safe area's top, in the screen's coordinates.
        var safeTop: CGFloat = 0
        /// How far the column is scrolled up: the video, the lockup's band and the scrim move up as far.
        var shift: CGFloat = 0
        /// The tagline's bottom, and whether it shows (its band fades with it).
        var taglineBottom: CGFloat = 0
        var showsTagline = true
        /// The bottom group's top: the slot above the doors when it shows, else the first door.
        var bottomGroupTop: CGFloat = .greatestFiniteMagnitude
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// The player layer has a frame to show: until then (and after it has gone) the poster shows in its place.
    @State private var frameReady = false
    @State private var shown: Bool

    init(covered: Bool, fadesIn: Bool, content: Content, loop: StellarLandingLoop) {
        self.covered = covered
        self.fadesIn = fadesIn
        self.content = content
        self.loop = loop
        _shown = State(initialValue: !fadesIn)
    }

    var body: some View {
        GeometryReader { proxy in
            let hero = OnboardingHeroGeometry(screen: proxy.size).shifted(by: content.shift)
            ZStack(alignment: .topLeading) {
                Self.midnightFallback
                if let poster = moves && !loop.failed ? Self.firstFrame : Self.still {
                    Image(uiImage: poster)
                        .resizable()
                        .frame(width: hero.video.width, height: hero.video.height)
                        .offset(x: hero.video.minX, y: hero.video.minY)
                }
                // A looper that fails after it has drawn frames would leave its last frame over the still: the layer
                // goes with the failure.
                if moves, !loop.failed, let player = loop.player {
                    StellarLandingVideoLayer(player: player) { ready in
                        // A dissolve, so any difference in tone between the poster and the decoded frame never pops.
                        withAnimation(.easeOut(duration: Self.frameSwapSeconds)) { frameReady = ready }
                    }
                        .frame(width: hero.video.width, height: hero.video.height)
                        .offset(x: hero.video.minX, y: hero.video.minY)
                        .opacity(frameReady ? 1 : 0)
                }
                OnboardingHeroGeometry.midnight.opacity(OnboardingHeroGeometry.veilOpacity)
                topShade
                taglineBand(hero)
                scrim(hero)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .ignoresSafeArea()
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            update()
            guard !shown else { return }
            withAnimation(Self.fadeIn) { shown = true }
        }
        .onDisappear {
            // A pushed form takes Landing off screen too: the video rests on its frame and goes on from there on the
            // way back. Only Landing leaving for good (the steps, the accessibility sizes' column) lets it go.
            if covered {
                loop.pause()
            } else {
                loop.stop()
                frameReady = false
            }
        }
        .onChange(of: plays) { _, _ in update() }
        // Reduce Motion or Low Power Mode turning on while Landing is covered leaves `plays` false: still let it go.
        .onChange(of: moves) { _, _ in update() }
        .onChange(of: loop.failed) { _, failed in
            if failed { frameReady = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    /// How long the backdrop takes to fade in when Landing comes on from launch, in seconds: Landing's entrance starts
    /// once it has (`StellarLandingView`).
    static let fadeSeconds = 0.4
    /// The fade-in itself: the hero lockup's launch look fades out with it (`StellarLandingView`), so the logo changes
    /// colour only as fast as the background does.
    static let fadeIn = Animation.easeOut(duration: fadeSeconds)
    /// How long the video takes to dissolve over the poster once it has its first frame, in seconds.
    static let frameSwapSeconds = 0.15

    /// Whether the video may be drawn at all: not with Reduce Motion or in Low Power Mode, where the poster stays.
    private var moves: Bool {
        !reduceMotion && !lowPower
    }

    /// Whether the video plays now: it may move, Landing is uncovered and the scene is active.
    private var plays: Bool {
        moves && !covered && scenePhase == .active
    }

    /// Plays or rests the video for the state now. A video that can't move is stopped, so it holds nothing.
    private func update() {
        if plays {
            loop.play()
        } else if moves {
            loop.pause()
        } else {
            loop.stop()
            frameReady = false
        }
    }

    /// Midnight from the scrim's start to the bottom, its top edge fading in over `scrimEdge` points. It starts higher
    /// when the bottom group does (`OnboardingHeroGeometry.scrimTop(bottomGroupTop:)`), and moves as the group grows.
    private func scrim(_ hero: OnboardingHeroGeometry) -> some View {
        let colour = OnboardingHeroGeometry.midnight.opacity(OnboardingHeroGeometry.scrimOpacity)
        let groupTop = content.bottomGroupTop + content.safeTop - content.shift
        let top = hero.scrimTop(bottomGroupTop: groupTop)
        return VStack(spacing: 0) {
            LinearGradient(colors: [colour.opacity(0), colour], startPoint: .top, endPoint: .bottom)
                .frame(height: OnboardingHeroGeometry.scrimEdge)
            colour
        }
        .frame(width: hero.screen.width, height: max(0, hero.screen.height - top))
        .offset(y: top)
        .animation(OnboardingMotion.settle(reduceMotion), value: content.bottomGroupTop)
    }

    /// Midnight over the status bar and the network line, fading out below them (`OnboardingHeroGeometry.topShade…`).
    /// It stays with the screen: the status bar never scrolls.
    private var topShade: some View {
        let colour = OnboardingHeroGeometry.midnight.opacity(OnboardingHeroGeometry.topShadeOpacity)
        return LinearGradient(colors: [colour, colour.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: OnboardingHeroGeometry.topShadeHeight(safeTop: content.safeTop))
            .frame(maxWidth: .infinity)
    }

    /// Midnight under the tagline, from just below the lockup to below the tagline, feathered at both ends
    /// (`OnboardingHeroGeometry.taglineBand(taglineBottom:)`); it fades with the tagline.
    private func taglineBand(_ hero: OnboardingHeroGeometry) -> some View {
        let colour = OnboardingHeroGeometry.midnight.opacity(OnboardingHeroGeometry.taglineBandOpacity)
        let feather = OnboardingHeroGeometry.taglineBandFeather
        let band = hero.taglineBand(taglineBottom: content.taglineBottom + content.safeTop - content.shift)
        return VStack(spacing: 0) {
            LinearGradient(colors: [colour.opacity(0), colour], startPoint: .top, endPoint: .bottom)
                .frame(height: feather)
            colour
                .frame(height: band.upperBound - band.lowerBound)
            LinearGradient(colors: [colour, colour.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: feather)
        }
        .frame(width: hero.screen.width)
        .offset(y: band.lowerBound - feather)
        .opacity(content.showsTagline ? 1 : 0)
        .animation(OnboardingMotion.settle(reduceMotion), value: content.showsTagline)
    }

    /// Under everything: Midnight, so even a poster that is missing never leaves the light canvas behind the dark content.
    private static let midnightFallback = OnboardingHeroGeometry.midnight

    /// The film's first frame, read once from the bundle: shown until the player has drawn it.
    private static let firstFrame = image(OnboardingBackground.current.firstFrame)
    /// The film's still, where the video doesn't play: the first frame again when the film uses it as its still.
    private static let still = OnboardingBackground.current.still == OnboardingBackground.current.firstFrame
        ? firstFrame : image(OnboardingBackground.current.still)

    private static func image(_ file: OnboardingBackground.File) -> UIImage? {
        file.url.flatMap { UIImage(contentsOfFile: $0.path) }
    }
}

/// The looping player: an `AVQueuePlayer` kept looping by an `AVPlayerLooper`, made on the first play and let go on
/// `stop()`. Muted and never keeping the display awake. The audio session is left alone: the video has no sound, so a
/// muted player of it never activates the session and never stops the person's music. It also says where the hero
/// lockup is in the film's logo timeline (`logo`), from the player's current item time (which starts again at 0 each
/// loop), read by a periodic observer: never a clock of its own, so pausing keeps the two in step. After a pause the
/// lockup stays fully shown until the loop is next before the takeoff (`OnboardingLogoFollower`).
@MainActor
@Observable
final class StellarLandingLoop {
    /// The player while one is made; nil before the first play and after `stop()`, or when the video isn't in the bundle.
    private(set) var player: AVQueuePlayer?
    /// The hero lockup's phase now: always `.visible` while the film isn't playing.
    private(set) var logo: OnboardingLogoTimeline.Phase = .visible
    /// The video won't play (missing from the bundle, or the looper failed): the backdrop shows the film's still.
    private(set) var failed = false
    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private var looperStatus: NSKeyValueObservation?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var follower: OnboardingLogoFollower

    /// The film it plays.
    let background: OnboardingBackground

    /// How often the logo's phase is read while the film plays: often enough for the redraw to move smoothly. Only a
    /// change of phase redraws anything.
    static let logoInterval = CMTime(value: 1, timescale: 60)

    init(background: OnboardingBackground = .current) {
        self.background = background
        follower = OnboardingLogoFollower(timeline: background.logoTimeline)
    }

    /// Plays from where it rests, making the player first if there is none.
    func play() {
        if player == nil { make() }
        player?.play()
    }

    /// Rests on the frame it shows; the lockup shows fully while it rests, cross-fading from a half-drawn one, and stays
    /// shown after it plays again until the loop is next before the takeoff.
    func pause() {
        player?.pause()
        follower.pause()
        showLockup()
    }

    /// Lets the player and its looper go.
    func stop() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        looperStatus?.invalidate()
        looperStatus = nil
        looper?.disableLooping()
        looper = nil
        player?.removeAllItems()
        player = nil
        follower.reset()
        setLogo(.visible)
    }

    private func make() {
        guard let url = background.film.url else {
            failed = true
            return
        }
        failed = false
        let queue = AVQueuePlayer()
        queue.isMuted = true
        queue.preventsDisplaySleepDuringVideoPlayback = false
        queue.allowsExternalPlayback = false
        let looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(asset: AVURLAsset(url: url)))
        looperStatus = looper.observe(\.status, options: [.initial, .new]) { [weak self] looper, _ in
            let failed = looper.status == .failed
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.looperFailed(failed) } }
        }
        self.looper = looper
        // A film with no logo timeline keeps its lockup shown: nothing to watch.
        if background.logoTimeline != nil {
            timeObserver = queue.addPeriodicTimeObserver(forInterval: Self.logoInterval, queue: .main) { [weak self] time in
                MainActor.assumeIsolated { self?.tick(time) }
            }
        }
        player = queue
    }

    /// The phase for the player's time now: the time observer also fires as playback starts and stops.
    private func tick(_ time: CMTime) {
        guard let player else { return setLogo(.visible) }
        let moving = !failed && player.timeControlStatus == .playing
        let phase = follower.phase(at: time.seconds, moving: moving)
        // Stopping (a stall) shows the lockup as a pause does; the timeline's own changes while it plays are instant (the
        // redraw ends on the still lockup's very drawing).
        if moving { setLogo(phase) } else { showLockup() }
    }

    private func looperFailed(_ failed: Bool) {
        guard failed != self.failed, looper != nil else { return }
        self.failed = failed
        if failed { showLockup() }
    }

    /// Shows the lockup fully, cross-fading from whatever was drawn (`OnboardingHeroLockup`'s transitions).
    private func showLockup() {
        guard logo != .visible else { return }
        withAnimation(.easeOut(duration: showSeconds)) { logo = .visible }
    }

    /// How long the lockup takes to show fully when the film stops, in seconds: the timeline's fade, else 0.3.
    private var showSeconds: Double { background.logoTimeline?.fadeOutSeconds ?? 0.3 }

    /// Sets `logo` only when it changes, so a steady phase redraws nothing.
    private func setLogo(_ phase: OnboardingLogoTimeline.Phase) {
        if logo != phase { logo = phase }
    }
}

/// The hero lockup over the video, in the hero's frame: the still lockup, faded out while the film's takeoff has the
/// meeting point, and drawn back in (`BrandLockupDrawing`, the launch lockup's beats) as the airliner reaches it, from
/// `loop.logo`. Only its look changes: VoiceOver always finds it, with its label, where it is. Its own view, so the
/// phase's changes redraw it alone, never Landing. Both drawings cross-fade when the change is animated (the film
/// stopping mid-redraw); the timeline's own changes while it plays are instant.
struct OnboardingHeroLockup: View {
    let loop: StellarLandingLoop
    let size: CGSize

    var body: some View {
        let phase = loop.logo
        let hidden = phase == .hidden
        ZStack {
            if case .drawing(let progress) = phase {
                let beats = BrandLaunchLockup.beats(at: progress)
                BrandLockupDrawing(size: size, routes: beats.routes, exit: beats.exit, name: beats.name)
                    .transition(.opacity)
            } else {
                OnboardingWordmark(size: size)
                    .opacity(hidden ? 0 : 1)
                    .animation(.easeOut(duration: loop.background.logoTimeline?.fadeOutSeconds ?? 0), value: hidden)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        // One element, on the frame, whatever is drawn in it: hiding the lockup changes only its opacity.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: SupportLinks.name))
        .accessibilityAddTraits(.isHeader)
    }
}

/// The player's layer, aspect-filled into the frame it is given (the video's own aspect, so nothing is cropped
/// twice). `onReady` says whether it has a frame to show.
private struct StellarLandingVideoLayer: UIViewRepresentable {
    let player: AVPlayer
    let onReady: (Bool) -> Void

    func makeUIView(context: Context) -> StellarLandingPlayerView {
        let view = StellarLandingPlayerView()
        view.onReady = onReady
        view.player = player
        return view
    }

    func updateUIView(_ view: StellarLandingPlayerView, context: Context) {
        view.onReady = onReady
        if view.player !== player { view.player = player }
    }

    static func dismantleUIView(_ view: StellarLandingPlayerView, coordinator: ()) {
        view.player = nil
    }
}

/// A view whose layer is an `AVPlayerLayer`, reporting when the layer has a frame ready to show.
private final class StellarLandingPlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var onReady: ((Bool) -> Void)?
    private var readiness: NSKeyValueObservation?

    private var playerLayer: AVPlayerLayer {
        // swiftlint:disable:next force_cast
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        playerLayer.videoGravity = .resizeAspectFill
        readiness = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            DispatchQueue.main.async { self?.onReady?(ready) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used") // not localized: a developer message
    }

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }
}
#endif
