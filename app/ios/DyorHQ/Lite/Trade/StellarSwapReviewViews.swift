// The swap's review, in progress and complete screens in the Alliodesk brand: the parts `StellarConfirmationSheet`
// composes for a swap (docs/DESIGN-stellar-parity.md §8.6.1, §8.7). The sheet keeps every rule of the review (the plan's
// bound rows, the account check, the shortage, hold-to-confirm, the already-sent state); these views only draw.
// Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// What the swap's review shows beside the plan's own rows, frozen with the quote when Review was tapped
/// (`StellarSwapReview`): the two sides, what the quote brings, its rate and impact, the venue and route, the slippage.
struct StellarSwapPresentation {
    let sell: StellarSwapToken
    let buy: StellarSwapToken
    /// The amount typed, in the sold side's base units: drawn as a placeholder only, until the plan's bound spend says it.
    let amountIn: Int64
    /// What the quote brings, from the route the review names (nil when the quote has none for it).
    let received: Int64?
    let rate: StellarSwapRate?
    /// The impact the review names and holds Confirm to (`StellarSwapReview.reviewImpactBps`); nil for unknown.
    let impactBps: Int?
    /// Whether that impact warns (5% or more, unknown, or past the block).
    let impactWarns: Bool
    let venue: String
    let route: String
    let slippage: String
    /// "$999.80 → $167.86 (−83.2%)", where both values are known.
    let value: String?

    /// The plan's bound spend for the side sold, of the plan's spends: the one keyed by the side's id or contract (as
    /// `LiteStore.swapPlan` binds it), else the first. The others stay rows of their own.
    static func sellLine(_ lines: [StellarBoundRows.SpendLine], sell: StellarSwapToken, network: StellarNetwork = LiteGate.pinned.network)
        -> StellarBoundRows.SpendLine? {
        let keys = Set([sell.id, sell.contract, LiteStore.assetContract(sell.id, network: network)].compactMap { $0 })
        return lines.first { keys.contains($0.asset) } ?? lines.first
    }

    /// The side's value in dollars at the price Swap showed; nil while unknown.
    static func usd(_ units: Int64?, of token: StellarSwapToken) -> Double? {
        guard let units, let price = token.priceUsd else { return nil }
        return Double(units) / pow(10, Double(token.decimals)) * price
    }
}

/// Which screen the swap's sheet shows, from where its run stands: the review until Confirm, then in progress, then
/// complete, or failed. A failure before anything reached the network goes back to the review once acknowledged ("Try
/// again"), and at once for a prompt the person dismissed (nothing was sent); one after something reached the network
/// stays failed, with no Confirm again (`TransactionRun.alreadySent`).
enum StellarSwapStage: Equatable {
    case review
    case progress
    case complete
    case failed(String, sent: Bool)

    /// The review's height: Swap shows above it, as a sheet over Swap. Every later screen is full height.
    static var reviewDetent: PresentationDetent { .fraction(0.9) }

    @MainActor
    static func of(_ phase: StellarReviewRun.Phase, reachedNetwork: Bool, acknowledged: Bool) -> StellarSwapStage {
        switch phase {
        case .idle: return .review
        case .running: return .progress
        case .done: return .complete
        case .failed(let message):
            if reachedNetwork { return .failed(message, sent: true) }
            if acknowledged || message == TransactionRun.notSent { return .review }
            return .failed(message, sent: false)
        }
    }
}

/// The guide's swap review: Midnight in both appearances, a lifted card with what leaves and what arrives, the rows
/// (Wallet, Rate, Minimum received, Price impact, Network fee), Transaction details folded, then Cancel and the Sky
/// Confirm with "You sign after you review." Every figure it shows of the plan comes from the review sheet
/// (`StellarConfirmationSheet`): the plan's bound spend (`sold`), its bound minimums, its fee; nil while it is built.
struct StellarSwapReviewLayout<Destination: View, Notes: View, Status: View>: View {
    /// Confirm's state, from the sheet.
    struct Confirm {
        /// False for an account that can't sign: Cancel only, and why.
        let canSign: Bool
        /// The action's word for the prompt and the hold ("Swap").
        let title: String
        /// Set when Confirm is held, not tapped: the question VoiceOver's action asks first.
        let hold: String?
        /// Confirm asks for Face ID, the passcode or the passkey.
        let prompts: Bool
        let busy: Bool
        let off: Bool
    }

    let swap: StellarSwapPresentation
    let networkLabel: String
    let wallet: String
    /// The plan's bound spend of the side sold; nil until built (a placeholder of the amount typed meanwhile).
    let sold: StellarBoundRows.SpendLine?
    /// Any other amount the plan may spend.
    var otherSpends: [StellarBoundRows.SpendLine] = []
    /// The plan's bound minimums, as written; nil until built.
    let minimums: [String]?
    let feeLabel: Text
    /// The plan's network fee, as written; nil until built.
    let fee: String?
    /// The codes of the assets the plan enables, and what it restores.
    var enables: [String] = []
    var restores: [String] = []
    let confirm: Confirm
    let onCancel: () -> Void
    let onConfirm: () -> Void
    /// A "To" row, for a plan that may pay another account (never a swap's).
    @ViewBuilder var destination: Destination
    /// Transaction details' footnotes.
    @ViewBuilder var notes: Notes
    /// The review's state before Confirm: preparing, errors, a shortage, the account's read.
    @ViewBuilder var status: Status

    @State private var invertsRate = false
    @State private var showsDetails = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(StellarSwapReviewWords.title).font(.brandHeadline).foregroundStyle(Color.brandInk).accessibilityAddTraits(.isHeader)
                        // Every review names its network, Mainnet or Testnet: the app runs on both.
                        SwapSmallLabel(text: Text(verbatim: networkLabel))
                    }
                    .padding(.top, 24)
                    card
                    rows
                    destination
                    if swap.impactBps == nil {
                        // Unknown: a warning here too, and Confirm is held (`holdsToConfirm`).
                        SwapAlertLine(StellarSwapWords.unknownWarning, kind: .warning)
                    }
                    details
                    status
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            bottomBar
        }
        .foregroundStyle(Color.brandInk)
        .background(Color.brandMidnight.ignoresSafeArea())
        // The review is Midnight in both appearances: the brand's dark values (lifted cards, Sky-grey labels, Sky actions).
        .environment(\.colorScheme, .dark)
    }

    private func amount(_ units: Int64, of token: StellarSwapToken) -> String {
        StellarFormat.amount(units, code: token.code, decimals: token.decimals)
    }

    private var card: some View {
        SwapCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("You are swapping", tableName: "StellarReview", comment: "The Stellar swap review: the heading of the card with what leaves the account and what arrives")
                    .font(.brandCallout)
                    .foregroundStyle(Color.brandInkSecondary)
                // What leaves: the plan's bound spend, the figure the phone holds the transaction to.
                SwapReviewSide(token: swap.sell, amount: sold?.text, placeholder: amount(swap.amountIn, of: swap.sell),
                               usd: StellarSwapPresentation.usd(sold?.units, of: swap.sell))
                Image(systemName: "arrow.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.brandInkSecondary)
                    .padding(.leading, 13)
                    .accessibilityHidden(true)
                // What arrives: the quote reviewed (the least it may be is Minimum received, below).
                SwapReviewSide(token: swap.buy, amount: swap.received.map { swap.buy.shownAmount($0) } ?? "—",
                               usd: StellarSwapPresentation.usd(swap.received, of: swap.buy))
            }
        }
    }

    private var rows: some View {
        SwapRowGroup {
            SwapRow(Text("Wallet", tableName: "StellarReview", comment: "[tight] The Stellar swap review: the row naming the account the swap is made from"),
                    verbatim: wallet)
            if let rate = swap.rate {
                Button { invertsRate.toggle() } label: {
                    SwapRow(StellarSwapWords.rateLabel, verbatim: rate.text(inverted: invertsRate), symbol: "arrow.left.arrow.right")
                }
                .buttonStyle(SwapPressStyle())
                .accessibilityHint(StellarSwapWords.rateHint)
            }
            // Every amount the plan spends beyond what the card shows, and the least it must bring back as the phone
            // enforces it: the plan's bound rows (`StellarBoundRows`), never the quote's.
            ForEach(otherSpends, id: \.asset) { line in
                SwapRow(line.atMost ? Text("You pay at most", tableName: "StellarReview", comment: "The Stellar review: the most this transaction may spend of an asset (the contract may take less)") : Text("You pay"),
                        verbatim: line.text)
            }
            if let minimums {
                ForEach(minimums, id: \.self) { SwapRow(Text("Minimum received"), verbatim: $0) }
            } else {
                SwapRow(label: Text("Minimum received")) { ProgressView().controlSize(.small) }
            }
            // From the quote reviewed, never a requote: the stricter of the routes the plan may take until its swap step is
            // built, then the built route's (`reviewImpactBps`).
            SwapRow(Text(verbatim: StellarSwapWords.impactLabel), verbatim: StellarSwapWords.impactFigure(swap.impactBps), warns: swap.impactWarns)
            if let fee {
                SwapRow(feeLabel, verbatim: fee)
            } else {
                SwapRow(label: feeLabel) { ProgressView().controlSize(.small) }
            }
        }
    }

    /// Transaction details, folded: the venue, route and slippage, the dollar values, each asset the plan enables and
    /// any data it restores, and the footnotes (reserves, the fee, what the phone checks).
    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy) { showsDetails.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet").font(.footnote.weight(.semibold))
                    Text("Transaction details", tableName: "StellarReview", comment: "[tight] The Stellar swap review: the row that opens the swap's venue, route, slippage and checks")
                        .font(.brandBodyBold)
                    Spacer()
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).rotationEffect(.degrees(showsDetails ? 180 : 0))
                }
                .foregroundStyle(Color.brandInk)
                .padding(.horizontal, 16).padding(.vertical, 14)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.brandHairline))
                .contentShape(Rectangle())
            }
            .buttonStyle(SwapPressStyle())
            .accessibilityValue(StellarSwapReviewWords.shown(showsDetails))
            if showsDetails {
                SwapRowGroup {
                    SwapRow(Text("Venue"), verbatim: swap.venue)
                    SwapRow(Text("Route"), verbatim: swap.route)
                    SwapRow(Text("Slippage"), verbatim: swap.slippage)
                    if let value = swap.value { SwapRow(Text("Value"), verbatim: value) }
                    ForEach(enables, id: \.self) { code in
                        SwapRow(Text("Enable", tableName: "StellarReview", comment: "The Stellar review: a row for an asset this transaction enables (a Stellar trustline), so the account can hold it. The value is the asset's code (USDC)"),
                                verbatim: code)
                    }
                    ForEach(restores, id: \.self) { name in
                        Text("Restore archived data for \(name)", tableName: "StellarReview", comment: "The Stellar review: a step that first brings back data the Stellar network archived. The value is what it belongs to (a coin's symbol, an asset's code)")
                            .font(.brandCallout)
                            .padding(.horizontal, 16).padding(.vertical, 13)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                VStack(alignment: .leading, spacing: 8) { notes }
                    .font(.brandFootnote)
                    .foregroundStyle(Color.brandInkSecondary)
            }
        }
    }

    /// Cancel and the Sky Confirm (held for a large or unknown impact), with the guide's line under them; for an account
    /// that can't sign, why, and Cancel.
    private var bottomBar: some View {
        VStack(spacing: 10) {
            if !confirm.canSign {
                Paragraph(SessionError.readOnly.localizedDescription)
                    .font(.brandFootnote)
                    .foregroundStyle(Color.brandInkSecondary)
                    .multilineTextAlignment(.center)
                SwapCapsuleButton(title: Text("Cancel"), kind: .outlined, action: onCancel)
            } else {
                // Side by side; stacked at accessibility text sizes, where Confirm's title wouldn't fit beside Cancel.
                let stacked = typeSize.isAccessibilitySize
                let layout = stacked ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    SwapCapsuleButton(title: Text("Cancel"), kind: .outlined, isDisabled: confirm.busy, action: onCancel)
                        .frame(maxWidth: stacked ? .infinity : 140)
                    if let hold = confirm.hold {
                        HoldToConfirmButton(title: confirm.title, question: hold, isBusy: confirm.busy, isDisabled: confirm.off,
                                            fill: .brandAction, ink: .brandOnAction, font: .brandButton,
                                            unavailableFill: .brandUnavailable, unavailableInk: .brandInkSecondary, action: onConfirm)
                    } else {
                        SwapCapsuleButton(title: Text(StellarSwapReviewWords.confirm), symbol: confirm.prompts ? BiometricGate.promptSymbol : nil,
                                          isBusy: confirm.busy, isDisabled: confirm.off, action: onConfirm)
                    }
                }
                Text("You sign after you review.", tableName: "StellarReview", comment: "The Stellar swap review, under Confirm: nothing is signed before the person confirms")
                    .font(.brandFootnote)
                    .foregroundStyle(Color.brandInkSecondary)
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .background(Color.brandMidnight)
    }
}

/// An error or caution line: an amber glyph and the message in ink. Like `InlineError` it wraps between words in Korean
/// (`Paragraph`), and VoiceOver says what it is first: "Error: …", or "Warning: …" for a caution.
struct SwapAlertLine: View {
    enum Kind: Equatable {
        /// Something stops the swap or failed (an error message, a shortage, a blocked buy).
        case error
        /// A caution the swap can go ahead with (a thin pool, an unknown impact).
        case warning
    }

    private enum Message {
        case localized(LocalizedStringResource)
        case verbatim(String)
    }

    private let message: Message
    let kind: Kind

    init(_ resource: LocalizedStringResource, kind: Kind = .error) {
        message = .localized(resource)
        self.kind = kind
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ text: S, kind: Kind = .error) {
        message = .verbatim(String(text))
        self.kind = kind
    }

    /// The message in the app's language.
    var spoken: String {
        switch message {
        case .localized(let resource): return tr(resource)
        case .verbatim(let text): return text
        }
    }

    /// What VoiceOver says: the kind's word, then the message.
    static func spokenLabel(_ kind: Kind, _ message: String) -> LocalizedStringResource {
        switch kind {
        case .error: LocalizedStringResource("Error: \(message)")
        case .warning: LocalizedStringResource("Warning: \(message)", table: "StellarReview", comment: "VoiceOver, before a caution on the Stellar swap's screens (a thin pool, an unknown price impact). The value is the caution's sentence")
        }
    }

    var body: some View {
        Label {
            switch message {
            case .localized(let resource): Paragraph(resource)
            case .verbatim(let text): Paragraph(verbatim: text)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.attention).font(.footnote)
        }
        .modifier(ParagraphLabel())
        .font(.brandCallout)
        .foregroundStyle(Color.brandInk)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Self.spokenLabel(kind, spoken)))
    }
}

/// One side of "You are swapping": its logo, the amount with its code, and its dollar value.
struct SwapReviewSide: View {
    let token: StellarSwapToken
    /// "1,000 XLM"; nil draws a placeholder of `placeholder` until the plan says it.
    let amount: String?
    var placeholder = ""
    let usd: Double?

    var body: some View {
        HStack(spacing: 14) {
            StellarTokenLogo.init(symbol: token.code, classic: token.classic, image: token.image, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: amount ?? placeholder)
                    .font(BrandFont.font(22, bold: true, relativeTo: .title3))
                    .monospacedDigit()
                    .foregroundStyle(Color.brandInk)
                    .redacted(reason: amount == nil ? .placeholder : [])
                    // Never cut off: the bound spend is the figure the phone holds the transaction to, so at large text
                    // sizes it wraps.
                    .fixedSize(horizontal: false, vertical: true)
                if let usd {
                    Text(verbatim: PriceFormat.usdValue(usd)).font(.brandCallout).monospacedDigit().foregroundStyle(Color.brandInkSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The two sides joined by an arrow, as the in-progress and complete cards show them.
struct SwapPairLogos: View {
    let sell: StellarSwapToken
    let buy: StellarSwapToken

    var body: some View {
        HStack(spacing: 14) {
            StellarTokenLogo.init(symbol: sell.code, classic: sell.classic, image: sell.image, size: 44)
            Image(systemName: "arrow.right").font(.body.weight(.semibold)).foregroundStyle(Color.brandInkSecondary)
            StellarTokenLogo.init(symbol: buy.code, classic: buy.classic, image: buy.image, size: 44)
        }
        .accessibilityHidden(true)
    }
}

/// The screen after Confirm, on the brand's ground: in progress (a spinner, the pair and the live step line, Close off
/// until the run settles or stops), then complete (a check, the receipt, View transaction and Done) or failed (the reason,
/// Try again or Close). The pair card stays put from one to the next.
struct StellarSwapRunScreen<Steps: View>: View {
    enum Kind: Equatable {
        case progress
        case complete
        case failed(sent: Bool)

        /// Whether Close can be tapped: never while the swap runs, as the list review's Cancel never is. A sheet closed
        /// mid-run would report nothing of a run that then fails (`onCompleted` fires only on success).
        var closes: Bool { self != .progress }
    }

    let kind: Kind
    let sell: StellarSwapToken
    let buy: StellarSwapToken
    /// The card's sentence: "1,000 XLM to USDC", "1,000 XLM was swapped for 149.99 USDC".
    let sentence: LocalizedStringResource
    /// The failure's reason.
    var reason: String? = nil
    /// The transaction the receipt links to.
    var onViewTransaction: (() -> Void)? = nil
    let onClose: () -> Void
    var onDone: (() -> Void)? = nil
    var onTryAgain: (() -> Void)? = nil
    /// The run's step rows (in progress, and after a failure that sent something).
    @ViewBuilder var steps: Steps

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    icon.frame(height: 48).padding(.top, 72)
                    title.font(.brandHeadline).foregroundStyle(Color.brandInk).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    SwapCard(padding: 22) {
                        VStack(spacing: 16) {
                            SwapPairLogos(sell: sell, buy: buy)
                            Paragraph(sentence).font(BrandFont.font(20, relativeTo: .title3)).monospacedDigit().foregroundStyle(Color.brandInk)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    if let reason {
                        Paragraph(verbatim: reason).font(.brandCallout).foregroundStyle(Color.brandInk).multilineTextAlignment(.center)
                    }
                    if case .failed(sent: true) = kind {
                        Paragraph(verbatim: TransactionRun.alreadySent).font(.brandFootnote).foregroundStyle(Color.brandInkSecondary)
                            .multilineTextAlignment(.center)
                    }
                    steps.font(.brandCallout).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)
            }
            VStack(spacing: 12) {
                if kind == .progress {
                    Paragraph(LocalizedStringResource("Your swap should complete in less than a minute.", table: "StellarReview", comment: "The Stellar swap's in-progress screen, above Close (off until the swap settles or stops): how long the swap should take"))
                        .font(.brandFootnote).foregroundStyle(Color.brandInkSecondary).multilineTextAlignment(.center)
                }
                buttons
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.brandCanvas.ignoresSafeArea())
    }

    @ViewBuilder private var icon: some View {
        switch kind {
        case .progress: ProgressView().controlSize(.large).tint(Color.brandInkSecondary)
        // Success keeps green, with its word.
        case .complete: Image(systemName: "checkmark.circle").font(.system(size: 44, weight: .regular)).foregroundStyle(Color.positive)
        // A failure is an error, never a caution: red, with its word. Amber stays for "sent, outcome unknown".
        case .failed: Image(systemName: "exclamationmark.circle").font(.system(size: 44, weight: .regular)).foregroundStyle(Color.negative)
        }
    }

    private var title: Text {
        switch kind {
        case .progress: Text("Swap in progress", tableName: "StellarReview", comment: "[tight] The Stellar swap's screen after Confirm, while its transactions are signed and sent")
        case .complete: Text("Swap complete", tableName: "StellarReview", comment: "[tight] The Stellar swap's screen once its transactions settled")
        case .failed: Text("Swap failed", tableName: "StellarReview", comment: "[tight] The Stellar swap's screen when its run stopped with an error")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch kind {
        case .progress:
            SwapCapsuleButton(title: Text("Close"),
                              kind: .outlined, isDisabled: !kind.closes, action: onClose)
        case .complete:
            if let onViewTransaction {
                SwapCapsuleButton(title: Text("View transaction", tableName: "StellarReview", comment: "[tight] Button on the Stellar swap's complete screen: opens the swap's transaction on StellarExpert"),
                                  kind: .outlined, action: onViewTransaction)
            }
            SwapCapsuleButton(title: Text("Done"), action: onDone ?? onClose)
        case .failed(let sent):
            if !sent, let onTryAgain {
                SwapCapsuleButton(title: Text("Try again", tableName: "StellarReview", comment: "[tight] Button on the Stellar swap's failed screen when nothing was sent: back to the review, to confirm again"),
                                  action: onTryAgain)
            }
            SwapCapsuleButton(title: Text("Close"),
                              kind: .outlined, action: onClose)
        }
    }
}

enum StellarSwapReviewWords {
    static var title: LocalizedStringResource {
        LocalizedStringResource("Review swap", table: "StellarReview", comment: "[tight] The title of the Stellar swap's review sheet")
    }

    /// VoiceOver's state of a row that opens and folds what it lists: the review's Transaction details, a Route path.
    static func shown(_ isOpen: Bool) -> Text {
        isOpen
            ? Text("Shown", tableName: "StellarReview", comment: "VoiceOver: a row on the Stellar swap's screens that opens what it lists (the review's Transaction details, a path on the Route sheet) is open")
            : Text("Hidden", tableName: "StellarReview", comment: "VoiceOver: a row on the Stellar swap's screens that opens what it lists (the review's Transaction details, a path on the Route sheet) is folded")
    }

    static var confirm: LocalizedStringResource {
        LocalizedStringResource("Confirm swap", table: "StellarReview", comment: "[tight] The Stellar swap review's button that signs and sends the swap")
    }

    /// "1,000 XLM to USDC", the in-progress card.
    static func inProgress(_ amount: String, to code: String) -> LocalizedStringResource {
        LocalizedStringResource("\(amount) to \(code)", table: "StellarReview", comment: "The Stellar swap's in-progress card: what is being swapped for what. The values are an amount with its code (1,000 XLM) and the code it is swapped for (USDC)")
    }

    /// The receipt: "1,000 XLM was swapped for 149.99 USDC" when the transaction's result says what it brought; else the
    /// quoted amount, said to be the quote's.
    static func receipt(_ amount: String, received: String?, quoted: String) -> LocalizedStringResource {
        if let received {
            return LocalizedStringResource("\(amount) was swapped for \(received)", table: "StellarReview", comment: "The Stellar swap's complete card. The values are what was sold (1,000 XLM) and what the transaction brought (149.99 USDC)")
        }
        return LocalizedStringResource("\(amount) was swapped. You were quoted \(quoted).", table: "StellarReview", comment: "The Stellar swap's complete card, when the transaction's result didn't say what it brought. The values are what was sold (1,000 XLM) and what the quote said it would bring (149.99 USDC)")
    }
}
#endif
