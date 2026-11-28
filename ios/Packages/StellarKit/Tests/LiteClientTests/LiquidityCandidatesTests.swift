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

    /// testnet-qa's launchpad v2 and a launch it graduated on Soroswap in lite_e2e_v2's liquidity journey (2026-11-28):
    /// its Launch and Curve records' ledger keys and entries as the testnet RPC answered getLedgerEntries, the keys built
    /// by the Stellar SDK.
    private static let launchpad = "CDNRUQTMFMSM3EMP6TVWJPPC6ZTR2INPLYI3SWLM6UOTXELQLCUIHHVZ"
    private static let launch = "CDSIGTSSNSHAVP5ZUY5QLNSSJHN5QYKFCA6FPBNM7OI3V25GLIDVZX7D"
    private static let pool = "CANGTH65IRRJO3HXLU32LRTODG3BQCW5R2OVL3OFL7VXFC757T24ETBT"
    private static let xlm = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"
    private static let usdc = "CBIELTK6YBZJU5UP2WWQEUCYKLPU6AUNZ2BQ4WWFEIE3USCIHMXQDAMA"
    private static let launchKey = "AAAABgAAAAHbGkJsKyTNkY/062S94vZnHSGvXhG5WWz1HTuRcFiogwAAABAAAAABAAAAAgAAAA8AAAAGTGF1bmNoAAAAAAASAAAAAeSDTlJsjgq/uaY7BbZSSdvYYUUQPFeFrPuRuuumWgdcAAAAAQ=="
    private static let launchEntry = "AAAABgAAAAAAAAAB2xpCbCskzZGP9OtkveL2Zx0hr14RuVls9R07kXBYqIMAAAAQAAAAAQAAAAIAAAAPAAAABkxhdW5jaAAAAAAAEgAAAAHkg05SbI4Kv7mmOwW2Uknb2GFFEDxXhaz7kbrrploHXAAAAAEAAAARAAAAAQAAABMAAAAPAAAACmNyZWF0ZWRfYXQAAAAAAAUAAAAAawtYOwAAAA8AAAAOY3JlYXRlZF9sZWRnZXIAAAAAAAMAWzFGAAAADwAAAAdjcmVhdG9yAAAAABIAAAAAAAAAAHmEoi2+LQvFVRfGbOomr7kVz/hihZBzdVLNCJnOouXOAAAADwAAAA9jcmVhdG9yX2ZlZV9icHMAAAAAAwAAAGQAAAAPAAAACGZhbGxiYWNrAAAAEQAAAAEAAAAFAAAADwAAAAdlbmFibGVkAAAAAAAAAAABAAAADwAAAAhleGVjdXRvcgAAABIAAAABCwVNxTNssQ1g0iKgZpJR+3NGkUGDf4rMkijgiDvGPOsAAAAPAAAAAmlkAAAAAAADAAAAAAAAAA8AAAAEa2luZAAAAAMAAAAAAAAADwAAAAZwYXJhbXMAAAAAABEAAAABAAAAAQAAAA8AAAAMZmVlX2ZyYWN0aW9uAAAAAwAAAAAAAAAPAAAAB2ZlZV9icHMAAAAAAwAAAGQAAAAPAAAADmhvbGRlcl9zaGFyaW5nAAAAAAAAAAAAAQAAAA8AAAAPbGF1bmNoX2ZlZV9wYWlkAAAAAAoAAAAAAAAAAAAAAAAF9eEAAAAADwAAAARuYW1lAAAADgAAABBFMkUgdjIgbGlxdWlkaXR5AAAADwAAAAVub25jZQAAAAAAAAXGbXMG7V7DrAAAAA8AAAAScHJvdG9jb2xfc2hhcmVfYnBzAAAAAAADAAATiAAAAA8AAAAFcXVvdGUAAAAAAAASAAAAAdeSi3LCcDzP6vfrn/TvTVBKVai5efybRQ6iyEK00c5hAAAADwAAAA5zbmlwZV9zY2hlZHVsZQAAAAAAEAAAAAEAAAAEAAAAAwAAJkgAAAADAAAJxAAAAAMAAAEsAAAAAwAAAB4AAAAPAAAAD3NuaXBlX3N0ZXBfc2VjcwAAAAADAAAABQAAAA8AAAAGc3ltYm9sAAAAAAAOAAAACUUyRTI1OTExMgAAAAAAAA8AAAAFdG9rZW4AAAAAAAASAAAAAeSDTlJsjgq/uaY7BbZSSdvYYUUQPFeFrPuRuuumWgdcAAAADwAAAAN1cmkAAAAADgAAAAAAAAAPAAAABXZlbnVlAAAAAAAAEQAAAAEAAAAFAAAADwAAAAdlbmFibGVkAAAAAAAAAAABAAAADwAAAAhleGVjdXRvcgAAABIAAAABCwVNxTNssQ1g0iKgZpJR+3NGkUGDf4rMkijgiDvGPOsAAAAPAAAAAmlkAAAAAAADAAAAAAAAAA8AAAAEa2luZAAAAAMAAAAAAAAADwAAAAZwYXJhbXMAAAAAABEAAAABAAAAAQAAAA8AAAAMZmVlX2ZyYWN0aW9uAAAAAwAAAAAAAAAPAAAADHZlbnVlX2xvY2tlZAAAAAAAAAAA"
    private static let curveKey = "AAAABgAAAAHbGkJsKyTNkY/062S94vZnHSGvXhG5WWz1HTuRcFiogwAAABAAAAABAAAAAgAAAA8AAAAFQ3VydmUAAAAAAAASAAAAAeSDTlJsjgq/uaY7BbZSSdvYYUUQPFeFrPuRuuumWgdcAAAAAQ=="
    private static let curveEntry = "AAAABgAAAAAAAAAB2xpCbCskzZGP9OtkveL2Zx0hr14RuVls9R07kXBYqIMAAAAQAAAAAQAAAAIAAAAPAAAABUN1cnZlAAAAAAAAEgAAAAHkg05SbI4Kv7mmOwW2Uknb2GFFEDxXhaz7kbrrploHXAAAAAEAAAARAAAAAQAAABMAAAAPAAAABmJ1cm5lZAAAAAAACgAAAAAAAAAAAAONfqTIH/0AAAAPAAAADGNvbXBsZXRlZF9hdAAAAAUAAAAAawtYWQAAAA8AAAAMY3JlYXRvcl9mZWVzAAAACgAAAAAAAAAAAAAAAAAAAAAAAAAPAAAAEGZhbGxiYWNrX2FsbG93ZWQAAAAAAAAAAAAAAA8AAAAPZ3JhZHVhdGVkX3ZlbnVlAAAAAAMAAAAAAAAADwAAABFob2xkZXJfZmVlc190b3RhbAAAAAAAAAoAAAAAAAAAAAAAAAAndB/FAAAADwAAAA5sYXVuY2hfZmVlX2R1ZQAAAAAACgAAAAAAAAAAAAAAAAX14QAAAAAPAAAAB3BoYW50b20AAAAACgAAAAAAAAAAAAAABKgXyAAAAAAPAAAABXBoYXNlAAAAAAAAAwAAAAIAAAAPAAAABHBvb2wAAAASAAAAARppn91EYpds9103pcZuGbYYCt2OnVXtxV/rcov9/PXCAAAADwAAAA1wcm90b2NvbF9mZWVzAAAAAAAACgAAAAAAAAAAAAAAAA0mtUIAAAAPAAAADXF1b3RlX3Jlc2VydmUAAAAAAAAKAAAAAAAAAAAAAAAOubqOMAAAAA8AAAAKcmVhbF9xdW90ZQAAAAAACgAAAAAAAAAAAAAAAAAAAAAAAAAPAAAADHJlZnVuZF9xdW90ZQAAAAoAAAAAAAAAAAAAAAAAAAAAAAAADwAAAA1yZWZ1bmRfc3VwcGx5AAAAAAAACgAAAAAAAAAAAAAAAAAAAAAAAAAPAAAACHJlZnVuZGVkAAAACgAAAAAAAAAAAAAAAAAAAAAAAAAPAAAAC3N0dWNrX3NpbmNlAAAAAAUAAAAAAAAAAAAAAA8AAAAJdGhyZXNob2xkAAAAAAAACgAAAAAAAAAAAAAAChGixjAAAAAPAAAADXRva2VuX3Jlc2VydmUAAAAAAAAKAAAAAAAAAAAAAAAAAAAAAA=="

    func testTheLaunchRecordsAreReadUnderTheSDKsKeysAndNameTheQuoteAndTheGraduatedPool() throws {
        XCTAssertEqual(try LaunchRecordV2.key(launchpad: Self.launchpad, token: Self.launch), Self.launchKey)
        XCTAssertEqual(try LaunchRecordV2.curveKey(launchpad: Self.launchpad, token: Self.launch), Self.curveKey)
        let launch = [UInt8](try XCTUnwrap(Data(base64Encoded: Self.launchEntry)))
        let curve = [UInt8](try XCTUnwrap(Data(base64Encoded: Self.curveEntry)))
        XCTAssertEqual(try LaunchRecordV2.quote(ofEntry: launch, launchpad: Self.launchpad, token: Self.launch), Self.xlm)
        XCTAssertEqual(try LaunchRecordV2.graduatedPool(ofCurveEntry: curve, launchpad: Self.launchpad, token: Self.launch), Self.pool)
        // Another launch's records, another contract's, or one record read as the other: nothing.
        XCTAssertNil(try LaunchRecordV2.quote(ofEntry: launch, launchpad: Self.launchpad, token: Self.usdc))
        XCTAssertNil(try LaunchRecordV2.quote(ofEntry: launch, launchpad: Self.usdc, token: Self.launch))
        XCTAssertNil(try LaunchRecordV2.quote(ofEntry: curve, launchpad: Self.launchpad, token: Self.launch))
        XCTAssertNil(try LaunchRecordV2.graduatedPool(ofCurveEntry: launch, launchpad: Self.launchpad, token: Self.launch))
        XCTAssertNil(try LaunchRecordV2.graduatedPool(ofCurveEntry: curve, launchpad: Self.launchpad, token: Self.usdc))
    }

    /// The inspector reads both records from the pinned RPC; an RPC that answers with an error is a failed read the app
    /// offers to try again, never a launch with no record (which the runner refuses as another pool).
    func testTheInspectorReadsBothRecordsAndAnRPCErrorIsAFailedReadNotAMissingRecord() async throws {
        let pinned = PinnedContracts(network: .testnet, sponsor: PinnedContracts.testnet.sponsor, launchTokenWasmHash: "",
                                     roles: PinnedContracts.testnet.roles.merging(["launchpadV2": [Self.launchpad]]) { $1 },
                                     setupAsset: "", feePolicy: .standard)
        let inspector = ContractInspector(rpcURL: URL(string: "https://rpc.test")!, session: V2Stub.session)
        V2Stub.rpc([Self.launchKey: Self.launchEntry, Self.curveKey: Self.curveEntry])
        let own = try await inspector.launchPool(of: Self.launch, pinned: pinned)
        XCTAssertEqual(own, LaunchRecordV2.Pool(quote: Self.xlm, pool: Self.pool))
        V2Stub.rpc([Self.launchKey: Self.launchEntry])
        let ungraduated = try await inspector.launchPool(of: Self.launch, pinned: pinned)
        XCTAssertEqual(ungraduated, LaunchRecordV2.Pool(quote: Self.xlm, pool: nil), "no Curve record read: no pool")
        V2Stub.rpc([:])
        let none = try await inspector.launchPool(of: Self.launch, pinned: pinned)
        XCTAssertNil(none, "no record")
        V2Stub.answer(#"{"jsonrpc":"2.0","id":1,"error":{"code":-32603,"message":"internal error"}}"#)
        do {
            _ = try await inspector.launchPool(of: Self.launch, pinned: pinned)
            XCTFail("an RPC error read as an answer")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        }
    }

    /// The runner reads the launch's quote and graduated pool and refuses a liquidity step into any other pool, before
    /// anything is signed: another quote, another pair, or a launch that never graduated (rescued, or on another venue),
    /// whose token anyone may pair on the factory and price. With the launch's own pool it goes on to the verifier.
    func testALiquidityStepIntoAnotherPoolThanTheLaunchsIsRefusedBeforeSigning() async throws {
        let user = try StellarSigner(seed: [UInt8](repeating: 9, count: 32))
        let router = "CCJUD55AG6W5HAI5LRVNKAE5WDP5XGZBUDS5WNTIVDU7O264UZZE7BRD"
        let xdr = TestTransaction.envelope(source: user.address, fee: 100, ops: [.payment(to: user.address, stroops: 1)])
        func outcome(_ own: LaunchRecordV2.Pool?) async throws -> (reason: String?, signed: Int) {
            let intent = Intent(kind: "lp_add", summary: "", spend: [:], calls: [.init(contract: router, fn: "add_liquidity")],
                                liquidity: .init(pair: Self.pool, token: Self.launch, quote: Self.xlm))
            let plan = TestPlan.view([TestPlan.step("s1", "Add liquidity", xdr: xdr, intent: intent, stepKind: "lp_add")])
            let runner = PlanRunner(api: FakePlanBackend(plan: plan), user: user.address, pinned: .testnet, inspector: PoolInspector(own: own))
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
        let refusals: [(LaunchRecordV2.Pool?, String)] = [
            (LaunchRecordV2.Pool(quote: Self.usdc, pool: Self.pool), "another quote"),
            (LaunchRecordV2.Pool(quote: Self.xlm, pool: router), "another pool"),
            (LaunchRecordV2.Pool(quote: Self.xlm, pool: nil), "never graduated (rescued, or another venue)"),
            (nil, "no record"),
        ]
        for (own, why) in refusals {
            let refused = try await outcome(own)
            XCTAssertEqual(refused.reason, "the pool isn't the launch's own", why)
            XCTAssertEqual(refused.signed, 0, why)
        }
        let own = try await outcome(LaunchRecordV2.Pool(quote: Self.xlm, pool: Self.pool))
        XCTAssertNotEqual(own.reason, "the pool isn't the launch's own", "the launch's own pool passes this check")
    }
}

/// An inspector that knows one launch's records (or none) and no runtime contracts.
struct PoolInspector: LaunchTokenInspecting {
    let own: LaunchRecordV2.Pool?
    func launchTokens(among contracts: [String], pinned: PinnedContracts) async throws -> Set<String> { [] }
    func launchPool(of token: String, pinned: PinnedContracts) async throws -> LaunchRecordV2.Pool? { own }
}
