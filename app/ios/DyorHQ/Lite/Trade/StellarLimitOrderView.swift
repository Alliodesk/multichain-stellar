// Limit orders on the Stellar DEX, from Swap (DyorHQ on Stellar, plan step 3). Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// A limit order for Swap's pair, and the account's open orders with a cancel each. Native offers on the Stellar DEX:
/// no DyorHQ fee, the network fee only, and each open order keeps one base reserve of XLM until it fills or is
/// cancelled. Every change is reviewed and signed like any other action: the review shows the plan, and the phone holds
/// the order the server built to the one typed here (`LiteStore.limitOrderPlan`, `PlanBindings.order`).
struct StellarLimitOrderView: View {
    @Environment(\.stellarSession) private var session
    @Environment(\.dismiss) private var dismiss
    /// Swap's pair: what the order gives up and what it gets.
    let sell: StellarSwapToken
    let buy: StellarSwapToken
    /// Inside Swap, under its Instant | Limit switch: no navigation bar or Done of its own, and the pair is picked here.
    var embedded = false
    /// Opens Swap's token search for a side of the pair (embedded only).
    var onPick: ((StellarSwapModel.Side) -> Void)? = nil
    /// Turns Swap's pair around (embedded only).
    var onFlip: (() -> Void)? = nil
    /// How much of the asset sold the account can spend, as Swap writes it; nil while unread.
    var available: String? = nil
    /// Hands the amount typed to Swap's Instant (embedded only), when a swap now brings more than the order would.
    var onInstant: ((String) -> Void)? = nil

    @State private var amountText = ""
    @State private var priceText = ""
    @State private var reviewing: Review?
    /// The best bid from someone else on the pair's order book: the price a sell order trades at now. Nil while
    /// unread, or when nobody else is buying.
    @State private var market: StellarBookLevel?
    /// The pair's order book without the account's own offers; nil while unread.
    @State private var book: StellarBook?
    /// The account's own offers on the other side of the pair, which an order here must not reach.
    @State private var ownBids: [StellarLimitMarket.Own] = []
    /// Reads the book again at once (after an order is placed or cancelled).
    @State private var bookReads = 0
    /// What an Instant swap of the amount typed brings now (base units of the asset bought); nil while unread.
    @State private var instantOut: Int64?
    /// What became of the last order placed here, once the account's orders were read again.
    @State private var placed: Placed?
    /// The trades of orders placed here that filled as they were placed: Horizon gives those a made-up offer id, so
    /// they're listed under Recently Filled by their trade id.
    @State private var placedFills: Set<String> = []
    /// The price chip in use (0 for Market); nil once the price is typed.
    @State private var preset: Int?
    @FocusState private var focus: Field?

    private var store: LiteStore? { session?.store }

    enum Field { case price, amount }

    /// The price chips: Market (the best bid from someone else, which trades now) and that much above it (which waits
    /// for a buyer).
    static let presets = [0, 1, 5, 10]

    /// What the last order placed here did: filled as it was placed, partly, or waits on the book.
    enum Placed { case filled, partly, waiting }

    /// One change under review: how to build it and the rows the review shows beside the plan.
    struct Review: Identifiable {
        struct Row: Identifiable {
            let id = UUID()
            let label: LocalizedStringResource
            let value: String
        }
        let id = UUID()
        let title: LocalizedStringResource
        let confirm: LocalizedStringResource
        let rows: [Row]
        /// A new order: once it's on the network the amount field empties, so the next tap can't send it twice.
        var places = false
        /// A new order: the account's open orders and fills before it, to tell what it did once it's on the network.
        var before: (offers: Set<String>, fills: Set<String>)? = nil
        /// A new order: what it sells ("native" or CODE:ISSUER), to tell its trades from others.
        var selling: String? = nil
        let build: () async throws -> PreparedAction
    }

    /// Both sides are Stellar assets (trustlines or XLM): a DyorHQ coin lives only on Soroban and has no offers.
    private var classicPair: Bool { sell.classic != nil && buy.classic != nil && sell.id != buy.id }
    /// The price as the network reads it: how much of the asset bought one of the asset sold brings.
    private var priceUnit: LocalizedStringResource {
        LocalizedStringResource("\(buy.code) per \(sell.code)", table: "StellarSwap", comment: "A limit order's price field, its unit: how much of the first asset one of the second brings (USDC per XLM). The values are asset codes, never translated")
    }
    /// The amount typed, read as Instant reads it (a lone comma is the decimal mark, as on a comma keypad), so the
    /// Instant figure and Use Instant mean the same amount.
    private var amount: Int64? { Amount.parse(amountText, decimals: 7).flatMap { Int64(exactly: $0) }.flatMap { $0 > 0 ? $0 : nil } }
    /// The price as the server reads it: digits and one point, whatever the keyboard's decimal mark.
    private var price: String? {
        let text = priceText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard text.range(of: #"^[0-9]{1,10}(\.[0-9]{1,14})?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), value > 0 else { return nil }
        return text
    }
    /// What the order brings when it fills in full: the amount sold times the price, to the asset's seven places.
    private var receiveText: String? {
        guard let amount, let price else { return nil }
        return Self.receive(amount: amount, price: price)
    }

    /// `amount` (base units, seven places) times `price`, written plainly and rounded down; nil when it can't be worked out.
    static func receive(amount: Int64, price: String) -> String? {
        receiveUnits(amount: amount, price: price).map { StellarFormat.units($0, decimals: 7) }
    }

    /// `amount` (base units) times `price`, in base units of the asset bought, rounded down.
    static func receiveUnits(amount: Int64, price: String) -> Int64? {
        guard let rate = Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var product = Decimal(amount) * rate
        var rounded = Decimal()
        NSDecimalRound(&rounded, &product, 0, .down)
        return Int64(exactly: NSDecimalNumber(decimal: rounded))
    }

    /// What the order would do now at the price typed, against the book without the account's own offers.
    private var outlook: StellarLimitMarket.Outlook? {
        guard let book, let price, let typed = Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return StellarLimitMarket.outlook(price: typed, amount: amount.map { Double($0) / 1e7 }, others: book, ownBids: ownBids)
    }

    /// The order would reach one of the account's own: Stellar refuses it, so it isn't offered for review.
    private var crossesOwn: Bool {
        if case .crossesOwn = outlook { return true }
        return false
    }

    /// The price field's text for a chip: Market writes the best bid so that an order at it reaches the bid (rounded
    /// down, never up past it); a step above it waits for a buyer.
    static func chipPrice(_ step: Int, _ level: StellarBookLevel) -> String {
        if step == 0 { return StellarLimitMarket.fillText(level) ?? priceText(level.price) }
        return priceText(level.price * (1 + Double(step) / 100))
    }

    /// A price for the price field: plain digits with a point, six significant figures within seven places, no
    /// trailing zeros (0.1156455 reads 0.115646).
    static func priceText(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "" }
        let whole = max(0, Int(floor(log10(value))) + 1)
        let places = min(7, max(0, 6 - whole + (value < 1 ? Int(-floor(log10(value))) - 1 : 0)))
        return StellarMarketData.trimmed(String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value))
    }

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack {
                content
                    .navigationTitle(tr(LocalizedStringResource("Limit Order", table: "StellarSwap", comment: "[tight] The title of the screen where a limit order is placed on the Stellar DEX, and of Swap's button that opens it")))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { dismiss() } label: { Text("Done") }
                        }
                    }
            }
        }
    }

    private var content: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing: 16) {
                if classicPair {
                    VStack(spacing: 8) {
                        priceCard
                        sellCard
                        buyCard.overlay(alignment: .top) { flipButton.offset(y: -22) }
                            .id(Self.buyCardID)
                    }
                    if onInstant != nil { instantRow }
                    if let reserve = store?.orders.flatMap({ Int64($0.reserveStroops) }) {
                        Paragraph(LocalizedStringResource("No Alliodesk fee. Each open order keeps \(StellarFormat.units(reserve, decimals: 7)) XLM until it fills or you cancel it.", table: "StellarSwap", comment: "Under the limit order form: Alliodesk charges nothing for an order on the Stellar DEX, and the network keeps this much of the account's XLM (0.5) for each open order. XLM and Alliodesk are never translated"))
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    SwapCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Paragraph(LocalizedStringResource("Limit orders trade Stellar assets only. Pick two in Swap first.", table: "StellarSwap", comment: "In place of the limit order form when Swap's pair includes a DyorHQ coin, which can't be traded with an order on the Stellar DEX"))
                            if let onPick {
                                HStack {
                                    SwapTokenPill(token: sell) { Haptics.selection(); onPick(.pay) }
                                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                                    SwapTokenPill(token: buy) { Haptics.selection(); onPick(.receive) }
                                }
                            }
                        }
                    }
                }
                if let placed { placedNote(placed) }
                openOrders
                recentlyFilled
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        // The number pad has no return key and the keyboard's Done doesn't reach this form: a drag puts it away.
        .scrollDismissesKeyboard(.immediately)
        // Typing an amount keeps what it brings in sight: the keyboard and the button above it would cover the Buy card.
        // On each digit, since the keyboard is still on its way up when the field takes focus.
        .onChange(of: amountText) {
            if !amountText.isEmpty { placed = nil }
            guard focus == .amount else { return }
            withAnimation(.snappy) { proxy.scrollTo(Self.buyCardID, anchor: .bottom) }
        }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        // Over the keyboard, as Swap's own button is: the order can be reviewed without putting the keyboard away.
        .safeAreaInset(edge: .bottom) {
            if classicPair {
                PrimaryButton(title: Text(LocalizedStringResource("Review Order", table: "StellarSwap", comment: "[tight] The button that opens the review of a new limit order")),
                              isDisabled: amount == nil || price == nil || store == nil || crossesOwn) {
                    focus = nil
                    review()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.systemGroupedBackground))
            }
        }
        .sheet(item: $reviewing) { review in
            StellarConfirmationSheet(title: review.title, confirmTitle: review.confirm, build: review.build,
                                     onDone: { reviewing = nil },
                                     onCompleted: { _ in
                                         if review.places { amountText = "" }
                                         Task {
                                             // Horizon shows a new order, its trades or a cancel a moment after the
                                             // ledger closes (the plan settles through Stellar RPC, ahead of Horizon).
                                             try? await Task.sleep(for: .seconds(1.5))
                                             await store?.refreshOrders()
                                             if let before = review.before { placed = placedOutcome(before, selling: review.selling) }
                                             bookReads += 1
                                         }
                                     }) {
                ForEach(review.rows) { row in DetailRow(Text(row.label), Text(verbatim: row.value)) }
            }
        }
        // A new pair starts with nothing of the last one: its price, book, own offers and what the last order did.
        .onChange(of: "\(sell.id)>\(buy.id)") {
            market = nil
            book = nil
            ownBids = []
            preset = nil
            priceText = ""
            placed = nil
        }
        .refreshable {
            await store?.refreshOrders()
            bookReads += 1
        }
        .task(id: "\(sell.id)>\(buy.id)>\(bookReads)") { await followMarket() }
        .task(id: "\(sell.id)>\(buy.id)>\(amount ?? 0)") { await quoteInstant() }
    }

    // MARK: Cards

    private static let buyCardID = "limit-buy-card"

    /// "When 1 XLM is worth": the price the order waits for, with the market price and steps above it a tap away.
    private var priceCard: some View {
        SwapCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(LocalizedStringResource("When 1 \(sell.code) is worth", table: "StellarSwap", comment: "A limit order, over its price: the order trades when one of the asset sold (its code, never translated) reaches the price typed under this line. The price's asset follows the price"))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 12) {
                    TextField(text: $priceText, prompt: Text(verbatim: "0").foregroundStyle(.tertiary)) { Text(priceUnit) }
                        .keyboardType(.decimalPad)
                        .font(.largeTitle.weight(.medium))
                        .monospacedDigit()
                        .textFieldStyle(.plain)
                        .focused($focus, equals: .price)
                        .minimumScaleFactor(0.5)
                        .onChange(of: priceText) { _, text in
                            // Typing over a chip's price lets go of the chip.
                            if let preset, let market, text != Self.chipPrice(preset, market) { self.preset = nil }
                        }
                    HStack(spacing: 6) {
                        StellarTokenLogo(symbol: buy.code, classic: buy.classic, image: buy.image, size: 22)
                        Text(verbatim: buy.code).font(.headline)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(Self.presets, id: \.self) { step in
                        Button {
                            guard let market else { return }
                            Haptics.selection()
                            preset = step
                            priceText = Self.chipPrice(step, market)
                        } label: {
                            Group {
                                if step == 0 {
                                    Text("Market", tableName: "StellarSwap", comment: "[tight] A limit order's price chip: use the market's price now (the best price a buyer pays now, so the order trades at once)")
                                } else {
                                    Text(verbatim: "+\(step)%")
                                }
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .foregroundStyle(preset == step ? Color.accentColor : Color.primary)
                            .background(preset == step ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemFill), in: Capsule())
                        }
                        .buttonStyle(SwapPressStyle())
                        .disabled(market == nil)
                        .opacity(market == nil ? 0.5 : 1)
                    }
                    Spacer(minLength: 0)
                }
                if let outlook { outlookLine(outlook) }
            }
        }
    }

    // MARK: What the order does

    /// One line under the price: whether the order trades now or waits, and why.
    @ViewBuilder private func outlookLine(_ outlook: StellarLimitMarket.Outlook) -> some View {
        let warns = { if case .crossesOwn = outlook { true } else { false } }()
        let now: Bool = switch outlook {
        case .fillsNow, .partly, .fillsUpTo: true
        default: false
        }
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Paragraph(outlookText(outlook))
            } icon: {
                Image(systemName: warns ? "exclamationmark.triangle.fill" : now ? "bolt.fill" : "clock")
                    .foregroundStyle(warns ? Color.orange : now ? Color.accentColor : Color.secondary)
            }
            .modifier(ParagraphLabel())
            .font(.footnote)
            .foregroundStyle(warns ? .primary : .secondary)
            if case let .crossesOwn(own) = outlook, let order = store?.orders?.orders.first(where: { $0.offerId == own.offerId }) {
                Button(role: .destructive) { cancel(order) } label: {
                    Text(LocalizedStringResource("Cancel That Order", table: "StellarSwap", comment: "[tight] Under a limit order's price that would trade with one of the account's own open orders: the button that takes that open order off the Stellar DEX"))
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    /// The words for what the order does now.
    private func outlookText(_ outlook: StellarLimitMarket.Outlook) -> LocalizedStringResource {
        switch outlook {
        case .fillsNow:
            LocalizedStringResource("Fills now, at this price or better.", table: "StellarSwap", comment: "Under a limit order's price: buyers on the Stellar DEX pay this price or more now, so the whole order trades as soon as it is placed")
        case let .partly(fills):
            LocalizedStringResource("\(Self.written(fills)) \(sell.code) fills now. The rest waits for a buyer at this price.", table: "StellarSwap", comment: "Under a limit order's price: buyers on the Stellar DEX take this much of the order now (an amount, then the asset's code, never translated); the rest stays on the DEX until someone pays the price")
        case let .fillsUpTo(size):
            LocalizedStringResource("Up to \(Self.written(size)) \(sell.code) fills now, at this price or better.", table: "StellarSwap", comment: "Under a limit order's price, before an amount is typed: how much buyers on the Stellar DEX take now at this price (an amount, then the asset's code, never translated)")
        case let .waits(best, gap):
            LocalizedStringResource("Waits for a buyer. The best bid now is \(StellarLimitMarket.fillText(best) ?? best.priceText) \(buy.code), \((gap / 100).formatted(.percent.precision(.fractionLength(1)))) lower.", table: "StellarSwap", comment: "Under a limit order's price: nobody pays this price now, so the order waits on the Stellar DEX. Then the best price a buyer pays now (a number, then the asset's code, never translated) and how far below the order's price it is (a percentage)")
        case .nobodyBuying:
            LocalizedStringResource("Nobody else is buying \(sell.code) on the order book now. The order waits for a buyer.", table: "StellarSwap", comment: "Under a limit order's price: the Stellar DEX has no buyer for this asset (its code, never translated) apart from the account itself, so the order waits")
        case let .crossesOwn(own):
            LocalizedStringResource("This price would trade with your own open order, which pays \(StellarLimitMarket.ceilText(StellarPrice(n: own.price.d, d: own.price.n)) ?? own.priceShown) \(buy.code) for 1 \(sell.code). Cancel that order or set a higher price.", table: "StellarSwap", comment: "Under a limit order's price: the Stellar DEX refuses an order that would trade with another order of the same account. The values: that open order's price in the price field's terms (a number), the asset it pays in and the asset sold (codes, never translated)")
        }
    }

    /// An amount in asset units, to seven places at most.
    private static func written(_ amount: Double) -> String {
        StellarFormat.units(Int64((amount * 1e7).rounded(.down)), decimals: 7)
    }

    /// What an Instant swap of the same amount brings now, and a way to it when that is more than the order brings.
    @ViewBuilder private var instantRow: some View {
        if amount != nil, let instantOut, instantOut > 0 {
            let better = amount.flatMap { a in price.flatMap { Self.receiveUnits(amount: a, price: $0) } }.map { instantOut >= $0 } ?? true
            HStack(spacing: 12) {
                Text(LocalizedStringResource("Instant now: \(StellarFormat.amount(instantOut, code: buy.code, decimals: buy.decimals))", table: "StellarSwap", comment: "Under the limit order form: what swapping the same amount right now with Instant brings (an amount with the asset's code, never translated)"))
                    .font(.footnote).foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                if better, let onInstant {
                    Button {
                        Haptics.selection()
                        if let amount { onInstant(StellarFormat.plain(units: amount, decimals: 7)) }
                    } label: {
                        Text(LocalizedStringResource("Use Instant", table: "StellarSwap", comment: "[tight] Under the limit order form, when a swap now brings at least what the order would: the button that opens Instant with the same amount"))
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    /// What the order just placed did.
    private func placedNote(_ placed: Placed) -> some View {
        Label {
            Paragraph(Self.placedText(placed))
        } icon: {
            Image(systemName: placed == .waiting ? "clock" : "checkmark.circle.fill")
                .foregroundStyle(placed == .waiting ? Color.secondary : Color.green)
        }
        .modifier(ParagraphLabel())
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private static func placedText(_ placed: Placed) -> LocalizedStringResource {
        switch placed {
        case .filled: LocalizedStringResource("Order filled.", table: "StellarSwap", comment: "After a limit order was placed: it traded in full at once on the Stellar DEX")
        case .partly: LocalizedStringResource("Order partly filled. The rest waits under Open Orders.", table: "StellarSwap", comment: "After a limit order was placed: part of it traded at once on the Stellar DEX, and the rest is listed under Open Orders")
        case .waiting: LocalizedStringResource("Order placed. It waits for a buyer under Open Orders.", table: "StellarSwap", comment: "After a limit order was placed: nothing traded yet, and the order is listed under Open Orders until someone pays its price")
        }
    }

    /// What the order just placed did, from the account's orders and fills before it and now: no new open order but new
    /// trades is a fill in full; a new open order is waiting, partly filled if new trades came with it. Only trades of
    /// this order count: selling its asset, under the new order's id or a made-up one (taken as it was placed).
    private func placedOutcome(_ before: (offers: Set<String>, fills: Set<String>), selling: String?) -> Placed? {
        guard let now = store?.orders else { return nil }
        let opened = now.orders.first { !before.offers.contains($0.offerId) && $0.selling == selling }
        let trades = now.fills.filter { fill in
            !before.fills.contains(fill.id) && fill.sold == selling
                && (fill.offerId == opened?.offerId || !StellarLimitMarket.isWaitingOrderFill(offerId: fill.offerId))
        }
        placedFills.formUnion(trades.filter { !StellarLimitMarket.isWaitingOrderFill(offerId: $0.offerId) }.map(\.id))
        if opened != nil { return trades.isEmpty ? .waiting : .partly }
        return trades.isEmpty ? nil : .filled
    }

    private var sellCard: some View {
        SwapCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Sell", tableName: "StellarSwap", comment: "[tight] A limit order: the label of the card with the amount and asset the order sells")
                    Spacer(minLength: 8)
                    if let available {
                        Text("\(available) available", tableName: "StellarSwap", comment: "Swap on Stellar, at the top right of 'You sell': how much of the asset can be swapped, rounded down (for XLM, less what the account must keep). The value is an amount with its asset code")
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    TextField(text: $amountText, prompt: Text(verbatim: "0").foregroundStyle(.tertiary)) {
                        Text(LocalizedStringResource("Amount (\(sell.code))", table: "StellarSwap", comment: "[tight] A limit order's amount field: how much of the asset (its code, never translated) the order sells or buys"))
                    }
                    .keyboardType(.decimalPad)
                    .font(.largeTitle.weight(.medium))
                    .monospacedDigit()
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .amount)
                    .minimumScaleFactor(0.5)
                    pill(sell, side: .pay)
                }
            }
        }
    }

    private var buyCard: some View {
        SwapCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Buy", tableName: "StellarSwap", comment: "[tight] A limit order: the label of the card with what the order brings when it fills in full")
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Text(verbatim: receiveText ?? "0")
                        .font(.largeTitle.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(receiveText == nil ? .tertiary : .primary)
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    pill(buy, side: .receive)
                }
            }
        }
    }

    /// A side's token: Swap's pill where the pair is picked here, else its logo and code.
    @ViewBuilder private func pill(_ token: StellarSwapToken, side: StellarSwapModel.Side) -> some View {
        if let onPick {
            SwapTokenPill(token: token) { Haptics.selection(); onPick(side) }
                .accessibilityHint("Choose a different token")
        } else {
            HStack(spacing: 6) {
                StellarTokenLogo(symbol: token.code, classic: token.classic, image: token.image, size: 24)
                Text(verbatim: token.code).font(.headline)
            }
        }
    }

    @ViewBuilder private var flipButton: some View {
        if let onFlip {
            Button {
                Haptics.selection()
                priceText = ""
                preset = nil
                market = nil
                onFlip()
            } label: {
                Image(systemName: "arrow.down")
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
    }

    private var openOrders: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringResource("Open Orders", table: "StellarSwap", comment: "[tight] The header of the list of the account's limit orders still on the Stellar DEX"))
                .font(.headline).padding(.top, 8)
            let orders = store?.orders?.orders ?? []
            SwapCard {
                VStack(spacing: 12) {
                    if orders.isEmpty {
                        Paragraph(LocalizedStringResource("No open orders.", table: "StellarSwap", comment: "In place of the list of the account's open limit orders when it has none")).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(orders) { order in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: "\(StellarFormat.amount(Int64(order.amount) ?? 0, code: LiteSpendAsset.code(ofClassic: order.selling), decimals: 7))")
                                Text(LocalizedStringResource("at \(order.priceShown) \(LiteSpendAsset.code(ofClassic: order.buying)) each", table: "StellarSwap", comment: "Under an open limit order's amount: the price it sells at, per unit, and the asset it is paid in (its code, never translated)"))
                                    .font(.footnote).foregroundStyle(.secondary)
                                if let filled = filled(order) {
                                    Text(LocalizedStringResource("\(StellarFormat.units(filled, decimals: 7)) filled recently", table: "StellarSwap", comment: "Under an open limit order: how much of it (an amount of the asset it sells) traded on the Stellar DEX lately (among the account's latest trades)"))
                                        .font(.footnote).foregroundStyle(.green)
                                }
                            }
                            Spacer()
                            Button(role: .destructive) { cancel(order) } label: {
                                Text(LocalizedStringResource("Cancel", table: "StellarSwap", comment: "[tight] The button beside an open limit order that takes it off the Stellar DEX"))
                            }
                            .buttonStyle(.borderless)
                        }
                        if order.id != orders.last?.id { Divider() }
                    }
                }
            }
        }
    }

    /// How much of an open order has traded so far (base units of what it sells), from the account's recent fills.
    private func filled(_ order: StellarOrders.Order) -> Int64? {
        let total = (store?.orders?.fills ?? []).filter { $0.offerId == order.offerId }.compactMap { Int64($0.soldAmount) }.reduce(0, +)
        return total > 0 ? total : nil
    }

    /// The account's waiting orders that traded lately, newest first: an order that filled in full leaves Open Orders,
    /// and this is where it shows.
    @ViewBuilder private var recentlyFilled: some View {
        let open = Set((store?.orders?.orders ?? []).map(\.offerId))
        let fills = (store?.orders?.fills ?? []).filter { fill in
            placedFills.contains(fill.id) || (StellarLimitMarket.isWaitingOrderFill(offerId: fill.offerId) && !open.contains(fill.offerId ?? ""))
        }.prefix(5)
        if !fills.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(LocalizedStringResource("Recently Filled", table: "StellarSwap", comment: "[tight] The header of the list of the account's limit orders that traded on the Stellar DEX lately"))
                    .font(.headline).padding(.top, 8)
                SwapCard {
                    VStack(spacing: 12) {
                        ForEach(Array(fills)) { fill in
                            HStack {
                                Text(LocalizedStringResource("Sold \(StellarFormat.amount(Int64(fill.soldAmount) ?? 0, code: LiteSpendAsset.code(ofClassic: fill.sold), decimals: 7)) for \(StellarFormat.amount(Int64(fill.boughtAmount) ?? 0, code: LiteSpendAsset.code(ofClassic: fill.bought), decimals: 7))", table: "StellarSwap", comment: "A limit order that traded on the Stellar DEX: what it sold and what it brought (amounts with their asset codes, never translated)"))
                                    .font(.subheadline).monospacedDigit()
                                Spacer(minLength: 0)
                            }
                            if fill.id != fills.last?.id { Divider() }
                        }
                    }
                }
            }
        }
    }

    /// Reads the pair's order book, takes the account's own offers out of it, and keeps the best bid from someone else
    /// as Market: the price a sell order trades at now. Again every 10 seconds. The first read fills an empty price
    /// field, as Market.
    private func followMarket() async {
        guard let base = StellarDexAsset(classic: sell.classic), let counter = StellarDexAsset(classic: buy.classic), base != counter,
              let baseSpec = sell.classic, let counterSpec = buy.classic else {
            await store?.refreshOrders()
            return
        }
        var first = true
        while !Task.isCancelled {
            // The own offers come from the account's orders, read again on each tick (a cancel or a fill elsewhere
            // changes them): without them the book would count the account's own offers as buyers, so nothing is
            // offered until they are known. After the first read, only while a session is open: a tick never starts a
            // sign-in.
            if first || session?.access == .session { await store?.refreshOrders() }
            first = false
            if let orders = store?.orders, !Task.isCancelled,
               let read = try? await StellarMarketData.book(LiteGate.pinned.network, base: base, counter: counter, limit: 20), !Task.isCancelled {
                let own = orders.orders.compactMap { StellarLimitMarket.Own($0) }
                let others = StellarLimitMarket.excludingOwn(read, base: baseSpec, counter: counterSpec, own: own)
                book = others
                ownBids = StellarLimitMarket.ownBids(base: baseSpec, counter: counterSpec, own: own)
                market = others.bids.first
                if let market {
                    if let preset { priceText = Self.chipPrice(preset, market) }
                    else if priceText.isEmpty, focus != .price { preset = 0; priceText = Self.chipPrice(0, market) }
                }
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// What an Instant swap of the amount typed brings now, read a moment after the typing stops.
    private func quoteInstant() async {
        instantOut = nil
        // Only with a session already open: typing an amount never starts a sign-in.
        guard onInstant != nil, classicPair, session?.access == .session, let store, let amount else { return }
        try? await Task.sleep(for: .milliseconds(700))
        guard !Task.isCancelled,
              let quote = try? await store.swapQuote(sell: sell.id, buy: buy.id, amount: amount, slippageBps: StellarSwapModel.defaultSlippageBps),
              !Task.isCancelled else { return }
        instantOut = Int64(quote.best.amountOut)
    }

    private func review() {
        guard let store, let amount, let price else { return }
        let sell = self.sell
        let buy = self.buy
        var rows = [
            Review.Row(label: LocalizedStringResource("Amount (\(sell.code))", table: "StellarSwap", comment: "[tight] A limit order's amount field: how much of the asset (its code, never translated) the order sells or buys"),
                       value: StellarFormat.units(amount, decimals: 7)),
            Review.Row(label: priceUnit, value: price),
        ]
        if let receiveText {
            rows.append(Review.Row(label: LocalizedStringResource("You receive (\(buy.code))", table: "StellarSwap", comment: "[tight] A limit order's review: how much of the asset bought (its code, never translated) the order brings when it fills in full"), value: receiveText))
        }
        if let outlook {
            rows.append(Review.Row(label: LocalizedStringResource("What happens", table: "StellarSwap", comment: "[tight] A limit order's review: the row that says whether the order trades now or waits on the Stellar DEX"),
                                   value: tr(outlookText(outlook))))
        }
        reviewing = Review(title: LocalizedStringResource("Review Order", table: "StellarSwap", comment: "[tight] The button that opens the review of a new limit order"),
                           confirm: LocalizedStringResource("Place Order", table: "StellarSwap", comment: "[tight] The review's button that signs and sends a new limit order"),
                           rows: rows,
                           places: true,
                           before: (Set(store.orders?.orders.map(\.offerId) ?? []), Set(store.orders?.fills.map(\.id) ?? [])),
                           selling: sell.classic,
                           build: { @MainActor in
                               try await store.limitOrderPlan(side: "sell", sell: sell.id, buy: buy.id, amount: amount, price: price) // not localized: the API's word for the side
                           })
    }

    private func cancel(_ order: StellarOrders.Order) {
        guard let store else { return }
        reviewing = Review(title: LocalizedStringResource("Cancel Order", table: "StellarSwap", comment: "[tight] The title of the review that takes an open limit order off the Stellar DEX"),
                           confirm: LocalizedStringResource("Cancel Order", table: "StellarSwap", comment: "[tight] The title of the review that takes an open limit order off the Stellar DEX"),
                           rows: [Review.Row(label: LocalizedStringResource("Amount (\(LiteSpendAsset.code(ofClassic: order.selling)))", table: "StellarSwap", comment: "[tight] A limit order's amount field: how much of the asset (its code, never translated) the order sells or buys"),
                                             value: StellarFormat.units(Int64(order.amount) ?? 0, decimals: 7))],
                           build: { @MainActor in try await store.cancelOrderPlan(order) })
    }
}
#endif
