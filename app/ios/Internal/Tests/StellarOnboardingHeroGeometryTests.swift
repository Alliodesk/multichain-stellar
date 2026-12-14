// Onboarding's match cut (`OnboardingHeroGeometry`): on every iPhone size the video covers the screen, its meeting
// point lands at the same fraction of the screen, and the lockup is centred on the video at 60% of its drawn width,
// just below the meeting point; Landing's column over it keeps the lockup still and the doors pinned; and the launch
// stage and Landing both take the lockup's frame from the one helper. Which film plays (`OnboardingBackground`): both
// films' files are in the bundle, and the lockup makes way for Background 2's takeoff on its timeline, never while the
// film isn't playing.
@testable import Alliodesk
import SwiftUI
import UIKit
import XCTest

@MainActor
final class StellarOnboardingHeroGeometryTests: XCTestCase {
    /// iPhone 16 (393 × 852), iPhone SE (375 × 667) and iPhone 17 Pro Max (440 × 956): a screen as tall as the video's
    /// aspect, a wider one and a taller one.
    private let screens = [CGSize(width: 393, height: 852), CGSize(width: 375, height: 667), CGSize(width: 440, height: 956)]
    private let accuracy: CGFloat = 0.0001

    func testTheVideoCoversEveryScreen() {
        for screen in screens {
            let hero = OnboardingHeroGeometry(screen: screen)
            let name = "\(screen)"
            XCTAssertLessThanOrEqual(hero.video.minX, accuracy, name)
            XCTAssertLessThanOrEqual(hero.video.minY, accuracy, name)
            XCTAssertGreaterThanOrEqual(hero.video.maxX, screen.width - accuracy, name)
            XCTAssertGreaterThanOrEqual(hero.video.maxY, screen.height - accuracy, name)
            // Aspect fill: the video keeps its own aspect, and one side meets the screen's exactly.
            XCTAssertEqual(hero.video.width / hero.video.height, 1080.0 / 2340.0, accuracy: accuracy, name)
            XCTAssertTrue(abs(hero.video.width - screen.width) < accuracy || abs(hero.video.height - screen.height) < accuracy, name)
        }
    }

    func testTheMeetingPointLandsAtTheSameFractionOfTheScreen() {
        for screen in screens {
            let hero = OnboardingHeroGeometry(screen: screen)
            let onVideo = hero.videoFraction(atScreen: CGPoint(x: 0.5, y: 0.355))
            XCTAssertEqual(onVideo.x, 0.5, accuracy: accuracy, "\(screen)")
            XCTAssertEqual(onVideo.y, 0.355, accuracy: accuracy, "\(screen)")
            // The same point, in points.
            XCTAssertEqual(hero.video.minX + 0.5 * hero.video.width, 0.5 * screen.width, accuracy: accuracy, "\(screen)")
            XCTAssertEqual(hero.video.minY + 0.355 * hero.video.height, 0.355 * screen.height, accuracy: accuracy, "\(screen)")
        }
    }

    func testTheLockupIsCentredAt60PercentOfTheVideoJustBelowTheMeetingPoint() {
        for screen in screens {
            let hero = OnboardingHeroGeometry(screen: screen)
            let name = "\(screen)"
            XCTAssertEqual(hero.lockup.width, 0.60 * hero.video.width, accuracy: accuracy, name)
            XCTAssertEqual(hero.lockup.midX, hero.video.midX, accuracy: accuracy, name)
            XCTAssertEqual(hero.lockup.midX, screen.width / 2, accuracy: accuracy, "centred on the screen too")
            XCTAssertEqual(hero.lockup.midY, hero.video.minY + 0.462 * hero.video.height, accuracy: accuracy, name)
            XCTAssertEqual(hero.lockup.height / hero.lockup.width, 51.12 / 285.59, accuracy: accuracy, "the artwork's own aspect")
            XCTAssertGreaterThan(hero.lockup.minY, hero.video.minY + 0.355 * hero.video.height, "under the meeting point")
            XCTAssertGreaterThan(hero.scrimTop, hero.lockup.maxY, "the scrim starts below the lockup")
        }
    }

    /// A view inside the safe area sees the same lockup, moved by the insets: the launch stage and Landing both use it.
    func testTheSafeAreaViewSeesTheSameLockup() {
        let insets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        let safe = OnboardingHeroGeometry(safeAreaSize: CGSize(width: 393, height: 852 - 59 - 34), insets: insets)
        let full = OnboardingHeroGeometry(screen: CGSize(width: 393, height: 852))
        XCTAssertEqual(safe, full)
        XCTAssertEqual(safe.lockup(inSafeArea: insets), full.lockup.offsetBy(dx: 0, dy: -59))
    }

    /// At the accessibility text sizes Landing shows its column with no video, its wordmark 156 × 40 centred 16 pt under
    /// the safe area's top: the launch lockup ends there, so it doesn't jump to the top as launch fades out.
    func testTheLaunchLockupAtAccessibilitySizesIsTheColumnsWordmark() {
        let insets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        let size = CGSize(width: 393, height: 852 - 59 - 34)
        let large = OnboardingHeroGeometry.launchLockup(safeAreaSize: size, insets: insets, accessibilitySize: true)
        // Centred to the half point, as the column's VStack centres it (393 − 156 is odd).
        XCTAssertEqual(large, CGRect(x: CGFloat(393 - 156) / 2, y: 16, width: 156, height: 40))
        XCTAssertEqual(large.minX, 118.5)
        XCTAssertEqual(large.size, OnboardingLayout.wordmark)
        XCTAssertEqual(large.minY, OnboardingLayout.wordmarkTop)
        let regular = OnboardingHeroGeometry.launchLockup(safeAreaSize: size, insets: insets, accessibilitySize: false)
        XCTAssertEqual(regular, OnboardingHeroGeometry(safeAreaSize: size, insets: insets).lockup(inSafeArea: insets))
    }

    /// The launch stage and Landing's column take the lockup's frame from the helper, the launch lockup at its size.
    func testTheLaunchStageAndLandingShareTheFrame() throws {
        let container = Self.squeezed(try Self.source("DyorHQ/Lite/Onboarding/StellarOnboardingView.swift"))
        XCTAssertTrue(container.contains("let lockup = OnboardingHeroGeometry.launchLockup(safeAreaSize: proxy.size, insets: proxy.safeAreaInsets, accessibilitySize: dynamicTypeSize.isAccessibilitySize)"))
        XCTAssertTrue(container.contains("BrandLaunchLockup(size: lockup.size) { wordmarkSettled = true }"))
        XCTAssertTrue(container.contains("OnboardingWordmark(size: lockup.size) .opacity(wordmarkShown ? 1 : 0)"), "the still lockup under Reduce Motion")
        XCTAssertTrue(container.contains(".position(x: lockup.midX, y: lockup.midY)"))
        let landing = Self.squeezed(try Self.source("DyorHQ/Lite/Onboarding/Landing/StellarLandingView.swift"))
        XCTAssertTrue(landing.contains("let lockup = OnboardingHeroGeometry(safeAreaSize: geometry.size, insets: geometry.safeAreaInsets) .lockup(inSafeArea: geometry.safeAreaInsets)"))
        XCTAssertTrue(landing.contains("heroWordmark(size: lockup.size)"))
        XCTAssertTrue(landing.contains("OnboardingHeroLockup(loop: heroLoop, size: size) .overlay {"))
        XCTAssertTrue(landing.contains(".accessibilityFocused($focus, equals: .wordmark) }"), "VoiceOver lands on the hero lockup")
        XCTAssertTrue(landing.contains("StellarLandingBackdrop(covered: !path.isEmpty || sheetOpen, fadesIn: playsEntrance,"))
        XCTAssertTrue(landing.contains("loop: heroLoop)"), "the backdrop plays Landing's own player, which the lockup follows")
        XCTAssertTrue(landing.contains("shift: scrollShift"), "the backdrop follows the column when it scrolls")
        XCTAssertFalse(landing.contains("StellarTrailHero("), "no trail hero over the video")
    }

    // MARK: - Landing's column over the video

    /// A 393 × 852 iPhone at the default text size: the safe area runs from 59 to 818, a 759 pt viewport.
    private let viewport: CGFloat = 759
    private var lockup: CGRect {
        OnboardingHeroGeometry(screen: CGSize(width: 393, height: 852)).lockup.offsetBy(dx: 0, dy: -59)
    }

    /// Four doors (244 pt with their gaps), 4 pt, More options (44): the doors end at the viewport's bottom, the
    /// tagline sits 16 pt under the lockup, the network line 8 pt under the safe area's top, nothing scrolls.
    func testFourDoorsAndTheTaglineFit() {
        let column = StellarLandingColumn(viewport: viewport, lockup: lockup, headline: 25, bottom: 292)
        XCTAssertEqual(column.networkY, 8)
        XCTAssertEqual(column.lockup, lockup, "the lockup never moves")
        XCTAssertEqual(column.headlineY, (lockup.maxY + 16).rounded())
        XCTAssertTrue(column.showsHeadline)
        XCTAssertEqual(column.bottomY, viewport - 292)
        XCTAssertEqual(column.height, viewport, "nothing scrolls")
    }

    /// An error card above the doors: the doors stay where they are, the tagline goes once it no longer ends 24 pt
    /// above the group, the lockup stays, and nothing scrolls while the lockup still ends 12 pt above it.
    func testAnErrorHidesTheTaglineAndTheDoorsStay() {
        let idle = StellarLandingColumn(viewport: viewport, lockup: lockup, headline: 25, bottom: 292)
        let failed = StellarLandingColumn(viewport: viewport, lockup: lockup, headline: 25, bottom: 292 + 92)
        XCTAssertFalse(failed.showsHeadline)
        XCTAssertEqual(failed.bottomY + 92, idle.bottomY, "the doors don't move")
        XCTAssertEqual(failed.lockup, idle.lockup)
        XCTAssertEqual(failed.height, viewport)
    }

    /// Taller than the screen (a small iPhone with an error card): the column grows and scrolls, the doors last, 12 pt
    /// under the lockup.
    func testATallColumnScrollsWithTheDoorsLast() {
        let tall = StellarLandingColumn(viewport: viewport, lockup: lockup, headline: 25, bottom: 500)
        XCTAssertFalse(tall.showsHeadline)
        XCTAssertGreaterThan(tall.height, viewport)
        XCTAssertEqual(tall.height, (lockup.maxY + 12 + 500).rounded(.up))
        XCTAssertEqual(tall.bottomY, tall.height - 500)
    }

    // MARK: - A small iPhone, and what the backdrop does for the text over it

    /// An iPhone SE (375 × 667, 20 pt status bar, no home indicator) with four doors and the waiting line (30 pt with
    /// its gap): the column is taller than its 647 pt viewport and, anchored at its bottom, scrolls up by the
    /// difference. The backdrop moved up as far keeps the lockup on the video's meeting point, still covers the screen,
    /// and its scrim is at full strength above the waiting line.
    func testOnASmallIPhoneTheBackdropFollowsTheScrolledColumn() {
        let screen = CGSize(width: 375, height: 667)
        let insets = EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)
        let viewport: CGFloat = 647
        let hero = OnboardingHeroGeometry(screen: screen)
        let lockup = hero.lockup(inSafeArea: insets)
        let resting = StellarLandingColumn(viewport: viewport, lockup: lockup, headline: 25, bottom: 292)
        XCTAssertEqual(resting.height, viewport, "at rest nothing scrolls")
        let waiting = StellarLandingColumn(viewport: viewport, lockup: lockup, headline: 25, bottom: 292 + 30)
        let overflow = waiting.height - viewport
        XCTAssertGreaterThan(overflow, 0, "the waiting line makes it scroll")
        // Scrolled to its bottom: the lockup is `overflow` higher on screen, and so is the backdrop's.
        let shifted = hero.shifted(by: overflow)
        let onScreen = waiting.lockup.offsetBy(dx: insets.leading, dy: insets.top - overflow)
        XCTAssertEqual(shifted.lockup.minY, onScreen.minY, accuracy: accuracy)
        XCTAssertEqual(shifted.lockup.midX, onScreen.midX, accuracy: accuracy)
        XCTAssertEqual(shifted.lockup.minY - shifted.video.minY, hero.lockup.minY - hero.video.minY, accuracy: accuracy,
                       "the lockup keeps its place on the video")
        XCTAssertLessThanOrEqual(shifted.video.minY, 0)
        XCTAssertGreaterThanOrEqual(shifted.video.maxY, screen.height, "the screen is still covered")
        // The slot (the waiting line) is the bottom group's top.
        let slotTop = waiting.bottomY + insets.top - overflow
        let scrim = shifted.scrimTop(bottomGroupTop: slotTop)
        XCTAssertLessThanOrEqual(scrim + OnboardingHeroGeometry.scrimEdge, slotTop - OnboardingHeroGeometry.scrimLead,
                                 "full strength above the waiting line")
        XCTAssertLessThan(scrim, shifted.scrimTop, "higher than the scrim's own start")
    }

    /// A 402 × 874 iPhone with four doors and the waiting line: the scrim grows upward to sit under the line.
    func testTheScrimGrowsUpwardWithTheBottomGroup() {
        let hero = OnboardingHeroGeometry(screen: CGSize(width: 402, height: 874))
        let insets = EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
        let column = StellarLandingColumn(viewport: 874 - 62 - 34, lockup: hero.lockup(inSafeArea: insets), headline: 25,
                                          bottom: 292 + 48)
        let groupTop = column.bottomY + insets.top
        XCTAssertLessThanOrEqual(hero.scrimTop(bottomGroupTop: groupTop) + OnboardingHeroGeometry.scrimEdge,
                                 groupTop - OnboardingHeroGeometry.scrimLead)
        // At rest, far below, the scrim starts where the design puts it.
        XCTAssertEqual(hero.scrimTop(bottomGroupTop: 10_000), hero.scrimTop)
    }

    /// The top shade reaches past the network line's target, and the tagline band covers the tagline and starts below
    /// the lockup, so the logo itself stays on the video.
    func testTheShadesCoverTheNetworkLineAndTheTagline() {
        let screen = CGSize(width: 393, height: 852)
        let insets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        let hero = OnboardingHeroGeometry(screen: screen)
        let column = StellarLandingColumn(viewport: viewport, lockup: hero.lockup(inSafeArea: insets), headline: 25, bottom: 292)
        let networkBottom = insets.top + column.networkY + OnboardingLayout.touchTarget
        XCTAssertGreaterThan(OnboardingHeroGeometry.topShadeHeight(safeTop: insets.top), networkBottom)
        let taglineTop = column.headlineY + insets.top
        let band = hero.taglineBand(taglineBottom: taglineTop + 25)
        XCTAssertGreaterThan(band.lowerBound, hero.lockup.maxY)
        XCTAssertLessThanOrEqual(band.lowerBound, taglineTop)
        XCTAssertGreaterThanOrEqual(band.upperBound, taglineTop + 25)
    }

    // MARK: - Which film plays, and the lockup's timeline

    /// Background 2 plays, and Background 1 stays in the app to switch back to: every file of both films is bundled.
    func testBothFilmsResolveInTheBundle() throws {
        XCTAssertEqual(OnboardingBackground.current, .one, "the owner chose Background 1 (build 38)")
        XCTAssertEqual(OnboardingBackground.allCases, [.one, .two])
        for background in OnboardingBackground.allCases {
            let name = "\(background)"
            for file in [background.film, background.firstFrame, background.still] {
                let url = try XCTUnwrap(file.url, "\(name): \(file.name).\(file.ext) is in the bundle")
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), name)
            }
            XCTAssertEqual(background.film.ext, "mp4", name)
            for file in [background.firstFrame, background.still] {
                let image = try XCTUnwrap(file.url.flatMap { UIImage(contentsOfFile: $0.path) }, "\(name): \(file.name)")
                XCTAssertEqual(image.size.width * image.scale, OnboardingHeroGeometry.videoSize.width, "\(name): the video's size")
                XCTAssertEqual(image.size.height * image.scale, OnboardingHeroGeometry.videoSize.height, "\(name): the video's size")
            }
        }
        XCTAssertEqual(OnboardingBackground.one.film.name, "onboarding-loop-1")
        XCTAssertEqual(OnboardingBackground.one.firstFrame, OnboardingBackground.one.still, "Background 1's still is its first frame")
        XCTAssertEqual(OnboardingBackground.two.film.name, "onboarding-loop-2")
        XCTAssertEqual(OnboardingBackground.two.firstFrame.name, "onboarding-first-2")
        XCTAssertEqual(OnboardingBackground.two.still.name, "onboarding-still-2", "its last frame, where the video doesn't play")
    }

    /// Background 1 keeps its lockup on screen throughout and asks no credit; Background 2 has the takeoff timeline and
    /// credits NASA's footage.
    func testEachFilmsTimelineAndCredit() {
        XCTAssertNil(OnboardingBackground.one.logoTimeline)
        XCTAssertNil(OnboardingBackground.one.footageCredit)
        for seconds in stride(from: 0.0, through: 25, by: 0.1) {
            XCTAssertEqual(OnboardingBackground.one.logoPhase(at: seconds, moving: true), .visible, "Background 1 at \(seconds) s")
        }
        XCTAssertEqual(OnboardingBackground.two.logoTimeline, .background2)
        XCTAssertNotNil(OnboardingBackground.two.footageCredit)
        let timeline = OnboardingLogoTimeline.background2
        XCTAssertEqual(timeline.hidesAt, 19.5)
        XCTAssertEqual(timeline.fadeOutSeconds, 0.3)
        XCTAssertEqual(timeline.drawsAt, 22.9)
        XCTAssertEqual(timeline.drawEndsAt, 24.6)
        XCTAssertEqual(timeline.loopLength, 25)
    }

    /// Background 2 while it plays: shown until the takeoff (19.5 s), hidden through it, drawing from 22.9 s to 24.6 s,
    /// then shown again to the loop's end and from its start.
    func testBackground2sLogoTimeline() throws {
        let two = OnboardingBackground.two
        XCTAssertEqual(two.logoPhase(at: 0.0, moving: true), .visible, "the loop's start")
        XCTAssertEqual(two.logoPhase(at: 19.4, moving: true), .visible, "just before the takeoff")
        XCTAssertEqual(two.logoPhase(at: 19.5, moving: true), .hidden, "the takeoff starts")
        XCTAssertEqual(two.logoPhase(at: 19.6, moving: true), .hidden)
        XCTAssertEqual(two.logoPhase(at: 22.8, moving: true), .hidden, "just before the redraw")
        XCTAssertEqual(two.logoPhase(at: 22.9, moving: true), .drawing(0))
        guard case .drawing(let progress) = two.logoPhase(at: 23.5, moving: true) else {
            return XCTFail("drawing at 23.5 s")
        }
        XCTAssertEqual(progress, 0.6 / 1.7, accuracy: 0.0001)
        XCTAssertEqual(two.logoPhase(at: 24.6, moving: true), .visible, "the redraw holds")
        XCTAssertEqual(two.logoPhase(at: 24.9, moving: true), .visible)
        // A time past the loop's length is taken into the loop.
        XCTAssertEqual(two.logoPhase(at: 25.0, moving: true), .visible)
        XCTAssertEqual(two.logoPhase(at: 44.6, moving: true), .hidden, "19.6 s into the second loop")
        XCTAssertEqual(two.logoPhase(at: .nan, moving: true), .visible)
    }

    /// While the film isn't playing (paused, covered, before its first frame, Reduce Motion, Low Power Mode, a load
    /// failure) the lockup is always shown, whatever the time.
    func testTheLockupIsAlwaysShownWhileTheFilmIsntPlaying() {
        for seconds in [0.0, 19.4, 19.6, 21, 22.8, 23.5, 24.5, 24.9] {
            XCTAssertEqual(OnboardingLogoTimeline.background2.phase(at: seconds, moving: false), .visible, "\(seconds) s")
            XCTAssertEqual(OnboardingBackground.two.logoPhase(at: seconds, moving: false), .visible, "\(seconds) s")
        }
    }

    /// The redraw plays the launch lockup's beats stretched over its length: nothing drawn at its start, the whole
    /// lockup at its end, the routes before the leaving line, the name last.
    func testTheRedrawPlaysTheLaunchLockupsBeats() {
        let start = BrandLaunchLockup.beats(at: 0)
        XCTAssertEqual(start.routes, 0, accuracy: 0.0001)
        XCTAssertEqual(start.exit, 0, accuracy: 0.0001)
        XCTAssertEqual(start.name, 0, accuracy: 0.0001)
        let end = BrandLaunchLockup.beats(at: 1)
        XCTAssertEqual(end.routes, 1, accuracy: 0.0001)
        XCTAssertEqual(end.exit, 1, accuracy: 0.0001)
        XCTAssertEqual(end.name, 1, accuracy: 0.0001)
        let early = BrandLaunchLockup.beats(at: 0.3)
        XCTAssertGreaterThan(early.routes, 0)
        XCTAssertEqual(early.exit, 0, accuracy: 0.0001, "the line leaves once the routes have nearly met")
        XCTAssertEqual(early.name, 0, accuracy: 0.0001)
        let late = BrandLaunchLockup.beats(at: 0.8)
        XCTAssertEqual(late.routes, 1, accuracy: 0.0001)
        XCTAssertEqual(late.exit, 1, accuracy: 0.0001)
        XCTAssertGreaterThan(late.name, 0)
        XCTAssertLessThan(late.name, 1)
        XCTAssertEqual(BrandLaunchLockup.Beat.total, 0.78, accuracy: 0.0001, "the launch lockup's own length is unchanged")
    }

    /// The hero lockup changes only its look: one accessibility element with the name, on its frame, while hidden too.
    func testTheHeroLockupStaysOneAccessibilityElement() throws {
        let backdrop = Self.squeezed(try Self.source("DyorHQ/Lite/Onboarding/Landing/StellarLandingBackdrop.swift"))
        XCTAssertTrue(backdrop.contains("OnboardingWordmark(size: size) .opacity(hidden ? 0 : 1)"), "hidden by opacity, never removed")
        XCTAssertTrue(backdrop.contains(".accessibilityElement(children: .ignore) .accessibilityLabel(Text(verbatim: SupportLinks.name)) .accessibilityAddTraits(.isHeader)"))
        XCTAssertTrue(backdrop.contains("queue.addPeriodicTimeObserver(forInterval: Self.logoInterval, queue: .main)"),
                      "from the player's time, never a clock of its own")
    }

    /// After the film stops (a pause, More options, Control Center, a stall) the lockup is shown, and it stays shown
    /// once the film moves again until the loop is next before the takeoff: a resume inside the takeoff or the redraw
    /// never jumps into a hidden or half-drawn lockup.
    func testAPauseHoldsTheLockupShownUntilTheNextLoop() {
        var follower = OnboardingLogoFollower(timeline: .background2)
        XCTAssertEqual(follower.phase(at: 0, moving: false), .visible, "before the first frame")
        XCTAssertEqual(follower.phase(at: 0.1, moving: true), .visible, "playing from the start lets go at once")
        XCTAssertFalse(follower.held)
        guard case .drawing = follower.phase(at: 23.5, moving: true) else { return XCTFail("drawing at 23.5 s") }
        follower.pause()
        XCTAssertEqual(follower.phase(at: 23.5, moving: false), .visible, "paused mid-redraw")
        XCTAssertEqual(follower.phase(at: 23.6, moving: true), .visible, "resumed mid-redraw: still the full lockup")
        XCTAssertEqual(follower.phase(at: 24.0, moving: true), .visible)
        XCTAssertEqual(follower.phase(at: 24.9, moving: true), .visible)
        XCTAssertEqual(follower.phase(at: 0.2, moving: true), .visible, "the next loop")
        XCTAssertFalse(follower.held, "let go before the takeoff")
        XCTAssertEqual(follower.phase(at: 19.6, moving: true), .hidden, "the next takeoff plays as usual")
        // Resumed in the takeoff: shown through it and the redraw.
        XCTAssertEqual(follower.phase(at: 20.0, moving: false), .visible, "a stall holds it as a pause does")
        XCTAssertEqual(follower.phase(at: 20.1, moving: true), .visible)
        XCTAssertEqual(follower.phase(at: 23.0, moving: true), .visible)
        // Paused before the takeoff: nothing changes once it plays again.
        follower.pause()
        XCTAssertEqual(follower.phase(at: 5, moving: true), .visible)
        XCTAssertFalse(follower.held)
        XCTAssertEqual(follower.phase(at: 19.6, moving: true), .hidden)
        // Let go: the next player starts with nothing held.
        follower.pause()
        follower.reset()
        XCTAssertFalse(follower.held)
        XCTAssertEqual(follower.phase(at: 20, moving: true), .hidden)
        // No timeline: always shown.
        var none = OnboardingLogoFollower(timeline: nil)
        XCTAssertEqual(none.phase(at: 20, moving: true), .visible)
    }

    /// The loop follows the timeline through the follower, cross-fades to the full lockup when the film stops, and lets
    /// the player go when Landing leaves for good (a pushed form or More options only rests it in the backdrop).
    func testTheLoopHoldsTheLockupAndIsLetGo() throws {
        let backdrop = Self.squeezed(try Self.source("DyorHQ/Lite/Onboarding/Landing/StellarLandingBackdrop.swift"))
        XCTAssertTrue(backdrop.contains("let phase = follower.phase(at: time.seconds, moving: moving)"))
        XCTAssertTrue(backdrop.contains("player?.pause() follower.pause() showLockup()"))
        XCTAssertTrue(backdrop.contains("withAnimation(.easeOut(duration: showSeconds)) { logo = .visible }"))
        XCTAssertTrue(backdrop.contains("BrandLockupDrawing(size: size, routes: beats.routes, exit: beats.exit, name: beats.name) .transition(.opacity)"),
                      "the half-drawn lockup cross-fades to the full one")
        XCTAssertTrue(backdrop.contains("if moves, !loop.failed, let player = loop.player {"), "a failed looper's last frame never covers the still")
        XCTAssertTrue(backdrop.contains("if failed { frameReady = false }"))
        XCTAssertTrue(backdrop.contains("withAnimation(.easeOut(duration: Self.frameSwapSeconds)) { frameReady = ready }"),
                      "the poster dissolves into the video")
        let landing = Self.squeezed(try Self.source("DyorHQ/Lite/Onboarding/Landing/StellarLandingView.swift"))
        XCTAssertTrue(landing.contains(".onDisappear { slowTask?.cancel() heroLoop.stop() }"), "Landing leaving lets the player go")
    }

    /// From launch, the launch lockup's look (the system's appearance) lies over the hero lockup and fades out with the
    /// backdrop's own fade-in: in Light mode the logo turns from navy to its look over the film only as fast as the light
    /// canvas turns to the film.
    func testTheLaunchLookFadesWithTheBackdrop() throws {
        XCTAssertEqual(StellarLandingBackdrop.fadeSeconds, 0.4)
        let backdrop = Self.squeezed(try Self.source("DyorHQ/Lite/Onboarding/Landing/StellarLandingBackdrop.swift"))
        XCTAssertTrue(backdrop.contains("static let fadeIn = Animation.easeOut(duration: fadeSeconds)"))
        XCTAssertTrue(backdrop.contains("withAnimation(Self.fadeIn) { shown = true }"))
        let landing = Self.squeezed(try Self.source("DyorHQ/Lite/Onboarding/Landing/StellarLandingView.swift"))
        XCTAssertTrue(landing.contains("_launchLook = State(initialValue: playsEntrance)"), "only from launch")
        XCTAssertTrue(landing.contains("OnboardingWordmark(size: size) .environment(\\.colorScheme, systemScheme) .opacity(launchLook ? 1 : 0)"))
        XCTAssertTrue(landing.contains(".allowsHitTesting(false) .accessibilityHidden(true)"), "VoiceOver finds the hero lockup alone")
        XCTAssertTrue(landing.contains("withAnimation(StellarLandingBackdrop.fadeIn) { launchLook = false }"), "the same fade as the backdrop's")
        XCTAssertTrue(landing.contains(".environment(\\.colorScheme, .dark)"), "the column over the video stays dark")
    }

    // MARK: - Helpers

    /// A source file of this checkout, from the `ios` folder.
    private static func source(_ path: String) throws -> String {
        var ios = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { ios.deleteLastPathComponent() } // StellarOnboardingHeroGeometryTests.swift → Tests → Internal → ios
        return try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
    }

    /// `text` with every run of blanks and line breaks made one space, and none at either end.
    private static func squeezed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
