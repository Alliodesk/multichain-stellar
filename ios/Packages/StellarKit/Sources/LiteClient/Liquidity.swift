import Foundation
import StellarCore

// Launch liquidity (docs/DESIGN-launch-liquidity.md §4): a graduated launch's pool, the account's positions in launch
// pools, and the plans that add to one and take the account's own liquidity back out, through Soroswap's router.
// DyorHQ takes no share. Amounts are base units, as decimal strings.

/// A graduated launch's pool (`GET /v1/launches/:token/liquidity`): closed (`open` false, the rest nil) until the
/// launch graduates to Soroswap.
public struct StellarLaunchLiquidity: Codable, Equatable, Sendable {
    public struct Pool: Codable, Equatable, Sendable {
        public let tokenReserve: String
        public let quoteReserve: String
        public let totalLp: String
        /// The launch's LP, locked for ever in the lp-locker.
        public let lockedLp: String
        /// Everything else but the 1,000 the pair keeps: what users added.
        public let usersLp: String
        /// Soroswap's fee on every swap's input, which the pool's LPs share.
        public let feeBps: Int
        public let volume24hQuote: String
        /// fee × the day's volume × 365 / the pool's value in the quote: an estimate, in basis points a year.
        public let feeApr24hBps: Int
        /// Whether the launch shares fees with its holders: tokens in the pool earn none of them.
        public let holderSharing: Bool
    }

    public let open: Bool
    public let token: String
    public let pair: String?
    /// The quote's registry id (XLM, USDC).
    public let quote: String?
    public let pool: Pool?
}

/// Exactly what an add takes now, the LP it mints and the account's share once it lands (`POST /v1/liquidity/quote`).
public struct StellarLiquidityQuote: Codable, Equatable, Sendable {
    public struct Reserves: Codable, Equatable, Sendable {
        public let token: String
        public let quote: String
        public let totalLp: String
    }

    public let token: String
    public let quote: String
    public let pair: String
    public let tokenAmount: String
    public let quoteAmount: String
    public let lpEstimate: String
    public let shareAfterBps: Int
    public let reserves: Reserves
}

/// An account's liquidity in a launch's pool (`GET /v1/liquidity/positions`): its LP, read live, what it would withdraw
/// now, and while its cost basis is known and the indexer has caught up, its fees earned and how it compares with
/// holding.
public struct StellarLiquidityPosition: Codable, Equatable, Sendable, Identifiable {
    public struct Fees: Codable, Equatable, Sendable {
        public let token: String
        public let quote: String
    }

    public let token: String
    public let symbol: String
    public let quote: String
    public let pair: String
    public let lp: String
    public let shareBps: Int
    public let tokenAmount: String
    public let quoteAmount: String
    public let feesEarned: Fees?
    /// The position's value now less holding what was deposited, in the quote's base units, signed.
    public let vsHoldQuote: String?
    public let basisKnown: Bool
    /// The live LP isn't yet what the indexer recorded (an add or a removal it hasn't read yet).
    public let pending: Bool

    public var id: String { pair }
}

extension LiteAPI {
    /// Which side of an add the user typed: the other follows the pool's ratio.
    public enum LiquiditySide: String, Codable, Sendable {
        case token, quote
    }

    /// A launch's pool. A viewer read.
    public func launchLiquidity(_ token: String) async throws -> StellarLaunchLiquidity {
        try await request("GET", "launches/\(Self.segment(token))/liquidity", access: .viewer(aboutAccount: false))
    }

    /// The account's positions; with `token`, that launch's pool's alone, read live even before it is indexed. A
    /// viewer read about the account.
    public func liquidityPositions(token: String? = nil) async throws -> [StellarLiquidityPosition] {
        struct R: Decodable { let positions: [StellarLiquidityPosition] }
        let r: R = try await request("GET", Self.path("liquidity/positions", ["token": token]), access: .viewer(aboutAccount: true))
        return r.positions
    }

    public func liquidityQuote(token: String, side: LiquiditySide, amount: Int64) async throws -> StellarLiquidityQuote {
        struct Body: Encodable { let token: String; let side: LiquiditySide; let amount: String }
        return try await request("POST", "liquidity/quote", body: Body(token: token, side: side, amount: String(amount)))
    }

    /// One lp_add step of exactly the amounts priced when the server builds the plan.
    public func buildLiquidityAdd(token: String, side: LiquiditySide, amount: Int64) async throws -> PlanView {
        struct Body: Encodable { let token: String; let side: LiquiditySide; let amount: String }
        return try await request("POST", "liquidity/add", body: Body(token: token, side: side, amount: String(amount)))
    }

    /// One lp_remove step of `bps` of the account's LP (10,000: all of it), at its estimate less `slippageBps`.
    public func buildLiquidityRemove(token: String, bps: Int, slippageBps: Int) async throws -> PlanView {
        struct Body: Encodable { let token: String; let bps: Int; let slippageBps: Int }
        return try await request("POST", "liquidity/remove", body: Body(token: token, bps: bps, slippageBps: slippageBps))
    }
}
