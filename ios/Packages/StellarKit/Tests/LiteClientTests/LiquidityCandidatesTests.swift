import XCTest
@testable import LiteClient
@testable import StellarCore

/// Launch liquidity calls only Soroswap's router: the coin is an argument, so the runner must read it on chain too, or the
/// verifier's pool rule (launchTokenV2 known from the runtime check) refuses every add and removal at Confirm.
final class LiquidityCandidatesTests: XCTestCase {
    func testALiquidityIntentsCoinIsReadOnChainBesideItsCalls() throws {
        let router = "CCJUD55AG6W5HAI5LRVNKAE5WDP5XGZBUDS5WNTIVDU7O264UZZE7BRD"
        let coin = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"
        let source = "GDRXE2BQUC3AZNPVFSCEZ76NJ3WWL25FYFK6RGZGIEKWE4SOOHSUJUJ6"
        let tx = try TransactionEnvelope(base64: TestTransaction.envelope(source: source, fee: 100, ops: [.payment(to: source, stroops: 1)])).transaction
        let liquidity = Intent(kind: "lp_add", summary: "", spend: [:], calls: [.init(contract: router, fn: "add_liquidity")],
                               liquidity: .init(pair: router, token: coin, quote: router))
        XCTAssertEqual(PlanRunner.launchTokenCandidates(tx, intent: liquidity), [router, coin])
        let swap = Intent(kind: "swap_soroswap", summary: "", spend: [:], calls: [.init(contract: router, fn: "swap_exact_tokens_for_tokens")])
        XCTAssertEqual(PlanRunner.launchTokenCandidates(tx, intent: swap), [router], "no liquidity: the calls alone")
    }
}
