// A candlestick chart for a Stellar market (DyorHQ on Stellar). Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// A market's candles on TradingView's chart engine (`TradingViewChart`, bundled): candlesticks, volume, a crosshair
/// with open, high, low and close, pan and zoom, and a chip for each candle size. The candles are Stellar's own trade
/// history (`StellarMarketData`), read again while the chart is on screen. A market that has never traded says so.
struct StellarMarketChart: View {
    let source: StellarChartSource
    /// What the prices count, under the chips ("USDC per XLM"); nil shows no line.
    var unit: String? = nil
    var height: CGFloat = 260
    /// Shows the button that opens the chart full screen.
    var expandable = true

    @State private var span: StellarCandleSpan = .h1
    @State private var candles: [PerpCandle] = []
    @State private var load: Load = .loading
    @State private var expanded = false

    enum Load: Equatable { case loading, loaded, failed }

    /// What a new read is for: another market, or another candle size.
    private struct Key: Hashable {
        let source: StellarChartSource
        let span: StellarCandleSpan
    }

    private var shownSpan: StellarCandleSpan { source.spans.contains(span) ? span : (source.spans.contains(.h1) ? .h1 : source.spans[0]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(source.spans) { choice in
                    Button {
                        Haptics.selection()
                        span = choice
                    } label: {
                        Text(verbatim: choice.label)
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(choice == shownSpan ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(choice == shownSpan ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(choice == shownSpan ? .isSelected : [])
                }
                Spacer(minLength: 4)
                if expandable {
                    Button {
                        Haptics.selection()
                        expanded = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.footnote.weight(.semibold))
                            .padding(7).background(Color(.tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Open the chart full screen", tableName: "StellarSwap", comment: "VoiceOver: the button on a price chart that opens it on the whole screen"))
                }
            }
            if let unit {
                Text(verbatim: unit).font(.caption).foregroundStyle(.secondary)
            }
            chart.frame(height: height)
        }
        .task(id: Key(source: source, span: shownSpan)) { await follow() }
        .fullScreenCover(isPresented: $expanded) {
            NavigationStack {
                StellarMarketChart(source: source, unit: unit, height: 520, expandable: false)
                    .padding(16)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .navigationTitle(tr(LocalizedStringResource("Chart", table: "StellarSwap", comment: "[tight] The title of a price chart: candlesticks of a Stellar market")))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { expanded = false } label: { Text("Done") }
                        }
                    }
            }
        }
    }

    @ViewBuilder private var chart: some View {
        if !candles.isEmpty {
            TradingViewChart(candles: candles)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                // A new market or candle size is a new chart: the old one's zoom and scale don't carry over.
                .id(Key(source: source, span: shownSpan))
        } else {
            VStack(spacing: 8) {
                switch load {
                case .loading:
                    ProgressView()
                case .loaded:
                    Image(systemName: "chart.bar.xaxis").font(.title2).foregroundStyle(.tertiary)
                    Text("No trades yet", tableName: "StellarSwap", comment: "In place of a price chart: nobody has traded this market yet, so it has no price history")
                        .font(.subheadline).foregroundStyle(.secondary)
                case .failed:
                    Text("The chart couldn't be loaded.", tableName: "StellarSwap", comment: "In place of a price chart when reading its data failed")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Retry") { Task { await read() } }.font(.footnote.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.tertiarySystemFill).opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    /// Reads the candles, then again every 20 seconds while the chart is on screen.
    private func follow() async {
        candles = []
        load = .loading
        while !Task.isCancelled {
            await read()
            try? await Task.sleep(for: .seconds(20))
        }
    }

    private func read() async {
        let span = shownSpan
        do {
            let rows: [PerpCandle]
            switch source {
            case .dex(let network, let base, let counter):
                rows = try await StellarMarketData.candles(network, base: base, counter: counter, span: span)
            }
            if Task.isCancelled { return }
            candles = rows
            load = .loaded
        } catch {
            if !Task.isCancelled, candles.isEmpty { load = .failed }
        }
    }
}
#endif
