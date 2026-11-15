// The Disperse tab's state: the list, its token, what each recipient can receive, and what a run paid
// (docs/DESIGN-stellar-native.md §3.5). Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import CoreTransferable
import DyorLite
import Foundation
import Observation
import StellarKit
import UniformTypeIdentifiers

/// What a dispersal did, batch by batch, once its run ended: everyone paid, or where it stopped and who that leaves.
/// Read from the run's own progress (which transaction of the plan was seen confirmed), never from a guess.
struct StellarDisperseResult: Identifiable, Equatable {
    struct Batch: Identifiable, Equatable {
        enum State: Equatable {
            /// Seen confirmed on the network: these recipients were paid.
            case paid
            /// Sent, and not seen confirmed before the run stopped: check its transaction before paying these again.
            case sent
            /// Never sent: these recipients were not paid.
            case notSent
        }

        /// The batch's number, from 1.
        let id: Int
        let recipients: [DisperseList.Recipient]
        let hash: String?
        let state: State

        /// What the batch pays in all, in base units. The list's own total was checked to fit before it was sent.
        var total: Int64 { recipients.reduce(0) { $0 &+ $1.amount } }
    }

    /// The plan's id.
    let id: String
    let code: String
    let decimals: Int
    let batches: [Batch]

    var isComplete: Bool { !batches.isEmpty && batches.allSatisfy { $0.state == .paid } }

    func recipients(_ state: Batch.State) -> [DisperseList.Recipient] {
        batches.filter { $0.state == state }.flatMap(\.recipients)
    }

    func total(_ state: Batch.State) -> Int64 {
        batches.filter { $0.state == state }.reduce(0) { $0 &+ $1.total }
    }

    /// Everyone not seen paid, in the list's order: what the list keeps after a run that stopped.
    var unpaid: [DisperseList.Recipient] { batches.filter { $0.state != .paid }.flatMap(\.recipients) }

    /// The recipients seen paid as CSV (`address,amount`), as the list exports itself.
    var paidCSV: String { Self.csv(recipients(.paid), decimals: decimals) }

    static func csv(_ recipients: [DisperseList.Recipient], decimals: Int) -> String {
        recipients.map { "\($0.address),\(DisperseList.plain($0.amount, decimals: decimals))\n" }.joined()
    }

    /// The result of a run of `list` sent `batchSize` to a transaction. `steps` is where each of the plan's Disperse
    /// steps got, in the plan's order (nil: never started). One step pays one batch; were the plan ever cut another
    /// way, the whole list reads as one batch that is paid only if every step was seen confirmed.
    static func of(planID: String, code: String, list: DisperseList, batchSize: Int, steps: [StellarStepProgress?]) -> StellarDisperseResult {
        let batches = list.batches(of: batchSize)
        func state(_ step: StellarStepProgress?) -> (Batch.State, String?) {
            switch step {
            case .confirmed(_, let hash)?: (.paid, hash)
            case .sent(_, let hash)?: (.sent, hash)
            case .preparing?, .confirming?, nil: (.notSent, nil)
            }
        }
        guard batches.count == steps.count else {
            let states = steps.map(state)
            let all: Batch.State = !states.isEmpty && states.allSatisfy { $0.0 == .paid } ? .paid
                : states.contains { $0.0 != .notSent } ? .sent : .notSent
            let whole = Batch(id: 1, recipients: list.recipients, hash: states.last { $0.1 != nil }?.1, state: all)
            return StellarDisperseResult(id: planID, code: code, decimals: list.decimals, batches: [whole])
        }
        let read = zip(batches, steps).enumerated().map { index, pair in
            let (state, hash) = state(pair.1)
            return Batch(id: index + 1, recipients: pair.0, hash: hash, state: state)
        }
        return StellarDisperseResult(id: planID, code: code, decimals: list.decimals, batches: read)
    }
}

/// A list as a file to share or save: `dyorhq-disperse-2026-11-15.csv`, one `address,amount` per line.
struct StellarDisperseExport: Transferable {
    let name: String
    let csv: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { Data($0.csv.utf8) }
            .suggestedFileName { $0.name }
    }
}

/// A list about to be reviewed, frozen when Review is tapped: an edit behind the sheet can't change what is signed
/// after it was shown.
struct StellarDisperseReview: Identifiable {
    let id = UUID()
    let asset: StellarSendAsset
    let list: DisperseList
    let batchSize: Int
    /// How many of the recipients are contracts, and how many are accounts the XLM creates.
    let contracts: Int
    let created: Int
}

/// The Disperse tab's state, kept while the tab lives: the list as the user builds it, the token it sends, the
/// server's word on what each recipient can receive, the last row removed (for Undo) and the last run's result.
@Observable
@MainActor
final class StellarDisperseModel {
    /// Where the check of the recipients stands, for the list and the token as they are.
    enum Checking: Equatable { case idle, checking, checked, failed }

    private(set) var list = DisperseList()
    /// The token to send, as the list showed it when it was chosen (`StellarSendAssets.initial`, then the user's pick).
    private(set) var picked: StellarSendAsset?
    private var pickedForUser = false
    /// The code of a pick a new read no longer held.
    private(set) var droppedChoice: String?
    /// What each recipient needs to receive the token, by address, for `checkedAsset`.
    private(set) var checks: [String: StellarDisperseCheck.Recipient] = [:]
    private var checkedAsset: String?
    private(set) var checking = Checking.idle
    /// The row last removed and where it was, while Undo is offered.
    private(set) var removed: (recipient: DisperseList.Recipient, index: Int)?
    /// What the last run did, until the user leaves its screen.
    var result: StellarDisperseResult?
    /// Counts the changes made to amounts from outside their fields (a merge, a split, an import): the rows write
    /// their fields again.
    private(set) var rewrites = 0

    // MARK: The token

    /// The pick, with its balance as `ranked` last read it.
    func choice(in ranked: [StellarSendAsset]) -> StellarSendAsset? {
        guard let picked else { return nil }
        return ranked.first { $0.id == picked.id } ?? picked
    }

    func pick(_ asset: StellarSendAsset) {
        let changed = asset.sendID != picked?.sendID
        picked = asset
        pickedForUser = true
        droppedChoice = nil
        list.setDecimals(asset.decimals)
        rewrites += 1
        if changed { forgetChecks() }
    }

    /// After a read of the holdings, as Send's: the first pick, made once (XLM where Send's rule picks nothing); a pick
    /// the account still holds stays; one it no longer holds is cleared, never swapped for another token under amounts
    /// already typed.
    func reconcile(_ holdings: StellarHoldings?) {
        guard let holdings else { return }
        let ranked = StellarSendAssets.ranked(holdings)
        guard let current = picked else {
            // Send's rule (the largest holding with a price); where no holding has a price (testnet, or before any
            // price is read), XLM, which every account holds.
            guard !pickedForUser, let first = StellarSendAssets.initial(preferred: nil, in: ranked) ?? ranked.first(where: \.isXLM) else { return }
            pick(first)
            return
        }
        let part = current.isClassic ? "spot" : "launch"
        guard holdings.parts[part] != "failed", !ranked.contains(where: { $0.id == current.id }) else { return }
        droppedChoice = current.code
        picked = nil
        forgetChecks()
    }

    // MARK: The list

    /// Adds a recipient. `amount`: what its amount field holds, empty for one to enter afterwards.
    func add(address: String, amount: String) -> DisperseList.AddProblem? {
        var units: Int64?
        if !amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            switch DisperseList.amount(amount, decimals: list.decimals) {
            case .success(let value): units = value
            case .failure(let problem): return .amount(problem)
            }
        }
        switch list.add(address: address, amount: units) {
        case .success: return nil
        case .failure(let problem): return problem
        }
    }

    func remove(_ id: Int) {
        guard let index = list.recipients.firstIndex(where: { $0.id == id }) else { return }
        removed = (list.recipients[index], index)
        list.remove(id)
    }

    func undoRemove() {
        guard let removed else { return }
        list.restore(removed.recipient, at: removed.index)
        self.removed = nil
        rewrites += 1
    }

    func forgetRemoved() { removed = nil }

    func clear() {
        list.removeAll()
        removed = nil
    }

    /// Takes the server's limit on a dispersal's recipients (`LiteConfig.Limits.disperseMax`) once it is known.
    func adopt(limit: Int?) {
        guard let limit, limit > 0, limit != list.limit else { return }
        var next = DisperseList(decimals: list.decimals, limit: max(limit, list.count))
        for recipient in list.recipients { next.add(address: recipient.address, amount: recipient.amount) }
        list = next
        removed = nil
    }

    /// What a row's amount field holds, read: an amount that can't be read leaves the row without one.
    func setAmount(_ id: Int, text: String) {
        list.setAmount(id, (try? DisperseList.amount(text, decimals: list.decimals).get()) ?? 0)
    }

    func merge(only address: String? = nil) {
        guard list.mergeDuplicates(only: address) > 0 else { return }
        removed = nil
        rewrites += 1
    }

    func split(_ total: Int64) {
        list.splitEqually(total)
        rewrites += 1
    }

    func apply(_ reviewed: DisperseImport) -> Bool {
        guard reviewed.apply(to: &list) else { return false }
        removed = nil
        rewrites += 1
        return true
    }

    var export: StellarDisperseExport {
        StellarDisperseExport(name: DisperseList.exportName(on: Date()), csv: list.csv)
    }

    // MARK: What each recipient can receive

    /// What the check is for: the token and the list's addresses. A new one starts as either changes.
    var checkKey: [String] {
        guard let picked, !list.isEmpty else { return [] }
        var seen = Set<String>()
        return [picked.sendID] + list.recipients.map(\.address).filter { seen.insert($0).inserted }
    }

    /// Whether every recipient has the server's answer for the token picked.
    var checksCover: Bool {
        guard let picked, checkedAsset == picked.sendID else { return false }
        return list.recipients.allSatisfy { checks[$0.address] != nil }
    }

    /// The answers that are for the token picked.
    var currentChecks: [String: StellarDisperseCheck.Recipient] {
        checkedAsset == picked?.sendID ? checks : [:]
    }

    /// Asks the server about the recipients it hasn't answered for yet (`LiteStore.disperseCheck`), after a pause, so
    /// a list being typed isn't asked about at every row.
    func check(store: LiteStore?) async {
        let key = checkKey
        guard let asset = key.first, let store else {
            checking = .idle
            return
        }
        if checkedAsset != asset { forgetChecks() }
        let missing = key.dropFirst().filter { checks[$0] == nil }
        guard !missing.isEmpty else {
            checkedAsset = asset
            checking = .checked
            return
        }
        checking = .checking
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        do {
            var answers: [String: StellarDisperseCheck.Recipient] = [:]
            // As many at a time as one dispersal takes at most.
            for start in stride(from: 0, to: missing.count, by: DisperseList.maxRecipients) {
                let slice = Array(missing[missing.index(missing.startIndex, offsetBy: start)...].prefix(DisperseList.maxRecipients))
                answers.merge(try await store.disperseCheck(asset: asset, recipients: slice)) { first, _ in first }
            }
            guard !Task.isCancelled, key == checkKey else { return }
            checks.merge(answers) { _, new in new }
            checkedAsset = asset
            checking = .checked
        } catch {
            guard !Task.isCancelled, key == checkKey else { return }
            checking = .failed
        }
    }

    private func forgetChecks() {
        checks = [:]
        checkedAsset = nil
        checking = .idle
    }

    // MARK: After a run

    /// Records what a run of `review` did, from where each of the plan's Disperse steps got.
    func ended(_ review: StellarDisperseReview, action: PreparedAction, progress: StellarPlanProgress) {
        let steps = action.plan.steps.filter { ($0.stepKind ?? $0.intent?.kind) == "disperse" }
        result = StellarDisperseResult.of(planID: action.plan.planId, code: review.asset.code, list: review.list, batchSize: review.batchSize,
                                          steps: steps.map { progress.row($0.id) })
    }

    /// Leaves a result's screen: after a run that paid everyone the list starts empty; after one that stopped it holds
    /// only who wasn't seen paid, so sending again pays no one twice.
    func leaveResult() {
        guard let result else { return }
        var next = DisperseList(decimals: list.decimals, limit: list.limit)
        for recipient in result.unpaid { next.add(address: recipient.address, amount: recipient.amount) }
        list = next
        removed = nil
        rewrites += 1
        self.result = nil
    }
}
#endif
