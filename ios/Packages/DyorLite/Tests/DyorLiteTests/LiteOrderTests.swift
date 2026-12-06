@testable import DyorLite
import Foundation
import StellarKit
import XCTest

/// Limit orders in the store (`LiteStore+Orders`): what the phone lets the server build an order of, and what each plan
/// is bound to (`PlanBindings.order`) before the review shows it.
@MainActor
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

    // MARK: - What each plan is bound to

    func testANewOrderIsBoundToWhatTheUserTyped() async throws {
        let store = try await readyStore()
        let sell = try await store.limitOrderPlan(side: "sell", sell: "XLM", buy: "USDC", amount: 100_000_000, price: "0.2")
        XCTAssertEqual(sell.bindings.order, PlanBindings.OrderBinding(op: "manageSellOffer", selling: "native", buying: usdc, amount: 100_000_000,
                                                                       price: price("0.2"), offerId: nil))
        XCTAssertEqual(sell.bindings.enables, [usdcContract], "the asset bought may be enabled first, and no other")
        let body = try XCTUnwrap(server.seen.last { $0.path == "/v1/orders/limit" }?.json)
        XCTAssertEqual(body, ["side": "sell", "sell": "XLM", "buy": "USDC", "amount": "100000000", "price": "0.2"])
        let buy = try await store.limitOrderPlan(side: "buy", sell: "USDC", buy: "XLM", amount: 50_000_000, price: "0.42857142857142")
        XCTAssertEqual(buy.bindings.order, PlanBindings.OrderBinding(op: "manageBuyOffer", selling: usdc, buying: "native", amount: 50_000_000,
                                                                      price: price("0.42857142857142"), offerId: nil))
        XCTAssertEqual(buy.bindings.enables, [], "XLM needs no trustline")
        // Nothing the form can't place reaches the server.
        for (side, amount, typed) in [("hold", Int64(1), "1"), ("sell", 0, "1"), ("sell", 1, "0"), ("sell", 1, "1e3")] {
            do {
                _ = try await store.limitOrderPlan(side: side, sell: "XLM", buy: "USDC", amount: amount, price: typed)
                XCTFail("\(side) \(amount) at \(typed)")
            } catch {
                XCTAssertNotNil(error as? PlanRunner.Failure)
            }
        }
        do {
            _ = try await store.limitOrderPlan(side: "sell", sell: "USDC", buy: usdc, amount: 1, price: "1")
            XCTFail("the same asset twice")
        } catch {
            XCTAssertEqual(error as? PlanRunner.Failure, .refused(step: "Limit sell", reason: "the order sells and buys the same asset"))
        }
        XCTAssertEqual(asked("/v1/orders/limit"), 2)
    }

    func testAnEditIsBoundToTheOfferTheNewAmountAndPrice() async throws {
        let store = try await readyStore()
        let order = try openOrder(selling: "native", buying: usdc)
        let edit = try await store.editOrderPlan(order, amount: 50_000_000, price: "0.25")
        XCTAssertEqual(edit.bindings.order, PlanBindings.OrderBinding(op: "manageSellOffer", selling: "native", buying: usdc, amount: 50_000_000,
                                                                       price: price("0.25"), offerId: "4242"))
        XCTAssertEqual(server.seen.last { $0.path == "/v1/orders/edit" }?.json, ["offerId": "4242", "amount": "50000000", "price": "0.25"])
        // An order the server lists as unlisted is never edited, only cancelled.
        do {
            _ = try await store.editOrderPlan(try openOrder(selling: "native", buying: usdc, listed: false), amount: 1, price: "1")
            XCTFail("unlisted")
        } catch {
            XCTAssertNotNil(error as? PlanRunner.Failure)
        }
        XCTAssertEqual(asked("/v1/orders/edit"), 1)
    }

    /// A cancel binds the offer at amount 0 and no price, whatever it trades: one placed elsewhere may be taken down too.
    func testACancelBindsTheOfferAtAmountZero() async throws {
        let store = try await readyStore()
        let elsewhere = try openOrder(selling: usdc, buying: eurc, listed: false, offerId: "777")
        let cancel = try await store.cancelOrderPlan(elsewhere)
        XCTAssertEqual(cancel.bindings.order, PlanBindings.OrderBinding(op: "manageSellOffer", selling: usdc, buying: eurc, amount: 0, price: nil, offerId: "777"))
        XCTAssertEqual(server.seen.last { $0.path == "/v1/orders/cancel" }?.json, ["offerId": "777"])
    }

    /// A plan whose order travels in two steps would place it twice: refused before the review, and so is a built order
    /// that isn't the one typed. The same plan with one order step passes.
    func testAPlanCarryingTheOrderTwiceIsRefusedBeforeTheReview() async throws {
        let store = try await readyStore()
        let me = TestAccount.seedSigner.address
        func step(_ id: String, amount: Int64 = 100_000_000) -> String {
            let xdr = TestEnvelope.offer(from: me, selling: "native", buying: usdc, amount: amount, price: (1, 5))
            return #"{"id":"\#(id)","label":"Limit sell","status":"built","xdr":"\#(xdr)","#
                + #""intent":{"kind":"limit_order","summary":"Sell 10 XLM at 0.2 USDC each","spend":{},"ops":["manageSellOffer"],"#
                + #""order":{"op":"manageSellOffer","selling":"native","buying":"\#(usdc)","amount":"\#(amount)","price":{"n":1,"d":5},"offerId":"0"}},"#
                + #""stepKind":"limit_order","maxFee":"100","feePayer":"user","reserveDelta":1}"#
        }
        func plan(_ steps: [String]) -> String {
            #"{"planId":"p","kind":"limit_order","expiresAt":"2030-01-01T00:00:00.000Z","steps":[\#(steps.joined(separator: ","))]}"#
        }
        server.update { $0.orderPlan = plan([step("s1")]) }
        let once = try await store.limitOrderPlan(side: "sell", sell: "XLM", buy: "USDC", amount: 100_000_000, price: "0.2")
        XCTAssertEqual(once.plan.steps.count, 1)
        for steps in [[step("s1"), step("s2")], [step("s1", amount: 100_000_001)]] {
            server.update { $0.orderPlan = plan(steps) }
            do {
                _ = try await store.limitOrderPlan(side: "sell", sell: "XLM", buy: "USDC", amount: 100_000_000, price: "0.2")
                XCTFail("\(steps.count) steps")
            } catch {
                XCTAssertNotNil(error as? PlanRunner.Failure, "\(error)")
            }
        }
    }
}
