import Foundation
@testable import LiteClient
import StellarCore
import XCTest

/// One approval per plan (DESIGN-stellar-native §2.4): one prompt covers each of the plan's steps once, the key goes at
/// the last signature, and nothing is signed beyond the plan or after it ended.
final class PlanApprovalTests: XCTestCase {
    private let user = try! StellarSigner(seed: [UInt8](repeating: 7, count: 32))
    private let friend = try! StellarSigner(seed: [UInt8](repeating: 8, count: 32)).address
    private let sponsor = try! StellarSigner(seed: [UInt8](repeating: 9, count: 32)).address
    private var pinned: PinnedContracts { PinnedContracts(network: .testnet, sponsor: sponsor, launchTokenWasmHash: "", roles: [:]) }
    private var xlm: String { AssetContract.id(.native, network: .testnet) }

    private func send(_ stroops: Int64) -> (xdr: String, intent: Intent) {
        let xdr = TestTransaction.envelope(source: user.address, fee: 100, ops: [.payment(to: friend, stroops: stroops)])
        return (xdr, Intent(kind: "payment", summary: "", spend: [xlm: String(stroops)], ops: ["payment"], to: friend))
    }

    private func twoSends() -> PlanView {
        let first = send(10_000_000)
        let second = send(20_000_000)
        return TestPlan.view([
            TestPlan.step("s1", "Send", xdr: first.xdr, intent: first.intent),
            TestPlan.step("s2", "Send again", xdr: second.xdr, intent: second.intent),
        ])
    }

    func testOnePromptCoversEachStepOnceAndTheKeyGoesAtTheLastSignature() async throws {
        let run = FakeKeyRun(key: user)
        let approval = PlanApproval(plan: twoSends(), run: run)
        XCTAssertEqual([approval.signatures, approval.remaining], [2, 2])
        _ = try await approval.signer(reason: "Send")
        XCTAssertFalse(run.ended, "the second step still needs the key")
        XCTAssertEqual(approval.remaining, 1)
        _ = try await approval.signer(reason: "Send again")
        XCTAssertEqual(run.prompts, 1, "one approval for the plan")
        XCTAssertTrue(run.ended, "the key goes with the last signature, before the plan settles")
        XCTAssertTrue(approval.hasEnded)
        XCTAssertEqual(approval.remaining, 0)
        do {
            _ = try await approval.signer(reason: "One more")
            XCTFail("a third signature under a two-step approval")
        } catch let refusal as PlanApproval.Refusal {
            XCTAssertEqual(refusal, .beyondPlan(planId: "plan-1", steps: 2))
        }
        XCTAssertEqual(run.prompts, 1)
    }

    func testThePlanRunnerSignsAPlanUnderOneApproval() async throws {
        let plan = twoSends()
        let run = FakeKeyRun(key: user)
        let approval = PlanApproval(plan: plan, run: run)
        let backend = FakePlanBackend(plan: plan)
        let runner = PlanRunner(api: backend, user: user.address, pinned: pinned, inspector: NoLaunchTokens())
        let results = try await approval.scoped { approval in
            try await runner.run(plan, limits: [xlm: 30_000_000], bindings: PlanBindings(destination: .confirmed(to: friend, memo: nil)),
                                 fees: try PlanFees(plan: plan, pinned: pinned), signer: { try await approval.signer(reason: "Send") })
        }
        XCTAssertEqual(results.map(\.status), ["success", "success"])
        let submitted = await backend.submitted
        XCTAssertEqual(submitted, ["s1", "s2"])
        XCTAssertEqual(run.prompts, 1)
        XCTAssertTrue(run.ended)
    }

    func testARefusedRunEndsItsApprovalWithNothingAsked() async throws {
        let plan = twoSends()
        let run = FakeKeyRun(key: user)
        let approval = PlanApproval(plan: plan, run: run)
        let runner = PlanRunner(api: FakePlanBackend(plan: plan), user: user.address, pinned: pinned, inspector: NoLaunchTokens())
        do {
            // A limit below what the first step spends: refused before anything is signed.
            _ = try await approval.scoped { approval in
                try await runner.run(plan, limits: [xlm: 1], fees: try PlanFees(plan: plan, pinned: pinned),
                                     signer: { try await approval.signer(reason: "Send") })
            }
            XCTFail("the run should have been refused")
        } catch PlanRunner.Failure.overLimit {}
        XCTAssertEqual(run.prompts, 0)
        XCTAssertTrue(run.ended, "the approval ends however the run ends")
        do {
            _ = try await approval.signer(reason: "Send")
            XCTFail("a signer after the run ended")
        } catch let refusal as PlanApproval.Refusal {
            XCTAssertEqual(refusal, .ended)
        }
    }

    func testADismissedPromptEndsTheApproval() async throws {
        let run = FakeKeyRun(key: user, failure: CancellationError())
        let approval = PlanApproval(plan: twoSends(), run: run)
        do {
            _ = try await approval.signer(reason: "Send")
            XCTFail("the prompt was dismissed")
        } catch is CancellationError {}
        XCTAssertTrue(run.ended)
        XCTAssertTrue(approval.hasEnded, "the next try is a new approval")
    }

    func testAnApprovalEndedDuringItsPromptSignsNothing() async throws {
        let run = FakeKeyRun(key: user, promptTime: 0.3)
        let approval = PlanApproval(plan: twoSends(), run: run)
        let asking = Task { try await approval.signer(reason: "Send") }
        try await Task.sleep(for: .milliseconds(50))
        approval.end()
        do {
            _ = try await asking.value
            XCTFail("a signer handed out after the action was cancelled")
        } catch let refusal as PlanApproval.Refusal {
            XCTAssertEqual(refusal, .ended)
        }
        XCTAssertTrue(run.ended)
    }

    func testEndingTwiceEndsTheRunOnce() {
        let run = FakeKeyRun(key: user)
        let approval = PlanApproval(plan: twoSends(), run: run)
        approval.end()
        approval.end()
        XCTAssertEqual(run.ends, 1)
    }

    func testAPlanWithNoStepIsApprovedForNothing() async throws {
        let run = FakeKeyRun(key: user)
        let approval = PlanApproval(plan: TestPlan.view([]), run: run)
        XCTAssertTrue(approval.hasEnded)
        XCTAssertTrue(run.ended)
        do {
            _ = try await approval.signer(reason: "Send")
            XCTFail("nothing to sign")
        } catch is PlanApproval.Refusal {}
        XCTAssertEqual(run.prompts, 0)
    }
}

/// A provider's run like a passkey account's: its first signer asks (a prompt), later ones reuse the key, `end()`
/// drops it.
final class FakeKeyRun: PlanSigning, @unchecked Sendable {
    private let lock = NSLock()
    private var key: StellarSigner?
    private let original: StellarSigner
    private let failure: Error?
    private let promptTime: TimeInterval
    private var asked = 0
    private var endCount = 0

    init(key: StellarSigner, failure: Error? = nil, promptTime: TimeInterval = 0) {
        original = key
        self.failure = failure
        self.promptTime = promptTime
    }

    var prompts: Int { lock.withLock { asked } }
    var ends: Int { lock.withLock { endCount } }
    var ended: Bool { lock.withLock { endCount > 0 } }

    func signer(reason: String) async throws -> any StellarHashSigner {
        if let held = lock.withLock({ key }) { return held }
        lock.withLock { asked += 1 }
        if promptTime > 0 { try await Task.sleep(for: .seconds(promptTime)) }
        if let failure { throw failure }
        return lock.withLock {
            key = original
            return original
        }
    }

    func end() {
        lock.withLock {
            endCount += 1
            key = nil
        }
    }
}
