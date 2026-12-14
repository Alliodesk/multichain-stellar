// The launch screen's lockup with the brand guide's logo motion. Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import SwiftUI

/// The lockup as the app opens, in the guide's three beats: 01 Enter (the four routes draw in from the left), 02 Converge
/// (they meet and leave as one line), 03 Hold (the name comes in and the mark stays). It is drawn at `size`, the very
/// frame Landing keeps its lockup in over the video (`OnboardingHeroGeometry`), its rails scaled with it, and ends as
/// `OnboardingWordmark` itself at that size, so the hand-off to Landing never moves the logo. About 0.8 s in all. Under
/// Reduce Motion the caller shows the still lockup instead.
struct BrandLaunchLockup: View {
    /// The frame it is drawn in; the lockup fits it.
    var size: CGSize = OnboardingLayout.wordmark
    /// Called once the lockup holds still.
    var onSettled: () -> Void = {}

    @State private var routes: CGFloat = 0
    @State private var exit: CGFloat = 0
    @State private var name: Double = 0
    @State private var settled = false

    var body: some View {
        Group {
            if settled {
                OnboardingWordmark(size: size)
            } else {
                BrandLockupDrawing(size: size, routes: routes, exit: exit, name: name)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: SupportLinks.name))
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .onAppear(perform: play)
    }

    /// The three beats, in seconds from the start: when each starts and how long it takes. The routes draw in (Enter),
    /// the line leaves (Converge), the name comes in (Hold). `beats(at:)` plays the same beats stretched over any
    /// length, for the hero's redraw over Background 2.
    enum Beat {
        static let routes = (start: 0.0, length: 0.42)
        static let exit = (start: 0.34, length: 0.2)
        static let name = (start: 0.48, length: 0.3)
        /// The whole motion: the name's beat ends last.
        static let total = name.start + name.length
    }

    /// The drawing `progress` (0 to 1) of the way through the motion, its beats stretched to fill it with the same
    /// curves as `play()`: how much of the routes and the leaving line is drawn, and the name's opacity.
    static func beats(at progress: Double) -> (routes: CGFloat, exit: CGFloat, name: Double) {
        let time = min(1, max(0, progress)) * Beat.total
        func share(_ beat: (start: Double, length: Double), _ curve: UnitCurve) -> Double {
            curve.value(at: min(1, max(0, (time - beat.start) / beat.length)))
        }
        return (CGFloat(share(Beat.routes, .easeOut)), CGFloat(share(Beat.exit, .easeInOut)), share(Beat.name, .easeOut))
    }

    private func play() {
        guard !settled, routes == 0 else { return }
        withAnimation(.easeOut(duration: Beat.routes.length).delay(Beat.routes.start)) { routes = 1 }
        withAnimation(.easeInOut(duration: Beat.exit.length).delay(Beat.exit.start)) { exit = 1 }
        withAnimation(.easeOut(duration: Beat.name.length).delay(Beat.name.start), completionCriteria: .logicallyComplete) {
            name = 1
        } completion: {
            settled = true
            onSettled()
        }
    }
}

/// The lockup at one moment of its motion, in its fitted frame within `size`: the routes and the leaving line drawn as
/// far as `routes` and `exit` (0 to 1), the name at `name`'s opacity. Fully drawn, it looks exactly like
/// `OnboardingWordmark` at that size. Its own accessibility is left to its caller.
struct BrandLockupDrawing: View {
    let size: CGSize
    let routes: CGFloat
    let exit: CGFloat
    let name: Double

    var body: some View {
        let frame = size
        let scale = min(frame.width / BrandRail.viewBox.width, frame.height / BrandRail.viewBox.height)
        let fitted = CGSize(width: BrandRail.viewBox.width * scale, height: BrandRail.viewBox.height * scale)
        let stroke = StrokeStyle(lineWidth: BrandRail.lineWidth * scale, lineCap: .round, lineJoin: .round)
        return ZStack(alignment: .topLeading) {
            Image(.wordmark)
                .renderingMode(.original)
                .resizable()
                .frame(width: fitted.width, height: fitted.height)
                // Only the name, right of the mark: the rails are drawn below, as they come in.
                .mask(alignment: .trailing) {
                    Rectangle().frame(width: fitted.width - BrandRail.nameStart * scale)
                }
                .opacity(name)
            ForEach(BrandRail.Part.routes, id: \.self) { part in
                BrandRail(part: part).trim(from: 0, to: routes).stroke(BrandRail.markColor, style: stroke)
            }
            BrandRail(part: .exit).trim(from: 0, to: exit).stroke(BrandRail.markColor, style: stroke)
        }
        .frame(width: fitted.width, height: fitted.height)
        .frame(width: frame.width, height: frame.height)
    }
}

/// One part of the "One Rail" symbol as the lockup draws it, in the lockup's own coordinates (its SVG's viewBox,
/// 285.59 × 51.12): four routes that converge, and the one line that leaves. Scaled to the rect it is drawn in, which is
/// the lockup's fitted frame. Never recoloured per rail: every part takes the mark's own colour.
struct BrandRail: Shape {
    enum Part: Hashable {
        case top, upper, lower, bottom, exit
        static let routes: [Part] = [.top, .upper, .lower, .bottom]
    }

    static let viewBox = CGSize(width: 285.59, height: 51.12)
    static let lineWidth: CGFloat = 6.09375
    /// Where the name begins: everything left of it is the mark.
    static let nameStart: CGFloat = 66
    /// The mark's stroke colour as the lockup artwork draws it (wordmark.svg, and wordmark-dark.svg in dark), so the
    /// drawn rails match the still lockup they hand off to. Not the app's tint: the logo keeps its own colours.
    static let markColor = Color(
        light: Color(.sRGB, red: 0x21 / 255, green: 0x4D / 255, blue: 0xD8 / 255),
        dark: Color(.sRGB, red: 0xBF / 255, green: 0xDF / 255, blue: 0xFF / 255)
    )

    let part: Part

    func path(in rect: CGRect) -> Path {
        let s = rect.width / Self.viewBox.width
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        switch part {
        case .top:
            path.move(to: p(3.995, 3.998))
            path.addLine(to: p(10.558, 3.998))
            path.addCurve(to: p(30.245, 17.123), control1: p(18.995, 3.998), control2: p(24.62, 10.56))
            path.addCurve(to: p(45.245, 25.56), control1: p(34.933, 22.748), control2: p(38.683, 25.56))
        case .upper:
            path.move(to: p(3.995, 18.06))
            path.addLine(to: p(12.433, 18.06))
            path.addCurve(to: p(35.87, 25.56), control1: p(19.933, 18.06), control2: p(26.495, 25.56))
        case .lower:
            path.move(to: p(3.995, 33.06))
            path.addLine(to: p(12.433, 33.06))
            path.addCurve(to: p(35.87, 25.56), control1: p(19.933, 33.06), control2: p(26.495, 25.56))
        case .bottom:
            path.move(to: p(3.995, 47.123))
            path.addLine(to: p(10.558, 47.123))
            path.addCurve(to: p(30.245, 33.998), control1: p(18.995, 47.123), control2: p(24.62, 40.56))
            path.addCurve(to: p(45.245, 25.56), control1: p(34.933, 28.373), control2: p(38.683, 25.56))
        case .exit:
            path.move(to: p(45.245, 25.56))
            path.addLine(to: p(53.683, 25.56))
        }
        return path
    }
}
#endif
