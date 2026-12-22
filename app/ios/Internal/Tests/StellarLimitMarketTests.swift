// What a limit order does on the Stellar DEX now (StellarLimitMarket): Market is the best bid from someone else, never
// the account's own offers or a midpoint, rounded down so an order at it trades; an order that would reach the account's
// own offer is caught before it is sent; and the form says whether an order fills now or waits. The book is testnet's
// XLM/USDC as Horizon served it on 2026-12-22, with an account's four open orders on top of both sides.
@testable import Alliodesk
import XCTest

final class StellarLimitMarketTests: XCTestCase {
    private let usdc = "USDC:GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5"

    /// Horizon's order_book for selling XLM, buying USDC: bids in USDC per XLM with their amounts in USDC.
    private let xlmBook = #"""
    {"bids":[{"price_r":{"n":50000,"d":429943},"price":"0.1162945","amount":"1.0000000"},
             {"price_r":{"n":50000,"d":435927},"price":"0.1146981","amount":"300.0000000"},
             {"price_r":{"n":100000,"d":895791},"price":"0.1116332","amount":"500.0000000"},
             {"price_r":{"n":27,"d":250},"price":"0.1080000","amount":"5088.6288831"}],
     "asks":[{"price_r":{"n":23423,"d":200000},"price":"0.1171150","amount":"1000.0000000"},
             {"price_r":{"n":7371,"d":62500},"price":"0.1179360","amount":"28.2727963"}]}
    """#

    /// The same market read the other way (selling USDC, buying XLM): bids in XLM per USDC with their amounts in XLM.
    private let usdcBook = #"""
    {"bids":[{"price_r":{"n":200000,"d":23423},"price":"8.5386159","amount":"1000.0000000"},
             {"price_r":{"n":62500,"d":7371},"price":"8.4791751","amount":"28.2727963"}],
     "asks":[{"price_r":{"n":429943,"d":50000},"price":"8.5988600","amount":"1.0000000"},
             {"price_r":{"n":435927,"d":50000},"price":"8.7185400","amount":"300.0000000"},
             {"price_r":{"n":895791,"d":100000},"price":"8.9579100","amount":"500.0000000"},
             {"price_r":{"n":250,"d":27},"price":"9.2592593","amount":"47116.9333623"}]}
    """#

    /// The account's open orders: three selling USDC for XLM, one selling XLM for USDC.
    private var own: [StellarLimitMarket.Own] {
        [StellarLimitMarket.Own(offerId: "1399848", selling: usdc, buying: "native", amount: 500, price: StellarPrice(n: 895791, d: 100000), priceShown: "8.95791"),
         StellarLimitMarket.Own(offerId: "1399869", selling: usdc, buying: "native", amount: 300, price: StellarPrice(n: 435927, d: 50000), priceShown: "8.71854"),
         StellarLimitMarket.Own(offerId: "1399870", selling: usdc, buying: "native", amount: 1, price: StellarPrice(n: 429943, d: 50000), priceShown: "8.59886"),
         StellarLimitMarket.Own(offerId: "1399894", selling: "native", buying: usdc, amount: 1000, price: StellarPrice(n: 23423, d: 200000), priceShown: "0.117115")]
    }

    private func book(_ json: String) throws -> StellarBook { try StellarMarketData.parseBook(Data(json.utf8)) }

    /// Horizon's exact fractions are kept on each level.
    func testTheBookKeepsEachLevelsExactFraction() throws {
        let read = try book(xlmBook)
        XCTAssertEqual(read.bids.first?.fraction, StellarPrice(n: 50000, d: 429943))
        XCTAssertEqual(read.asks.last?.fraction, StellarPrice(n: 7371, d: 62500))
    }

    /// The account's own offers come off the book, on both sides and both ways round: what is left is other traders.
    func testTheAccountsOwnOffersComeOffTheBook() throws {
        let xlm = StellarLimitMarket.excludingOwn(try book(xlmBook), base: "native", counter: usdc, own: own)
        XCTAssertEqual(xlm.bids.map(\.priceText), ["0.108"], "the three own USDC offers were the top bids")
        XCTAssertEqual(xlm.asks.map(\.priceText), ["0.117936"], "the own XLM offer was the best ask")
        let usdcSide = StellarLimitMarket.excludingOwn(try book(usdcBook), base: usdc, counter: "native", own: own)
        XCTAssertEqual(usdcSide.bids.map(\.priceText), ["8.4791751"])
        XCTAssertEqual(usdcSide.asks.map(\.priceText), ["9.2592593"])
    }

    /// A level shared with someone else keeps their part.
    func testASharedLevelKeepsTheOthersPart() throws {
        let mine = [StellarLimitMarket.Own(offerId: "1", selling: "native", buying: usdc, amount: 400, price: StellarPrice(n: 23423, d: 200000), priceShown: "0.117115")]
        let left = StellarLimitMarket.excludingOwn(try book(xlmBook), base: "native", counter: usdc, own: mine)
        XCTAssertEqual(try XCTUnwrap(left.asks.first).size, 600, accuracy: 1e-7)
    }

    /// Market's price is the best bid rounded down, never up past it, and fits the network's 32-bit price.
    func testMarketsPriceIsTheBestBidRoundedDown() throws {
        XCTAssertEqual(StellarLimitMarket.fillText(StellarBookLevel(price: 8.4791751, size: 1, priceText: "8.4791751", fraction: StellarPrice(n: 62500, d: 7371))), "8.4791751")
        XCTAssertEqual(StellarLimitMarket.fillText(StellarBookLevel(price: 0.108, size: 1, priceText: "0.108", fraction: StellarPrice(n: 27, d: 250))), "0.108")
        // 1/3 = 0.33333333…: seven places, rounded down.
        XCTAssertEqual(StellarLimitMarket.fillText(StellarBookLevel(price: 1.0 / 3, size: 1, priceText: "0.3333333", fraction: StellarPrice(n: 1, d: 3))), "0.3333333")
        // 2/3: rounded to nearest it would read 0.6666667 and sit above the bid.
        XCTAssertEqual(StellarLimitMarket.fillText(StellarBookLevel(price: 2.0 / 3, size: 1, priceText: "0.6666667", fraction: StellarPrice(n: 2, d: 3))), "0.6666666")
        // A large price drops places until its digits fit 32 bits: 12345.6789012 → 12345.67890 (1234567890 fits).
        let big = try XCTUnwrap(StellarLimitMarket.fillText(StellarBookLevel(price: 12345.6789012, size: 1, priceText: "12345.6789012", fraction: StellarPrice(n: 123456789012, d: 10000000))))
        XCTAssertEqual(big, "12345.6789")
        for text in ["8.4791751", "0.108", "0.3333333", "0.6666666", big] {
            let value = try XCTUnwrap(Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")))
            XCTAssertLessThanOrEqual(NSDecimalNumber(decimal: value * Decimal(10_000_000)).int64Value, Int64(Int32.max) * 10_000_000)
        }
        XCTAssertNil(StellarLimitMarket.fillText(StellarBookLevel(price: 1e-8, size: 1, priceText: "0.00000001", fraction: StellarPrice(n: 1, d: 100_000_000))))
    }

    /// Market's chip writes that price; the steps above it still wait.
    func testTheChipsWriteMarketAndStepsAboveIt() {
        let bid = StellarBookLevel(price: 0.108, size: 47, priceText: "0.108", fraction: StellarPrice(n: 27, d: 250))
        XCTAssertEqual(StellarLimitOrderView.chipPrice(0, bid), "0.108")
        XCTAssertEqual(StellarLimitOrderView.chipPrice(1, bid), "0.10908")
        XCTAssertEqual(StellarLimitOrderView.presets, [0, 1, 5, 10])
    }

    /// The account's case: selling XLM at Market (the best bid from someone else) would reach its own USDC offers above
    /// it, which Stellar refuses; the form says so and names the order to cancel.
    func testAnOrderThatWouldReachTheAccountsOwnIsCaught() throws {
        let others = StellarLimitMarket.excludingOwn(try book(xlmBook), base: "native", counter: usdc, own: own)
        let mine = StellarLimitMarket.ownBids(base: "native", counter: usdc, own: own)
        XCTAssertEqual(mine.count, 3)
        guard case let .crossesOwn(reached) = StellarLimitMarket.outlook(price: Decimal(string: "0.108")!, amount: 10, others: others, ownBids: mine) else {
            return XCTFail("Market would trade with the account's own 1 USDC offer")
        }
        XCTAssertEqual(reached.offerId, "1399870", "the highest own bid is reached first")
        // The own bid is exactly 50000/429943 = 0.11629448…, which Horizon writes rounded up as 0.1162945: just below it is
        // caught; Horizon's rounded figure is already above it and is not.
        if case .crossesOwn = StellarLimitMarket.outlook(price: Decimal(string: "0.1162944")!, amount: 10, others: others, ownBids: mine) {} else { XCTFail() }
        if case .crossesOwn = StellarLimitMarket.outlook(price: Decimal(string: "0.1162945")!, amount: 10, others: others, ownBids: mine) { XCTFail() }
    }

    /// Without its own offers in the way: Market fills now, a bigger amount partly, a higher price waits, and an empty
    /// side says nobody is buying.
    func testTheFormSaysWhetherAnOrderFillsOrWaits() throws {
        let others = StellarLimitMarket.excludingOwn(try book(xlmBook), base: "native", counter: usdc, own: own)
        let price = Decimal(string: "0.108")!
        XCTAssertEqual(StellarLimitMarket.outlook(price: price, amount: 10, others: others, ownBids: []), .fillsNow)
        guard case let .partly(fills) = StellarLimitMarket.outlook(price: price, amount: 100_000, others: others, ownBids: []) else { return XCTFail() }
        XCTAssertEqual(fills, 5088.6288831 / 0.108, accuracy: 1e-6)
        guard case let .fillsUpTo(size) = StellarLimitMarket.outlook(price: price, amount: nil, others: others, ownBids: []) else { return XCTFail() }
        XCTAssertEqual(size, fills, accuracy: 1e-6)
        guard case let .waits(best, gap) = StellarLimitMarket.outlook(price: Decimal(string: "0.12")!, amount: 10, others: others, ownBids: []) else { return XCTFail() }
        XCTAssertEqual(best.priceText, "0.108")
        XCTAssertEqual(gap, 10, accuracy: 1e-9)
        XCTAssertEqual(StellarLimitMarket.outlook(price: price, amount: 10, others: StellarBook(), ownBids: []), .nobodyBuying)
    }

    /// Other traders' bids above the account's own take the whole amount first: the own offer is never reached.
    func testBetterBidsFromOthersComeFirst() {
        let others = StellarBook(bids: [StellarBookLevel(price: 0.12, size: 50, priceText: "0.12", fraction: StellarPrice(n: 3, d: 25))])
        let mine = [StellarLimitMarket.Own(offerId: "9", selling: usdc, buying: "native", amount: 1, price: StellarPrice(n: 429943, d: 50000), priceShown: "8.59886")]
        XCTAssertEqual(StellarLimitMarket.outlook(price: Decimal(string: "0.11")!, amount: 40, others: others, ownBids: mine), .fillsNow)
        if case .crossesOwn = StellarLimitMarket.outlook(price: Decimal(string: "0.11")!, amount: 60, others: others, ownBids: mine) {} else { XCTFail() }
    }

    /// The own bid's price as the form writes prices, rounded up: an order has to go above it.
    func testTheOwnBidsPriceIsWrittenRoundedUp() {
        XCTAssertEqual(StellarLimitMarket.ceilText(StellarPrice(n: 50000, d: 429943)), "0.1162945")
        XCTAssertEqual(StellarLimitMarket.ceilText(StellarPrice(n: 1, d: 1)), "1")
        XCTAssertEqual(StellarLimitMarket.ceilText(StellarPrice(n: 1, d: 3)), "0.3333334")
    }

    /// A level at exactly the own bid's price isn't counted as filled before it, even where Horizon rounded it up.
    func testALevelAtTheOwnBidsPriceDoesntComeFirst() {
        let same = StellarBookLevel(price: 0.1162945, size: 50, priceText: "0.1162945", fraction: StellarPrice(n: 50000, d: 429943))
        let mine = [StellarLimitMarket.Own(offerId: "1399870", selling: usdc, buying: "native", amount: 1, price: StellarPrice(n: 429943, d: 50000), priceShown: "8.59886")]
        if case .crossesOwn = StellarLimitMarket.outlook(price: Decimal(string: "0.108")!, amount: 5, others: StellarBook(bids: [same]), ownBids: mine) {} else { XCTFail() }
    }

    /// Waiting, the best bid is named as a price that reaches it, and the gap is measured from that price.
    func testWaitingNamesAPriceThatReachesTheBestBid() {
        let bid = StellarBookLevel(price: 0.0952381, size: 10, priceText: "0.0952381", fraction: StellarPrice(n: 2, d: 21))
        XCTAssertEqual(StellarLimitMarket.fillText(bid), "0.095238")
        guard case let .waits(_, gap) = StellarLimitMarket.outlook(price: Decimal(string: "0.0952381")!, amount: 1, others: StellarBook(bids: [bid]), ownBids: []) else { return XCTFail() }
        XCTAssertGreaterThan(gap, 0)
    }

    /// A trade Horizon names with a made-up id (2^62 or more) was taken at once, not a waiting order's fill.
    func testInstantHopsAreNotWaitingOrderFills() {
        XCTAssertTrue(StellarLimitMarket.isWaitingOrderFill(offerId: "1399870"))
        XCTAssertFalse(StellarLimitMarket.isWaitingOrderFill(offerId: "4639053292339478529"))
        XCTAssertFalse(StellarLimitMarket.isWaitingOrderFill(offerId: nil))
        XCTAssertFalse(StellarLimitMarket.isWaitingOrderFill(offerId: ""))
    }

    /// The form no longer takes the middle of the book, and every new line is in the app's five languages.
    func testTheFormHasNoMidpointAndItsWordsAreTranslated() throws {
        var folder = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { folder.deleteLastPathComponent() }
        let screen = try String(contentsOf: folder.appendingPathComponent("DyorHQ/Lite/Trade/StellarLimitOrderView.swift"), encoding: .utf8)
        XCTAssertFalse(screen.contains("(bid + ask) / 2"))
        XCTAssertTrue(screen.contains("StellarLimitMarket.excludingOwn(read, base: baseSpec, counter: counterSpec, own: own)"))
        XCTAssertTrue(screen.contains("isDisabled: amount == nil || price == nil || store == nil || crossesOwn"))
        let data = try Data(contentsOf: folder.appendingPathComponent("Internal/Resources/StellarSwap.xcstrings"))
        let strings = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["strings"] as? [String: Any])
        for key in ["Fills now, at this price or better.", "%@ %@ fills now. The rest waits for a buyer at this price.",
                    "Waits for a buyer. The best bid now is %@ %@, %@ lower.", "Nobody else is buying %@ on the order book now. The order waits for a buyer.",
                    "This price would trade with your own open order, which pays %@ %@ for 1 %@. Cancel that order or set a higher price.", "Cancel That Order",
                    "Instant now: %@", "Use Instant", "Order filled.", "Recently Filled", "Sold %@ for %@", "What happens"] {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], key)
            XCTAssertEqual(Set(((entry["localizations"] as? [String: Any]) ?? [:]).keys), ["es", "fr", "ko", "zh-Hans"], key)
        }
    }
}
