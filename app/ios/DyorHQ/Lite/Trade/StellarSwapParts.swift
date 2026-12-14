// Swap's parts in DyorHQ's own system: grouped cards, token pills, chips, capsule buttons, the venue marks and the
// sheets' header. Monochrome system surfaces and text, the brand tint for the primary action, links and selection.
// Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import SwiftUI

/// A grouped card (`secondarySystemGroupedBackground`) on the screen's ground, with continuous 18 pt corners.
struct SwapCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Rows on a card, a separator between each, as a grouped list draws them.
struct SwapRowGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider().padding(.leading, 16) }
                    row
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// One label and value on a row group, as `DetailRow` draws them: the label secondary (the attention colour when it
/// warns), the value primary with tabular figures.
struct SwapRow<Value: View>: View {
    let label: Text
    var warns = false
    var symbol: String? = nil
    @ViewBuilder var value: Value

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(spacing: 6) {
                if warns { Image(systemName: "exclamationmark.triangle.fill").font(.footnote) }
                label
            }
            .foregroundStyle(warns ? Color.attention : Color.secondary)
            Spacer(minLength: 8)
            value
                .monospacedDigit()
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
            if let symbol { Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

extension SwapRow where Value == Text {
    init(_ label: Text, verbatim value: String, warns: Bool = false, symbol: String? = nil) {
        self.init(label: label, warns: warns, symbol: symbol) { Text(verbatim: value) }
    }
}

/// A side's token: its logo, its code and a chevron, on a control-fill capsule. Opens the token search.
struct SwapTokenPill: View {
    let token: StellarSwapToken
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                StellarTokenLogo.init(symbol: token.code, classic: token.classic, image: token.image, size: 24)
                Text(verbatim: token.code).font(.headline).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.primary)
            .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 6)
            .background(Color(.tertiarySystemFill), in: Capsule())
            // The tap reaches 44 pt tall, above and below the drawn pill.
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(SwapPressStyle())
        .fixedSize()
    }
}

/// A quick-size chip (25% · 50% · Max): a control-fill capsule with primary text.
struct SwapChip: View {
    let title: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            title
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(SwapPressStyle())
    }
}

/// A full-width capsule with `PrimaryButton`'s look: the brand fill with white text (a solid neutral gray while it can't
/// be used), or a neutral control fill with primary text for a secondary action.
struct SwapCapsuleButton: View {
    enum Kind { case filled, neutral }

    let title: Text
    var kind: Kind = .filled
    var symbol: String? = nil
    var isBusy = false
    var isDisabled = false
    /// PrimaryButton's 62 pt at the default text size; `HoldToConfirmButton`'s 54 pt beside one.
    var minHeight: CGFloat = 62
    let action: () -> Void

    var body: some View {
        let unavailable = isDisabled && !isBusy
        Button {
            Haptics.commit()
            action()
        } label: {
            HStack(spacing: 8) {
                if isBusy { ProgressView().controlSize(.small).tint(kind == .filled ? Color.white : Color.primary) }
                else if let symbol { Image(systemName: symbol) }
                // Up to two lines at large text sizes (a translated title, or the form's title saying why it can't go
                // yet), the capsule growing with them.
                title.lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(unavailable ? Color(.secondaryLabel) : kind == .filled ? Color.white : Color.primary)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background {
                switch kind {
                case .filled: Capsule().fill(unavailable ? Color(.systemGray5) : Color.brand)
                case .neutral: Capsule().fill(Color(.tertiarySystemFill))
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

/// A venue's mark: no provider logos ship with the app, so each venue is a monogram disc in DyorHQ's logo look, letters
/// on a colour derived from the venue's name (as a token with no logo), with the faint ring every logo has.
struct SwapVenueMark: View {
    let venue: String
    var size: CGFloat = 28

    /// The disc's letters, per venue.
    static func letters(_ venue: String) -> String {
        switch venue.lowercased() {
        case "sdex": "SD" // not localized: a venue's monogram
        case "soroswap": "So" // not localized: a venue's monogram
        case "aquarius": "Aq" // not localized: a venue's monogram
        case "phoenix": "Ph" // not localized: a venue's monogram
        default: String(venue.prefix(2)).capitalized
        }
    }

    var body: some View {
        let seed = venue.lowercased().unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        let tint = Color(hue: Double(seed % 360) / 360, saturation: 0.5, brightness: 0.62)
        ZStack {
            LinearGradient(colors: [tint, tint.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
            // A fixed size, as the token logo's letters: the disc doesn't grow with the text size, so its letters don't either.
            Text(verbatim: Self.letters(venue))
                .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.logoRing, lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: StellarSwapRoute.name(venue)))
    }
}

/// A path's share of the amount: the brand tint on a faint brand capsule.
struct SwapPercentPill: View {
    let percent: Int

    var body: some View {
        Text(verbatim: "\(percent)%") // not localized: a percentage
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Color.brand)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Color.brand.opacity(0.14), in: Capsule())
    }
}

/// A sheet's top row: an optional back chevron, the title centred as a navigation bar's, and DyorHQ's round close button.
struct SwapSheetHeader: View {
    let title: Text
    var onBack: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    var body: some View {
        ZStack {
            title.font(.headline).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
            HStack {
                if let onBack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left").font(.body.weight(.semibold)).foregroundStyle(.primary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Back"))
                }
                Spacer()
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(width: 32, height: 32).background(Color(.tertiarySystemFill), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Close"))
                }
            }
        }
        .frame(minHeight: 44)
    }
}
#endif
