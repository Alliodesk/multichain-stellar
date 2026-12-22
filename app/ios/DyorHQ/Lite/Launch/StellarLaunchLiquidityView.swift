// Launch liquidity on a graduated Stellar coin's page (docs/DESIGN-launch-liquidity.md §5): the pool's depth, locked
// forever and added by users, its fee and an estimate of its yearly rate; the viewer's own position; and the sheets that
// add to the pool and take the viewer's liquidity back out, through Soroswap's router. Alliodesk takes no share of either.
// Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// The pool and the viewer's position, read by the page while liquidity is open, with the page's own parts: at once,
/// then every `StellarLaunchDetailView.refresh` while the app is active, and again on Retry, a pull to refresh or a settled
/// action. The viewer is any account in view: the owner's live, a watched account's indexed LP (the public view).
@MainActor @Observable
final class StellarLiquidityReads {
    private(set) var pool: StellarLaunchLiquidity?
    private(set) var position: StellarLiquidityPosition?
    private(set) var failed = false

    var reserves: LiquidityReserves? {
        guard let p = pool?.pool else { return nil }
        return LiquidityReserves(token: p.tokenReserve, quote: p.quoteReserve, total: p.totalLp)
    }

    func read(_ store: LiteStore, token: String) async {
        do {
            pool = try await store.launchLiquidity(token)
            failed = false
        } catch {
            if !Task.isCancelled, pool == nil { failed = true }
        }
        // A failed read keeps the last position; an answer without one clears it (all of it removed).
        if let mine = try? await store.liquidityPositions(token: token) { position = mine.first { $0.token == token } }
    }
}

/// A sheet of the Liquidity section. The page's List presents it: a Section's rows come and go as it scrolls and as reads
/// land, so none of them hosts a sheet.
enum StellarLiquiditySheet: Identifiable {
    case explain(StellarLaunchLiquidity.Pool, LiquidityReserves, held: Int64)
    case add(StellarLaunchLiquidity.Pool, LiquidityReserves, held: Int64)
    case remove(StellarLiquidityPosition, LiquidityReserves)

    var id: String {
        switch self {
        case .explain: return "explain"
        case .add: return "add"
        case .remove: return "remove"
        }
    }
}

/// The Liquidity section of a graduated coin's page, shown while launchpad v2's state says liquidity is open
/// (`actions.addLiquidity`): the pool's depth, its fee and estimated yearly rate, the viewer's position, and the buttons
/// that open the add and remove sheets (`sheet`, presented by the page).
struct StellarLaunchLiquiditySection: View {
    let symbol: String
    let quoteCode: String
    let reads: StellarLiquidityReads
    /// Whether the viewer can act (a session that signs, the coin's ticker read): a watched account sees its position only.
    let canAct: Bool
    @Binding var sheet: StellarLiquiditySheet?
    /// Whether the section has its own Add liquidity row: the pool's page has that button at its foot instead.
    var offersAdd = true
    let retry: () -> Void
    @Environment(\.stellarSession) private var session

    private var store: LiteStore? { session?.store }

    var body: some View {
        Section {
            if let p = reads.pool?.pool, let r = reads.reserves {
                LabeledContent { Text(verbatim: NumberStyle.basisPoints(p.feeBps)) } label: { Text("Pool fee") }
                LabeledContent {
                    Text(verbatim: NumberStyle.basisPoints(p.feeApr24hBps))
                } label: {
                    Text("Est. fee APR (24 h)", tableName: "StellarLaunch", comment: "[tight] A launch pool's estimated yearly yield from its trading fees, earned by liquidity providers, from the last 24 hours' volume")
                }
                LabeledContent {
                    Text(verbatim: Self.depth(lp: p.lockedLp, r, symbol: symbol, quoteCode: quoteCode))
                } label: {
                    Text("Locked forever", tableName: "StellarLaunch", comment: "[tight] The part of a launch pool's liquidity that is locked forever (the curve's)")
                }
                LabeledContent {
                    Text(verbatim: Self.depth(lp: p.usersLp, r, symbol: symbol, quoteCode: quoteCode))
                } label: {
                    Text("Added by users", tableName: "StellarLaunch", comment: "[tight] The part of a launch pool's liquidity that people added and can take out")
                }
            } else if reads.failed {
                InlineError(message: LocalizedStringResource("The pool couldn't be read.", table: "StellarLaunch", comment: "A launch pool's read failed"))
                Button("Try again") { retry() }
            } else {
                ProgressView()
            }
            if let position = reads.position { positionRows(position) }
            if let p = reads.pool?.pool, let r = reads.reserves {
                let held = reads.position.flatMap { Int64($0.lp) } ?? 0
                if offersAdd {
                    Button {
                        Haptics.tap()
                        sheet = Self.opening(p, r, held: held, address: store?.address)
                    } label: {
                        Label { Text("Add liquidity", tableName: "StellarLaunch", comment: "[tight] Button on a graduated coin's page: add to its pool") } icon: { Image(systemName: "plus.circle") }
                    }
                    .disabled(!canAct)
                }
                if let position = reads.position {
                    Button {
                        Haptics.tap()
                        sheet = .remove(position, r)
                    } label: {
                        Label { Text("Remove liquidity", tableName: "StellarLaunch", comment: "[tight] Button on a graduated coin's page: take the user's own liquidity out of its pool") } icon: { Image(systemName: "minus.circle") }
                    }
                    .disabled(!canAct)
                }
            }
        } header: {
            Text("Liquidity", tableName: "StellarLaunch", comment: "[tight] Header of a graduated coin's pool section")
        } footer: {
            Paragraph(LocalizedStringResource("Anyone can add liquidity to this pool and earn its fee. Alliodesk takes no share of what your liquidity earns.", table: "StellarLaunch", comment: "Footer of a graduated coin's pool section: liquidity people add earns the pool's fee on its share, and Alliodesk takes none of it (Alliodesk's own share comes only from the locked liquidity, as the coin's page says). Alliodesk is never translated"))
        }
    }

    @ViewBuilder private func positionRows(_ p: StellarLiquidityPosition) -> some View {
        LabeledContent {
            Text(verbatim: Self.share(p.shareBps))
        } label: {
            Text("Your share", tableName: "StellarLaunch", comment: "[tight] The user's share of a launch pool")
        }
        LabeledContent {
            Text(verbatim: "\(StellarFormat.units(p.tokenAmount, compact: true)) \(symbol) · \(StellarFormat.units(p.quoteAmount, compact: true)) \(quoteCode)")
        } label: {
            Text("Your liquidity", tableName: "StellarLaunch", comment: "[tight] What the user's liquidity in a launch pool would withdraw now, fees included")
        }
        LabeledContent {
            if p.pending {
                Text("Updating…", tableName: "StellarLaunch", comment: "[tight] Fees earned while the indexer hasn't read the user's latest add or removal")
            } else if let fees = p.feesEarned {
                Text(verbatim: "\(StellarFormat.units(fees.token, compact: true)) \(symbol) · \(StellarFormat.units(fees.quote, compact: true)) \(quoteCode)")
            } else if !p.basisKnown {
                Text("Not known", tableName: "StellarLaunch", comment: "[tight] Fees earned on liquidity that came from another account")
            } else {
                // A public view (a watched account, or the owner's without a live session) has no cost basis.
                Text(verbatim: "—")
            }
        } label: {
            Text("Fees earned", tableName: "StellarLaunch", comment: "[tight] The fees the user's liquidity in a launch pool has earned")
        }
    }

    /// A share of a pool: a position under 0.01% reads as "<0.01%", never 0%.
    static func share(_ bps: Int) -> String {
        bps > 0 ? NumberStyle.basisPoints(bps) : "<" + NumberStyle.basisPoints(1)
    }

    /// `lp`'s share of the pool, in both tokens.
    static func depth(lp: String, _ r: LiquidityReserves, symbol: String, quoteCode: String) -> String {
        guard let units = Int64(lp), let paid = LiquidityMath.removal(lp: units, reserves: r) else { return "—" }
        return "\(StellarFormat.units(paid.token, compact: true)) \(symbol) · \(StellarFormat.units(paid.quote, compact: true)) \(quoteCode)"
    }

    /// What an Add opens: the explainer the first time for this account (`explainedKey`), then the add itself.
    static func opening(_ pool: StellarLaunchLiquidity.Pool, _ reserves: LiquidityReserves, held: Int64, address: String?) -> StellarLiquiditySheet {
        let explained = address.map { UserDefaults.standard.bool(forKey: explainedKey($0)) } ?? false
        return explained ? .add(pool, reserves, held: held) : .explain(pool, reserves, held: held)
    }

    /// Per account, under "lite." as every Stellar default (§3.10 rule 9).
    static func explainedKey(_ address: String) -> String { "lite.liquidityExplained.\(address)" }
}

/// What the page's List presents for a `StellarLiquiditySheet`: the explainer (whose Got it opens the add), the add, the
/// removal.
struct StellarLiquiditySheetView: View {
    let sheet: StellarLiquiditySheet
    /// The page's reads: an open add follows the pool as the page reads it again, from the figures it opened with.
    let reads: StellarLiquidityReads
    let token: String
    let symbol: String
    let quoteID: String
    let quoteCode: String
    let present: (StellarLiquiditySheet?) -> Void
    let onSettled: () -> Void
    @Environment(\.stellarSession) private var session

    var body: some View {
        switch sheet {
        case let .explain(pool, reserves, held):
            StellarLiquidityExplainer(symbol: symbol, holderSharing: pool.holderSharing) {
                if let address = session?.store?.address {
                    UserDefaults.standard.set(true, forKey: StellarLaunchLiquiditySection.explainedKey(address))
                }
                present(.add(pool, reserves, held: held))
            }
        case let .add(pool, reserves, held):
            StellarAddLiquiditySheet(token: token, symbol: symbol, quoteID: quoteID, quoteCode: quoteCode, pool: reads.pool?.pool ?? pool,
                                     reserves: reads.reserves ?? reserves, held: reads.position.flatMap { Int64($0.lp) } ?? held,
                                     onSettled: onSettled)
        case let .remove(position, reserves):
            StellarRemoveLiquiditySheet(position: position, reserves: reserves, quoteCode: quoteCode, onSettled: onSettled)
        }
    }
}

// MARK: Explainer

/// Before the first add: how the pool's fee is earned, what a change in price does to a position against holding, and
/// (for a launch that shares fees with its holders) that coins in the pool earn no holder rewards.
struct StellarLiquidityExplainer: View {
    let symbol: String
    let holderSharing: Bool
    let onContinue: () -> Void

    private static let ratios: [Double] = [0.1, 0.25, 0.5, 2, 4, 10]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Paragraph(LocalizedStringResource("Every trade in this pool pays a 0.3% fee. It stays in the pool, so each share grows with it, and you receive your part when you remove your liquidity.", table: "StellarLaunch", comment: "Liquidity explainer: how a launch pool's fee is earned"))
                    if holderSharing {
                        Paragraph(LocalizedStringResource("\(symbol) in the pool doesn't earn holder rewards.", table: "StellarLaunch", comment: "Liquidity explainer: coins added to a launch pool stop earning holder rewards. The value is the coin's ticker"))
                    }
                }
                Section {
                    ForEach(Self.ratios, id: \.self) { ratio in
                        LabeledContent {
                            Text(verbatim: NumberStyle.percent(LiquidityMath.impermanentLoss(ratio: ratio) * 100, fractionDigits: 1))
                        } label: {
                            Text(LocalizedStringResource("\(symbol) price ×\(Self.factor(ratio))", table: "StellarLaunch", comment: "[tight] A row of the impermanent-loss table: the coin's price changed by this factor. Values: the coin's ticker, the factor (0.1, 2, …)"))
                        }
                    }
                } header: {
                    Text("Compared with holding", tableName: "StellarLaunch", comment: "[tight] Header of the table of what a price change does to a pool position against holding the same coins")
                } footer: {
                    Paragraph(LocalizedStringResource("Fees may or may not make up for this. You can remove your liquidity at any time.", table: "StellarLaunch", comment: "Liquidity explainer: under the impermanent-loss table"))
                }
            }
            .navigationTitle(tr(LocalizedStringResource("Adding liquidity", table: "StellarLaunch", comment: "[tight] Title of the liquidity explainer shown before the first add")))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                // The page swaps this sheet for the add's.
                PrimaryButton(title: liteTr(LocalizedStringResource("Got it", table: "StellarLaunch", comment: "[tight] Closes the liquidity explainer and opens the add sheet"))) {
                    onContinue()
                }
                .padding()
            }
        }
    }

    static func factor(_ ratio: Double) -> String {
        ratio < 1 ? String(format: "%.2g", ratio) : String(format: "%.0f", ratio)
    }
}

// MARK: Add

/// An add: two linked amounts at the pool's ratio (typing one fills the other), what it leaves the account's share at,
/// and the review, which prices the add again from the pool as it is then (the amount typed, or Max against both
/// balances) and binds the plan to exactly those amounts.
struct StellarAddLiquiditySheet: View {
    let token: String
    let symbol: String
    let quoteID: String
    let quoteCode: String
    let pool: StellarLaunchLiquidity.Pool
    let reserves: LiquidityReserves
    /// The account's LP so far.
    let held: Int64
    let onSettled: () -> Void
    @Environment(\.stellarSession) private var session
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var tokenText = ""
    @State private var quoteText = ""
    @State private var side: LiteAPI.LiquiditySide = .token
    /// The value this sheet last wrote into the other field: its own change isn't the user typing.
    @State private var echo: String?
    /// What Max wrote into both fields, while they still hold it: the review then prices Max again, against both
    /// balances, so a price move since can't take more than either.
    @State private var maxFill: (token: String, quote: String)?
    @State private var reviewing = false

    private var store: LiteStore? { session?.store }
    private var tokenUnits: Int64 { StellarLaunchDetailView.units(tokenText) }
    private var quoteUnits: Int64 { StellarLaunchDetailView.units(quoteText) }
    private var typedUnits: Int64 { side == .token ? tokenUnits : quoteUnits }
    private var amounts: (token: Int64, quote: Int64)? { LiquidityMath.addAmounts(side: side, amount: typedUnits, reserves: reserves) }
    private var tokenBalance: Int64 { store?.maxAmount(asset: token, stepKind: "lp_add") ?? 0 }
    private var quoteMax: Int64 { store?.maxAmount(asset: quoteID, stepKind: "lp_add") ?? 0 }

    /// What stops the review: an amount that leaves nothing on one side, or more than the account holds.
    private var shortfall: LocalizedStringResource? {
        guard typedUnits > 0 else { return nil }
        guard let amounts else { return LocalizedStringResource("That's too little: the pool's ratio leaves nothing on one side.", table: "StellarLaunch", comment: "Add liquidity: the amount typed rounds to nothing on one side") }
        if amounts.token > tokenBalance { return LocalizedStringResource("Not enough \(symbol).", table: "StellarLaunch", comment: "Add liquidity: the account holds less than the add takes of the coin, or of its quote asset when that isn't XLM. The value is the coin's ticker or the asset's code (USDC), never translated") }
        if amounts.quote > quoteMax {
            // XLM keeps back the network fee and the minimum balance; another quote asset keeps nothing back.
            if quoteID == "XLM" { return LocalizedStringResource("Not enough \(quoteCode) (the network fee and minimum balance stay).", table: "StellarLaunch", comment: "Add liquidity: the account can spend less XLM than the add takes, once the network fee and Stellar's minimum balance are kept back. The value is XLM, never translated") }
            return LocalizedStringResource("Not enough \(quoteCode).", table: "StellarLaunch", comment: "Add liquidity: the account holds less than the add takes of the coin, or of its quote asset when that isn't XLM. The value is the coin's ticker or the asset's code (USDC), never translated")
        }
        return nil
    }

    /// The account's share once the add lands, as a fraction (display only; the plan carries the pair's own figure).
    private var shareAfter: Double? {
        guard let amounts, reserves.token > 0, reserves.total > 0 else { return nil }
        let minted = min(Double(amounts.token) * Double(reserves.total) / Double(reserves.token),
                         Double(amounts.quote) * Double(reserves.total) / Double(reserves.quote))
        return (Double(held) + minted) / (Double(reserves.total) + minted)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent {
                        Text(verbatim: "0 – ∞")
                    } label: {
                        Text("Full range", tableName: "StellarLaunch", comment: "[tight] Add liquidity: the position covers every price, from zero up without limit. The only kind this pool has")
                    }
                    LabeledContent {
                        Text(verbatim: StellarLiquidityPoolView.price(reserves).map { "\(NumberStyle.number($0)) \(quoteCode)" } ?? "—")
                    } label: {
                        Text("Current price", tableName: "StellarLaunch", comment: "[tight] Add liquidity: the pool's price now, in the quote asset for one coin")
                    }
                    LabeledContent {
                        Text(verbatim: "0 \(quoteCode)")
                    } label: {
                        Text("Min price", tableName: "StellarLaunch", comment: "[tight] Add liquidity: the lowest price the position covers (always 0)")
                    }
                    LabeledContent {
                        Text(verbatim: "∞ \(quoteCode)")
                    } label: {
                        Text("Max price", tableName: "StellarLaunch", comment: "[tight] Add liquidity: the highest price the position covers (always without limit)")
                    }
                } header: {
                    Text("Price range", tableName: "StellarLaunch", comment: "[tight] Add liquidity: header of the prices the position covers")
                } footer: {
                    Paragraph(LocalizedStringResource("Prices are in \(quoteCode) for 1 \(symbol). Your liquidity works at every price, so it earns the pool's fee on every trade. This pool has no custom ranges.", table: "StellarLaunch", comment: "Add liquidity: under the price range. Values: the quote asset's code (XLM), the coin's ticker, never translated"))
                }
                Section {
                    StellarAmountField(title: symbol, text: $tokenText, code: symbol) { fillMax(.token) }
                    StellarAmountField(title: quoteCode, text: $quoteText, code: quoteCode) { fillMax(.quote) }
                } header: {
                    Text("Deposit tokens", tableName: "StellarLaunch", comment: "[tight] Add liquidity: header of the two amounts the user adds to the pool")
                } footer: {
                    if let shortfall {
                        VStack(alignment: .leading, spacing: 6) {
                            Paragraph(shortfall).foregroundStyle(Color.attention)
                            if let amounts, amounts.token > tokenBalance {
                                Button {
                                    dismiss()
                                    router.openStellarSwap(sell: quoteID, buy: token)
                                } label: {
                                    Text(LocalizedStringResource("Get \(symbol)", table: "StellarLaunch", comment: "Button that opens Swap to buy what an action lacks: under a Stellar coin's curve ticket, the coin's quote asset; under an add of liquidity, the coin or its quote asset. The value is the asset's code (USDC) or the coin's ticker, never translated"))
                                }
                            } else if let amounts, StellarLaunchDetailView.offersQuoteSwap(buying: true, quoteIsXLM: quoteID == "XLM", amount: amounts.quote, balance: quoteMax) {
                                // A quote other than XLM, as the curve ticket offers it.
                                Button {
                                    dismiss()
                                    router.openStellarSwap(sell: "XLM", buy: quoteID)
                                } label: {
                                    Text(LocalizedStringResource("Get \(quoteCode)", table: "StellarLaunch", comment: "Button that opens Swap to buy what an action lacks: under a Stellar coin's curve ticket, the coin's quote asset; under an add of liquidity, the coin or its quote asset. The value is the asset's code (USDC) or the coin's ticker, never translated"))
                                }
                            }
                        }
                    } else {
                        Paragraph(LocalizedStringResource("Available: \(StellarFormat.units(tokenBalance, compact: true)) \(symbol) · \(StellarFormat.units(quoteMax)) \(quoteCode)", table: "StellarLaunch", comment: "Add liquidity: what the account can add (for XLM, what is left once the network fee and minimum balance are kept back). Values: the coin's amount, its ticker, the quote's amount, its code"))
                    }
                }
                Section {
                    LabeledContent {
                        Text(verbatim: shareAfterText)
                    } label: {
                        Text("Pool share after", tableName: "StellarLaunch", comment: "[tight] Add liquidity: the user's share of the pool once the add lands")
                    }
                    LabeledContent { Text(verbatim: NumberStyle.basisPoints(pool.feeApr24hBps)) } label: {
                        Text("Est. fee APR (24 h)", tableName: "StellarLaunch", comment: "[tight] A launch pool's estimated yearly yield from its trading fees, earned by liquidity providers, from the last 24 hours' volume")
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Paragraph(LocalizedStringResource("The review prices your add again and shows the exact amounts you add. If the price moves before they land, nothing is added, only the network fee is paid, and you can try again.", table: "StellarLaunch", comment: "Add liquidity: the review re-prices the add, which then goes through at exactly the reviewed amounts or not at all (a failed add still pays Stellar's network fee)"))
                        if pool.holderSharing {
                            Paragraph(LocalizedStringResource("\(symbol) in the pool doesn't earn holder rewards.", table: "StellarLaunch", comment: "Liquidity explainer: coins added to a launch pool stop earning holder rewards. The value is the coin's ticker"))
                        }
                    }
                }
                Section {
                    PrimaryButton(title: liteTr(LocalizedStringResource("Review", table: "StellarLaunch", comment: "[tight] Add or remove liquidity: opens the review")),
                                  isDisabled: amounts == nil || shortfall != nil) {
                        reviewing = true
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            }
            .navigationTitle(tr(LocalizedStringResource("Add \(symbol) liquidity", table: "StellarLaunch", comment: "Title of the add-liquidity sheet and its review. The value is the coin's ticker")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: tokenText) { _, new in edited(.token, new) }
            .onChange(of: quoteText) { _, new in edited(.quote, new) }
            .sheet(isPresented: $reviewing) { review }
        }
    }

    /// The account's share once the add lands, as the sheet prices it ("<0.01%" for a sliver).
    private var shareAfterText: String {
        guard let shareAfter else { return "—" }
        let bps = Int((shareAfter * 10_000).rounded(.down))
        return StellarLaunchLiquiditySection.share(bps)
    }

    private var review: some View {
        // The amount typed, or Max against both balances, priced again from the pool as it is when the review builds.
        let add: LiteStore.LiquidityAdd = maxFill != nil ? .max(tokenBalance: tokenBalance, quoteBalance: quoteMax) : .typed(side, typedUnits)
        return StellarConfirmationSheet(
            title: LocalizedStringResource("Add \(symbol) liquidity", table: "StellarLaunch", comment: "Title of the add-liquidity sheet and its review. The value is the coin's ticker"),
            confirmTitle: LocalizedStringResource("Add Liquidity", table: "StellarLaunch", comment: "[tight] Confirm button of the add-liquidity review"),
            build: {
                guard let store else { throw LiteAPIError.decoding("the session") }
                return try await store.liquidityAddPlan(token: token, symbol: symbol, add: add)
            },
            onDone: {
                dismiss()
                onSettled()
            }
        ) {
            DetailRow(Text("Pool", tableName: "StellarLaunch", comment: "[tight] Review row: the pool liquidity goes into or comes out of"),
                      Text(verbatim: "\(symbol)/\(quoteCode) · Soroswap"))
        }
    }

    /// The user typed in `field`: the other follows at the pool's ratio.
    private func edited(_ field: LiteAPI.LiquiditySide, _ text: String) {
        if let echo, echo == text {
            self.echo = nil
            return
        }
        // Max's own writes: the fields still hold what it wrote.
        if let maxFill, text == (field == .token ? maxFill.token : maxFill.quote) { return }
        maxFill = nil
        side = field
        let typed = StellarLaunchDetailView.units(text)
        guard typed > 0, let pair = LiquidityMath.addAmounts(side: field, amount: typed, reserves: reserves) else {
            write(field == .token ? .quote : .token, "")
            return
        }
        write(field == .token ? .quote : .token, StellarFormat.plain(units: field == .token ? pair.quote : pair.token))
    }

    private func write(_ field: LiteAPI.LiquiditySide, _ text: String) {
        let current = field == .token ? tokenText : quoteText
        guard current != text else { return }
        echo = text
        if field == .token { tokenText = text } else { quoteText = text }
    }

    /// Max: the most both balances allow at the pool's ratio (the side that runs out first decides), in both fields; the
    /// review prices it again against both balances. When one balance buys nothing, the pressed field takes its own
    /// balance, and the shortfall says what is missing.
    private func fillMax(_ field: LiteAPI.LiquiditySide) {
        guard let pair = LiquidityMath.maxAdd(tokenBalance: tokenBalance, quoteBalance: quoteMax, reserves: reserves) else {
            // One side buys nothing: the pressed field takes its own balance, if any, and the shortfall names the other.
            let balance = field == .token ? tokenBalance : quoteMax
            guard balance > 0 else { return }
            if field == .token { tokenText = StellarFormat.plain(units: balance) } else { quoteText = StellarFormat.plain(units: balance) }
            return
        }
        let fill = (token: StellarFormat.plain(units: pair.token), quote: StellarFormat.plain(units: pair.quote))
        maxFill = fill
        echo = nil
        side = .token
        tokenText = fill.token
        quoteText = fill.quote
    }
}

// MARK: Remove

/// A removal of 25, 50, 75 or 100% of the account's LP: what it would bring back now, fees included, and the least it
/// accepts at the account's slippage, which Swap keeps too. The review prices it again from the position and the pool as
/// they are then.
struct StellarRemoveLiquiditySheet: View {
    let position: StellarLiquidityPosition
    let reserves: LiquidityReserves
    let quoteCode: String
    let onSettled: () -> Void
    @Environment(\.stellarSession) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var bps = 10_000
    @State private var slippageBps = StellarSwapModel.defaultSlippageBps
    @State private var pickingSlippage = false
    @State private var reviewing = false

    private static let steps = [2_500, 5_000, 7_500, 10_000]
    private var store: LiteStore? { session?.store }
    private var held: Int64 { Int64(position.lp) ?? 0 }
    private var paid: (token: Int64, quote: Int64)? { LiquidityMath.removal(lp: LiquidityMath.removalLp(held: held, bps: bps), reserves: reserves) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(selection: $bps) {
                        ForEach(Self.steps, id: \.self) { step in Text(verbatim: NumberStyle.basisPoints(step)).tag(step) }
                    } label: {
                        Text("Amount", tableName: "StellarLaunch", comment: "[tight] Remove liquidity: how much of the position")
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    if let paid {
                        LabeledContent {
                            Text(verbatim: "\(StellarFormat.units(paid.token, compact: true)) \(position.symbol) · \(StellarFormat.units(paid.quote, compact: true)) \(quoteCode)")
                        } label: {
                            Text("You receive (est.)", tableName: "StellarLaunch", comment: "[tight] Remove liquidity: what the removal would bring back now, fees included")
                        }
                    }
                    Button {
                        pickingSlippage = true
                    } label: {
                        LabeledContent {
                            Text(verbatim: NumberStyle.basisPoints(slippageBps))
                        } label: {
                            Text("Slippage", tableName: "StellarLaunch", comment: "[tight] Remove liquidity: the most the price may move against the user")
                        }
                    }
                }
                Section {
                    PrimaryButton(title: liteTr(LocalizedStringResource("Review", table: "StellarLaunch", comment: "[tight] Add or remove liquidity: opens the review")),
                                  isDisabled: LiquidityMath.removal(held: held, bps: bps, slippageBps: slippageBps, reserves: reserves) == nil) {
                        reviewing = true
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            }
            .navigationTitle(tr(LocalizedStringResource("Remove \(position.symbol) liquidity", table: "StellarLaunch", comment: "Title of the remove-liquidity sheet and its review. The value is the coin's ticker")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear {
                if let address = store?.address { slippageBps = StellarSwapModel.storedSlippage(for: address, defaults: .standard) }
            }
            .sheet(isPresented: $pickingSlippage) {
                SlippageSheet(slippageBps: $slippageBps, range: StellarSwapModel.slippageRange)
                    .onDisappear {
                        if let address = store?.address { UserDefaults.standard.set(slippageBps, forKey: StellarSwapModel.slippageKey(address)) }
                    }
            }
            .sheet(isPresented: $reviewing) { review }
        }
    }

    private var review: some View {
        let share = bps
        let slippage = slippageBps
        return StellarConfirmationSheet(
            title: LocalizedStringResource("Remove \(position.symbol) liquidity", table: "StellarLaunch", comment: "Title of the remove-liquidity sheet and its review. The value is the coin's ticker"),
            confirmTitle: LocalizedStringResource("Remove", table: "StellarLaunch", comment: "[tight] Confirm button of the remove-liquidity review"),
            build: {
                guard let store else { throw LiteAPIError.decoding("the session") }
                // Priced again from the position and the pool read now: the plan binds exactly that LP and its minimums.
                return try await store.liquidityRemovePlan(token: position.token, bps: share, slippageBps: slippage)
            },
            onDone: {
                dismiss()
                onSettled()
            },
            // The coin's minimum by its ticker: only the LP is spent, and the coin isn't in the registry.
            named: [position.token: StellarBoundRows.Name(code: position.symbol)]
        ) {
            DetailRow(Text("Pool", tableName: "StellarLaunch", comment: "[tight] Review row: the pool liquidity goes into or comes out of"),
                      Text(verbatim: "\(position.symbol)/\(quoteCode) · Soroswap"))
        }
    }
}
#endif
