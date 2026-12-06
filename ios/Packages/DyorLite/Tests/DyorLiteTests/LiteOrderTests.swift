@testable import DyorLite
import Foundation
import StellarKit
import XCTest

/// Limit orders in the store (`LiteStore+Orders`): what the phone lets the server build an order of, and what each plan
/// is bound to (`PlanBindings.order`) before the review shows it.
final class LiteOrderTests: XCTestCase {
    private var server: FakeLite!
    private var backend: TestBackend!
    private var vault: MemoryVault!
    private var defaults: UserDefaults!
    private var suite = ""
    private var tally: Tally!
    private var sessions: [LiteSession] = []

    private let usdc = FakeLite.circleUSDC
    /// Circle's test USDC's asset contract.
    private let usdcContract = "CBIELTK6YBZJU5UP2WWQEUCYKLPU6AUNZ2BQ4WWFEIE3USCIHMXQDAMA"
    /// A classic asset nobody lists: EURC of Circle's test issuer.
    private let eurc = "EURC:GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5"

    override func setUp() async throws {
        server = FakeLite()
        server.serve()
        backend = TestBackend(api: server.api())
        vault = MemoryVault()
        suite = "lite.order.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        tally = Tally()
    }

    override func tearDown() async throws {
        server.stop()
        defaults.removePersistentDomain(forName: suite)
        sessions = []
    }

    private func readyStore() async throws -> LiteStore {
        let keys = TestAccount.seedKeys(passcode: true, tally: tally)
        defaults.set(true, forKey: LiteSession.activatedKey(keys.address))
        vault.save(server.issueSession(), account: keys.address, network: "testnet")
        let env = LiteEnvironment(apiURL: server.base, pinned: .testnet, buildNumber: 23)
        let session = LiteSession(env: env, stellarAddress: keys.address, keys: keys, setupKey: nil, backend: backend,
                                  vault: vault, defaults: defaults)
        sessions.append(session)
        await session.resumeAtLaunch()
        return try XCTUnwrap(session.store)
    }

    /// The requests the server saw on `path`.
    private func asked(_ path: String) -> Int { server.seen.filter { $0.path == path }.count }

    /// One of the account's open orders, as GET /v1/orders lists it.
    private func openOrder(selling: String, buying: String, listed: Bool = true, offerId: String = "4242") throws -> StellarOrders.Order {
        let json = """
        {"offerId":"\(offerId)","selling":"\(selling)","buying":"\(buying)","amount":"100000000","price":{"n":1,"d":5},"priceShown":"0.2",
         "receiveAtLeast":"20000000","listed":\(listed),"updatedAt":null}
        """
        return try JSONDecoder().decode(StellarOrders.Order.self, from: Data(json.utf8))
    }

    private func price(_ text: String) -> Decimal { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))! }

    // MARK: - What an order may trade

    /// Fails before the fix: a registry id of a pinned token the network doesn't list (testnet's Blend USDC) and a pasted
    /// CODE:ISSUER were classic assets to the phone, so the server was asked for an order the verifier then refused.
    func testAnOrderOfAnAssetThePinsDontListIsRefusedBeforeTheServerIsAsked() async throws {
        server.update { $0.blendTestUSDC = true }
        let store = try await readyStore()
        for buy in ["BUSDC", FakeLite.blendClassic, eurc] {
            do {
                _ = try await store.limitOrderPlan(side: "sell", sell: "XLM", buy: buy, amount: 100_000_000, price: "0.2")
                XCTFail("\(buy) is not listed")
            } catch {
                XCTAssertEqual(error as? PlanRunner.Failure, .refused(step: "Limit sell", reason: "the order trades an asset this app doesn't list"), buy)
            }
        }
        XCTAssertEqual(asked("/v1/orders/limit"), 0, "the server was never asked")
        // Circle's USDC is listed, by its id or its classic form.
        _ = try await store.limitOrderPlan(side: "sell", sell: "XLM", buy: usdc, amount: 100_000_000, price: "0.2")
        XCTAssertEqual(asked("/v1/orders/limit"), 1)
    }

    /// Fails before the fix: an edit was allowed whenever the server's list said the order was listed.
    func testAnEditIsOnlyOfAnOrderThePinsList() async throws {
        let store = try await readyStore()
        let blend = try openOrder(selling: FakeLite.blendClassic, buying: "native", listed: true)
        do {
            _ = try await store.editOrderPlan(blend, amount: 50_000_000, price: "0.25")
            XCTFail("Blend's test USDC is not listed")
        } catch {
            XCTAssertEqual(error as? PlanRunner.Failure, .refused(step: "Edit order", reason: "the order trades an asset this app doesn't list"))
        }
        XCTAssertEqual(asked("/v1/orders/edit"), 0)
    }
}
