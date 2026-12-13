// How the Stellar screens write amounts, fees and the server's dates (docs/DESIGN-stellar-parity.md §7.3). Internal
// builds only (STELLAR_LITE).
#if STELLAR_LITE
import BigInt
import DyorKit
import DyorLite
import Foundation

/// The Stellar screens' figures in the app's own number style (`NumberStyle`), so a Stellar balance reads as a Monad one.
/// Amounts come in base units (7 decimals for XLM, USDC and the launches' coins); USD always goes through `PriceFormat`
/// or `USDText`, never here.
enum StellarFormat {
    /// Every Stellar asset's decimals unless it says otherwise: XLM, the classic assets and the launches' coins.
    static let decimals = 7

    /// An amount for display, from base units: "1,250.5", "0.0₆42", or compact "1.2M".
    static func units(_ units: Int64, decimals: Int = decimals, compact: Bool = false) -> String {
        NumberStyle.units(BigUInt(max(0, units)), decimals: decimals, compact: compact)
    }

    /// The same, for base units as the API writes them (a decimal string); "—" for one that isn't a whole number.
    static func units(_ text: String, decimals: Int = decimals, compact: Bool = false) -> String {
        guard let value = BigUInt(text) else { return "—" }
        return NumberStyle.units(value, decimals: decimals, compact: compact)
    }

    /// An amount with its asset's code, as one piece of text with nothing to translate: "12.5 XLM".
    static func amount(_ units: Int64, code: String, decimals: Int = decimals, compact: Bool = false) -> String {
        "\(self.units(units, decimals: decimals, compact: compact)) \(code)"
    }

    /// An amount as `units` writes it, but rounded down instead of to nearest, so it never reads more than it is: a
    /// minimum the review binds, what can be swapped, what a swap brings. Worked in whole base units, never in Double:
    /// two decimals from 1,000 ("1,432.43"), four from 1 ("148.9999", never "149"), six below 1 ("0.004999", never
    /// "0.005"), and below 0.0001 the leading-zero notation `NumberStyle` uses ("0.0₅42"), its digits cut, not rounded.
    static func unitsDown(_ units: Int64, decimals: Int = decimals) -> String {
        let value = BigUInt(max(0, units))
        let decimals = max(0, decimals)
        guard value > 0 else { return "0" }
        let one = BigUInt(10).power(decimals)
        let whole = value / one
        if whole >= 1_000 { return truncated(units, decimals: decimals, digits: 2) }
        if whole >= 1 { return truncated(units, decimals: decimals, digits: 4) }
        if value * 10_000 >= one { return truncated(units, decimals: decimals, digits: 6) }
        // Below 0.0001: "0.0₅42", four significant digits at most, cut.
        let fraction = Amount.exact(value, decimals: decimals).split(separator: ".").last.map(String.init) ?? ""
        let zeros = fraction.prefix { $0 == "0" }.count
        var significant = String(fraction.dropFirst(zeros).prefix(4))
        while significant.count > 1, significant.hasSuffix("0") { significant.removeLast() }
        let subscripts = Array("₀₁₂₃₄₅₆₇₈₉")
        let count = String(zeros).compactMap { digit in digit.wholeNumberValue.map { String(subscripts[$0]) } }.joined()
        return "0.0\(count)\(significant)"
    }

    /// The same, with its asset's code: "148.9999 USDC".
    static func amountDown(_ units: Int64, code: String, decimals: Int = decimals) -> String {
        "\(unitsDown(units, decimals: decimals)) \(code)" // not localized: an amount with its code
    }

    /// An amount cut (never rounded) at `digits` decimals, in whole base units with no Double, written with "," between
    /// thousands and "." as the decimal point in every region, trailing zeros trimmed, as `NumberStyle` writes figures:
    /// 11,500,000 base units at 7 decimals and 2 digits is "1.15", 14,324,399,999 is "1,432.43". Any decimals the
    /// asset has: the power of ten never overflows.
    static func truncated(_ units: Int64, decimals: Int = decimals, digits: Int) -> String {
        let decimals = max(0, decimals)
        let digits = min(max(0, digits), decimals)
        let kept = BigUInt(max(0, units)) / BigUInt(10).power(decimals - digits)
        return grouped(Amount.exact(kept, decimals: digits))
    }

    /// "1234567.5" as "1,234,567.5": "," between the whole part's thousands.
    private static func grouped(_ plain: String) -> String {
        let parts = plain.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let whole = parts.first, whole.count > 3 else { return plain }
        var out = ""
        for (index, digit) in whole.enumerated() {
            if index > 0, (whole.count - index) % 3 == 0 { out.append(",") }
            out.append(digit)
        }
        return parts.count > 1 ? "\(out).\(parts[1])" : out
    }

    /// What an amount field holds after Max, a percent button or a quote: the exact amount, POSIX, with no grouping and
    /// no trailing zeros ("1250.5"), so it reads back as it was written (`Amount.parse`).
    static func plain(units: Int64, decimals: Int = decimals) -> String {
        Amount.exact(BigUInt(max(0, units)), decimals: decimals)
    }

    /// A network fee in stroops as XLM: "0.0154 XLM" (§4.6).
    static func xlm(stroops: Int64) -> String {
        "\(NumberStyle.number(StellarFeeSummary.xlm(stroops), maximumFractionDigits: 7)) XLM"
    }

    /// The review's "Max network fee" value (§4.6), in the app's language: Monad's own words for the user's fees, and
    /// the sponsored value (`sponsoredFee`) only for what the phone checked DyorHQ pays (§4.3).
    static func feeSummary(_ summary: StellarFeeSummary) -> String {
        switch summary.value {
        case .upTo(let stroops):
            let fee = xlm(stroops: stroops)
            return tr("Up to \(fee)")
        case .upToAndMore(let stroops, let steps):
            let fee = xlm(stroops: stroops)
            return tr("Up to \(fee) + \(steps) more steps")
        case .pricedAsSigned:
            return tr("Priced as each step is signed")
        case .paidByDyorHQ:
            return sponsoredFee
        }
    }

    /// The review's "Network fee" value where the network has no fee ceilings (testnet): about what the user's steps cost
    /// together (`StellarFeeSummary.estimatedTotal`), or the sponsored value when DyorHQ pays every step (§4.3).
    static func feeEstimate(_ summary: StellarFeeSummary, stroops: Int64) -> String {
        guard summary.value != .paidByDyorHQ else { return sponsoredFee }
        return feeAbout(stroops: stroops)
    }

    /// About what a user-paid fee will cost, as the testnet review writes it: "About 0.05 XLM".
    static func feeAbout(stroops: Int64) -> String {
        let fee = xlm(stroops: stroops)
        return tr(LocalizedStringResource("About \(fee)", table: "StellarReview",
                                          comment: "The Stellar review, on testnet: the network fee's value, about what it will cost. The value is an amount of XLM"))
    }

    /// A server time (ISO 8601, with or without fractions of a second) as a date.
    static func date(_ text: String) -> Date? {
        fractional.date(from: text) ?? whole.date(from: text)
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let whole = ISO8601DateFormatter()
}
#endif
