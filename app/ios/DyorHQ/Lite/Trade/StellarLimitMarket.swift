// What a limit order would do on the Stellar DEX right now (DyorHQ on Stellar). Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import Foundation
import StellarKit

/// An exact price as the network stores it: `n` / `d`, each a positive 32-bit number.
struct StellarPrice: Equatable, Sendable {
    let n: Int64
    let d: Int64
}

/// What a limit order to sell would do on the Stellar DEX now, worked out from the pair's order book with the account's
/// own open orders taken out. A sell order trades at once only against bids at its price or above (each at the bid's own
/// price), never against a liquidity pool or another pair; the rest waits on the book. Stellar refuses an order that
/// would trade with one of the same account's offers (`op_cross_self`), and still charges the fee.
enum StellarLimitMarket {
    /// One of the account's open orders as the book sees it: `amount` (asset units) of `selling` at `price` of `buying`
    /// per `selling`.
    struct Own: Equatable, Sendable {
        let offerId: String
        let selling: String
        let buying: String
        let amount: Double
        let price: StellarPrice
        let priceShown: String

        init(offerId: String, selling: String, buying: String, amount: Double, price: StellarPrice, priceShown: String) {
            self.offerId = offerId
            self.selling = selling
            self.buying = buying
            self.amount = amount
            self.price = price
            self.priceShown = priceShown
        }

        init?(_ order: StellarOrders.Order) {
            guard let units = Int64(order.amount), order.price.n > 0, order.price.d > 0 else { return nil }
            self.init(offerId: order.offerId, selling: order.selling, buying: order.buying, amount: Double(units) / 1e7,
                      price: StellarPrice(n: order.price.n, d: order.price.d), priceShown: order.priceShown)
        }
    }

    /// What the form says about an order at the price typed.
    enum Outlook: Equatable {
        /// The whole amount trades now, at the price or better.
        case fillsNow
        /// `fills` (asset units of what is sold) trades now; the rest waits on the book.
        case partly(fills: Double)
        /// No amount typed yet: up to `size` trades now at the price or better.
        case fillsUpTo(size: Double)
        /// Nothing trades now: the best bid from someone else is `best`, `gapPercent` below the price.
        case waits(best: StellarBookLevel, gapPercent: Double)
        /// Nobody else is buying on the book: the order waits.
        case nobodyBuying
        /// The order would reach the account's own open order `own` (Stellar would refuse it).
        case crossesOwn(own: Own)
    }

    /// `book` (selling `base`, buying `counter`) without the account's own offers: Horizon's levels add up everyone's
    /// offers at a price and don't say whose they are, so each own offer is taken off its level by its exact price. An
    /// ask is an offer selling `base`, at its own fraction; a bid is an offer selling `counter`, which Horizon shows at
    /// the inverse fraction, its amount in `counter`.
    static func excludingOwn(_ book: StellarBook, base: String, counter: String, own: [Own]) -> StellarBook {
        let asks = own.filter { $0.selling == base && $0.buying == counter }
        let bids = own.filter { $0.selling == counter && $0.buying == base }
        func strip(_ level: StellarBookLevel, _ mine: [Own], bid: Bool) -> StellarBookLevel? {
            guard let f = level.fraction else { return level }
            let matching = mine.filter { o in bid ? f.n * o.price.n == f.d * o.price.d : f.n * o.price.d == o.price.n * f.d }
            guard !matching.isEmpty else { return level }
            // An ask's size is already the base asset; a bid's own amount is the counter asset, so it's divided by the price.
            let taken = matching.reduce(0) { $0 + (bid ? $1.amount / level.price : $1.amount) }
            let left = level.size - taken
            guard left > 0.000_000_1 else { return nil }
            return StellarBookLevel(price: level.price, size: left, priceText: level.priceText, fraction: f)
        }
        return StellarBook(bids: book.bids.compactMap { strip($0, bids, bid: true) },
                           asks: book.asks.compactMap { strip($0, asks, bid: false) })
    }

    /// The account's own bids on the pair (offers selling `counter` for `base`), each with its price as a bid: `counter`
    /// per `base`, the inverse of its own fraction.
    static func ownBids(base: String, counter: String, own: [Own]) -> [Own] {
        own.filter { $0.selling == counter && $0.buying == base }
    }

    /// The price field's text for a price that trades now against `level`: the largest decimal at or below its exact
    /// fraction, with at most seven places and digits that fit the network's 32-bit price (so the server stores it as
    /// typed and the order reaches the bid). Rounding to nearest could land just above the bid and leave the order
    /// waiting. Nil for a level without a fraction or a price below 0.0000001.
    static func fillText(_ level: StellarBookLevel) -> String? {
        guard let f = level.fraction, f.n > 0, f.d > 0 else { return nil }
        for places in stride(from: 7, through: 0, by: -1) {
            let scale = Int64(pow(10, Double(places)))
            let (product, overflow) = f.n.multipliedReportingOverflow(by: scale)
            guard !overflow else { continue }
            let scaled = product / f.d
            guard scaled > 0 else { return nil }
            guard scaled <= Int64(Int32.max) else { continue }
            var text = String(scaled)
            if places > 0 {
                if text.count <= places { text = String(repeating: "0", count: places - text.count + 1) + text }
                text.insert(".", at: text.index(text.endIndex, offsetBy: -places))
            }
            return StellarMarketData.trimmed(text)
        }
        return nil
    }

    /// The smallest decimal with at most seven places at or above `f`: the own bid's price as the form writes prices,
    /// which an order must go above not to reach it.
    static func ceilText(_ f: StellarPrice) -> String? {
        guard f.n > 0, f.d > 0 else { return nil }
        let (product, overflow) = f.n.multipliedReportingOverflow(by: 10_000_000)
        guard !overflow else { return nil }
        let scaled = (product + f.d - 1) / f.d
        var text = String(scaled)
        if text.count <= 7 { text = String(repeating: "0", count: 7 - text.count + 1) + text }
        text.insert(".", at: text.index(text.endIndex, offsetBy: -7))
        return StellarMarketData.trimmed(text)
    }

    /// Whether `price` (a decimal: counter per base) is at or below an exact fraction n/d, the bid's price.
    static func atOrBelow(_ price: Decimal, _ f: StellarPrice) -> Bool { price * Decimal(f.d) <= Decimal(f.n) }

    /// What a sell order of `amount` (asset units, nil while not typed) at `price` does now, against `others` (the book
    /// without the account's own offers) and `ownBids` (the account's own offers on the other side).
    static func outlook(price: Decimal, amount: Double?, others: StellarBook, ownBids: [Own]) -> Outlook {
        // The account's own bid that the order would reach first: the highest one at or above the price. Other traders'
        // bids above it trade first; if they take the whole amount, it is never reached.
        let reached = ownBids
            .filter { price * Decimal($0.price.n) <= Decimal($0.price.d) }
            .max { Double($0.price.d) / Double($0.price.n) < Double($1.price.d) / Double($1.price.n) }
        if let reached {
            // Strictly better than the own bid, compared exactly (n/d > own d/n); a level at the same price may be
            // reached after it (Stellar takes equal prices oldest first), so it doesn't count.
            let ownPrice = Double(reached.price.d) / Double(reached.price.n)
            let before = others.bids.filter { level in
                guard let f = level.fraction else { return level.price > ownPrice }
                return f.n * reached.price.n > f.d * reached.price.d
            }.reduce(0) { $0 + $1.size }
            if let amount, amount <= before { return .fillsNow }
            return .crossesOwn(own: reached)
        }
        let crossing = others.bids.filter { level in
            guard let f = level.fraction else { return Decimal(level.price) >= price }
            return atOrBelow(price, f)
        }
        let now = crossing.reduce(0) { $0 + $1.size }
        guard let best = others.bids.first else { return .nobodyBuying }
        if now > 0 {
            guard let amount else { return .fillsUpTo(size: now) }
            return now >= amount ? .fillsNow : .partly(fills: now)
        }
        // The best bid as a price that reaches it (rounded down), and how far the typed price is above it.
        let typed = NSDecimalNumber(decimal: price).doubleValue
        let reach = fillText(best).flatMap { Double($0) } ?? best.price
        let gap = typed > 0 ? (typed - reach) / typed * 100 : 0
        return .waits(best: best, gapPercent: gap)
    }

    /// A fill of the account's that came from one of its waiting orders: Horizon names a waiting offer by its real id;
    /// a trade the account took at once (an Instant swap's hop, or an order that filled as it was placed) carries a
    /// made-up id of 2^62 or more, or none.
    static func isWaitingOrderFill(offerId: String?) -> Bool {
        guard let offerId, let id = UInt64(offerId) else { return false }
        return id < (1 << 62)
    }
}
#endif
