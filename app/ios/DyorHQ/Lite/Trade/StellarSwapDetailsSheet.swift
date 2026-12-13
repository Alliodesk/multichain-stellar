// Swap's Details and Route sheets (docs/DESIGN-stellar-parity.md §8.6.1): the line under the cards in layers, each smaller
// than the screen. Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import SwiftUI

/// Details (the network fee, the rate, the minimum received at the slippage, the price impact and the route) and, from
/// its Route row, Route (the paths the swap takes and the venues that quoted), in one sheet sized to what it shows. Both
/// read the quote on screen, the one the form shows and Review freezes.
struct StellarSwapDetailsSheet: View {
    enum Page: Identifiable { case details, route; var id: Self { self } }

    let model: StellarSwapModel
    @State private var page: Page
    @State private var inverted = false
    /// The paths whose assets are open.
    @State private var open: Set<Int> = []
    @State private var height: CGFloat = 320
    @Environment(\.dismiss) private var dismiss

    init(model: StellarSwapModel, start: Page = .details) {
        self.model = model
        _page = State(initialValue: start)
    }

    var body: some View {
        ScrollView {
            Group {
                switch page {
                case .details: details
                case .route: route
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 20)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.brandCanvas.ignoresSafeArea())
        .presentationDetents([.height(height)])
        .presentationBackground(Color.brandCanvas)
        .presentationCornerRadius(28)
        .animation(.snappy, value: page)
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            SwapSheetHeader(title: Text("Details", tableName: "StellarSwap", comment: "[tight] The title of Swap's sheet with the network fee, rate, minimum received, price impact and route"),
                            onClose: { dismiss() })
            if let route = model.shownRoute {
                SwapRowGroup {
                    SwapRow(Text("Network fee", tableName: "StellarSwap", comment: "[tight] Swap's Details: the row with about what the swap's network fee costs"),
                            verbatim: model.networkFeeText ?? "—")
                }
                SwapRowGroup {
                    if let rate = model.rate {
                        Button { inverted.toggle() } label: {
                            SwapRow(StellarSwapWords.rateLabel, verbatim: rate.text(inverted: inverted), symbol: "arrow.left.arrow.right")
                        }
                        .buttonStyle(SwapPressStyle())
                        .accessibilityHint(StellarSwapWords.rateHint)
                    }
                    // The least the review binds (`StellarSwapRoute.minimum`), at the slippage the quote was asked for, rounded
                    // down so it never reads more than the review binds.
                    SwapRow(label: Text("Minimum received")) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(verbatim: StellarFormat.amountDown(route.minimum, code: model.tokenOut.code, decimals: model.tokenOut.decimals))
                            Text("at \(NumberStyle.basisPoints(model.currentResult?.slippageBps ?? model.slippageBps)) slippage", tableName: "StellarSwap", comment: "Swap's Details, under Minimum received: the slippage it is worked out at. The value is a percentage (1%)")
                                .font(.brandFootnote)
                                .foregroundStyle(Color.brandInkSecondary)
                        }
                    }
                    // The figure the form's tier reads (the stricter of the routes the plan may take), never 0 when unknown.
                    SwapRow(Text(verbatim: StellarSwapWords.impactLabel), verbatim: StellarSwapWords.impactFigure(model.impactBps),
                            warns: model.impact.warns || model.impact == .blocked)
                    Button { open = []; page = .route } label: {
                        SwapRow(label: Text("Route"), symbol: "chevron.right") {
                            let providers = model.providers
                            HStack(spacing: 8) {
                                if providers.count > 1 {
                                    Text("\(providers.count) providers", tableName: "StellarSwap", comment: "[tight] Swap's Details, the Route row: how many venues quoted this swap (2 or more)")
                                } else {
                                    Text(verbatim: StellarSwapRoute.name(route.venue))
                                }
                                HStack(spacing: -6) {
                                    ForEach(providers.prefix(3), id: \.self) { venue in
                                        SwapVenueMark(venue: venue, size: 22).overlay(Circle().strokeBorder(Color.brandCard, lineWidth: 1.5))
                                    }
                                }
                            }
                        }
                    }
                    .buttonStyle(SwapPressStyle())
                    .accessibilityHint(Text("Shows the route", tableName: "StellarSwap", comment: "VoiceOver hint on the Route row of Swap's Details: opens Route"))
                }
                notes
            } else {
                Text("Fetching quote…", tableName: "StellarSwap", comment: "Swap on Stellar, under the cards: every venue is being asked for a quote for the amount typed")
                    .font(.brandCallout)
                    .foregroundStyle(Color.brandInkSecondary)
            }
        }
    }

    /// The footnote, and what the form's line has no room for: a blocked buy's most, an asset the swap enables, testnet's
    /// prices.
    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Paragraph(LocalizedStringResource("Best route by rate and fees. Quotes refresh every 15 seconds.", table: "StellarSwap", comment: "The footnote of Swap's Details: the route shown is the best one found, and quotes are asked for again every 15 seconds"))
            impactNote
            if model.impact == .blocked, let max = model.shownRoute?.maxAmountAtImpact {
                Paragraph(LocalizedStringResource("Up to \(StellarFormat.amount(max, code: model.tokenIn.code, decimals: model.tokenIn.decimals)) moves it under \(NumberStyle.basisPoints(StellarSwapImpact.warningBps)).", table: "StellarSwap", comment: "Swap on Stellar, under a blocked buy: the most that can be swapped with a small price impact. The values are an amount with its code (427 USDC) and a percentage (5%)"))
            }
            if model.needsEnable, let reserve = model.baseReserve {
                Paragraph(LocalizedStringResource("Enabling \(model.tokenOut.code) holds \(StellarFormat.units(reserve)) XLM. It's part of this review.", table: "StellarSwap", comment: "Swap on Stellar, under 'You Receive', when the account hasn't enabled the asset it buys (a Stellar trustline): enabling it is a step of the same review and keeps this much of the account's XLM. The values are the asset's code (USDC) and an amount of XLM (0.5). XLM is never translated"))
            }
            if StellarChain.isTestnet {
                Paragraph(StellarSwapWords.testnetNote)
            }
        }
        .font(.brandFootnote)
        .foregroundStyle(Color.brandInkSecondary)
    }

    /// The price impact in a sentence, when it warns: a blocked buy, a thin pool, a starter's fallback through the
    /// Stellar DEX, an impact that couldn't be read.
    @ViewBuilder private var impactNote: some View {
        if let route = model.shownRoute {
            switch model.impact {
            case .blocked:
                SwapAlertLine(liteTr(LocalizedStringResource("This buy would move the price \(NumberStyle.basisPoints(route.priceImpactBps ?? 0)), more than \(NumberStyle.basisPoints(StellarSwapImpact.blockBps)). Swap a smaller amount.", table: "StellarSwap", comment: "Swap on Stellar, when a buy is blocked for its price impact. The values are percentages: this swap's impact, then the most the app allows")))
            case .warning, .confirm:
                if model.impactBps != route.priceImpactBps {
                    // The warning is a starter's fallback's, not the route shown.
                    SwapAlertLine(LocalizedStringResource("If it goes out through the Stellar DEX instead, you get about \(NumberStyle.basisPoints(model.impactBps ?? 0)) less than its price for a small amount.", table: "StellarSwap", comment: "Swap on Stellar, under what the swap brings, for a free first swap that may go out through the Stellar DEX instead of the venue shown, when that route's price impact is 5% or more. The value is a percentage"), kind: .warning)
                } else {
                    SwapAlertLine(LocalizedStringResource("This pool is thin: you get about \(NumberStyle.basisPoints(model.impactBps ?? 0)) less than its price for a small amount.", table: "StellarSwap", comment: "Swap on Stellar, under what the swap brings, when its price impact is 5% or more. The value is a percentage"), kind: .warning)
                }
            case .unknown:
                SwapAlertLine(StellarSwapWords.unknownWarning, kind: .warning)
            case .low, .notable:
                EmptyView()
            }
        }
    }

    // MARK: Route

    private var route: some View {
        VStack(alignment: .leading, spacing: 16) {
            SwapSheetHeader(title: Text("Route"), onBack: { page = .details }, onClose: { dismiss() })
            if let route = model.shownRoute {
                let paths = StellarSwapPath.paths(route, assets: model.pathText(route))
                VStack(spacing: 0) {
                    VStack(spacing: 6) {
                        HStack(spacing: 10) {
                            side(model.tokenIn)
                            Image(systemName: "arrow.right").font(.footnote.weight(.bold)).foregroundStyle(Color.brandInkSecondary)
                            side(model.tokenOut)
                        }
                        Group {
                            if paths.count == 1 {
                                Text("One path", tableName: "StellarSwap", comment: "[tight] Swap's Route sheet, under the pair: the whole amount goes one way")
                            } else {
                                Text("Split across \(paths.count) paths", tableName: "StellarSwap", comment: "Swap's Route sheet, under the pair: the amount is split between several ways. The value is how many (4)")
                            }
                        }
                        .font(.brandCallout)
                        .foregroundStyle(Color.brandInkSecondary)
                    }
                    .padding(.vertical, 18)
                    ForEach(paths) { path in
                        Rectangle().fill(Color.brandHairline).frame(height: 1).padding(.horizontal, 16)
                        pathRow(path)
                    }
                }
                .background(Color.brandCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                VStack(alignment: .leading, spacing: 10) {
                    Text("Providers", tableName: "StellarSwap", comment: "[tight] Swap's Route sheet: the heading of the venues that quoted this swap")
                        .font(.brandBodyBold)
                        .foregroundStyle(Color.brandInk)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.providers, id: \.self) { venue in
                                HStack(spacing: 6) {
                                    SwapVenueMark(venue: venue, size: 22)
                                    Text(verbatim: StellarSwapRoute.name(venue)).font(.brandCallout).foregroundStyle(Color.brandInk)
                                }
                                .padding(.leading, 4).padding(.trailing, 12).padding(.vertical, 4)
                                .background(Color.brandCard, in: Capsule())
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            }
        }
    }

    private func side(_ token: StellarSwapToken) -> some View {
        HStack(spacing: 6) {
            StellarTokenLogo.init(symbol: token.code, classic: token.classic, image: token.image, size: 30)
            Text(verbatim: token.code).font(BrandFont.font(22, bold: true, relativeTo: .title3)).foregroundStyle(Color.brandInk)
        }
    }

    /// A path: its share, its venues in hop order, how many pools it goes through, and, opened, its assets.
    private func pathRow(_ path: StellarSwapPath) -> some View {
        let isOpen = open.contains(path.id)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy) { if isOpen { open.remove(path.id) } else { open.insert(path.id) } }
            } label: {
                HStack(spacing: 12) {
                    SwapPercentPill(percent: path.percent)
                    HStack(spacing: -6) {
                        ForEach(Array(path.venues.prefix(3).enumerated()), id: \.offset) { _, venue in
                            SwapVenueMark(venue: venue, size: 30).overlay(Circle().strokeBorder(Color.brandCard, lineWidth: 2))
                        }
                    }
                    if path.venues.count > 3 {
                        Text(verbatim: "+\(path.venues.count - 3)").font(.brandCallout).foregroundStyle(Color.brandInkSecondary)
                    }
                    Spacer()
                    Group {
                        if path.pools == 1 {
                            Text("1 pool", tableName: "StellarSwap", comment: "[tight] Swap's Route sheet: a path that goes through a single pool")
                        } else {
                            Text("\(path.pools) pools", tableName: "StellarSwap", comment: "[tight] Swap's Route sheet: how many pools a path goes through (2 or more)")
                        }
                    }
                    .font(.brandCallout)
                    .foregroundStyle(Color.brandInkSecondary)
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Color.brandInkSecondary)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SwapPressStyle())
            // Open or folded, as the review's Transaction details: the venues are already in the label (each mark names its own).
            .accessibilityValue(StellarSwapReviewWords.shown(isOpen))
            if isOpen {
                Text(verbatim: path.assets).font(.brandCallout).monospacedDigit().foregroundStyle(Color.brandInk)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}
#endif
