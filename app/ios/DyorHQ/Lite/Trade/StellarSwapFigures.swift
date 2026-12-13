// The figures every Swap surface reads from the one quote on screen: the line under the cards, Details, Route, the
// review and the receipt (docs/DESIGN-stellar-parity.md §8.6.1). Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import Foundation
import StellarKit

/// What the one line under Swap's cards says, from the quote on screen: nothing until there is an amount, then that a
/// quote is on its way, or the one thing to know before Review (a coin still on its launchpad, a failed quote, a blocked
/// or high price impact, an asset the swap enables), else the network fee. Every line once quoted opens Details.
enum StellarSwapNotice: Equatable {
    case none
    /// A quote is on its way.
    case fetching
    /// A side is a coin still on its launchpad: no venue routes it.
    case curve
    /// The quote failed, or answered nothing the phone would sign.
    case error(String)
    /// A buy past the price-impact block: the most that stays under the warning, when the route says.
    case blocked(maxText: String?)
    /// The impact warns (5% or more) or couldn't be read: its figure, nil for unknown.
    case impact(Int?)
    /// The bought asset is enabled in the same review: its code and the reserve that holds.
    case enable(code: String, reserve: String)
    /// The network fee, as Details writes it; nil when no estimate is known.
    case fee(String?)

    /// Whether the line opens Details.
    var opensDetails: Bool {
        switch self {
        case .blocked, .impact, .enable, .fee: true
        case .none, .fetching, .curve, .error: false
        }
    }
}

/// A rate between the two sides of a quote, as Details and the review write it: "1 XLM ≈ 0.14897 USDC", or inverted
/// "1 USDC ≈ 6.7128 XLM".
struct StellarSwapRate: Equatable {
    let sellCode: String
    let buyCode: String
    /// The amount sold and the amount it brings, in base units at each side's decimals.
    let amountIn: Int64
    let inDecimals: Int
    let amountOut: Int64
    let outDecimals: Int

    /// What one unit of the side sold brings; nil while either amount is zero.
    var value: Double? {
        let sold = Double(amountIn) / pow(10, Double(inDecimals))
        let bought = Double(amountOut) / pow(10, Double(outDecimals))
        guard sold > 0, bought > 0 else { return nil }
        return bought / sold
    }

    /// "1 XLM ≈ 0.14897 USDC", or for `inverted` what one unit of the side bought costs; "—" with no rate.
    func text(inverted: Bool = false) -> String {
        guard let value else { return "—" }
        let (from, to, rate) = inverted ? (buyCode, sellCode, 1 / value) : (sellCode, buyCode, value)
        return "1 \(from) ≈ \(NumberStyle.number(rate)) \(to)" // not localized: a rate between two codes
    }
}

/// One path of a route, as Route lists it: the share of the amount it carries, the venues of its hops in order, how many
/// pools it goes through and the assets it passes.
struct StellarSwapPath: Equatable, Identifiable {
    let id: Int
    /// Whole percent of the amount sold.
    let percent: Int
    /// The venue of each hop, in order ("soroswap", "sdex", "aquarius", "phoenix").
    let venues: [String]
    let pools: Int
    /// The assets it goes through, by code: "XLM → USDC".
    let assets: String

    /// A route's paths: its quote's plan, the shares in whole percents adding up to 100 (largest remainder), a split
    /// with no venues named going through the route's own venue. Without a plan, or with one whose shares don't add up
    /// to about 100, the route is one path at 100% through its venue, with a pool per hop. The assets passed are the
    /// route's, so a path of several names its venues in their place ("Soroswap → Phoenix").
    static func paths(_ route: StellarSwapRoute, assets: String) -> [StellarSwapPath] {
        let single = [StellarSwapPath(id: 0, percent: 100, venues: [route.venue], pools: max(1, route.path.count - 1), assets: assets)]
        let splits = (route.plan ?? []).filter { $0.percent.isFinite && $0.percent > 0 }
        let total = splits.reduce(0) { $0 + $1.percent }
        guard !splits.isEmpty, abs(total - 100) <= 1 else { return single }
        let percents = wholePercents(splits.map { $0.percent * 100 / total })
        return splits.enumerated().map { index, split in
            let venues = split.venues.isEmpty ? [route.venue] : split.venues
            return StellarSwapPath(id: index, percent: percents[index], venues: venues, pools: max(1, split.pools),
                                   assets: splits.count == 1 ? assets : venues.map(StellarSwapRoute.name).joined(separator: " → "))
        }
    }

    /// Shares that add up to 100 as whole percents adding up to 100: each rounded down, the rest given one by one to the
    /// largest remainders; then every positive share that came to 0 gets 1, taken from the largest, so no path that
    /// carries part of the amount reads 0% (99.7 and 0.3 are 99% and 1%).
    static func wholePercents(_ shares: [Double]) -> [Int] {
        var whole = shares.map { Int($0.rounded(.down)) }
        let order = shares.indices.sorted { shares[$0] - Double(whole[$0]) > shares[$1] - Double(whole[$1]) }
        for i in order.prefix(max(0, 100 - whole.reduce(0, +))) { whole[i] += 1 }
        for i in shares.indices where shares[i] > 0 && whole[i] == 0 {
            guard let largest = whole.indices.max(by: { whole[$0] < whole[$1] }), whole[largest] > 1 else { break }
            whole[largest] -= 1
            whole[i] = 1
        }
        return whole
    }
}

/// What a settled swap brought, as its receipt says it.
enum StellarSwapReceipt {
    /// The amount the swap's transaction delivered, read from its result (the last step that reports one); nil when no
    /// step's result says, and the receipt then names the quoted amount as quoted.
    static func received(_ statuses: [TxStatus]) -> Int64? {
        statuses.reversed().lazy.compactMap { $0.result?.amountOut.flatMap { Int64($0) } }.first { $0 >= 0 }
    }

    /// The hash the receipt's "View transaction" opens: the last step's, the swap itself.
    static func hash(_ statuses: [TxStatus]) -> String? { statuses.last?.hash }
}

extension StellarSwapToken {
    /// The decimals an amount of it shows: two more than its price's whole digits, so a step is worth about a cent
    /// (between $0.01 and $0.10), at least two (USDC "148.99" at $1 or $1.0003, XLM "1,432.43"); nil while its price
    /// is unknown.
    var shownDigits: Int? {
        guard let price = priceUsd, price.isFinite, price > 0 else { return nil }
        return min(max(2, Int(Foundation.log10(price).rounded(.down)) + 2), decimals)
    }

    /// An amount of it as Swap shows a quote and a receipt: cut at `shownDigits` in whole base units (never Double maths,
    /// whose rounding can lose a step or gain one), so it never reads more than arrives; while its price is unknown, or
    /// for dust that would read 0, at the app's usual digits but rounded down too (`StellarFormat.unitsDown`).
    func shown(_ units: Int64) -> String {
        guard let digits = shownDigits, units > 0 else { return StellarFormat.unitsDown(units, decimals: decimals) }
        let kept = decimals - digits <= 18 ? units / Self.power(decimals - digits) : 0 // 10^19 is past any Int64
        guard kept > 0 else { return StellarFormat.unitsDown(units, decimals: decimals) }
        return StellarFormat.truncated(units, decimals: decimals, digits: digits)
    }

    /// 10 to the `n` (0 through 18), which fits an Int64.
    private static func power(_ n: Int) -> Int64 {
        (0..<max(0, n)).reduce(Int64(1)) { value, _ in value * 10 }
    }

    /// The same, with its code: "148.99 USDC".
    func shownAmount(_ units: Int64) -> String { "\(shown(units)) \(code)" } // not localized: an amount with its code
}

extension StellarSwapRoute {
    /// The step kind a swap through this route is priced at (`/v1/fees`): "swap_soroswap", "swap_sdex", "swap_aquarius".
    var stepKind: String { "swap_\(venue.lowercased())" }
}

extension StellarSwapModel {
    /// The network fee of the swap on screen, in stroops: its route's step at the quote's own estimate for it (else the
    /// fees' current estimate, else the shipped default), and an Enable step's when the bought asset must be enabled, as
    /// the review prices the steps it hasn't built (`StellarFeeSummary.estimatedTotal`). Nil without a route, or for a
    /// step nothing prices, or for figures whose sum is past any Int64 (a server's absurd estimate), as
    /// `StellarFeeSummary.estimatedTotal` guards it.
    var networkFee: Int64? {
        guard let route = shownRoute else { return nil }
        let kinds = [route.stepKind] + (needsEnable ? ["trust"] : [])
        var figures: [Int64] = []
        for kind in kinds {
            let quoted = kind == route.stepKind ? route.networkFee : nil
            guard let each = quoted ?? source?.fees?.estimate(kind) ?? StellarFeeDefaults.estimate(kind) else { return nil }
            figures.append(each)
        }
        return Self.feeTotal(figures)
    }

    /// Steps' fees added up, a negative one as 0; nil when the sum is past any Int64.
    static func feeTotal(_ figures: [Int64]) -> Int64? {
        var total: Int64 = 0
        for each in figures {
            let (sum, overflow) = total.addingReportingOverflow(max(0, each))
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }

    /// The network fee as the line and Details write it: "0.05 XLM ($0.0125)", the dollars where XLM's price is known.
    var networkFeeText: String? {
        guard let stroops = networkFee else { return nil }
        return Self.feeText(stroops: stroops, xlmPrice: token("XLM").priceUsd)
    }

    static func feeText(stroops: Int64, xlmPrice: Double?) -> String {
        let xlm = StellarFormat.xlm(stroops: stroops)
        guard let xlmPrice else { return xlm }
        let usd = PriceFormat.usdValue(StellarFeeSummary.xlm(stroops) * xlmPrice, fractionDigits: 2...4)
        return "\(xlm) (\(usd))" // not localized: an amount with its dollar value
    }

    /// The rate of the route on screen.
    var rate: StellarSwapRate? {
        shownRoute.map { StellarSwapRate(sellCode: tokenIn.code, buyCode: tokenOut.code, amountIn: amountIn, inDecimals: tokenIn.decimals,
                                         amountOut: $0.amountOut, outDecimals: tokenOut.decimals) }
    }

    /// The venues that quoted the swap on screen, best first: Route's providers.
    var providers: [String] {
        var seen = Set<String>()
        return routes.map(\.venue).filter { seen.insert($0.lowercased()).inserted }
    }

    /// What the sold side has that can be swapped, the limit `insufficient` checks and Max fills: for XLM `maxIn` (its
    /// spendable part less the swap's fee at its ceiling, and an Enable step's fee and reserve when the bought asset
    /// needs one), any other asset's balance; nil until read.
    var available: Int64? {
        isXLM(sell) ? maxIn : balance(sell)
    }

    /// `available` as You sell writes it, rounded down so it never reads more than can be swapped: "1,432.43 XLM".
    var availableText: String? {
        available.map { StellarFormat.amountDown($0, code: tokenIn.code, decimals: tokenIn.decimals) }
    }

    /// The line under the cards (`StellarSwapNotice`).
    var notice: StellarSwapNotice {
        guard amountIn > 0, sell != buy else { return .none }
        if curveToken != nil { return .curve }
        if let error = currentError { return .error(error) }
        guard let route = shownRoute else { return awaitingQuote ? .fetching : .none }
        switch impact {
        case .blocked:
            return .blocked(maxText: route.maxAmountAtImpact.map { StellarFormat.amount($0, code: tokenIn.code, decimals: tokenIn.decimals) })
        case .warning, .confirm, .unknown:
            return .impact(impactBps)
        case .low, .notable:
            break
        }
        if needsEnable, let reserve = baseReserve { return .enable(code: tokenOut.code, reserve: StellarFormat.units(reserve)) }
        return .fee(networkFeeText)
    }
}
#endif
