import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// Alliodesk's brand ("One Rail"): five colours and one serif. Light uses Paper for the ground, Surface for cards, Midnight
// for text and Signal Blue for actions. Dark is derived from Midnight and Sky: Midnight is the ground, cards are lifted a
// step, and Sky is the action. Blue is for action, never for profit. Gains and losses keep green and red, always with a
// sign; amber is for caution only.

/// One brand colour, with its light and dark values (0xRRGGBB, sRGB).
public enum BrandToken: String, CaseIterable, Sendable {
    /// The screen's ground.
    case canvas
    /// A card on the ground.
    case card
    /// A control on a card: chips, pills, inset rows.
    case control
    /// Hairlines and outlines.
    case hairline
    /// Body text and figures.
    case ink
    /// Supporting text.
    case inkSecondary
    /// The one action colour: primary buttons, links, selection.
    case action
    /// Text and glyphs on `action`.
    case onAction
    /// An action that can't be taken yet.
    case unavailable

    public var light: UInt32 { values.light }
    public var dark: UInt32 { values.dark }

    private var values: (light: UInt32, dark: UInt32) {
        switch self {
        case .canvas: (BrandPalette.paper, BrandPalette.midnight)
        case .card: (BrandPalette.surface, 0x15294A)
        case .control: (0xD5E6FA, 0x1F3761)
        case .hairline: (0xC9DBF0, 0x2A4470)
        case .ink: (BrandPalette.midnight, BrandPalette.paper)
        case .inkSecondary: (0x4F6180, 0xA9BEDA)
        case .action: (BrandPalette.signalBlue, BrandPalette.sky)
        case .onAction: (0xFFFFFF, BrandPalette.midnight)
        case .unavailable: (0xD5E6FA, 0x1F3761)
        }
    }

    /// The colour, following the active appearance.
    public var color: Color { Color(brandLight: light, dark: dark) }
}

/// The guide's five colours, as written there.
public enum BrandPalette {
    public static let midnight: UInt32 = 0x0C1C35
    public static let signalBlue: UInt32 = 0x214DD8
    public static let sky: UInt32 = 0xBFDFFF
    public static let surface: UInt32 = 0xE7F2FF
    public static let paper: UInt32 = 0xF7FBFF

    public static func color(_ value: UInt32, opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255, opacity: opacity)
    }
}

extension Color {
    /// A colour with a light and a dark value, resolved per the trait collection (so it follows the in-app appearance).
    init(brandLight light: UInt32, dark: UInt32) {
        #if canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            let v = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
        #else
        self = BrandPalette.color(light)
        #endif
    }

    public static var brandCanvas: Color { BrandToken.canvas.color }
    public static var brandCard: Color { BrandToken.card.color }
    public static var brandControl: Color { BrandToken.control.color }
    public static var brandHairline: Color { BrandToken.hairline.color }
    public static var brandInk: Color { BrandToken.ink.color }
    public static var brandInkSecondary: Color { BrandToken.inkSecondary.color }
    public static var brandAction: Color { BrandToken.action.color }
    public static var brandOnAction: Color { BrandToken.onAction.color }
    public static var brandUnavailable: Color { BrandToken.unavailable.color }
    /// The guide's review sheet: Midnight in both appearances.
    public static var brandMidnight: Color { BrandPalette.color(BrandPalette.midnight) }
    public static var brandSky: Color { BrandPalette.color(BrandPalette.sky) }
}

// MARK: Type

/// The brand serif. The guide names Liberation Serif; the app uses the system's Times New Roman, its metric twin, so no
/// font ships with the app. Every size scales with Dynamic Type from the text style it stands in for.
public enum BrandFont {
    public static let regular = "TimesNewRomanPSMT"
    public static let bold = "TimesNewRomanPS-BoldMT"

    public static func font(_ size: CGFloat, bold isBold: Bool = false, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(isBold ? bold : regular, size: size, relativeTo: style)
    }

    /// The face a weight is drawn in: the serif has two, so semibold and heavier are Bold, and medium and lighter Regular.
    public static func isBold(_ weight: Font.Weight) -> Bool {
        weight == .semibold || weight == .bold || weight == .heavy || weight == .black
    }

    /// The size a text style is drawn at in the serif at the default Dynamic Type size. A step above the system's in the
    /// small styles: the serif's letters are smaller than SF's at the same size.
    public static func size(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline: 17
        case .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 14
        case .caption: 13
        case .caption2: 12
        @unknown default: 17
        }
    }

    /// Whether a text style is Bold when no weight is given: the headline and the two largest titles.
    public static func isBoldByDefault(_ style: Font.TextStyle) -> Bool {
        style == .headline || style == .title || style == .largeTitle
    }

    /// A text style in the serif, scaling with Dynamic Type as the style does, in the style's own face.
    public static func font(_ style: Font.TextStyle) -> Font {
        font(size(style), bold: isBoldByDefault(style), relativeTo: style)
    }

    /// A text style in the serif at a weight (Bold for semibold and heavier, else Regular).
    public static func font(_ style: Font.TextStyle, weight: Font.Weight) -> Font {
        font(size(style), bold: isBold(weight), relativeTo: style)
    }

    /// The serif at a fixed size that never scales, as `Font.system(size:weight:)` draws: for letters inside a fixed
    /// frame (a monogram's disc, a hero figure that shrinks to fit).
    public static func fixed(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(isBold(weight) ? bold : regular, fixedSize: size)
    }

    #if canImport(UIKit)
    /// A text style in the serif for UIKit, scaled for the trait collection's Dynamic Type size (the current one when nil).
    public static func uiFont(style: UIFont.TextStyle, bold isBold: Bool? = nil,
                              compatibleWith traits: UITraitCollection? = nil) -> UIFont {
        let textStyle = Self.textStyle(style)
        let bold = isBold ?? isBoldByDefault(textStyle)
        let base = UIFont(name: bold ? Self.bold : regular, size: size(textStyle)) ?? .systemFont(ofSize: size(textStyle))
        let metrics = UIFontMetrics(forTextStyle: style)
        // Without traits, the font follows the text size as it changes (`adjustsFontForContentSizeCategory`).
        guard let traits else { return metrics.scaledFont(for: base) }
        return metrics.scaledFont(for: base, compatibleWith: traits)
    }

    /// The serif at a fixed size, for UIKit text that doesn't scale (bar titles, segmented controls).
    public static func uiFont(size: CGFloat, bold isBold: Bool = false) -> UIFont {
        UIFont(name: isBold ? bold : regular, size: size) ?? .systemFont(ofSize: size, weight: isBold ? .bold : .regular)
    }

    private static func textStyle(_ style: UIFont.TextStyle) -> Font.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title1: .title
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption1: .caption
        case .caption2: .caption2
        default: .body
        }
    }
    #endif
}

extension Font {
    /// Screen and sheet titles.
    public static var brandTitle: Font { BrandFont.font(19, bold: true, relativeTo: .headline) }
    /// A hero amount (what you sell, what you receive).
    public static var brandAmount: Font { BrandFont.font(36, bold: true, relativeTo: .largeTitle) }
    /// A large status line ("Swap complete").
    public static var brandHeadline: Font { BrandFont.font(24, bold: true, relativeTo: .title2) }
    /// Body text and row values.
    public static var brandBody: Font { BrandFont.font(17, relativeTo: .body) }
    public static var brandBodyBold: Font { BrandFont.font(17, bold: true, relativeTo: .body) }
    /// Row labels and supporting lines.
    public static var brandCallout: Font { BrandFont.font(16, relativeTo: .callout) }
    public static var brandFootnote: Font { BrandFont.font(14, relativeTo: .footnote) }
    /// Buttons.
    public static var brandButton: Font { BrandFont.font(18, bold: true, relativeTo: .body) }

    /// A system text style in the serif (`BrandFont.size(_:)`), scaling with Dynamic Type: `.brand(.footnote)` stands in
    /// for `.footnote`. The headline and the two largest titles are Bold, the rest Regular.
    public static func brand(_ style: Font.TextStyle) -> Font { BrandFont.font(style) }

    /// A system text style in the serif at a weight: `.brand(.subheadline, weight: .semibold)` stands in for
    /// `.subheadline.weight(.semibold)`. Semibold and heavier are Bold, medium and lighter Regular.
    public static func brand(_ style: Font.TextStyle, weight: Font.Weight) -> Font { BrandFont.font(style, weight: weight) }
}
