// Which film plays behind Landing, and what goes with it: its files, the picture shown before its first frame, the
// still shown where it doesn't play, when the hero lockup makes way for it, and the credit its footage asks for. Both
// films share one geometry (`OnboardingHeroGeometry`): 1080 × 2340, the meeting point at (0.5, 0.355), the lockup's
// centre at 0.462 and its width 0.60 of the video's. Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import Foundation
import SwiftUI

/// The film behind Landing. Switching films is one word: set `current` to `.one` to bring Background 1 back.
enum OnboardingBackground: CaseIterable, Equatable {
    /// Background 1: the rendered routes film. The lockup stays on screen all the way through.
    case one
    /// Background 2: real footage. Its last shot is an airliner taking off toward the meeting point, so the lockup makes
    /// way for it and draws itself back in as the airliner reaches it (`OnboardingLogoTimeline.background2`).
    case two

    /// The film Landing plays. Change `.two` to `.one` to switch back to Background 1: nothing else needs to change.
    static let current: OnboardingBackground = .one

    /// A file in the app's bundle (Internal/Resources/Onboarding).
    struct File: Equatable {
        let name: String
        let ext: String

        var url: URL? { Bundle.main.url(forResource: name, withExtension: ext) }
    }

    /// The looping video.
    var film: File {
        switch self {
        case .one: File(name: "onboarding-loop-1", ext: "mp4") // not localized: a bundled file's name
        case .two: File(name: "onboarding-loop-2", ext: "mp4") // not localized: a bundled file's name
        }
    }

    /// The video's own first frame, shown until the player has drawn it, so nothing jumps when the video takes over.
    var firstFrame: File {
        switch self {
        case .one: File(name: "onboarding-poster-1", ext: "jpg") // not localized: a bundled file's name
        case .two: File(name: "onboarding-first-2", ext: "jpg") // not localized: a bundled file's name
        }
    }

    /// The still shown where the video doesn't play: Reduce Motion, Low Power Mode, a video that won't load. Background
    /// 1 uses its first frame; Background 2 its last (the airliner small at the meeting point, under the lockup).
    var still: File {
        switch self {
        case .one: File(name: "onboarding-poster-1", ext: "jpg") // not localized: a bundled file's name
        case .two: File(name: "onboarding-still-2", ext: "jpg") // not localized: a bundled file's name
        }
    }

    /// When the hero lockup makes way for the film, if it ever does: nil keeps it on screen throughout.
    var logoTimeline: OnboardingLogoTimeline? {
        switch self {
        case .one: nil
        case .two: .background2
        }
    }

    /// The credit the film's footage asks for, shown on Support's About group; nil when it needs none.
    var footageCredit: LocalizedStringResource? {
        switch self {
        case .one: nil
        case .two: LocalizedStringResource("Launch footage: NASA", table: "Lite", comment: "Support, under the About links: credits NASA for the rocket launch footage in the video behind the first screen. NASA is never translated")
        }
    }

    /// The hero lockup's phase `seconds` into the film's loop: always shown with no timeline, or while the film isn't
    /// moving (paused, covered, not playing yet, Reduce Motion, Low Power Mode, a load failure).
    func logoPhase(at seconds: Double, moving: Bool) -> OnboardingLogoTimeline.Phase {
        logoTimeline?.phase(at: seconds, moving: moving) ?? .visible
    }
}

/// When the hero lockup makes way for a film and comes back, in seconds into each loop: the player's current item time,
/// which starts again at 0 every loop, never a clock of its own, so a paused film keeps it in step. Pure, so a test
/// pins it.
struct OnboardingLogoTimeline: Equatable {
    /// The lockup starts to fade out here, over `fadeOutSeconds` (the view animates it).
    let hidesAt: Double
    let fadeOutSeconds: Double
    /// The lockup draws itself back in from here to `drawEndsAt` (`BrandLaunchLockup`'s Enter, Converge and Hold).
    let drawsAt: Double
    let drawEndsAt: Double
    /// The film's length: a time past it is taken into the loop.
    let loopLength: Double

    /// Background 2: the airliner's takeoff starts at 19.5 s, it reaches the meeting point as the lockup draws in from
    /// 22.9 s to 24.6 s, and the last frame holds to 25 s. The owner approved this timing in the preview.
    static let background2 = OnboardingLogoTimeline(hidesAt: 19.5, fadeOutSeconds: 0.3, drawsAt: 22.9, drawEndsAt: 24.6,
                                                    loopLength: 25)

    enum Phase: Equatable {
        /// The still lockup, fully shown.
        case visible
        /// Faded out (VoiceOver still finds it: only its opacity changes).
        case hidden
        /// Drawing itself back in: 0 at the start, 1 once it holds.
        case drawing(Double)
    }

    /// The phase `seconds` into the loop. `moving`: the film is playing now; when it isn't, the lockup is always shown.
    func phase(at seconds: Double, moving: Bool) -> Phase {
        guard moving, let time = loopTime(seconds) else { return .visible }
        if time < hidesAt { return .visible }
        if time < drawsAt { return .hidden }
        if time < drawEndsAt { return .drawing(min(1, max(0, (time - drawsAt) / (drawEndsAt - drawsAt)))) }
        return .visible
    }

    /// Whether `seconds` into the loop comes before the takeoff (`hidesAt`): where a lockup held shown by a pause lets go.
    func isBeforeTakeoff(_ seconds: Double) -> Bool {
        loopTime(seconds).map { $0 < hidesAt } ?? false
    }

    /// `seconds` taken into the loop, nil for a time that isn't one.
    private func loopTime(_ seconds: Double) -> Double? {
        guard seconds.isFinite, loopLength > 0 else { return nil }
        let time = seconds.truncatingRemainder(dividingBy: loopLength)
        return time < 0 ? time + loopLength : time
    }
}

/// Follows a film's logo timeline across pauses. While the film isn't moving the lockup is fully shown, and it stays
/// shown after the film moves again until the loop is next before the takeoff: resuming inside the takeoff or the
/// redraw never jumps from the full lockup into a hidden or half-drawn one. Pure, so a test pins it.
struct OnboardingLogoFollower: Equatable {
    /// The film's timeline; nil keeps the lockup shown throughout.
    let timeline: OnboardingLogoTimeline?
    /// The lockup is held shown since the film last stopped moving.
    private(set) var held = false

    init(timeline: OnboardingLogoTimeline?) {
        self.timeline = timeline
    }

    /// The film stopped (paused, covered, stalled): the lockup shows and is held until the loop is before the takeoff.
    mutating func pause() {
        held = true
    }

    /// The film was let go: the next one starts from the loop's start, nothing held.
    mutating func reset() {
        held = false
    }

    /// The phase `seconds` into the loop. `moving`: the film is playing now.
    mutating func phase(at seconds: Double, moving: Bool) -> OnboardingLogoTimeline.Phase {
        guard let timeline else { return .visible }
        guard moving else {
            held = true
            return .visible
        }
        if held {
            guard timeline.isBeforeTakeoff(seconds) else { return .visible }
            held = false
        }
        return timeline.phase(at: seconds, moving: true)
    }
}
#endif
