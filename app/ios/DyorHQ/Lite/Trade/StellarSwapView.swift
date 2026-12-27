// Stellar copy of ios/DyorHQ/Swap/SwapView.swift SwapView (42cd8c7 sha256:621f0d426a56)
// Stellar copy of ios/DyorHQ/Swap/SwapView.swift SwapConfirmation (42cd8c7 sha256:8de476a28af6)
// Stellar's Swap tab (docs/DESIGN-stellar-parity.md §8.6.1, §8.6.2). Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// Spot swaps on Stellar, the Swap tab: what you sell and what you receive on two cards with the flip between them, one
/// line under them (a quote on its way, the fee, or the one thing to know), and one action where the quick sizes were.
/// The best price across the venues is the one shown, with no venue to pick; Details and Route say how it goes. It opens
/// the pair a Swap entry asked for (`Router.openStellarSwap`): Home's search and add-funds card, a token page, a
/// graduated coin's Swap, the side menu's Spot. The review builds the venue on screen, and binds the minimum Details
/// shows.
struct StellarSwapView: View {
    @Environment(\.stellarSession) private var session
    @Environment(Router.self) private var router
    @State private var model = StellarSwapModel()
    /// The override (Trading Preferences), watched here so a change reaches the model and the screen at once.
    @AppStorage(StellarSwapImpact.overrideKey) private var allowHighImpact = false
    @State private var picking: StellarSwapModel.Side?
    /// The quote under review, frozen when the sheet opens. Quotes refresh every 15 s, and the sheet builds its plan once,
    /// so reading the live quote would let the details drift from what's signed.
    @State private var reviewing: StellarSwapReview?
    /// Details, or Route, over the form.
    @State private var details: StellarSwapDetailsSheet.Page?
    @State private var showSlippage = false
    /// Instant (a swap at the best quote now) or Limit (an order at a price the person sets), only while
    /// `LiteFeatures.limitOrders` is on. Both trade the pair picked here.
    @State private var mode: StellarSwapMode = .instant
    @State private var showHistory = false
    @State private var historyWindow: SwapHistoryService.Window = .day
    /// Counts the swaps settled here, so Swap History reads again after each.
    @State private var settledSwaps = 0

    private var store: LiteStore? { session?.store }

    /// How often Top Tokens' prices are read again while Swap is on screen: Home's cadence (§8.2.7).
    static let pricesInterval: Duration = .seconds(30)

    var body: some View {
        NavigationStack {
            Group {
                if limitShown {
                    StellarLimitOrderView(sell: model.tokenIn, buy: model.tokenOut, embedded: true, onPick: { picking = $0 }, onFlip: { model.flip() }, available: model.availableText,
                                          onInstant: { text in
                                              model.amountText = text
                                              mode = .instant
                                          })
                } else {
                    StellarSwapForm(model: model,
                                    isCovered: picking != nil || reviewing != nil || details != nil || showSlippage || showHistory,
                                    onPick: { picking = $0 },
                                    onDetails: { details = .details },
                                    onReview: { reviewing = model.review },
                                    onLaunch: { coin in router.openStellar(.launch(token: coin.contract ?? coin.id)) })
                }
            }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if LiteFeatures.limitOrders { StellarSwapModeSwitch(mode: $mode) }
                }
                .navigationTitle(TradeMode.swap.label)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        // All the account's swaps, in a sheet of their own (a passkey account whose session ended signs in
                        // for it only when it taps to, decision 6).
                        if session?.canSign == true {
                            Button { Haptics.selection(); showHistory = true } label: {
                                Label { Text("Swap History") } icon: { Image(systemName: "clock.arrow.circlepath") }
                            }
                        }
                    }
                    // Slippage belongs to an instant swap: an order trades at its own price or better.
                    if !limitShown { ToolbarItem(placement: .topBarTrailing) {
                        Button { Haptics.selection(); showSlippage = true } label: {
                            Label("Slippage \(NumberStyle.basisPoints(model.slippageBps))", systemImage: "slider.horizontal.3")
                                .labelStyle(.iconOnly)
                        }
                    } }
                }
                .keyboardDoneButton()
                .sheet(item: $picking) { side in
                    StellarSearchSheet(purpose: side == .pay ? .pay : .receive) { id in
                        picking = nil
                        model.select(id, for: side)
                    }
                }
                .sheet(item: $reviewing) { review in confirmation(review) }
                .sheet(item: $details) { page in StellarSwapDetailsSheet(model: model, start: page) }
                .sheet(isPresented: $showHistory) { StellarSwapHistorySheet(model: model, window: $historyWindow, settledSwaps: settledSwaps) }
                // Monad's sheet, within what a Stellar swap takes: a custom value outside it is capped, and the sheet says so.
                .sheet(isPresented: $showSlippage) { SlippageSheet(slippageBps: $model.slippageBps, range: StellarSwapModel.slippageRange) }
                .onChange(of: model.slippageBps) { _, _ in model.saveSlippage() }
                .onChange(of: allowHighImpact, initial: true) { _, _ in model.readSettings() }
                // The account's figures as Swap opens: its balances and XLM position, its holdings (a coin bought on a pool is
                // listed there, not in the account's balances), the fee estimates Max keeps back and the fee line shows, and
                // Top Tokens for the sides' names, logos and prices, read again every 30 s while Swap is on screen (as Home
                // polls) with the rows looked up for sides Top Tokens doesn't list, so the dollar values follow the market.
                .task(id: store.map(ObjectIdentifier.init)) {
                    guard let session, let store else { return }
                    let reads = session.publicReads
                    model.attach(store) { try await reads.market($0).row }
                    model.markets = reads.markets
                    async let account: Void = store.refreshAccount()
                    async let holdings: Void = store.refreshHoldings()
                    async let fees: Void = store.refreshFees()
                    await reads.refreshMarkets()
                    _ = await (account, holdings, fees)
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: Self.pricesInterval) } catch { return }
                        await reads.refreshMarkets()
                        await model.refreshFound()
                    }
                }
                .onChange(of: session?.publicReads.markets) { _, rows in model.markets = rows ?? [] }
                .task(id: "\(model.sell)|\(model.buy)|\(model.account ?? "")") { await model.learnSides() }
                .task(id: model.quoteKey) { await model.quote() }
                .onChange(of: router.pendingStellar, initial: true) { _, pending in
                    guard case .swap(let request) = pending else { return }
                    router.pendingStellar = nil
                    model.apply(request)
                }
        }
    }

    /// The limit order form in place of the instant form: never while `LiteFeatures.limitOrders` is off.
    private var limitShown: Bool { LiteFeatures.limitOrders && mode == .limit }

    private func confirmation(_ review: StellarSwapReview) -> some View {
        StellarSwapConfirmation(review: review, build: { try await model.plan(for: review) }, pathText: { model.pathText($0) },
                                onDone: { model.amountText = "" }, onCompleted: {
                                    // Swap History reads again, and a coin's price follows the pool the swap just moved. The
                                    // store reads the balances again itself (`LiteStore.run`).
                                    settledSwaps += 1
                                    // Closed while it ran (closing never stops it): the form starts afresh all the same.
                                    if reviewing == nil { model.amountText = "" }
                                    Task {
                                        await session?.publicReads.refreshMarkets()
                                        await model.refreshFound()
                                    }
                                })
    }
}

/// How Swap trades the pair: at the best quote now, or with an order at a set price on the Stellar DEX.
enum StellarSwapMode: String, CaseIterable, Identifiable {
    case instant, limit
    var id: String { rawValue }

    var label: LocalizedStringResource {
        switch self {
        case .instant: LocalizedStringResource("Instant", table: "StellarSwap", comment: "[tight] Swap's switch at the top, the first choice: swap now at the best quote. Beside 'Limit'")
        case .limit: LocalizedStringResource("Limit", table: "StellarSwap", comment: "[tight] Swap's switch at the top, the second choice: place a limit order at a price you set. Beside 'Instant'")
        }
    }
}

/// Swap's Instant | Limit switch, pinned under the navigation bar on the grouped ground.
struct StellarSwapModeSwitch: View {
    @Binding var mode: StellarSwapMode

    var body: some View {
        Picker(selection: $mode) {
            ForEach(StellarSwapMode.allCases) { Text($0.label).tag($0) }
        } label: {
            EmptyView()
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.systemGroupedBackground))
        .onChange(of: mode) { _, _ in Haptics.selection() }
    }
}

/// Swap's form: the two cards, the line under them and the bottom action, on the grouped ground. It reads and edits the
/// model only; the screen around it opens the sheets.
struct StellarSwapForm: View {
    @Bindable var model: StellarSwapModel
    /// The amount takes the focus as the form appears, with the decimal pad up.
    var focusOnAppear = true
    /// A sheet is over the form: the decimal pad goes down, so it never covers the sheet.
    var isCovered = false
    let onPick: (StellarSwapModel.Side) -> Void
    let onDetails: () -> Void
    let onReview: () -> Void
    /// Opens a coin's Launch page: where a coin still on its launchpad trades.
    let onLaunch: (StellarSwapToken) -> Void
    @FocusState private var amountFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 8) {
                    sellCard
                    receiveCard.overlay(alignment: .top) { flipButton.offset(y: -22) }
                }
                noticeLine
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            bottomSlot
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.systemGroupedBackground))
        }
        .onAppear { if focusOnAppear { amountFocused = true } }
        .onChange(of: isCovered) { _, covered in if covered { amountFocused = false } }
    }

    // MARK: Cards

    private var sellCard: some View {
        SwapCard {
            VStack(alignment: .leading, spacing: 10) {
                // At accessibility text sizes the available amount goes under "You sell", and wraps: never cut off.
                let stacked = typeSize.isAccessibilitySize
                let header = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                header {
                    Text("You sell", tableName: "StellarSwap", comment: "[tight] Swap on Stellar: the label of the card with the amount and asset the swap sells")
                    if !stacked { Spacer(minLength: 8) }
                    if let available = model.availableText {
                        Text("\(available) available", tableName: "StellarSwap", comment: "Swap on Stellar, at the top right of 'You sell': how much of the asset can be swapped, rounded down (for XLM, the balance less what Stellar keeps in the account and the swap's network fees). The value is an amount with its code (1,432.43 XLM)")
                            .monospacedDigit()
                            .lineLimit(stacked ? nil : 1)
                            .minimumScaleFactor(stacked ? 1 : 0.8)
                            .fixedSize(horizontal: false, vertical: stacked)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    TextField(text: $model.amountText, prompt: Text(verbatim: "0").foregroundStyle(.tertiary)) {
                        Text("You sell", tableName: "StellarSwap", comment: "[tight] Swap on Stellar: the label of the card with the amount and asset the swap sells")
                    }
                    .keyboardType(.decimalPad)
                    .font(.title2.weight(.medium))
                    .monospacedDigit()
                    .textFieldStyle(.plain)
                    .focused($amountFocused)
                    .minimumScaleFactor(0.5)
                    SwapTokenPill(token: model.tokenIn) { Haptics.selection(); onPick(.pay) }
                        .accessibilityLabel(Text("Pay with \(model.tokenIn.code)"))
                        .accessibilityHint("Choose a different token")
                }
                sideFooter(usd: model.payUSD.map { PriceFormat.usdValue($0) }, badge: model.tokenIn.badge)
            }
        }
    }

    private var receiveCard: some View {
        SwapCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("You receive", tableName: "StellarSwap", comment: "[tight] Swap on Stellar: the label of the card with what the swap brings, as quoted")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    let route = model.shownRoute
                    Text(verbatim: route.map { model.tokenOut.shown($0.amountOut) } ?? "0")
                        .font(.title2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(route == nil ? Color(.tertiaryLabel) : Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentTransition(.numericText())
                        .animation(.snappy, value: route?.amountOut)
                    SwapTokenPill(token: model.tokenOut) { Haptics.selection(); onPick(.receive) }
                        .accessibilityLabel(Text("Receive \(model.tokenOut.code)"))
                        .accessibilityHint("Choose a different token")
                }
                // What it brings in dollars, and how that compares with what it costs: "$167.86 (−83.2%)".
                sideFooter(usd: model.receiveUSD.map { StellarSwapWords.valueLine($0, lossBps: model.shownRoute?.totalLossBps) }, badge: model.tokenOut.badge)
            }
        }
    }

    /// A card's last line: its dollar value, and the server's word about the asset when it has one (a look-alike's warning).
    private func sideFooter(usd: String?, badge: StellarTokenBadge.Kind?) -> some View {
        HStack(spacing: 8) {
            // No price, no dollar value: never "$0" for an asset whose price isn't known.
            Text(verbatim: usd ?? " ").monospacedDigit()
            if let badge { StellarTokenBadge(badge) }
            Spacer(minLength: 0)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    /// The flip, on the seam between the cards: the ground's colour around it cuts the seam.
    private var flipButton: some View {
        Button { Haptics.selection(); model.flip() } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                .overlay(Circle().strokeBorder(Color(.systemGroupedBackground), lineWidth: 4))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(SwapPressStyle())
        .accessibilityLabel("Swap direction")
    }

    // MARK: The line under the cards

    @ViewBuilder private var noticeLine: some View {
        let notice = model.notice
        Group {
            switch notice {
            case .none:
                EmptyView()
            case .fetching:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Paragraph(LocalizedStringResource("Fetching quote…", table: "StellarSwap", comment: "Swap on Stellar, under the cards: every venue is being asked for a quote for the amount typed"))
                }
            case .curve:
                Paragraph(LocalizedStringResource("This coin trades on its Launch page until it graduates.", table: "StellarSwap", comment: "Swap on Stellar, when one side is a DyorHQ coin still on its launchpad's curve: no venue can swap it yet, it trades on its Launch page"))
            case .error(let message):
                SwapAlertLine(message)
            case .blocked(let max):
                detailsLine(warns: true) {
                    if let max {
                        Paragraph(LocalizedStringResource("Price impact too high. Try up to \(max).", table: "StellarSwap", comment: "Swap on Stellar, under the cards, when a buy is blocked for its price impact: the most that moves the price less than 5%. The value is an amount with its code (427 USDC)"))
                    } else {
                        Paragraph(LocalizedStringResource("Price impact too high. Try a smaller amount.", table: "StellarSwap", comment: "Swap on Stellar, under the cards, when a buy is blocked for its price impact"))
                    }
                }
            case .impact(let bps):
                detailsLine(warns: true) { Paragraph(verbatim: StellarSwapWords.impact(bps)) }
            case .enable(let code, let reserve):
                detailsLine(warns: false) {
                    Paragraph(StellarSwapWords.enabling(code, holds: reserve))
                }
            case .fee(let fee):
                detailsLine(warns: false) {
                    if let fee {
                        Paragraph(LocalizedStringResource("\(fee) network fee", table: "StellarSwap", comment: "Swap on Stellar, under the cards once quoted: about what the swap's network fee costs. The value is an amount of XLM with its dollar value (0.05 XLM ($0.0125))"))
                    }
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: notice)
    }

    /// A line that opens Details: its message, then "See details ⓘ".
    private func detailsLine<Message: View>(warns: Bool, @ViewBuilder message: () -> Message) -> some View {
        Button { Haptics.selection(); onDetails() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if warns { Image(systemName: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Color.attention) }
                message().foregroundStyle(warns ? Color.primary : Color.secondary).monospacedDigit()
                HStack(spacing: 4) {
                    Text("See details", tableName: "StellarSwap", comment: "[tight] Swap on Stellar, at the end of the line under the cards: opens Details (fee, rate, minimum received, price impact, route)")
                        .fontWeight(.semibold)
                    Image(systemName: "info.circle").font(.footnote)
                }
                .foregroundStyle(Color.brand)
                .fixedSize()
            }
            // A 44 pt tap target however short the line, all of it tappable.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SwapPressStyle())
    }

    // MARK: The bottom slot

    /// The quick sizes while there is no amount; then, in the same place, the one action: Review swap (its title says why
    /// it can't go yet), or a coin's Launch page.
    @ViewBuilder private var bottomSlot: some View {
        if model.amountIn == 0 {
            HStack(spacing: 10) {
                ForEach([25, 50, 100], id: \.self) { pct in
                    SwapChip(title: pct == 100 ? Text("Max") : Text(verbatim: "\(pct)%")) {
                        Haptics.selection()
                        model.applyPercent(pct)
                    }
                }
            }
            .disabled((model.balance(model.sell) ?? 0) == 0)
        } else if let coin = model.curveToken {
            PrimaryButton(title: Text("Open the Launch page", tableName: "StellarSwap", comment: "[tight] Swap on Stellar, the button when one side is a DyorHQ coin still on its launchpad: opens the coin's Launch page, where it trades")) {
                onLaunch(coin)
            }
        } else {
            // Off while the amount can't be swapped: the title says why (UI-4).
            PrimaryButton(title: StellarSwapWords.action(model), isBusy: false, isDisabled: model.review == nil) { onReview() }
        }
    }
}

extension StellarSwapReview {
    /// The two sides as Swap showed them, for the review's You pay and Minimum received rows (Monad's name both by symbol,
    /// as You receive does): a DyorHQ coin or an asset the registry doesn't list would otherwise read as its short contract.
    /// Keyed by each side's id and the contract the phone derives from it, as `LiteStore.swapPlan` binds them (a coin's
    /// id is its contract; a classic asset's "CODE:ISSUER" has its Stellar Asset Contract), never by a server's string.
    var named: [String: StellarBoundRows.Name] {
        var named: [String: StellarBoundRows.Name] = [:]
        for side in [sell, buy] {
            let name = StellarBoundRows.Name(code: side.code, decimals: side.decimals)
            named[side.id] = name
            if let contract = LiteStore.assetContract(side.id, network: LiteGate.pinned.network) { named[contract] = name }
        }
        return named
    }

    /// What the review draws beside the plan's rows, from the frozen quote: the route the review names once built
    /// (`shown`), the impact it holds Confirm to, and the dollar values of the route that goes out (`valued`).
    func presentation(shown: (venue: String, route: StellarSwapRoute?), valued: StellarSwapRoute, impactBps: Int?, warns: Bool,
                      pathText: (StellarSwapRoute) -> String) -> StellarSwapPresentation {
        let value = valued.valueInUsd.flatMap { valueIn in valued.valueOutUsd.map { StellarSwapWords.valueRow(valueIn, $0, lossBps: valued.totalLossBps) } }
        return StellarSwapPresentation(
            sell: sell, buy: buy, amountIn: amountIn, received: shown.route?.amountOut,
            rate: shown.route.map { StellarSwapRate(sellCode: sell.code, buyCode: buy.code, amountIn: amountIn, inDecimals: sell.decimals,
                                                    amountOut: $0.amountOut, outDecimals: buy.decimals) },
            impactBps: impactBps, impactWarns: warns, venue: StellarSwapRoute.name(shown.venue), route: shown.route.map(pathText) ?? "—",
            slippage: NumberStyle.basisPoints(slippageBps), value: value)
    }
}

/// Builds the plan for the reviewed quote through the venue it shows, then hands it to the Stellar review sheet, drawn as
/// the swap's (`StellarSwapPresentation`): what leaves (the plan's bound spend) and what arrives (the quote), Wallet, Rate,
/// the plan's bound minimum as Minimum received, Price impact and the network fee; Venue, Route, Slippage and the rest
/// under Transaction details. What the account pays and the least it receives are the plan's own rows, checked against
/// the review before anything is signed; any asset the swap enables and who pays the network fee come from the plan too.
/// Venue, Route and You receive follow the plan once it is built: a starter swap that goes out through the quote's
/// Stellar DEX route names that route (`StellarSwapReview.shown`).
private struct StellarSwapConfirmation: View {
    let review: StellarSwapReview
    let build: () async throws -> PreparedAction
    /// A route's assets by code ("XLM → USDC").
    let pathText: (StellarSwapRoute) -> String
    let onDone: () -> Void
    let onCompleted: () -> Void
    /// The plan, once built.
    @State private var built: PlanView?

    var body: some View {
        let shown = review.shown(built: built, pinned: LiteGate.pinned)
        // The route that goes out: the built one once built (a starter's fallback), as You receive is.
        let valued = shown.route ?? review.route
        // One figure for the row, the hold and its question: the stricter of the routes the plan may take until its swap
        // step is built, then the route it takes (`reviewImpactBps`).
        let impactBps = review.reviewImpactBps(builtVenue: StellarSwapReview.builtVenue(built, pinned: LiteGate.pinned))
        let tier = StellarSwapImpact.of(impactBps: impactBps, isBuy: StellarSwapImpact.isBuy(sell: review.sell.id),
                                        override: review.acceptHighImpact)
        // A route past the block here is one the server built all the same: it is held, never sent on a tap.
        let holds = tier.holdsToConfirm || tier == .blocked
        StellarConfirmationSheet(title: StellarSwapReviewWords.title, confirmTitle: "Swap", build: { @MainActor in
                                     let action = try await build()
                                     built = action.plan
                                     return action
                                 }, onDone: onDone, onCompleted: { _ in onCompleted() },
                                 named: review.named,
                                 holdToConfirm: holds ? StellarSwapWords.holdQuestion(impactBps) : nil,
                                 swap: review.presentation(shown: shown, valued: valued, impactBps: impactBps, warns: tier.warns || tier == .blocked,
                                                           pathText: pathText)) {
            EmptyView()
        }
    }
}

/// Swap's words for its price impact, rate and dollar values (table StellarSwap), each where a figure goes so the form,
/// Details and the review say the same.
enum StellarSwapWords {
    /// "Enabling USDC holds 0.5 XLM": under Swap's cards and in its Details, when the swap enables the asset it buys.
    static func enabling(_ code: String, holds reserve: String) -> LocalizedStringResource {
        LocalizedStringResource("Enabling \(code) holds \(reserve) XLM", table: "StellarSwap", comment: "Swap on Stellar, under the cards, when the account hasn't enabled the asset it buys (a Stellar trustline): enabling it is a step of the same review and keeps this much XLM. The values are the asset's code (USDC) and an amount of XLM (0.5). XLM is never translated")
    }

    static func impact(_ bps: Int?) -> String {
        guard let bps else {
            return liteTr(LocalizedStringResource("Price impact unknown", table: "StellarSwap", comment: "Swap on Stellar: the price impact couldn't be read for this amount; it is never shown as zero"))
        }
        return liteTr(LocalizedStringResource("Price impact \(NumberStyle.basisPoints(bps))", table: "StellarSwap", comment: "Swap on Stellar, beside the best route: how much the swap moves the pool's price. The value is a percentage (11.69%)"))
    }

    static var impactLabel: String {
        liteTr(LocalizedStringResource("Price impact", table: "StellarSwap", comment: "[tight] The Stellar swap review: the label of the row with how much the swap moves the pool's price"))
    }

    /// The review row's figure: the percentage, or "Unknown".
    static func impactFigure(_ bps: Int?) -> String {
        bps.map { NumberStyle.basisPoints($0) }
            ?? liteTr(LocalizedStringResource("Unknown", table: "StellarSwap", comment: "[tight] The Stellar swap review's Price impact row, when the impact couldn't be read"))
    }

    static var rateLabel: Text {
        Text("Rate", tableName: "StellarSwap", comment: "[tight] Swap's Details and the Stellar swap review: the row with what one unit of an asset brings of the other")
    }

    static var rateHint: Text {
        Text("Shows the rate the other way round", tableName: "StellarSwap", comment: "VoiceOver hint on the Rate row of Swap's Details and of the Stellar swap review: tapping it inverts the rate")
    }

    /// "$167.86 (−83.2%)": what the swap brings in dollars, and its change from what it sells.
    static func valueLine(_ usd: Double, lossBps: Int?) -> String {
        guard let lossBps, lossBps != 0 else { return PriceFormat.usdValue(usd) }
        return "\(PriceFormat.usdValue(usd)) (\(lossBps > 0 ? "−" : "+")\(NumberStyle.basisPoints(abs(lossBps))))"
    }

    /// "$999.80 → $167.86 (−83.2%)", the review's Value row.
    static func valueRow(_ valueIn: Double, _ valueOut: Double, lossBps: Int?) -> String {
        "\(PriceFormat.usdValue(valueIn)) → \(valueLine(valueOut, lossBps: lossBps))"
    }

    /// On the review when the impact couldn't be read: a warning, with Confirm held.
    static var unknownWarning: LocalizedStringResource {
        LocalizedStringResource("We couldn't read this swap's price impact. Check what you receive before you swap.", table: "StellarSwap", comment: "Swap on Stellar, under what the swap brings and on its review, when the swap's price impact couldn't be read: a warning")
    }

    static var testnetNote: LocalizedStringResource {
        LocalizedStringResource("Testnet pool prices are illustrative. Dollar values use mainnet prices.", table: "StellarSwap", comment: "Swap on Stellar testnet, under what the swap brings and on its review: testnet pools aren't priced like mainnet markets, and the dollar figures use mainnet prices")
    }

    /// The button where the quick sizes were: "Review swap", "Insufficient XLM" while the amount is more than can be
    /// swapped, "Swap anyway" once the impact warns or is unknown, "Price impact too high" when a buy is blocked.
    @MainActor
    static func action(_ model: StellarSwapModel) -> String {
        if model.amountIn > 0, model.insufficient { return model.actionTitle }
        guard model.amountIn > 0, model.shownRoute != nil else { return review }
        switch model.impact {
        case .blocked:
            return liteTr(LocalizedStringResource("Price impact too high", table: "StellarSwap", comment: "[tight] Swap on Stellar, the button when a buy would move the price more than the app allows: it is off"))
        case .warning, .confirm, .unknown:
            return liteTr(LocalizedStringResource("Swap anyway", table: "StellarSwap", comment: "[tight] Swap on Stellar, the button that opens the review when the swap moves the price a lot (5% or more) or its price impact couldn't be read"))
        case .low, .notable:
            return review
        }
    }

    private static var review: String {
        liteTr(LocalizedStringResource("Review swap", table: "StellarSwap", comment: "[tight] Swap on Stellar, the button under the cards that opens the swap's review"))
    }

    /// What the review asks before a hold-to-confirm swap is sent through VoiceOver's action.
    static func holdQuestion(_ bps: Int?) -> String {
        guard let bps else {
            return liteTr(LocalizedStringResource("This swap's price impact couldn't be read. Swap anyway?", table: "StellarSwap", comment: "The Stellar swap review, asked before a swap whose price impact couldn't be read is sent"))
        }
        return liteTr(LocalizedStringResource("This swap moves the price \(NumberStyle.basisPoints(bps)). Swap anyway?", table: "StellarSwap", comment: "The Stellar swap review, asked before a swap with a large price impact (10% or more) is sent. The value is a percentage"))
    }
}
#endif
