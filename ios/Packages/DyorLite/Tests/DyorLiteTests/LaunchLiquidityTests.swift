import XCTest
@testable import DyorLite
import StellarKit

/// Launch liquidity's maths on the phone (docs/DESIGN-launch-liquidity.md §5), against figures worked out apart from it
/// with the server's formulas (backend/tests/unit/liquidity.test.ts uses the same pool): the add the review shows is the
/// one the plan's call must carry, so the two must agree to the unit.
final class LaunchLiquidityTests: XCTestCase {
    /// About what a launch graduates: ~207M launch tokens against ~4,325 XLM.
    private let pool = LiquidityReserves(token: 2_069_138_080_000_000, quote: 43_245_550_000, total: 9_459_000_000_000)

    func testAnAddTypedInTheTokenTakesItAndTheRoutersQuote() throws {
        let add = try XCTUnwrap(LiquidityMath.addAmounts(side: .token, amount: 1_000_000_000_000, reserves: pool))
        XCTAssertEqual(add.token, 1_000_000_000_000)
        XCTAssertEqual(add.quote, 20_900_272)
    }

    func testAnAddTypedInTheQuoteBuysTheMostTokensAndNeverTakesMoreThanTyped() throws {
        let add = try XCTUnwrap(LiquidityMath.addAmounts(side: .quote, amount: 123_456_789, reserves: pool))
        XCTAssertEqual(add.token, 5_906_946_341_402)
        XCTAssertEqual(add.quote, 123_456_788)
        XCTAssertLessThanOrEqual(add.quote, 123_456_789)
    }

    func testAnAddThatLeavesNothingOnASideIsRefused() {
        XCTAssertNil(LiquidityMath.addAmounts(side: .token, amount: 1, reserves: pool), "1 unit of the coin buys no quote")
        XCTAssertNil(LiquidityMath.addAmounts(side: .quote, amount: 0, reserves: pool))
        XCTAssertNil(LiquidityMath.addAmounts(side: .token, amount: 5, reserves: LiquidityReserves(token: 0, quote: 0, total: 0)))
    }

    func testARemovalPaysTheLpsShareAndItsMinimumsAreLessTheSlippage() throws {
        let paid = try XCTUnwrap(LiquidityMath.removal(lp: 123_456_789, reserves: pool))
        XCTAssertEqual(paid.token, 27_005_935_442)
        XCTAssertEqual(paid.quote, 564_431)
        XCTAssertEqual(LiquidityMath.removalLp(held: 1_000, bps: 2_500), 250)
        XCTAssertEqual(LiquidityMath.removalLp(held: 999, bps: 3_333), 332)
        XCTAssertEqual(LiquidityMath.removalLp(held: 999, bps: 10_000), 999, "all of it, unrounded")
        XCTAssertEqual(LiquidityMath.lessSlippage(10_000, bps: 100), 9_900)
        XCTAssertEqual(LiquidityMath.lessSlippage(99, bps: 100), 98)
    }

    func testMaxTakesTheSideThatRunsOutFirstAndNeverMoreThanEitherBalance() throws {
        // Plenty of the quote: the coin runs out first, and the quote follows it.
        let coinBound = try XCTUnwrap(LiquidityMath.maxAdd(tokenBalance: 1_000_000_000_000, quoteBalance: 1_000_000_000, reserves: pool))
        XCTAssertEqual(coinBound.token, 1_000_000_000_000)
        XCTAssertEqual(coinBound.quote, 20_900_272)
        // Plenty of the coin: the quote runs out first.
        let quoteBound = try XCTUnwrap(LiquidityMath.maxAdd(tokenBalance: 10_000_000_000_000_000, quoteBalance: 123_456_789, reserves: pool))
        XCTAssertEqual(quoteBound.token, 5_906_946_341_402)
        XCTAssertLessThanOrEqual(quoteBound.quote, 123_456_789)
        XCTAssertNil(LiquidityMath.maxAdd(tokenBalance: 0, quoteBalance: 123_456_789, reserves: pool), "no coin: nothing to add")
    }

    func testARemovalIsPricedWithItsMinimumsAndRefusedWhenASidePaysNothing() throws {
        let r = try XCTUnwrap(LiquidityMath.removal(held: 1_000_000_000, bps: 2_500, slippageBps: 100, reserves: pool))
        XCTAssertEqual(r.lp, 250_000_000)
        XCTAssertEqual(r.paid.token, try XCTUnwrap(LiquidityMath.removal(lp: 250_000_000, reserves: pool)).token)
        XCTAssertEqual(r.minToken, LiquidityMath.lessSlippage(r.paid.token, bps: 100))
        XCTAssertEqual(r.minQuote, LiquidityMath.lessSlippage(r.paid.quote, bps: 100))
        XCTAssertNil(LiquidityMath.removal(held: 1, bps: 10_000, slippageBps: 100, reserves: pool), "one LP unit pays no quote")
    }

    func testTheMultiplyDivideHoldsItsProductAt128BitsAndRefusesWhatDoesntFit() {
        XCTAssertEqual(LiquidityMath.mulDiv(Int64.max, 2, 4), Int64.max / 2)
        XCTAssertNil(LiquidityMath.mulDiv(Int64.max, 2, 1))
        XCTAssertNil(LiquidityMath.mulDiv(5, 5, 0))
        XCTAssertNil(LiquidityMath.mulDiv(-5, 5, 1))
    }

    func testImpermanentLossIsTheFullRangeFormula() {
        XCTAssertEqual(LiquidityMath.impermanentLoss(ratio: 1), 0, accuracy: 1e-12)
        XCTAssertEqual(LiquidityMath.impermanentLoss(ratio: 2), -0.0572, accuracy: 1e-4)
        XCTAssertEqual(LiquidityMath.impermanentLoss(ratio: 0.5), -0.0572, accuracy: 1e-4)
        XCTAssertEqual(LiquidityMath.impermanentLoss(ratio: 4), -0.2, accuracy: 1e-12)
        XCTAssertEqual(LiquidityMath.impermanentLoss(ratio: 0.1), -0.4250, accuracy: 1e-4)
    }

    func testTheActionsLiquidityFlagIsFalseFromAServerThatDoesntSendIt() throws {
        let old = #"{"buy":false,"sell":false,"graduate":false,"graduateFallback":false,"markStuck":false,"rescue":false,"refund":false}"#
        let new = #"{"buy":false,"sell":false,"graduate":false,"graduateFallback":false,"markStuck":false,"rescue":false,"refund":false,"addLiquidity":true}"#
        XCTAssertFalse(try JSONDecoder().decode(StellarLaunchStatusV2.Actions.self, from: Data(old.utf8)).addLiquidity)
        XCTAssertTrue(try JSONDecoder().decode(StellarLaunchStatusV2.Actions.self, from: Data(new.utf8)).addLiquidity)
    }
}
