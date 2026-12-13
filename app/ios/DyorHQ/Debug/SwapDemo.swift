// The Swap demo: DEBUG + Simulator only, compiled out of every other build. Launched with `-SwapDemo <state>`, it shows
// one of Swap's screens with fixture data and no network, for QA screenshots: empty, fetching, quoted, details, route,
// review, progress, complete, failed. The form, the Details and Route sheets, the review's layout and the run screens are
// the app's own views; the swap's model reads a fixture source (no server, no key), and nothing is built, signed or sent.
// Everything written here is a DEBUG-only QA tool's: not localized, and written with `Text(verbatim:)` only.
#if DEBUG && targetEnvironment(simulator)
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// The demo's launch argument and states.
enum SwapDemo {
    static let argument = "-SwapDemo" // not localized: a launch argument

    enum State: String, CaseIterable {
        case empty, fetching, quoted, details, route, review, progress, complete, failed
    }

    /// The app was launched with `-SwapDemo`.
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    /// `-SwapDemo <state>`; empty when the state is missing or unknown.
    static var state: State {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count else { return .empty }
        return State(rawValue: arguments[index + 1]) ?? .empty
    }

    /// The demo's swap: 1,000 XLM for USDC.
    static let amountText = "1000"
    static let amountIn: Int64 = 10_000_000_000
    static let amountOut: Int64 = 1_489_700_000
    static let xlmContract = "CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"
    static let usdcContract = "CBIELTK6YBZJU5UP2WWQEUCYKLPU6AUNZ2BQ4WWFEIE3USCIHMXQDAMA"
    static let usdcClassic = "USDC:GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5"

    static func decode<T: Decodable>(_ json: String) -> T? { try? JSONDecoder().decode(T.self, from: Data(json.utf8)) }

    static func row(_ id: String, code: String, name: String, contract: String, classic: String, price: Double) -> StellarMarketRow? {
        decode("""
            {"id": "\(id)", "kind": "registry", "contract": "\(contract)", "classic": "\(classic)", "code": "\(code)", "name": "\(name)",
             "decimals": 7, "logo": null, "image": null, "verified": true, "badges": [], "note": null, "priceUsd": \(price), "change24h": null,
             "isNew": false, "volume24hUsd": null, "marketCapUsd": null, "priceSource": {"kind": "reference"}, "stale": false, "launch": null}
            """)
    }

    static var markets: [StellarMarketRow] {
        [row("XLM", code: "XLM", name: "Stellar Lumens", contract: xlmContract, classic: "native", price: 0.149),
         row("USDC", code: "USDC", name: "USD Coin", contract: usdcContract, classic: usdcClassic, price: 1)].compactMap { $0 }
    }

    static func token(_ code: String) -> StellarSwapToken {
        let usdc = code == "USDC"
        return StellarSwapToken(id: code, code: code, name: nil, decimals: 7, classic: usdc ? usdcClassic : "native",
                                contract: usdc ? usdcContract : xlmContract, image: nil, badges: [], verified: true, imitates: nil, phase: nil,
                                priceUsd: usdc ? 1 : 0.149)
    }

    /// The review's figures, as the sheet draws them once the plan is built.
    static var presentation: StellarSwapPresentation {
        StellarSwapPresentation(sell: token("XLM"), buy: token("USDC"), amountIn: amountIn, received: amountOut,
                                rate: StellarSwapRate(sellCode: "XLM", buyCode: "USDC", amountIn: amountIn, inDecimals: 7, amountOut: amountOut, outDecimals: 7),
                                impactBps: 12, impactWarns: false, venue: "Soroswap", route: "XLM → USDC", slippage: NumberStyle.basisPoints(100),
                                value: StellarSwapWords.valueRow(149, 148.97, lossBps: 2))
    }
}

/// Puts the demo over the app when it was launched with `-SwapDemo`.
struct SwapDemoCover: ViewModifier {
    @State private var shown = SwapDemo.requested

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $shown) { SwapDemoView() }
    }
}

/// The account's store as the demo's Swap sees it: an account with 1,432.43 XLM to spend, USDC enabled, the server's
/// default fee estimates, and one quote (Soroswap best, the Stellar DEX behind), or, for `fetching`, a quote that never
/// comes. Nothing is built.
@MainActor
final class SwapDemoSource: StellarSwapSource {
    let address = "GCLJGH5ZEKQ4G5FLKD6Z5667CUAWQZCNZRMDZLSZKARC6GMOTN46BNYH" // not localized: a fixture address
    let config: LiteConfig?
    let account: AccountView?
    let holdings: StellarHoldings? = nil
    let fees: StellarFees?
    private let quoteNever: Bool

    struct NotBuilt: Error {}

    init(fetching: Bool) {
        quoteNever = fetching
        let asset = { (id: String, contract: String, classic: String) in
            "{\"id\": \"\(id)\", \"code\": \"\(id)\", \"name\": \"\(id)\", \"decimals\": 7, \"contract\": \"\(contract)\", \"classic\": \"\(classic)\"}"
        }
        config = SwapDemo.decode("""
            {"network": "testnet", "passphrase": "Test SDF Network ; September 2015", "rpcUrl": "https://soroban-testnet.stellar.org",
             "horizonUrl": "https://horizon-testnet.stellar.org", "activation": "friendbot", "sponsor": "",
             "assets": [\(asset("XLM", SwapDemo.xlmContract, "native")), \(asset("USDC", SwapDemo.usdcContract, SwapDemo.usdcClassic))],
             "contracts": {"soroswapRouter": "CCJUD55AG6W5HAI5LRVNKAE5WDP5XGZBUDS5WNTIVDU7O264UZZE7BRD", "blendPools": []},
             "allowlist": {}, "bridge": {"routes": []}, "flags": {"enabled": true}, "minBuild": 1}
            """)
        account = SwapDemo.decode("""
            {"address": "\(address)", "exists": true, "network": "testnet", "activation": "friendbot", "sponsor": "",
             "balances": [{"asset": "XLM", "code": "XLM", "name": "Stellar Lumens", "contract": "\(SwapDemo.xlmContract)", "classic": "native",
               "decimals": 7, "balance": "14339300000", "enabled": true, "kind": "native", "verified": true},
              {"asset": "USDC", "code": "USDC", "name": "USD Coin", "contract": "\(SwapDemo.usdcContract)", "classic": "\(SwapDemo.usdcClassic)",
               "decimals": 7, "balance": "0", "enabled": true, "kind": "classic", "verified": true}],
             "xlm": {"balance": "14339300000", "minBalance": "15000000", "sellingLiabilities": "0", "spendable": "14324300000",
                     "baseReserve": "5000000", "reserves": {"base": 3, "subentries": 1, "sponsoring": 0, "sponsored": 0}}}
            """)
        fees = SwapDemo.decode("""
            {"network": "testnet", "baseReserve": "5000000", "baseFee": "100", "inclusionFee": {"classic": "100", "soroban": "100"},
             "estimates": {"swap_sdex": "10000", "swap_soroswap": "500000", "swap_aquarius": "500000", "trust": "10000"}, "estimateBasis": {}}
            """)
    }

    func maxAmount(asset: String, stepKind: String, newReserves: Int) -> Int64 {
        guard let xlm = account?.xlm, let spendable = Int64(xlm.spendable) else { return 0 }
        return max(0, spendable - 1_000_000)
    }

    func swapQuote(sell: String, buy: String, amount: Int64, slippageBps: Int) async throws -> SwapQuote {
        if quoteNever { try await Task.sleep(for: .seconds(86_400)) }
        let out = Int64(Double(SwapDemo.amountOut) * Double(amount) / Double(SwapDemo.amountIn))
        let path = "[\"\(SwapDemo.xlmContract)\", \"\(SwapDemo.usdcContract)\"]"
        let expires = ISO8601DateFormatter().string(from: Date().addingTimeInterval(60))
        guard let quote: SwapQuote = SwapDemo.decode("""
            {"quoteId": "demo", "sell": "\(sell)", "buy": "\(buy)", "amountIn": "\(amount)", "slippageBps": \(slippageBps),
             "best": {"venue": "soroswap", "amountOut": "\(out)", "path": [], "minOut": "\(out - out / 100)"}, "alternatives": [],
             "expiresAt": "\(expires)",
             "routes": [{"venue": "soroswap", "amountOut": "\(out)", "minOut": "\(out - out / 100)", "priceImpactBps": 12, "path": \(path), "best": true,
                         "valueInUsd": 149.0, "valueOutUsd": 148.97, "totalLossBps": 2},
                        {"venue": "sdex", "amountOut": "\(out - out / 300)", "minOut": "\(out - out / 100 - out / 300)", "priceImpactBps": 30,
                         "path": ["native", "\(SwapDemo.usdcClassic)"], "best": false}],
             "needsEnable": []}
            """) else { throw NotBuilt() }
        return quote
    }

    func swapPlan(_ quote: SwapQuote, venue: String?, selling: LiteSpendAsset?, buying: LiteSpendAsset?, acceptHighImpact: Bool) async throws -> PreparedAction {
        throw NotBuilt()
    }

    func readActivity(section: String?, kind: String?, period: VolumePeriodKey?) async -> (items: [StellarActivityItem], status: LiteReadStatus) {
        ([], .read)
    }
}

/// The demo's screen: Swap's form on the fixture source, with the sheet its state names over it.
struct SwapDemoView: View {
    let state = SwapDemo.state
    @State private var model = StellarSwapModel(defaults: SwapDemoView.defaults())
    @State private var source = SwapDemoSource(fetching: SwapDemo.state == .fetching)
    @State private var details: StellarSwapDetailsSheet.Page?
    @State private var reviewing = false

    /// A fresh store of settings, so the demo's slippage is the default.
    private static func defaults() -> UserDefaults {
        let suite = "swap-demo" // not localized: a settings suite
        guard let defaults = UserDefaults(suiteName: suite) else { return .standard }
        // Key by key: only the app's erase (`AppLockStore`) removes a whole domain.
        for key in defaults.persistentDomain(forName: suite)?.keys.map({ $0 }) ?? [] { defaults.removeObject(forKey: key) }
        return defaults
    }

    var body: some View {
        NavigationStack {
            StellarSwapForm(model: model, focusOnAppear: true, isCovered: details != nil || reviewing, onPick: { _ in }, onDetails: { details = .details }, onReview: { reviewing = true },
                            onLaunch: { _ in })
                .navigationTitle(TradeMode.swap.label)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color.brandCanvas, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .principal) { Text(verbatim: TradeMode.swap.label).font(.brandTitle).foregroundStyle(Color.brandInk) }
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button {} label: { Image(systemName: "list.bullet.rectangle") }
                        Button {} label: { Image(systemName: "clock.arrow.circlepath") }
                    }
                    ToolbarItem(placement: .topBarTrailing) { Button {} label: { Image(systemName: "slider.horizontal.3") } }
                }
                .tint(Color.brandInk)
        }
        .task {
            model.attach(source)
            model.markets = SwapDemo.markets
            if state != .empty { model.amountText = SwapDemo.amountText }
            await model.quote()
        }
        .onChange(of: model.shownRoute != nil) { _, quoted in
            guard quoted else { return }
            switch state {
            case .details: details = .details
            case .route: details = .route
            case .review, .progress, .complete, .failed: reviewing = true
            case .empty, .fetching, .quoted: break
            }
        }
        .sheet(item: $details) { page in StellarSwapDetailsSheet(model: model, start: page) }
        .sheet(isPresented: $reviewing) { SwapDemoReview(state: state) }
    }
}

/// The review sheet's screens with the demo's figures: the review as it reads once the plan is built (Confirm on, Face
/// ID's glyph), then in progress, complete or failed, full height.
private struct SwapDemoReview: View {
    let state: SwapDemo.State
    @Environment(\.dismiss) private var dismiss
    @State private var detent = StellarSwapStage.reviewDetent

    private var swap: StellarSwapPresentation { SwapDemo.presentation }

    private var sold: StellarBoundRows.SpendLine {
        StellarBoundRows.SpendLine(asset: SwapDemo.xlmContract, units: SwapDemo.amountIn, text: StellarFormat.amount(SwapDemo.amountIn, code: "XLM"))
    }

    var body: some View {
        Group {
            switch state {
            case .progress:
                StellarSwapRunScreen(kind: .progress, sell: swap.sell, buy: swap.buy,
                                     sentence: StellarSwapReviewWords.inProgress(sold.text, to: "USDC"), onClose: { dismiss() }) {
                    StellarTransactionProgress(steps: [.preparing("Swap 1,000 XLM for USDC")], look: .brand) // not localized: a fixture step
                }
            case .complete:
                StellarSwapRunScreen(kind: .complete, sell: swap.sell, buy: swap.buy,
                                     sentence: StellarSwapReviewWords.receipt(sold.text, received: swap.buy.shownAmount(1_489_912_000),
                                                                              quoted: swap.buy.shownAmount(SwapDemo.amountOut)),
                                     onViewTransaction: {}, onClose: { dismiss() }, onDone: { dismiss() }) { EmptyView() }
            case .failed:
                StellarSwapRunScreen(kind: .failed(sent: false), sell: swap.sell, buy: swap.buy,
                                     sentence: StellarSwapReviewWords.inProgress(sold.text, to: "USDC"),
                                     reason: "The price moved past your slippage. Nothing left your account.", // not localized: a fixture reason
                                     onClose: { dismiss() }, onTryAgain: { dismiss() }) { EmptyView() }
            default:
                StellarSwapReviewLayout(
                    swap: swap, networkLabel: "\(StellarChain.name) \(liteTr(TestnetBadge.resource))", wallet: "GCLJ…BNYH", sold: sold,
                    minimums: [StellarFormat.amount(SwapDemo.amountOut - SwapDemo.amountOut / 100, code: "USDC")],
                    feeLabel: Text(verbatim: "Network fee"),
                    fee: StellarFormat.feeAbout(stroops: 500_000),
                    confirm: .init(canSign: true, title: "Swap", hold: nil, prompts: true, busy: false, off: false),
                    onCancel: { dismiss() }, onConfirm: {}
                ) {
                    EmptyView()
                } notes: {
                    Paragraph(StellarSwapWords.testnetNote)
                } status: {
                    EmptyView()
                }
            }
        }
        .presentationDetents([StellarSwapStage.reviewDetent, .large], selection: $detent)
        .presentationBackground(state == .review ? Color.brandMidnight : Color.brandCanvas)
        .interactiveDismissDisabled(state == .progress)
        .onAppear { if state != .review { detent = .large } }
    }
}
#endif
#endif
