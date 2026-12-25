// A graduated Stellar coin's pool, opened by Provide Liquidity under the coin page's Swap button
// (docs/DESIGN-launch-liquidity.md §5): the pair and its venue, the pool's own price, the day's volume and what the
// pool holds, the coin's price chart, the pool's liquidity and the viewer's position, and the buttons that swap, add and
// remove. Every position covers the whole price range: the pool is Soroswap's, which has no ranges.
// Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

struct StellarLiquidityPoolView: View {
    let token: String
    let symbol: String
    let quoteID: String
    let quoteCode: String
    let venueName: String
    /// The pool and the viewer's position, shared with the coin page. This page reads them itself while it is open
    /// (a page under another stops its own reads).
    let reads: StellarLiquidityReads
    /// Whether the viewer can act (a session that signs): a watched account sees the pool and its position only.
    let canAct: Bool
    /// The coin page's chart: its points, whether they are still being read, and its tint.
    let points: [PricePoint]
    let chartLoading: Bool
    let tint: Color
    /// Tells the coin page to read the pool again.
    let retry: () -> Void
    let onSettled: () -> Void
    @Environment(\.stellarSession) private var session
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: StellarLiquiditySheet?
    /// Counts a Try again, a pull to refresh and a settled add or removal: each reads the pool again at once.
    @State private var readsAgain = 0

    var body: some View {
        List {
            headerSection
            Section {
                StellarPriceChart(points: points, isLoading: chartLoading, tint: tint)
                    .frame(height: 180)
                    .padding(.vertical, 4)
                    .accessibilityLabel(Text("Price from curve trades and the \(venueName) pool", tableName: "StellarLaunch", comment: "VoiceOver: a graduated Stellar coin's price chart, drawn from its curve's trades and then its pool's. The value is the venue's name (Soroswap)"))
            } header: {
                Text("Price", tableName: "StellarLaunch", comment: "[tight] Header of the price chart on a launch pool's page")
            }
            StellarLaunchLiquiditySection(symbol: symbol, quoteCode: quoteCode, reads: reads, canAct: canAct, sheet: $sheet) { readAgain() }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Text(verbatim: "\(symbol) / \(quoteCode)"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { readAgain() }
        // At once, then every `StellarLaunchDetailView.refresh` while the app is active, and again on each `readsAgain`.
        .task(id: "\(readsAgain)-\(scenePhase == .active)-\(session?.store.map { String(describing: ObjectIdentifier($0)) } ?? "")") {
            guard scenePhase == .active, let store = session?.store else { return }
            await StellarLaunchDetailView.follow(every: StellarLaunchDetailView.refresh) { await reads.read(store, token: token) }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                // The page's one filled button is Add liquidity: Swap, which leaves the page, is bordered at the same size.
                Button {
                    router.openStellarSwap(sell: quoteID, buy: token)
                } label: {
                    Label {
                        Text("Swap", tableName: "StellarLaunch", comment: "[tight] Button on a launch pool's page: opens Swap with the coin")
                    } icon: {
                        Image(systemName: "arrow.left.arrow.right")
                    }
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                PrimaryButton(title: liteTr(LocalizedStringResource("Add liquidity", table: "StellarLaunch", comment: "[tight] Button on a graduated coin's pool page: add to its pool")), systemImage: "plus",
                              isDisabled: !canAct || reads.pool?.pool == nil || reads.reserves == nil) {
                    guard let pool = reads.pool?.pool, let reserves = reads.reserves else { return }
                    sheet = StellarLaunchLiquiditySection.opening(pool, reserves, held: reads.position.flatMap { Int64($0.lp) } ?? 0, address: session?.store?.address)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .sheet(item: $sheet) { sheet in
            StellarLiquiditySheetView(sheet: sheet, reads: reads, token: token, symbol: symbol, quoteID: quoteID, quoteCode: quoteCode,
                                      present: { self.sheet = $0 }) {
                readAgain()
                onSettled()
            }
        }
    }

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(verbatim: "\(symbol) / \(quoteCode)").font(.title3.weight(.semibold))
                    badge(venueName)
                }
                Text(verbatim: Self.priceLine(reads.reserves, symbol: symbol, quoteCode: quoteCode))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.vertical, 2)
            // One element to VoiceOver: the pair, its venue and its price.
            .accessibilityElement(children: .combine)
            HStack(spacing: 0) {
                stat(Text("24h Volume", tableName: "StellarLaunch", comment: "[tight] A launch pool's page: what traded in the pool in the last 24 hours"),
                     Self.quoteAmount(reads.pool?.pool?.volume24hQuote, quoteCode: quoteCode))
                Divider().frame(height: 34)
                stat(Text("Total liquidity", tableName: "StellarLaunch", comment: "[tight] A launch pool's page: the value of everything the pool holds, in its quote asset"),
                     Self.totalLiquidity(reads.reserves, quoteCode: quoteCode))
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 5))
    }

    private func stat(_ label: Text, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(verbatim: value).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            label.font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        // VoiceOver reads the name, then the figure.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: value))
    }

    /// Reads the pool again now, here and on the coin's page.
    private func readAgain() {
        readsAgain += 1
        retry()
    }

    /// The pool's own price: what one coin is worth in the quote asset, from what the pool holds of each (both count in
    /// the same seven decimals). Nil while the pool is unread or holds none of the coin.
    static func price(_ reserves: LiquidityReserves?) -> Double? {
        guard let reserves, reserves.token > 0, reserves.quote > 0 else { return nil }
        return Double(reserves.quote) / Double(reserves.token)
    }

    /// "1 COIN = 0.0123 XLM", or "—" while the pool's price isn't known.
    static func priceLine(_ reserves: LiquidityReserves?, symbol: String, quoteCode: String) -> String {
        guard let price = price(reserves) else { return "—" }
        return "1 \(symbol) = \(NumberStyle.number(price)) \(quoteCode)"
    }

    /// Everything the pool holds, valued in the quote asset at the pool's own price: twice its quote side.
    static func totalLiquidity(_ reserves: LiquidityReserves?, quoteCode: String) -> String {
        guard let reserves, reserves.quote > 0 else { return "—" }
        return "\(NumberStyle.number(Double(reserves.quote) * 2 / 10_000_000, compact: true)) \(quoteCode)"
    }

    /// An amount of the quote asset the API sends as base units ("12500000" is 1.25).
    static func quoteAmount(_ units: String?, quoteCode: String) -> String {
        guard let units, let value = Double(units) else { return "—" }
        return "\(NumberStyle.number(value / 10_000_000, compact: true)) \(quoteCode)"
    }
}
#endif
