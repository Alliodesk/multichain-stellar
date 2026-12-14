// The launch screen's lockup with the brand guide's logo motion. Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import SwiftUI

/// The lockup as the app opens, in the guide's three beats: 01 Enter (the four routes draw in from the left), 02 Converge
/// (they meet and leave as one line), 03 Hold (the name comes in and the mark stays). It is drawn in the very frame
/// Landing keeps its wordmark in and ends as `OnboardingWordmark` itself, so the hand-off to Landing never moves a pixel.
/// About 0.8 s in all. Under Reduce Motion the caller shows the still lockup instead.
struct BrandLaunchLockup: View {
    /// Called once the lockup holds still.
    var onSettled: () -> Void = {}

    @State private var routes: CGFloat = 0
    @State private var exit: CGFloat = 0
    @State private var name: Double = 0
    @State private var settled = false

    var body: some View {
        Group {
            if settled {
                OnboardingWordmark()
            } else {
                drawing
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: SupportLinks.name))
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .onAppear(perform: play)
    }

    /// The lockup's image with its name masked in, and the rails drawn over its own, in its fitted frame.
    private var drawing: some View {
        let frame = OnboardingLayout.wordmark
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

    private func play() {
        guard !settled, routes == 0 else { return }
        withAnimation(.easeOut(duration: 0.42)) { routes = 1 }
        withAnimation(.easeInOut(duration: 0.2).delay(0.34)) { exit = 1 }
        withAnimation(.easeOut(duration: 0.3).delay(0.48), completionCriteria: .logicallyComplete) {
            name = 1
        } completion: {
            settled = true
            onSettled()
        }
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
