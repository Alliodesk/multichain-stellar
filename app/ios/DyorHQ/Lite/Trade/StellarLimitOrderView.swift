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

    @State private var amountText = ""
    @State private var priceText = ""
    @State private var reviewing: Review?
    /// The pair's price on Stellar's exchange now: what one of the asset sold brings. Nil while unread, or with no orders.
    @State private var market: Double?
    /// The price chip in use (0 for Market); nil once the price is typed.
    @State private var preset: Int?
    @FocusState private var focus: Field?

    private var store: LiteStore? { session?.store }

    enum Field { case price, amount }

    /// The price chips: the market price, and that much above it.
    static let presets = [0, 1, 5, 10]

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
        let build: () async throws -> PreparedAction
    }

    /// Both sides are Stellar assets (trustlines or XLM): a DyorHQ coin lives only on Soroban and has no offers.
    private var classicPair: Bool { sell.classic != nil && buy.classic != nil && sell.id != buy.id }
    /// The price as the network reads it: how much of the asset bought one of the asset sold brings.
    private var priceUnit: LocalizedStringResource {
        LocalizedStringResource("\(buy.code) per \(sell.code)", table: "StellarSwap", comment: "A limit order's price field, its unit: how much of the first asset one of the second brings (USDC per XLM). The values are asset codes, never translated")
    }
    private var amount: Int64? { StellarAmount.parse(amountText).flatMap { $0 > 0 ? $0 : nil } }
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
        guard let rate = Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var product = Decimal(amount) * rate
        var rounded = Decimal()
        NSDecimalRound(&rounded, &product, 0, .down)
        guard let units = Int64(exactly: NSDecimalNumber(decimal: rounded)) else { return nil }
        return StellarFormat.units(units, decimals: 7)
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
                openOrders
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
            guard focus == .amount else { return }
            withAnimation(.snappy) { proxy.scrollTo(Self.buyCardID, anchor: .bottom) }
        }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        // Over the keyboard, as Swap's own button is: the order can be reviewed without putting the keyboard away.
        .safeAreaInset(edge: .bottom) {
            if classicPair {
                PrimaryButton(title: Text(LocalizedStringResource("Review Order", table: "StellarSwap", comment: "[tight] The button that opens the review of a new limit order")),
                              isDisabled: amount == nil || price == nil || store == nil) {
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
                                         Task { await store?.refreshOrders() }
                                     }) {
                ForEach(review.rows) { row in DetailRow(Text(row.label), Text(verbatim: row.value)) }
            }
        }
        .task { await store?.refreshOrders() }
        .refreshable { await store?.refreshOrders() }
        .task(id: "\(sell.id)>\(buy.id)") { await followMarket() }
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
                            if let preset, let market, text != Self.priceText(market * (1 + Double(preset) / 100)) { self.preset = nil }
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
                            priceText = Self.priceText(market * (1 + Double(step) / 100))
                        } label: {
                            Group {
                                if step == 0 {
                                    Text("Market", tableName: "StellarSwap", comment: "[tight] A limit order's price chip: use the market's price now")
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
            }
        }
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

    /// Reads the pair's price on Stellar's exchange (the middle of its best bid and ask, or the one there is), and again
    /// every 10 seconds. The first price read fills an empty price field, as Market.
    private func followMarket() async {
        market = nil
        guard let base = StellarDexAsset(classic: sell.classic), let counter = StellarDexAsset(classic: buy.classic), base != counter else { return }
        while !Task.isCancelled {
            if let book = try? await StellarMarketData.book(LiteGate.pinned.network, base: base, counter: counter, limit: 1), !Task.isCancelled {
                let bid = book.bids.first?.price, ask = book.asks.first?.price
                let read: Double? = if let bid, let ask { (bid + ask) / 2 } else { bid ?? ask }
                market = read
                if let read {
                    if let preset { priceText = Self.priceText(read * (1 + Double(preset) / 100)) }
                    else if priceText.isEmpty, focus != .price { preset = 0; priceText = Self.priceText(read) }
                }
            }
            try? await Task.sleep(for: .seconds(10))
        }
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
        reviewing = Review(title: LocalizedStringResource("Review Order", table: "StellarSwap", comment: "[tight] The button that opens the review of a new limit order"),
                           confirm: LocalizedStringResource("Place Order", table: "StellarSwap", comment: "[tight] The review's button that signs and sends a new limit order"),
                           rows: rows,
                           places: true,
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
