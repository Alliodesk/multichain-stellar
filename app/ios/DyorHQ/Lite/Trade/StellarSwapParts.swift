// Swap's parts in the Alliodesk brand ("One Rail"): cards, token pills, chips, capsule buttons, the venue marks and
// the sheets' header. Colours and type come from the brand theme only (DyorLite BrandTheme). Internal builds only
// (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import SwiftUI

/// A Surface card on the screen's ground (lifted Midnight on the review).
struct SwapCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.brandCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Rows on a card, a hairline between each.
struct SwapRowGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Rectangle().fill(Color.brandHairline).frame(height: 1).padding(.horizontal, 16) }
                    row
                }
            }
        }
        .background(Color.brandCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// One label and value on a row group: the label in the secondary ink (amber when it warns), the value in ink with
/// tabular figures.
struct SwapRow<Value: View>: View {
    let label: Text
    var warns = false
    var symbol: String? = nil
    @ViewBuilder var value: Value

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(spacing: 6) {
                if warns { Image(systemName: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.attention) }
                label
            }
            .font(.brandCallout)
            .foregroundStyle(warns ? Color.attention : Color.brandInkSecondary)
            Spacer(minLength: 8)
            value
                .font(.brandBody)
                .monospacedDigit()
                .foregroundStyle(Color.brandInk)
                .multilineTextAlignment(.trailing)
            if let symbol { Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(Color.brandInkSecondary) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}

extension SwapRow where Value == Text {
    init(_ label: Text, verbatim value: String, warns: Bool = false, symbol: String? = nil) {
        self.init(label: label, warns: warns, symbol: symbol) { Text(verbatim: value) }
    }
}

/// A side's token: its logo, its code and a chevron, on a Paper capsule with a hairline. Opens the token search.
struct SwapTokenPill: View {
    let token: StellarSwapToken
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                StellarTokenLogo.init(symbol: token.code, classic: token.classic, image: token.image, size: 24)
                Text(verbatim: token.code).font(.brandBodyBold).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.brandInkSecondary)
            }
            .foregroundStyle(Color.brandInk)
            .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 6)
            .background(Color.brandCanvas, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.brandHairline))
            // The tap reaches 44 pt tall, above and below the drawn pill.
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(SwapPressStyle())
        .fixedSize()
    }
}

/// A quick-size chip (25% · 50% · Max): a Surface capsule with Midnight text.
struct SwapChip: View {
    let title: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            title
                .font(.brandBodyBold)
                .foregroundStyle(Color.brandInk)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color.brandCard, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.brandHairline))
        }
        .buttonStyle(SwapPressStyle())
    }
}

/// A full-width capsule: the action colour filled (Signal Blue on Paper, Sky on Midnight), or outlined.
struct SwapCapsuleButton: View {
    enum Kind { case filled, outlined }

    let title: Text
    var kind: Kind = .filled
    var symbol: String? = nil
    var isBusy = false
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        let unavailable = isDisabled && !isBusy
        Button {
            Haptics.commit()
            action()
        } label: {
            HStack(spacing: 8) {
                if isBusy { ProgressView().tint(kind == .filled ? Color.brandOnAction : Color.brandInk) }
                else if let symbol { Image(systemName: symbol) }
                // Up to two lines at large text sizes (a translated title, or the form's title saying why it can't go
                // yet), the capsule growing with them.
                title.lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .font(.brandButton)
            .foregroundStyle(unavailable ? Color.brandInkSecondary : kind == .filled ? Color.brandOnAction : Color.brandInk)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                switch kind {
                case .filled: Capsule().fill(unavailable ? Color.brandUnavailable : Color.brandAction)
                case .outlined: Capsule().strokeBorder(Color.brandHairline, lineWidth: 1.5)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(SwapPressStyle())
        .disabled(isDisabled || isBusy)
    }
}

/// A slight dim while pressed.
struct SwapPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A venue's mark: no provider logos ship with the app, so each venue is a monogram disc in the brand's colours.
struct SwapVenueMark: View {
    let venue: String
    var size: CGFloat = 28

    /// The disc's fill, its letters' colour and the letters, per venue.
    static func look(_ venue: String) -> (fill: UInt32, ink: UInt32, letters: String, ring: Bool) {
        switch venue.lowercased() {
        case "sdex": (BrandPalette.midnight, BrandPalette.sky, "SD", false) // not localized: a venue's monogram
        case "soroswap": (BrandPalette.signalBlue, 0xFFFFFF, "So", false) // not localized: a venue's monogram
        case "aquarius": (BrandPalette.sky, BrandPalette.midnight, "Aq", false) // not localized: a venue's monogram
        case "phoenix": (BrandPalette.surface, BrandPalette.signalBlue, "Ph", true) // not localized: a venue's monogram
        default: (BrandPalette.surface, BrandPalette.midnight, String(venue.prefix(2)).capitalized, true)
        }
    }

    var body: some View {
        let look = Self.look(venue)
        Circle()
            .fill(BrandPalette.color(look.fill))
            .overlay { if look.ring { Circle().strokeBorder(BrandPalette.color(BrandPalette.signalBlue).opacity(0.35)) } }
            // The Stellar DEX's Midnight disc keeps a Sky rim, so it stands out on the dark cards too.
            .overlay { if venue.lowercased() == "sdex" { Circle().strokeBorder(BrandPalette.color(BrandPalette.sky).opacity(0.5), lineWidth: 1) } }
            // A fixed size, as the token logo's letters: the disc doesn't grow with the text size, so its letters don't either.
            .overlay(Text(verbatim: look.letters).font(.custom(BrandFont.bold, fixedSize: size * 0.42)).foregroundStyle(BrandPalette.color(look.ink)))
            .frame(width: size, height: size)
            .accessibilityLabel(Text(verbatim: StellarSwapRoute.name(venue)))
    }
}

/// A path's share of the amount: Signal Blue on a Sky pill.
struct SwapPercentPill: View {
    let percent: Int

    var body: some View {
        Text(verbatim: "\(percent)%") // not localized: a percentage
            .font(BrandFont.font(15, bold: true, relativeTo: .subheadline))
            .monospacedDigit()
            .foregroundStyle(BrandPalette.color(BrandPalette.signalBlue))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(BrandPalette.color(BrandPalette.sky), in: Capsule())
    }
}

/// A small label: bold, uppercase and letter-spaced, as the guide's ("STELLAR TESTNET", "YOU PAY").
struct SwapSmallLabel: View {
    /// The label's words, written by the caller (`Text(verbatim:)` for text already in the app's language).
    let text: Text

    var body: some View {
        text.textCase(.uppercase)
            .font(BrandFont.font(12, bold: true, relativeTo: .caption))
            .tracking(1.4)
            .foregroundStyle(Color.brandInkSecondary)
    }
}

/// A sheet's top row: an optional back arrow, the title centred, and the close button.
struct SwapSheetHeader: View {
    let title: Text
    var onBack: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    var body: some View {
        ZStack {
            title.font(.brandTitle).foregroundStyle(Color.brandInk).accessibilityAddTraits(.isHeader)
            HStack {
                if let onBack {
                    Button(action: onBack) { Image(systemName: "arrow.left").font(.body.weight(.semibold)).frame(width: 44, height: 44) }
                        .accessibilityLabel(Text("Back"))
                }
                Spacer()
                if let onClose {
                    Button(action: onClose) { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44) }
                        .accessibilityLabel(Text("Close"))
                }
            }
            .foregroundStyle(Color.brandInk)
        }
        .frame(minHeight: 44)
    }
}
#endif
