import Foundation
import StellarKit

// Launch liquidity (docs/DESIGN-launch-liquidity.md §5): the rules the add and remove screens show, and the plans they
// confirm. Both are priced here, on the phone, from a read of the pool made as the review builds, and the server builds
// exactly those figures or says why not (pool_moved, position_changed): the plan can't differ from what the phone binds
// because the pool traded in between. An add takes exactly the amounts the review shows, or nothing: the phone binds the
// router's call to them (`PlanBindings.calls`) and the verifier holds the transfers to the pair it derives. A removal
// sends exactly the reviewed LP and receives at least the reviewed minimums. DyorHQ takes no share of either.

/// A pool's reserves in its launch token and its quote, and its LP supply (base units).
public struct LiquidityReserves: Equatable, Sendable {
    public let token: Int64
    public let quote: Int64
    public let total: Int64

    public init(token: Int64, quote: Int64, total: Int64) {
        self.token = token
        self.quote = quote
        self.total = total
    }

    /// From a pool read's base-unit strings; nil when any of them isn't a whole number.
    public init?(token: String, quote: String, total: String) {
        guard let t = Int64(token), let q = Int64(quote), let s = Int64(total) else { return nil }
        self.init(token: t, quote: q, total: s)
    }
}

/// The server's maths, as Soroswap's router and pair round (_shared/liquidity.ts): the phone prices an add and a removal
/// with these, sends the figures, and refuses a plan whose call carries others.
public enum LiquidityMath {
    /// `a · b / c` for amounts (none negative), rounded down, the product held at 128 bits; nil when `c` isn't positive,
    /// an amount is negative, or the result doesn't fit Int64.
    static func mulDiv(_ a: Int64, _ b: Int64, _ c: Int64) -> Int64? {
        guard a >= 0, b >= 0, c > 0 else { return nil }
        let (hi, lo) = UInt64(a).multipliedFullWidth(by: UInt64(b))
        // The quotient fits 64 bits only when the high half is below the divisor (dividingFullWidth traps otherwise).
        guard hi < UInt64(c) else { return nil }
        let q = UInt64(c).dividingFullWidth((hi, lo)).quotient
        return q <= UInt64(Int64.max) ? Int64(q) : nil
    }

    /// The exact pair of amounts an add takes for `amount` typed on `side`: the launch token's amount (typed, or the most
    /// the typed quote buys) and the router's quote for it, floor(token · r_quote / r_token), never more than typed.
    public static func addAmounts(side: LiteAPI.LiquiditySide, amount: Int64, reserves r: LiquidityReserves) -> (token: Int64, quote: Int64)? {
        guard r.token > 0, r.quote > 0, amount > 0 else { return nil }
        let token = side == .token ? amount : mulDiv(amount, r.token, r.quote)
        guard let token, let quote = mulDiv(token, r.quote, r.token), token > 0, quote > 0 else { return nil }
        return (token, quote)
    }

    /// The most an add takes from both balances at the pool's ratio: the side that runs out first decides, and the other
    /// follows it, so neither is above its balance. Nil when either balance buys nothing.
    public static func maxAdd(tokenBalance: Int64, quoteBalance: Int64, reserves r: LiquidityReserves) -> (token: Int64, quote: Int64)? {
        guard let byToken = addAmounts(side: .token, amount: tokenBalance, reserves: r),
              let byQuote = addAmounts(side: .quote, amount: quoteBalance, reserves: r) else { return nil }
        return byToken.token <= byQuote.token ? byToken : byQuote
    }

    /// A removal of `bps` of `held` LP at `reserves`: the LP it sends, what it would pay now, and its minimums less
    /// `slippageBps`. Nil when it pays, or accepts, nothing on a side.
    public static func removal(held: Int64, bps: Int, slippageBps: Int, reserves r: LiquidityReserves)
        -> (lp: Int64, paid: (token: Int64, quote: Int64), minToken: Int64, minQuote: Int64)? {
        let lp = removalLp(held: held, bps: bps)
        guard lp > 0, let paid = removal(lp: lp, reserves: r), paid.token > 0, paid.quote > 0 else { return nil }
        let (minToken, minQuote) = (lessSlippage(paid.token, bps: slippageBps), lessSlippage(paid.quote, bps: slippageBps))
        guard minToken > 0, minQuote > 0 else { return nil }
        return (lp, paid, minToken, minQuote)
    }

    /// What `lp` withdraws, as the pair rounds it: floor(lp · r / T) of each side.
    public static func removal(lp: Int64, reserves r: LiquidityReserves) -> (token: Int64, quote: Int64)? {
        guard let t = mulDiv(lp, r.token, r.total), let q = mulDiv(lp, r.quote, r.total) else { return nil }
        return (t, q)
    }

    /// The LP a removal of `bps` of `held` sends: all of it at 10,000, else floor(held · bps / 10,000).
    public static func removalLp(held: Int64, bps: Int) -> Int64 {
        bps >= 10_000 ? held : (mulDiv(held, Int64(bps), 10_000) ?? 0)
    }

    /// `amount` less `slippageBps`, rounded down: a removal's minimum, as a swap's.
    public static func lessSlippage(_ amount: Int64, bps: Int) -> Int64 {
        mulDiv(amount, Int64(10_000 - bps), 10_000) ?? 0
    }

    /// A full-range position's value against holding the same two amounts when the token's price changes by `ratio`:
    /// 2·√r / (1 + r) − 1 (0 at 1×, −5.7% at 2× or ½×, −20% at 4× or ¼×).
    public static func impermanentLoss(ratio: Double) -> Double {
        guard ratio > 0 else { return -1 }
        return 2 * ratio.squareRoot() / (1 + ratio) - 1
    }
}

extension LiteStore {
    /// A launch's pool (closed until it graduates to Soroswap).
    public func launchLiquidity(_ token: String) async throws -> StellarLaunchLiquidity {
        try await api.launchLiquidity(token)
    }

    /// The account's liquidity positions; with `token`, that launch's pool's alone.
    public func liquidityPositions(token: String? = nil) async throws -> [StellarLiquidityPosition] {
        try await api.liquidityPositions(token: token)
    }

    /// What an add is made of: an amount typed on one side (the other follows the pool's ratio), or Max, the most both
    /// balances allow.
    public enum LiquidityAdd: Sendable, Equatable {
        case typed(LiteAPI.LiquiditySide, Int64)
        case max(tokenBalance: Int64, quoteBalance: Int64)
    }

    /// An add to `token`'s pool (`symbol`, as the screen names the coin), priced here from a read of the pool made now:
    /// the exact two amounts it gives for `add`, which the server builds only while they still fit the pool (409
    /// pool_moved otherwise, and the review can price it again). The phone holds the router's call to the token, quote
    /// and amounts, desired and minimum alike, and caps both sides at them.
    public func liquidityAddPlan(token: String, symbol: String, add: LiquidityAdd) async throws -> PreparedAction {
        let step = tr("Add liquidity")
        // The session first: the read is then the owner's, live, never a public view's cached copy.
        try await ensureSession()
        let read = try await launchLiquidity(token)
        guard read.open, let p = read.pool, let reserves = LiquidityReserves(token: p.tokenReserve, quote: p.quoteReserve, total: p.totalLp) else {
            throw LiteAPIError.server(status: 422, code: "liquidity_closed", message: "Liquidity opens when this coin graduates to Soroswap.")
        }
        let priced: (token: Int64, quote: Int64)?
        switch add {
        case let .typed(side, amount): priced = LiquidityMath.addAmounts(side: side, amount: amount, reserves: reserves)
        case let .max(tokenBalance, quoteBalance): priced = LiquidityMath.maxAdd(tokenBalance: tokenBalance, quoteBalance: quoteBalance, reserves: reserves)
        }
        guard let (a, b) = priced else {
            throw LiteAPIError.server(status: 422, code: "amount_too_small", message: "That's too little to add: the pool's ratio leaves nothing on one side.")
        }
        let coin = try limit(.token(contract: token, code: symbol, decimals: StellarFormatDecimals.coin), String(a), step: step)
        let quoted = try pinnedLimit(try await quoteAsset(of: token), b, shown: nil, step: step)
        guard let quoteContract = quoted.limits.keys.first, let quoteName = quoted.names[quoteContract] else {
            throw PlanRunner.Failure.refused(step: step, reason: "the asset you add can't be checked")
        }
        let plan = try await api.buildLiquidityAdd(token: token, tokenAmount: a, quoteAmount: b)
        let limits = coin.limits.merging(quoted.limits) { $1 }
        try Self.spendsOnly(limits, plan: plan)
        let call = PlanBindings.Call(role: "soroswapRouter", fn: "add_liquidity", args: [0: token, 1: quoteContract, 6: address],
                                     amounts: [2: a, 3: b, 4: a, 5: b], required: true)
        let main = LiteTitles.intent(kind: "lp_add", display: ["symbol": .string(symbol), "quoteCode": .string(quoteName.code)])
        return try prepare(plan, limits: limits, spendNames: coin.names.merging(quoted.names) { $1 },
                           bindings: PlanBindings(calls: [call]), classes: [.lpAdd], ops: [], title: step,
                           titles: Self.unbuilt(plan, main: main, before: nil), section: .earn, reference: "stellar:launch/\(token)",
                           summary: .liquidity(add: true, symbol: symbol, quoteCode: quoteName.code))
    }

    /// A removal of `bps` of the account's LP in `token`'s pool (10,000: all of it), priced here from the position and the
    /// pool read live now: exactly that LP, for at least what it pays now less `slippageBps`. The server builds it only
    /// while the account holds that LP and the pool pays the minimums (409 position_changed or pool_moved otherwise).
    /// The phone holds the router's call to the LP and caps it, and holds both tokens to the minimums.
    public func liquidityRemovePlan(token: String, bps: Int, slippageBps: Int) async throws -> PreparedAction {
        let step = tr("Remove liquidity")
        guard (1...10_000).contains(bps), (1...1_000).contains(slippageBps) else {
            throw PlanRunner.Failure.refused(step: step, reason: "the amount can't be read")
        }
        // The session first: the position is then the owner's, read live, never a public view's indexed copy.
        try await ensureSession()
        guard let position = try await liquidityPositions(token: token).first(where: { $0.token == token }),
              let held = Int64(position.lp), held > 0 else {
            throw LiteAPIError.server(status: 422, code: "nothing_to_remove", message: "This account has no liquidity in this pool.")
        }
        guard let rs = position.reserves, let reserves = LiquidityReserves(token: rs.token, quote: rs.quote, total: rs.totalLp) else {
            throw PlanRunner.Failure.refused(step: step, reason: "the pool can't be read")
        }
        guard let removal = LiquidityMath.removal(held: held, bps: bps, slippageBps: slippageBps, reserves: reserves) else {
            throw LiteAPIError.server(status: 422, code: "amount_too_small", message: "That's too little to remove: one side would pay nothing.")
        }
        let quoteContract = try await quoteAsset(of: token)
        guard let quoteName = pinnedName(quoteContract) else {
            throw PlanRunner.Failure.refused(step: step, reason: "the asset you receive can't be checked")
        }
        let pairName = "\(position.symbol)/\(quoteName.code) LP"
        let cap = try limit(.token(contract: position.pair, code: pairName, decimals: StellarFormatDecimals.coin), String(removal.lp), step: step)
        let plan = try await api.buildLiquidityRemove(token: token, lp: removal.lp, minToken: removal.minToken, minQuote: removal.minQuote)
        try Self.spendsOnly(cap.limits, plan: plan)
        let call = PlanBindings.Call(role: "soroswapRouter", fn: "remove_liquidity", args: [0: token, 1: quoteContract, 5: address],
                                     amounts: [2: removal.lp], required: true)
        let main = LiteTitles.intent(kind: "lp_remove", display: ["symbol": .string(position.symbol), "quoteCode": .string(quoteName.code)])
        return try prepare(plan, limits: cap.limits, spendNames: cap.names,
                           bindings: PlanBindings(minimums: [token: removal.minToken, quoteContract: removal.minQuote], calls: [call]),
                           classes: [.lpRemove], ops: [], title: step,
                           titles: Self.unbuilt(plan, main: main, before: nil), section: .earn, reference: "stellar:launch/\(token)",
                           summary: .liquidity(add: false, symbol: position.symbol, quoteCode: quoteName.code))
    }
}
