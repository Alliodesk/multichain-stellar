import Foundation
import StellarCore

/// What a key provider's signing run gives (DyorLite's `LiteSigningRun`): a signer each time it is asked, until `end()`.
/// The first ask may prompt the user (Face ID, the passkey); a run holds at most one action's key, and nothing after
/// `end()`.
public protocol PlanSigning: Sendable {
    /// A signer for one step; `reason` names the step in the prompt, in the current language. Throws after `end()`.
    func signer(reason: String) async throws -> any StellarHashSigner
    /// Drops whatever the run holds. Called once the action settled, failed or was cancelled.
    func end()
}

/// The user's one approval of one plan (docs/DESIGN-stellar-native.md §2.4): one Face ID or one passkey prompt covers
/// every transaction the plan signs (one or two for an action, a dispersal's batches), and nothing of it outlives the
/// plan, so the next action asks again. There is no window between actions.
///
/// - It gives at most one signer per step of the plan it approves (`PlanRunner` asks once per step) and refuses one
///   more: an approval can't sign beyond the plan the user confirmed.
/// - Each signer it gives signs once. The provider's run, and a passkey account's key with it, ends as soon as the last
///   step's signature is made (or fails), and at the latest at `end()`, which the plan's run calls however it ends
///   (`scoped(_:)`). A signer that checks its run before signing (a Privy account's) still makes that last signature.
/// - A step whose signer can't be had (a dismissed prompt, a key that isn't here) ends the approval: the run stops
///   there, and the next try is a new approval.
/// - A signer asked for after `end()`, or whose prompt was still open when the approval ended, is refused (`.ended`);
///   one more than the plan's steps is refused as `.beyondPlan`.
public final class PlanApproval: PlanSigning, @unchecked Sendable {
    public enum Refusal: Error, Equatable, LocalizedError {
        /// The plan's run ended (it settled, failed or was cancelled): nothing more is signed under this approval.
        case ended
        /// A signature beyond the plan's steps.
        case beyondPlan(planId: String, steps: Int)

        public var errorDescription: String? {
            switch self {
            case .ended: return "Not signed: this action's approval has ended. Nothing more was sent."
            case let .beyondPlan(_, steps): return "Not signed: the action was approved for \(steps) transaction(s), and this would be one more."
            }
        }
    }

    public let planId: String
    /// How many signatures the approval covers: one per step of the plan.
    public let signatures: Int
    private let run: any PlanSigning
    private let lock = NSLock()
    private var given = 0
    private var isEnded = false

    /// An approval of `plan`, signing through `run` (the provider's run the user just approved, or whose first signer
    /// asks for that approval).
    public init(plan: PlanView, run: any PlanSigning) {
        planId = plan.planId
        signatures = plan.steps.count
        self.run = run
        // A plan with nothing to sign is approved for nothing: its run ends at once.
        if signatures == 0 { end() }
    }

    /// The signer for the plan's next step; `reason` names that step in a prompt, if one is asked. It signs that step's
    /// one signature and refuses a second; on the plan's last step the approval ends right after that signature.
    public func signer(reason: String) async throws -> any StellarHashSigner {
        let last: Bool = try lock.withLock {
            guard given < signatures else { throw Refusal.beyondPlan(planId: planId, steps: signatures) }
            guard !isEnded else { throw Refusal.ended }
            given += 1
            return given == signatures
        }
        let signer: any StellarHashSigner
        do {
            signer = try await run.signer(reason: reason)
        } catch {
            end()
            throw error
        }
        // The approval ended while the user was being asked (the action was cancelled): nothing is signed.
        if hasEnded { throw Refusal.ended }
        return StepSigner(inner: signer, approval: self, last: last)
    }

    /// Ends the approval: the provider's run drops what it holds, and no signer is given after this. Calling it again
    /// does nothing.
    public func end() {
        let first: Bool = lock.withLock {
            defer { isEnded = true }
            return !isEnded
        }
        if first { run.end() }
    }

    /// Whether the approval has ended: its last step's signature made or failed, a step's signer not had, or `end()`.
    public var hasEnded: Bool { lock.withLock { isEnded } }

    /// The signatures it still covers: 0 once it ended.
    public var remaining: Int { lock.withLock { isEnded ? 0 : signatures - given } }

    /// One step's signer: it signs once, never after its approval ended (the action was cancelled, or the app left), and
    /// on the plan's last step it ends the approval once its signature is made or has failed. The key's signer is taken
    /// out for that one signature, so nothing of the key stays here while the runner keeps this through the submit and
    /// the wait.
    private final class StepSigner: StellarHashSigner, @unchecked Sendable {
        let address: String
        let approval: PlanApproval
        let last: Bool
        private let lock = NSLock()
        private var inner: (any StellarHashSigner)?

        init(inner: any StellarHashSigner, approval: PlanApproval, last: Bool) {
            self.inner = inner
            address = inner.address
            self.approval = approval
            self.last = last
        }

        func signHash(_ hash: [UInt8]) async throws -> [UInt8] {
            let taken = lock.withLock { () -> (any StellarHashSigner)? in
                defer { inner = nil }
                return inner
            }
            guard let signer = taken else { throw Refusal.beyondPlan(planId: approval.planId, steps: approval.signatures) }
            defer { if last { approval.end() } }
            guard !approval.hasEnded else { throw Refusal.ended }
            return try await signer.signHash(hash)
        }
    }

    /// Runs `body` with this approval and ends it when `body` returns or throws, so the approval lives exactly as long
    /// as the plan's run.
    public func scoped<T>(_ body: (PlanApproval) async throws -> T) async rethrows -> T {
        defer { end() }
        return try await body(self)
    }
}
