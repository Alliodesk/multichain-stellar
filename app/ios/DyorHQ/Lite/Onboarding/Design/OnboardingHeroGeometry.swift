// The match cut between onboarding's launch lockup and Landing's video: where the looping video is drawn, where the
// lockup sits on it, and the veil and scrim over it. The video was rendered so every shot's routes meet at one point,
// with the lockup just below it, so the routes of every shot run into the logo; the launch stage draws its lockup in
// the same frame, so the logo never moves when launch fades over Landing. One place for both. Internal builds only
// (STELLAR_LITE).
#if STELLAR_LITE
import SwiftUI

/// Where Landing's video and the lockup go on a screen of a given size, in the screen's own coordinates (its top
/// leading corner, safe areas ignored). The video fills the screen (aspect fill) and is cropped so its meeting point
/// lands at the same fraction of the screen as of the video; the lockup is 60% of the drawn video's width, centred on
/// it, its centre at the design's height on the video. Pure, so a test pins it on every screen size.
struct OnboardingHeroGeometry: Equatable {
    /// The video's pixel size: every film's (`OnboardingBackground`), its first frame's and its still's.
    static let videoSize = CGSize(width: 1080, height: 2340)
    /// Where every shot's routes meet, as a fraction of the video's width and height.
    static let meetingPoint = CGPoint(x: 0.5, y: 0.355)
    /// The lockup's width as a fraction of the drawn video's width.
    static let lockupWidthShare: CGFloat = 0.60
    /// The lockup's vertical centre as a fraction of the drawn video's height, just below the meeting point.
    static let lockupCentreShare: CGFloat = 0.462
    /// The lockup artwork's height over its width (its SVG's viewBox).
    static let lockupAspect: CGFloat = BrandRail.viewBox.height / BrandRail.viewBox.width

    /// The screen it was made for.
    let screen: CGSize
    /// The video's drawn frame: at least the screen in both directions, so the screen is always covered.
    let video: CGRect
    /// The lockup's frame.
    let lockup: CGRect

    init(screen: CGSize) {
        self.screen = screen
        let source = Self.videoSize
        let scale = max(screen.width / source.width, screen.height / source.height)
        let drawn = CGSize(width: source.width * scale, height: source.height * scale)
        // The meeting point at the same fraction of the screen as of the video. Since the drawn video is at least the
        // screen's size, each origin lies between (screen - drawn) and 0, so no edge of the screen is ever uncovered.
        let point = Self.meetingPoint
        let video = CGRect(x: point.x * (screen.width - drawn.width), y: point.y * (screen.height - drawn.height),
                           width: drawn.width, height: drawn.height)
        self.video = video
        let width = video.width * Self.lockupWidthShare
        let height = width * Self.lockupAspect
        lockup = CGRect(x: video.midX - width / 2, y: video.minY + video.height * Self.lockupCentreShare - height / 2,
                        width: width, height: height)
    }

    private init(screen: CGSize, video: CGRect, lockup: CGRect) {
        self.screen = screen
        self.video = video
        self.lockup = lockup
    }

    /// For a view laid out inside the safe area: the whole screen is its size plus the insets around it.
    init(safeAreaSize size: CGSize, insets: EdgeInsets) {
        self.init(screen: CGSize(width: size.width + insets.leading + insets.trailing,
                                 height: size.height + insets.top + insets.bottom))
    }

    /// The lockup's frame in the coordinates of a view laid out inside the safe area these `insets` leave.
    func lockup(inSafeArea insets: EdgeInsets) -> CGRect {
        lockup.offsetBy(dx: -insets.leading, dy: -insets.top)
    }

    /// The video and the lockup moved up by `shift` points, the screen staying put: where they are while Landing's
    /// column is scrolled that far (an error card or the waiting line on a small iPhone), so the logo stays on the
    /// video's meeting point as both move together. The drawn video reaches past the screen where it is cropped, and
    /// the scrim, drawn to the screen's bottom, covers whatever a long scroll leaves below it.
    func shifted(by shift: CGFloat) -> OnboardingHeroGeometry {
        OnboardingHeroGeometry(screen: screen, video: video.offsetBy(dx: 0, dy: -shift), lockup: lockup.offsetBy(dx: 0, dy: -shift))
    }

    /// The launch stage's lockup frame, in the coordinates of a view laid out inside the safe area: the hero's lockup,
    /// where Landing keeps it over the video; at the accessibility text sizes, where Landing's column (no video) keeps
    /// its wordmark, 156 × 40 centred, `OnboardingLayout.wordmarkTop` below the safe area's top. Either way the logo
    /// never moves when launch fades over Landing.
    static func launchLockup(safeAreaSize size: CGSize, insets: EdgeInsets, accessibilitySize: Bool) -> CGRect {
        guard !accessibilitySize else {
            let mark = OnboardingLayout.wordmark
            return CGRect(x: (size.width - mark.width) / 2, y: OnboardingLayout.wordmarkTop, width: mark.width, height: mark.height)
        }
        return OnboardingHeroGeometry(safeAreaSize: size, insets: insets).lockup(inSafeArea: insets)
    }

    /// Where the screen's point at `fraction` (0 to 1 each way) is on the video, as a fraction of the video: what the
    /// match cut keeps equal at the meeting point.
    func videoFraction(atScreen fraction: CGPoint) -> CGPoint {
        CGPoint(x: (fraction.x * screen.width - video.minX) / video.width,
                y: (fraction.y * screen.height - video.minY) / video.height)
    }

    // MARK: - Over the video

    /// Midnight, the brand's darkest blue (#0C1C35): the veil's and the scrim's colour.
    static let midnight = Color(.sRGB, red: 0x0C / 255, green: 0x1C / 255, blue: 0x35 / 255)
    /// The flat veil over the whole frame.
    static let veilOpacity = 0.20
    /// The lower scrim: from this fraction of the drawn video's height to the bottom, at this opacity, its top edge
    /// fading in over `scrimEdge` points.
    static let scrimShare: CGFloat = 0.585
    static let scrimOpacity = 0.86
    static let scrimEdge: CGFloat = 30

    /// How far above the bottom group (the slot above the doors, the doors, More options) the scrim is at full strength.
    static let scrimLead: CGFloat = 8

    /// Where the scrim starts, in the screen's coordinates: it fades in from nothing here to full strength `scrimEdge`
    /// points below.
    var scrimTop: CGFloat {
        video.minY + video.height * Self.scrimShare
    }

    /// Where the scrim starts over Landing's content: at `scrimTop`, or higher when the bottom group (its top at
    /// `bottomGroupTop`, in the screen's coordinates) reaches above it, so the scrim is at full strength `scrimLead`
    /// points above the group and every text in it (the waiting line, an error card) sits on it.
    func scrimTop(bottomGroupTop: CGFloat) -> CGFloat {
        min(scrimTop, bottomGroupTop - Self.scrimEdge - Self.scrimLead)
    }

    /// The top shade, for the status bar and the network line, which sit on the veil alone: Midnight at this opacity at
    /// the screen's top, fading to nothing `topShadeReach` points below the safe area's top (the network line's 8 pt,
    /// its 44 pt target and 24 pt more). Over the 20% veil, light text there stays readable on the brightest shots.
    static let topShadeOpacity = 0.5
    static let topShadeReach: CGFloat = 76

    /// The top shade's height, from the screen's top, under a safe area that starts `safeTop` points down.
    static func topShadeHeight(safeTop: CGFloat) -> CGFloat {
        safeTop + topShadeReach
    }

    /// The tagline band: Midnight at this opacity (about half, with the veil) from `taglineBandGap` under the lockup to
    /// `taglineBandGap` × 4 under the tagline, its edges fading out over `taglineBandFeather` points beyond that, so
    /// the white tagline reads over the bright shots while the lockup stays on the video itself.
    static let taglineBandOpacity = 0.35
    static let taglineBandGap: CGFloat = 4
    static let taglineBandFeather: CGFloat = 24

    /// The tagline band's full-strength span, in the screen's coordinates, for a tagline ending at `taglineBottom`.
    func taglineBand(taglineBottom: CGFloat) -> ClosedRange<CGFloat> {
        let top = lockup.maxY + Self.taglineBandGap
        return top...max(top, taglineBottom + 4 * Self.taglineBandGap)
    }
}
#endif
