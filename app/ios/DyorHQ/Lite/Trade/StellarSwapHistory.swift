// Stellar copy of ios/DyorHQ/Swap/SwapView.swift SwapHistoryItem (42cd8c7 sha256:3e963320742b)
// Stellar copy of ios/DyorHQ/Swap/SwapView.swift SwapHistoryRow (42cd8c7 sha256:47e838c8160c)
// Swap History on Stellar (docs/DESIGN-stellar-parity.md §8.6.1). Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import StellarKit
import SwiftUI

/// One row of Swap History: a "sold → bought" line and when, linking to the transaction on StellarExpert.
struct StellarSwapHistoryItem: Identifiable, Hashable {
    let id: String
    let hash: String?
    let time: Date
    let text: String

    /// The account's settled swaps among `activity` (DyorHQ's `/v1/activity`), newest first: a swap that failed or isn't
    /// confirmed yet isn't one. `code` names an asset the item gives by its contract.
    static func items(_ activity: [StellarActivityItem], code: (String) -> String) -> [StellarSwapHistoryItem] {
        activity.compactMap { item in
            guard item.kind == "swap", item.status == "success", let time = StellarFormat.date(item.at),
                  let text = describe(item, code: code) else { return nil }
            return StellarSwapHistoryItem(id: item.id, hash: item.hash, time: time, text: text)
        }
        .sorted { $0.time > $1.time }
    }

    /// "10 XLM → 1.89 USDC": what the swap spent, and what it really brought (the transaction's result, never its
    /// minimum). When the result wasn't read, the bought asset is named without an amount, never "0 USDC". Nil for an
    /// item that doesn't say what it sold or bought.
    static func describe(_ item: StellarActivityItem, code: (String) -> String) -> String? {
        let display = item.display ?? [:]
        guard let sell = name(display["sell"], code: code), let buy = name(display["buy"], code: code) else { return nil }
        let spent = units(display["amountIn"]).map { StellarFormat.amount($0, code: sell, compact: true) } ?? sell
        let got = (item.result?.amountOut).flatMap { Int64($0) }.map { StellarFormat.amount($0, code: buy, compact: true) } ?? buy
        return "\(spent) → \(got)" // not localized: two amounts with their codes
    }

    /// An asset a swap names (a registry id, a contract, CODE:ISSUER or "native"), by the code the phone knows it by.
    private static func name(_ value: StellarJSON?, code: (String) -> String) -> String? {
        guard case .string(let id)? = value, !id.isEmpty else { return nil }
        return id == "native" ? "XLM" : code(id)
    }

    /// An amount in base units, as the server writes them.
    private static func units(_ value: StellarJSON?) -> Int64? {
        switch value {
        case .string(let text)?: Int64(text).flatMap { $0 >= 0 ? $0 : nil }
        case .number(let number)? where number.isFinite && number >= 0 && number < 9e18: Int64(number)
        default: nil
        }
    }
}

struct StellarSwapHistoryRow: View {
    let item: StellarSwapHistoryItem

    private var page: URL? {
        item.hash.flatMap { StellarExplorer.transaction($0, network: LiteGate.pinned.network) }
    }

    var body: some View {
        Group {
            if let page {
                Link(destination: page) { content }.foregroundStyle(Color.brandInk)
            } else {
                content
            }
        }
    }

    private var content: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.footnote.weight(.bold))
                .frame(width: 34, height: 34)
                .background(Color.brandControl, in: Circle())
                .foregroundStyle(Color.brandAction)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.text).font(.brandBody).monospacedDigit().foregroundStyle(Color.brandInk)
                Text("\(RelativeTime.short(Int(item.time.timeIntervalSince1970))) ago").font(.brandFootnote).foregroundStyle(Color.brandInkSecondary)
            }
            Spacer(minLength: 8)
            if page != nil { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Color.brandInkSecondary) }
        }
        .contentShape(Rectangle())
    }
}

/// Swap History, in a sheet from Swap's clock: all the account's swaps over the selected range, Alliodesk's activity, each
/// with what it really brought, newest first. A passkey account whose session ended signs in for it only when it taps to
/// (decision 6).
struct StellarSwapHistorySheet: View {
    @Environment(\.stellarSession) private var session
    @Environment(\.dismiss) private var dismiss
    let model: StellarSwapModel
    @Binding var window: SwapHistoryService.Window
    /// Counts the swaps settled on Swap: the history reads again after each.
    let settledSwaps: Int

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Range", selection: $window) {
                        ForEach(SwapHistoryService.Window.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    if model.historyStatus == .needsSignIn {
                        StellarSignInRow()
                    } else if model.historyStatus == .failed, model.history.isEmpty {
                        InlineError(message: session?.store?.lastError ?? tr("No connection. Check your network and try again."))
                    } else if model.history.isEmpty, model.loadingHistory || model.historyStatus == .unread {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading swaps…").font(.brandCallout).foregroundStyle(Color.brandInkSecondary) }
                    } else if model.history.isEmpty {
                        Text("No swaps in this range yet.").font(.brandCallout).foregroundStyle(Color.brandInkSecondary)
                    } else {
                        ForEach(model.history) { StellarSwapHistoryRow(item: $0) }
                    }
                }
                .listRowBackground(Color.brandCard)
            }
            .scrollContentBackground(.hidden)
            .background(Color.brandCanvas.ignoresSafeArea())
            .navigationTitle(tr("Swap History"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The serif title, as Swap's own and its sheets' headers.
                ToolbarItem(placement: .principal) {
                    Text("Swap History").font(.brandTitle).foregroundStyle(Color.brandInk).accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text("Done").font(.brandBodyBold).foregroundStyle(Color.brandAction) }
                }
            }
            // Again after each swap settles, and once a passkey account's sign-in brings its session back.
            .task(id: "\(window.rawValue)-\(model.account ?? "")-\(settledSwaps)-\(session?.access == .session)") {
                await model.loadHistory(window)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.brandCanvas)
    }
}
#endif
