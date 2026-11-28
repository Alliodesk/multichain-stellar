import XCTest
@testable import LiteClient
@testable import StellarCore

/// Launch liquidity in the phone's runner (docs/DESIGN-launch-liquidity.md §6): a step calls Soroswap's router only, so
/// its coin, an argument, is read on chain for the verifier's pool rule; and the pool must be the launch's own, its
/// quote read from launchpad v2's record on the pinned RPC, never the server's word.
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

    // MARK: - The launch's own pool

    /// testnet-qa's launchpad v2, a launch it graduated on Soroswap in lite_e2e_v2's liquidity journey (2026-11-28), and
    /// its record's ledger key and entry as the testnet RPC answered getLedgerEntries, the key built by the Stellar SDK.
    private static let launchpad = "CDNRUQTMFMSM3EMP6TVWJPPC6ZTR2INPLYI3SWLM6UOTXELQLCUIHHVZ"
    private static let launch = "CBBRG3GL4GA73WYJJDYV2ARLB5OHEQGBA3EXNH4ZBTQKPRS7U2QZAZKH"
    private static let xlm = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"
    private static let usdc = "CBIELTK6YBZJU5UP2WWQEUCYKLPU6AUNZ2BQ4WWFEIE3USCIHMXQDAMA"
    private static let sdkKey = "AAAABgAAAAHbGkJsKyTNkY/062S94vZnHSGvXhG5WWz1HTuRcFiogwAAABAAAAABAAAAAgAAAA8AAAAGTGF1bmNoAAAAAAASAAAAAUMTbMvhgf3bCUjxXQIrD1xyQMEGyXafmQzgp8ZfpqGQAAAAAQ=="
    private static let entry = "AAAABgAAAAAAAAAB2xpCbCskzZGP9OtkveL2Zx0hr14RuVls9R07kXBYqIMAAAAQAAAAAQAAAAIAAAAPAAAABkxhdW5jaAAAAAAAEgAAAAFDE2zL4YH92wlI8V0CKw9cckDBBsl2n5kM4KfGX6ahkAAAAAEAAAARAAAAAQAAABMAAAAPAAAACmNyZWF0ZWRfYXQAAAAAAAUAAAAAawtQkwAAAA8AAAAOY3JlYXRlZF9sZWRnZXIAAAAAAAMAWy++AAAADwAAAAdjcmVhdG9yAAAAABIAAAAAAAAAAORa7wNTbloPEJn5+TUGXH0H9gNW2iiJ1RKQ8HbhC9djAAAADwAAAA9jcmVhdG9yX2ZlZV9icHMAAAAAAwAAAGQAAAAPAAAACGZhbGxiYWNrAAAAEQAAAAEAAAAFAAAADwAAAAdlbmFibGVkAAAAAAAAAAABAAAADwAAAAhleGVjdXRvcgAAABIAAAABCwVNxTNssQ1g0iKgZpJR+3NGkUGDf4rMkijgiDvGPOsAAAAPAAAAAmlkAAAAAAADAAAAAAAAAA8AAAAEa2luZAAAAAMAAAAAAAAADwAAAAZwYXJhbXMAAAAAABEAAAABAAAAAQAAAA8AAAAMZmVlX2ZyYWN0aW9uAAAAAwAAAAAAAAAPAAAAB2ZlZV9icHMAAAAAAwAAAGQAAAAPAAAADmhvbGRlcl9zaGFyaW5nAAAAAAAAAAAAAQAAAA8AAAAPbGF1bmNoX2ZlZV9wYWlkAAAAAAoAAAAAAAAAAAAAAAAF9eEAAAAADwAAAARuYW1lAAAADgAAABBFMkUgdjIgbGlxdWlkaXR5AAAADwAAAAVub25jZQAAAAAAAAXcJl6gK7aurwAAAA8AAAAScHJvdG9jb2xfc2hhcmVfYnBzAAAAAAADAAATiAAAAA8AAAAFcXVvdGUAAAAAAAASAAAAAdeSi3LCcDzP6vfrn/TvTVBKVai5efybRQ6iyEK00c5hAAAADwAAAA5zbmlwZV9zY2hlZHVsZQAAAAAAEAAAAAEAAAAEAAAAAwAAJkgAAAADAAAJxAAAAAMAAAEsAAAAAwAAAB4AAAAPAAAAD3NuaXBlX3N0ZXBfc2VjcwAAAAADAAAABQAAAA8AAAAGc3ltYm9sAAAAAAAOAAAACUUyRTEyMDY4MwAAAAAAAA8AAAAFdG9rZW4AAAAAAAASAAAAAUMTbMvhgf3bCUjxXQIrD1xyQMEGyXafmQzgp8ZfpqGQAAAADwAAAAN1cmkAAAAADgAAAAAAAAAPAAAABXZlbnVlAAAAAAAAEQAAAAEAAAAFAAAADwAAAAdlbmFibGVkAAAAAAAAAAABAAAADwAAAAhleGVjdXRvcgAAABIAAAABCwVNxTNssQ1g0iKgZpJR+3NGkUGDf4rMkijgiDvGPOsAAAAPAAAAAmlkAAAAAAADAAAAAAAAAA8AAAAEa2luZAAAAAMAAAAAAAAADwAAAAZwYXJhbXMAAAAAABEAAAABAAAAAQAAAA8AAAAMZmVlX2ZyYWN0aW9uAAAAAwAAAAAAAAAPAAAADHZlbnVlX2xvY2tlZAAAAAAAAAAA"

    func testTheLaunchRecordIsReadUnderTheSDKsKeyAndNamesItsQuote() throws {
        XCTAssertEqual(try LaunchRecordV2.key(launchpad: Self.launchpad, token: Self.launch), Self.sdkKey)
        let bytes = [UInt8](try XCTUnwrap(Data(base64Encoded: Self.entry)))
        XCTAssertEqual(try LaunchRecordV2.quote(ofEntry: bytes, launchpad: Self.launchpad, token: Self.launch), Self.xlm)
        XCTAssertNil(try LaunchRecordV2.quote(ofEntry: bytes, launchpad: Self.launchpad, token: Self.usdc), "another launch's record")
        XCTAssertNil(try LaunchRecordV2.quote(ofEntry: bytes, launchpad: Self.usdc, token: Self.launch), "another contract's entry")
    }

    /// The runner reads the launch's quote and refuses a liquidity step into a pair of the coin with any other quote,
    /// before anything is signed; with the launch's own quote it goes on to the verifier.
    func testALiquidityStepIntoAnotherPoolThanTheLaunchsIsRefusedBeforeSigning() async throws {
        let user = try StellarSigner(seed: [UInt8](repeating: 9, count: 32))
        let router = "CCJUD55AG6W5HAI5LRVNKAE5WDP5XGZBUDS5WNTIVDU7O264UZZE7BRD"
        let xdr = TestTransaction.envelope(source: user.address, fee: 100, ops: [.payment(to: user.address, stroops: 1)])
        func outcome(launchQuote: String?) async throws -> (reason: String?, signed: Int) {
            let intent = Intent(kind: "lp_add", summary: "", spend: [:], calls: [.init(contract: router, fn: "add_liquidity")],
                                liquidity: .init(pair: router, token: Self.launch, quote: Self.usdc))
            let plan = TestPlan.view([TestPlan.step("s1", "Add liquidity", xdr: xdr, intent: intent, stepKind: "lp_add")])
            let runner = PlanRunner(api: FakePlanBackend(plan: plan), user: user.address, pinned: .testnet,
                                    inspector: QuoteInspector(quote: launchQuote))
            let signed = SignCount()
            do {
                _ = try await runner.run(plan, limits: [:], fees: try PlanFees(plan: plan, pinned: .testnet)) {
                    signed.add()
                    return user
                }
                return (nil, signed.value)
            } catch let PlanRunner.Failure.refused(_, reason) {
                return (reason, signed.value)
            }
        }
        for quote in [Self.xlm, nil] {
            let refused = try await outcome(launchQuote: quote)
            XCTAssertEqual(refused.reason, "the pool isn't the launch's own", "the launch's quote: \(quote ?? "unknown")")
            XCTAssertEqual(refused.signed, 0)
        }
        let own = try await outcome(launchQuote: Self.usdc)
        XCTAssertNotEqual(own.reason, "the pool isn't the launch's own", "the launch's own quote passes this check")
    }
}

/// An inspector that knows one launch quote (or none) and no runtime contracts.
struct QuoteInspector: LaunchTokenInspecting {
    let quote: String?
    func launchTokens(among contracts: [String], pinned: PinnedContracts) async throws -> Set<String> { [] }
    func launchQuote(of token: String, pinned: PinnedContracts) async throws -> String? { quote }
}
