// Disperse on Stellar (docs/DESIGN-stellar-native.md §3.5, §2.5): the tab's list as the screen edits it (add, remove
// with Undo, merge, split, a reviewed import), which rows an issue marks, what a run paid batch by batch and what the
// list keeps after one that stopped, the export, and the rules every gesture follows (`Motion`).
@testable import DyorHQ
import DyorKit
import DyorLite
import StellarKit
import SwiftUI
import XCTest

@MainActor
final class StellarDisperseTests: XCTestCase {
    private func account(_ n: UInt8) -> String { StrKey.accountID([UInt8](repeating: n, count: 32)) }
    private func contract(_ n: UInt8) -> String { StrKey.encode(.contract, [UInt8](repeating: n, count: 32)) }

    private func model(_ rows: [(UInt8, String)]) -> StellarDisperseModel {
        let model = StellarDisperseModel()
        for (n, amount) in rows { XCTAssertNil(model.add(address: account(n), amount: amount)) }
        return model
    }

    // MARK: - The token

    /// The holdings `/v1/holdings` gives, XLM and USDC with or without a price.
    private func holdings(priced: Bool, usdc: String = "50000000") throws -> StellarHoldings {
        let xlmPrice = priced ? #""priceUsd": 0.19, "valueUsd": 190"# : #""priceUsd": null, "valueUsd": null"#
        let usdcPrice = priced ? #""priceUsd": 1, "valueUsd": 5"# : #""priceUsd": null, "valueUsd": null"#
        let json = """
            {"address": "\(account(9))", "exists": true, "asOf": "2026-11-15T09:41:00.000Z",
             "pricing": {"kind": "reference", "source": "Kraken", "network": "mainnet", "note": null}, "xlm": null,
             "spot": [{"id": "XLM", "kind": "registry", "contract": "\(contract(1))", "classic": "native", "code": "XLM", "name": "Stellar Lumens",
                       "decimals": 7, "balance": "10000000000", "enabled": true, "verified": true, "badges": [], "note": null, "logo": "XLM",
                       \(xlmPrice), "change24h": null},
                      {"id": "USDC", "kind": "registry", "contract": "\(contract(2))", "classic": "USDC:GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5",
                       "code": "USDC", "name": "USD Coin", "decimals": 7, "balance": "\(usdc)", "enabled": true, "verified": true, "badges": [],
                       "note": null, "logo": "USDC", \(usdcPrice), "change24h": null}],
             "earn": [], "launch": [],
             "totals": {"spot": null, "earn": null, "launch": null, "total": null, "complete": false},
             "change24h": {"usd": null, "pct": null, "complete": false},
             "parts": {"spot": "ok", "earn": "ok", "launch": "ok"}, "view": "owner"}
            """
        return try JSONDecoder().decode(StellarHoldings.self, from: Data(json.utf8))
    }

    /// Send's rule picks the largest holding with a price; where no holding has one (testnet, before any price is read),
    /// Disperse starts on XLM rather than on no token.
    func testTheTokenIsSendsPickElseXLM() throws {
        let priced = StellarDisperseModel()
        priced.reconcile(try holdings(priced: true))
        XCTAssertEqual(priced.picked?.code, "XLM", "the largest holding with a price")

        let unpriced = StellarDisperseModel()
        unpriced.reconcile(try holdings(priced: false))
        XCTAssertEqual(unpriced.picked?.code, "XLM", "no price anywhere: XLM")

        let chosen = StellarDisperseModel()
        let ranked = StellarSendAssets.ranked(try holdings(priced: false))
        chosen.pick(try XCTUnwrap(ranked.first { $0.code == "USDC" }))
        chosen.reconcile(try holdings(priced: false))
        XCTAssertEqual(chosen.picked?.code, "USDC", "the user's pick stays")
    }

    // MARK: - The list

    func testARowIsAddedWithOrWithoutAnAmountAndRefusedWithWhy() {
        let model = StellarDisperseModel()
        XCTAssertNil(model.add(address: " \(account(1).lowercased()) ", amount: "12.5"), "pasted in any case, with blanks around it")
        XCTAssertNil(model.add(address: account(2), amount: ""), "an address alone: its amount comes later")
        XCTAssertEqual(model.list.recipients.map(\.address), [account(1), account(2)])
        XCTAssertEqual(model.list.recipients.map(\.amount), [125_000_000, 0])
        XCTAssertEqual(model.add(address: "nope", amount: "1"), .address(.notAnAddress))
        XCTAssertEqual(model.add(address: StrKey.encode(.seed, [UInt8](repeating: 7, count: 32)), amount: "1"), .address(.secretKey))
        XCTAssertEqual(model.add(address: account(3), amount: "1,5"), .amount(.notANumber), "never a guess at a decimal comma")
        XCTAssertEqual(model.add(address: account(3), amount: "0.00000001"), .amount(.tooManyDecimals(max: 7)))
        XCTAssertEqual(model.list.count, 2, "a refused row adds nothing")
        for problem in [DisperseList.AddProblem.address(.notAnAddress), .address(.secretKey), .address(.muxed), .amount(.notANumber), .amount(.zero),
                        .amount(.tooManyDecimals(max: 7)), .amount(.tooLarge), .full(limit: 500)] {
            XCTAssertFalse(StellarDisperseText.describe(problem).isEmpty, "\(problem)")
        }
    }

    func testARemovedRowComesBackWhereItWasWithUndo() {
        let model = model([(1, "1"), (2, "2"), (3, "3")])
        let second = model.list.recipients[1]
        model.remove(second.id)
        XCTAssertEqual(model.list.recipients.map(\.address), [account(1), account(3)])
        XCTAssertEqual(model.removed?.recipient, second)
        let rewrites = model.rewrites
        model.undoRemove()
        XCTAssertEqual(model.list.recipients.map(\.address), [account(1), account(2), account(3)], "in its place")
        XCTAssertEqual(model.list.recipients[1].amount, 20_000_000)
        XCTAssertNil(model.removed)
        XCTAssertGreaterThan(model.rewrites, rewrites, "the rows write their fields again")
        model.remove(second.id)
        model.forgetRemoved()
        model.undoRemove()
        XCTAssertEqual(model.list.count, 2, "nothing to undo once the banner went")
    }

    func testAnAmountFieldThatCantBeReadLeavesTheRowWithoutOne() {
        let model = model([(1, "1")])
        let id = model.list.recipients[0].id
        model.setAmount(id, text: "2.5")
        XCTAssertEqual(model.list.recipients[0].amount, 25_000_000)
        model.setAmount(id, text: "2.5 XLM")
        XCTAssertEqual(model.list.recipients[0].amount, 0, "never the last amount that could be read")
        XCTAssertEqual(model.list.withoutAmount, 1)
    }

    func testMergeSplitAndAnImportRewriteTheFields() throws {
        let model = model([(1, "1"), (2, "2"), (1, "3")])
        var rewrites = model.rewrites
        model.merge()
        XCTAssertEqual(model.list.recipients.map(\.amount), [40_000_000, 20_000_000])
        XCTAssertGreaterThan(model.rewrites, rewrites)
        rewrites = model.rewrites
        model.merge()
        XCTAssertEqual(model.rewrites, rewrites, "nothing to merge: nothing rewritten")
        model.split(10)
        XCTAssertEqual(model.list.recipients.map(\.amount), [5, 5])
        model.split(11)
        XCTAssertEqual(model.list.recipients.map(\.amount), [6, 5], "what doesn't divide goes to the first")

        var reviewed = DisperseImport(text: "\(account(3)),7\n\(account(1)), 1\nnot a line", into: model.list)
        XCTAssertEqual([reviewed.count(.valid), reviewed.count(.duplicates), reviewed.count(.invalid)], [1, 1, 1])
        reviewed.chooseAll(.merge)
        rewrites = model.rewrites
        XCTAssertTrue(model.apply(reviewed))
        XCTAssertEqual(model.list.recipients.map(\.address), [account(1), account(2), account(3)])
        XCTAssertEqual(model.list.recipients.map(\.amount), [10_000_006, 5, 70_000_000], "the duplicate's amount joined its row")
        XCTAssertGreaterThan(model.rewrites, rewrites)
    }

    func testTheServersLimitReplacesTheDefault() {
        let model = model([(1, "1"), (2, "2")])
        XCTAssertEqual(model.list.limit, DisperseList.maxRecipients)
        model.adopt(limit: 120)
        XCTAssertEqual(model.list.limit, 120)
        XCTAssertEqual(model.list.recipients.map(\.amount), [10_000_000, 20_000_000], "the list is kept")
        model.adopt(limit: 1)
        XCTAssertEqual(model.list.count, 2, "never cut short by a limit that came late")
        model.adopt(limit: nil)
        XCTAssertEqual(model.list.count, 2)
    }

    func testTheCheckIsForTheTokenAndEachAddressOnce() {
        let model = model([(1, "1"), (2, "2"), (1, "3")])
        XCTAssertEqual(model.checkKey, [], "no token yet: nothing to ask")
        XCTAssertFalse(model.checksCover)
        XCTAssertTrue(model.currentChecks.isEmpty)
    }

    func testAnIssueThatNamesAnAddressMarksItsRow() {
        let issues: [DisperseList.Issue] = [.duplicate(address: account(1), count: 2), .needsAmount(count: 1), .noTrustline(address: account(2)),
                                           .noAccount(address: account(3)), .belowNewAccountMinimum(address: account(4)),
                                           .noContract(address: contract(5)), .ownAddress, .contracts(count: 1), .createsAccounts(count: 2),
                                           .overBalance(short: 5), .totalTooLarge]
        XCTAssertEqual(StellarDisperseView.flagged(issues), [account(1), account(2), account(3), account(4), contract(5)])
        for issue in issues {
            let text = StellarDisperseText.describe(issue, code: "USDC", decimals: 7)
            XCTAssertFalse(text.isEmpty, "\(issue)")
            XCTAssertFalse(text.contains(account(1)), "an address is short in a sentence: its row shows it whole")
        }
        XCTAssertEqual(StellarDisperseText.describe(.duplicate(address: account(1), count: 2), code: "XLM", decimals: 7),
                       "\(account(1).stellarShort) is listed 2 times.")
        XCTAssertEqual(StellarDisperseText.recipients(1), "1 recipient")
        XCTAssertEqual(StellarDisperseText.recipients(12), "12 recipients")
    }

    func testAnAddressIsGroupedInFours() {
        let grouped = account(1).stellarGrouped
        XCTAssertEqual(grouped.split(separator: "\u{2009}").count, 14, "56 characters, in fours")
        XCTAssertEqual(grouped.replacingOccurrences(of: "\u{2009}", with: ""), account(1), "nothing but spaces added")
    }

    // MARK: - A run's result

    private func list(_ count: UInt8) -> DisperseList {
        var list = DisperseList()
        for n in 1...count { list.add(address: account(n), amount: Int64(n) * 10_000_000) }
        return list
    }

    func testARunThatPaidEveryBatchIsComplete() {
        let result = StellarDisperseResult.of(planID: "p", code: "XLM", list: list(5), batchSize: 2,
                                              steps: [.confirmed("a", hash: "h1"), .confirmed("b", hash: "h2"), .confirmed("c", hash: "h3")])
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.batches.map(\.recipients.count), [2, 2, 1])
        XCTAssertEqual(result.batches.map(\.hash), ["h1", "h2", "h3"], "each transaction's own link")
        XCTAssertEqual(result.total(.paid), 150_000_000)
        XCTAssertTrue(result.unpaid.isEmpty)
        XCTAssertEqual(result.paidCSV.split(separator: "\n").count, 5)
        XCTAssertTrue(result.paidCSV.hasPrefix("\(account(1)),1\n"), "address,amount, as the list exports itself")
    }

    func testARunThatStoppedSaysWhoWasPaidWhoWasSentAndWhoWasnt() {
        let result = StellarDisperseResult.of(planID: "p", code: "USDC", list: list(5), batchSize: 2,
                                              steps: [.confirmed("a", hash: "h1"), .sent("b", hash: "h2"), nil])
        XCTAssertFalse(result.isComplete)
        XCTAssertEqual(result.batches.map(\.state), [.paid, .sent, .notSent])
        XCTAssertEqual(result.recipients(.paid).map(\.address), [account(1), account(2)])
        XCTAssertEqual(result.recipients(.sent).map(\.address), [account(3), account(4)], "sent, not seen confirmed: to check before paying again")
        XCTAssertEqual(result.recipients(.notSent).map(\.address), [account(5)])
        XCTAssertEqual(result.unpaid.map(\.address), [account(3), account(4), account(5)], "everyone not seen paid, in order")
        XCTAssertEqual(result.batches.map(\.hash), ["h1", "h2", nil])
        XCTAssertEqual(result.total(.notSent), 50_000_000)
        // A step that was only being prepared, or waiting on its passkey prompt, never reached the network.
        let early = StellarDisperseResult.of(planID: "p", code: "USDC", list: list(4), batchSize: 2, steps: [.preparing("a"), .confirming("b")])
        XCTAssertEqual(early.batches.map(\.state), [.notSent, .notSent])
    }

    func testAPlanCutAnotherWayReadsAsOneBatchPaidOnlyIfEveryStepWas() {
        let all = StellarDisperseResult.of(planID: "p", code: "XLM", list: list(5), batchSize: 2, steps: [.confirmed("a", hash: "h1")])
        XCTAssertEqual(all.batches.count, 1)
        XCTAssertTrue(all.isComplete)
        let part = StellarDisperseResult.of(planID: "p", code: "XLM", list: list(5), batchSize: 2, steps: [.confirmed("a", hash: "h1"), nil])
        XCTAssertEqual(part.batches.map(\.state), [.sent], "never said paid on a guess at who a step paid")
        XCTAssertEqual(part.unpaid.count, 5)
        let none = StellarDisperseResult.of(planID: "p", code: "XLM", list: list(5), batchSize: 2, steps: [])
        XCTAssertEqual(none.batches.map(\.state), [.notSent])
    }

    func testAfterARunTheListKeepsOnlyWhoWasntPaid() {
        let model = model([(1, "1"), (2, "2"), (3, "3")])
        model.result = StellarDisperseResult.of(planID: "p", code: "XLM", list: model.list, batchSize: 2, steps: [.confirmed("a", hash: "h1"), nil])
        model.leaveResult()
        XCTAssertNil(model.result)
        XCTAssertEqual(model.list.recipients.map(\.address), [account(3)], "sending again pays no one twice")
        XCTAssertEqual(model.list.recipients.map(\.amount), [30_000_000])

        model.result = StellarDisperseResult.of(planID: "q", code: "XLM", list: model.list, batchSize: 2, steps: [.confirmed("a", hash: "h2")])
        model.leaveResult()
        XCTAssertTrue(model.list.isEmpty, "everyone paid: a new list")
    }

    func testTheProgressSaysWhereEachStepGot() {
        var progress = StellarPlanProgress()
        XCTAssertNil(progress.row("s1"))
        progress.apply(.building(stepId: "s1", label: "Send"), title: "Send", passkey: false)
        progress.apply(.submitted(stepId: "s1", hash: "h1"), title: "Send", passkey: false)
        progress.apply(.confirmed(stepId: "s1", hash: "h1"), title: "Send", passkey: false)
        progress.apply(.submitted(stepId: "s2", hash: "h2"), title: "Send", passkey: false)
        XCTAssertEqual(progress.row("s1"), .confirmed("Send", hash: "h1"))
        XCTAssertEqual(progress.row("s2"), .sent("Send", hash: "h2"))
        XCTAssertNil(progress.row("s3"), "never started")
    }

    // MARK: - Routing

    func testDisperseIsATabAndHomeOffersItWhereTheBuildSignsForIt() throws {
        XCTAssertEqual(StellarTab.allCases.last, .disperse)
        XCTAssertEqual(StellarDestination.disperse.tab, .disperse)
        XCTAssertEqual(StellarDisperseView.isAvailable, !LiteGate.pinned.contracts("disperse").isEmpty)
        XCTAssertFalse(StellarDisperseText.title.isEmpty)
        var lite = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { lite.deleteLastPathComponent() } // StellarDisperseTests.swift → Tests → Internal → ios
        let home = try String(contentsOf: lite.appending(path: "DyorHQ/Lite/Home/StellarHomeView.swift"), encoding: .utf8)
        XCTAssertTrue(home.contains("if StellarDisperseView.isAvailable {"), "no button where there is no contract to sign for")
        XCTAssertTrue(home.contains("router.openStellar(.disperse)"))
    }

    // MARK: - Motion

    func testADragPastTheEndResistsAndNeverPassesItsSize() {
        XCTAssertEqual(Motion.rubberBand(0, dimension: 300), 0)
        XCTAssertEqual(Motion.rubberBand(100, dimension: 300), 100 * 300 * 0.55 / (300 + 0.55 * 100), accuracy: 1e-9)
        XCTAssertEqual(Motion.rubberBand(-100, dimension: 300), -Motion.rubberBand(100, dimension: 300), accuracy: 1e-9, "the same either way")
        XCTAssertLessThan(Motion.rubberBand(100, dimension: 300), 100, "less than the finger moved")
        XCTAssertLessThan(Motion.rubberBand(1_000_000, dimension: 300), 300, "never more than its size")
        XCTAssertGreaterThan(Motion.rubberBand(200, dimension: 300), Motion.rubberBand(100, dimension: 300), "it still follows")
        XCTAssertEqual(Motion.rubberBand(100, dimension: 0), 0)
    }

    func testAReleaseDismissesOnDistanceOrOnSpeedNeverWhileThrownBack() {
        XCTAssertFalse(Motion.dismisses(distance: 119, velocity: 0, travel: 300))
        XCTAssertTrue(Motion.dismisses(distance: 120, velocity: 0, travel: 300), "40% of its travel")
        XCTAssertTrue(Motion.dismisses(distance: 10, velocity: Motion.flick, travel: 300), "thrown, wherever it is")
        XCTAssertFalse(Motion.dismisses(distance: 10, velocity: Motion.flick - 1, travel: 300))
        XCTAssertFalse(Motion.dismisses(distance: 250, velocity: -Motion.flick, travel: 300), "thrown back: it stays")
        XCTAssertTrue(Motion.dismisses(distance: 250, velocity: -100, travel: 300), "a slow drift back doesn't undo the distance")
        XCTAssertFalse(Motion.dismisses(distance: 500, velocity: 900, travel: 0), "nothing to travel")
    }

    func testASettleStartsAtTheFingersSpeed() {
        XCTAssertEqual(Motion.relativeVelocity(600, from: 100, to: 300), 3, accuracy: 1e-9, "the way left, three times a second")
        XCTAssertEqual(Motion.relativeVelocity(-300, from: 150, to: 0), 2, accuracy: 1e-9, "back toward rest")
        XCTAssertEqual(Motion.relativeVelocity(600, from: 300, to: 300), 0, "already there")
        XCTAssertEqual([Space.hair, Space.tight, Space.close, Space.base, Space.group, Space.wide, Space.section], [4, 8, 12, 16, 24, 32, 44])
        XCTAssertEqual(Space.gutter, 20)
    }
}
