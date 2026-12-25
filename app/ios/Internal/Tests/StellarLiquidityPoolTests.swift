// A graduated coin's pool page (StellarLiquidityPoolView): its price is the pool's own, from what it holds; its figures
// read "—" until the pool is read; Provide Liquidity sits under Swap on the coin's page and opens the pool; an add says
// it covers the whole price range; and every new line is in the app's five languages.
@testable import Alliodesk
import DyorKit
import DyorLite
import StellarKit
import XCTest

final class StellarLiquidityPoolTests: XCTestCase {
    /// 1,000,000 coins against 12,500 XLM: one coin is 0.0125 XLM.
    private let reserves = LiquidityReserves(token: 1_000_000 * 10_000_000, quote: 12_500 * 10_000_000, total: 111_803 * 10_000_000)

    func testThePriceIsThePoolsOwn() throws {
        XCTAssertEqual(try XCTUnwrap(StellarLiquidityPoolView.price(reserves)), 0.0125, accuracy: 1e-12)
        XCTAssertEqual(StellarLiquidityPoolView.priceLine(reserves, symbol: "CAT", quoteCode: "XLM"), "1 CAT = \(NumberStyle.number(0.0125)) XLM")
    }

    func testAnUnreadOrEmptyPoolShowsNoFigure() {
        XCTAssertNil(StellarLiquidityPoolView.price(nil))
        XCTAssertNil(StellarLiquidityPoolView.price(LiquidityReserves(token: 0, quote: 5, total: 1)))
        XCTAssertNil(StellarLiquidityPoolView.price(LiquidityReserves(token: 5, quote: 0, total: 1)))
        XCTAssertEqual(StellarLiquidityPoolView.priceLine(nil, symbol: "CAT", quoteCode: "XLM"), "—")
        XCTAssertEqual(StellarLiquidityPoolView.totalLiquidity(nil, quoteCode: "XLM"), "—")
        XCTAssertEqual(StellarLiquidityPoolView.quoteAmount(nil, quoteCode: "XLM"), "—")
        XCTAssertEqual(StellarLiquidityPoolView.quoteAmount("soon", quoteCode: "XLM"), "—")
    }

    /// The pool's value in its quote asset is twice its quote side; the day's volume arrives in base units.
    func testTotalsAreInTheQuoteAsset() {
        XCTAssertEqual(StellarLiquidityPoolView.totalLiquidity(reserves, quoteCode: "XLM"), "\(NumberStyle.number(25_000, compact: true)) XLM")
        XCTAssertEqual(StellarLiquidityPoolView.quoteAmount("12500000", quoteCode: "USDC"), "\(NumberStyle.number(1.25, compact: true)) USDC")
    }

    /// The first add for an account opens the explainer; once seen, the add itself.
    func testTheFirstAddExplains() throws {
        let pool = try JSONDecoder().decode(StellarLaunchLiquidity.Pool.self, from: Data(#"""
        {"tokenReserve":"10000000000000","quoteReserve":"125000000000","totalLp":"1118030000000","lockedLp":"1118029999000","usersLp":"0",
         "feeBps":30,"volume24hQuote":"12500000","feeApr24hBps":12,"holderSharing":true}
        """#.utf8))
        let address = "GTESTPOOLPAGE\(UUID().uuidString)"
        let key = StellarLaunchLiquiditySection.explainedKey(address)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertEqual(StellarLaunchLiquiditySection.opening(pool, reserves, held: 0, address: address).id, "explain")
        XCTAssertEqual(StellarLaunchLiquiditySection.opening(pool, reserves, held: 0, address: nil).id, "explain")
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertEqual(StellarLaunchLiquiditySection.opening(pool, reserves, held: 0, address: address).id, "add")
    }

    func testProvideLiquiditySitsUnderSwapAndItsWordsAreTranslated() throws {
        var folder = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { folder.deleteLastPathComponent() }
        let page = try String(contentsOf: folder.appendingPathComponent("DyorHQ/Lite/Launch/StellarLaunchDetailView.swift"), encoding: .utf8)
        let swap = try XCTUnwrap(page.range(of: #"Label("Swap \(symbol) on \(venueName)""#))
        let provide = try XCTUnwrap(page.range(of: #"Text("Provide Liquidity", tableName: "StellarLaunch""#))
        let fee = try XCTUnwrap(page.range(of: #"LabeledContent("Pool fee""#))
        XCTAssertLessThan(swap.lowerBound, provide.lowerBound)
        XCTAssertLessThan(provide.lowerBound, fee.lowerBound)
        // Only while the launchpad says liquidity is open, and it opens the pool's page.
        XCTAssertTrue(page[swap.upperBound..<provide.lowerBound].contains("if liquidityOpen {"))
        XCTAssertTrue(page.contains(".navigationDestination(isPresented: $showingPool)"))
        XCTAssertTrue(page.contains("StellarLiquidityPoolView(token: token, symbol: symbol"))
        // The viewer's own liquidity shows on the coin's page, and the pool's page reads the pool itself.
        XCTAssertTrue(page.contains("if let position = liquidity.position {"))
        let pool = try String(contentsOf: folder.appendingPathComponent("DyorHQ/Lite/Launch/StellarLiquidityPoolView.swift"), encoding: .utf8)
        XCTAssertTrue(pool.contains("await StellarLaunchDetailView.follow(every: StellarLaunchDetailView.refresh) { await reads.read(store, token: token) }"))
        let data = try Data(contentsOf: folder.appendingPathComponent("Internal/Resources/StellarLaunch.xcstrings"))
        let strings = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["strings"] as? [String: Any])
        for key in ["Provide Liquidity", "Price", "Swap", "24h Volume", "Total liquidity", "Full range", "Current price", "Min price", "Max price", "Price range",
                    "Deposit tokens", "Add liquidity", "Remove liquidity", "Your liquidity",
                    "Prices are in %@ for 1 %@. Your liquidity works at every price, so it earns its share of the pool's fee on every trade. This pool has no custom ranges.",
                    "Anyone can add liquidity to this pool and earn a share of its fee. Alliodesk takes no share of what your liquidity earns."] {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], key)
            XCTAssertEqual(Set(((entry["localizations"] as? [String: Any]) ?? [:]).keys), ["es", "fr", "ko", "zh-Hans"], key)
        }
    }
}
