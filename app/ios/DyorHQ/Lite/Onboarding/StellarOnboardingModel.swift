// Onboarding's state (docs/DESIGN-stellar-native.md §2.5): which screen is on, what drives the account's real setup,
// and how each row of the setup checklist reads the session. No timer stands in for a request: every row completes
// from what the session read or sent. Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import Foundation
import Observation
import StellarKit

/// The account's Stellar session as onboarding drives it: `LiteSession`, or a test's stand-in.
@MainActor
protocol StellarSetupDriving: AnyObject {
    var state: LiteSession.State { get }
    /// The setup as the phone priced it: DyorHQ's to pay, read from the plan's own transactions once built.
    var setupFee: PlanFees? { get }
    /// The account as the server last read it: nil until read.
    var accountExists: Bool? { get }
    /// Whether USDC is enabled on the account, as last read.
    var usdcEnabled: Bool { get }
    /// The account's XLM, in stroops, as last read; nil until read.
    var xlmBalance: Int64? { get }
    /// Whether the account may still claim testnet's test XLM (Friendbot's grant, once per address).
    var canClaimTestXLM: Bool { get }
    /// That grant, in XLM, as the server's config says it ("10000"); nil off testnet or until read.
    var testXLMAmount: String? { get }
    /// The account's Stellar address (G…), once known.
    var address: String? { get }
    func run() async
    func setUp(invite code: String?) async
    func retry() async
    func claimTestXLM() async throws
    /// Reads the account again (the server's view of the ledger).
    func readAccount() async
}

extension LiteSession: StellarSetupDriving {
    var accountExists: Bool? { store?.account?.exists }
    var usdcEnabled: Bool { store?.account.map(Self.usdcIsEnabled) ?? false }
    var xlmBalance: Int64? { store?.account?.balances.first { $0.asset == "XLM" }.flatMap { Int64($0.balance) } }
    var canClaimTestXLM: Bool { store?.canClaimFriendbot ?? false }
    var testXLMAmount: String? { store?.config?.faucet?.amount }

    func claimTestXLM() async throws {
        guard let store else { throw LiteSession.Failure.keyNotOnDevice }
        try await store.faucet()
    }

    func readAccount() async { await store?.refreshAccount() }

    private nonisolated static func usdcIsEnabled(_ account: AccountView) -> Bool {
        account.exists && (account.balances.first { $0.asset == "USDC" }?.enabled ?? false)
    }
}

/// Where onboarding is, and the account it is for once it is past signing in.
@MainActor
@Observable
final class StellarOnboardingModel {
    enum Phase: Equatable {
        /// The first screen: the doors (Apple, Google, a passkey) and More options.
        case landing
        /// The account's setup, row by row.
        case settingUp
        /// Testnet's first task: claim the test XLM.
        case firstTask
        /// The account is ready: Enter DyorHQ.
        case ready
    }

    /// The screen on after signing in. Before that, onboarding is on its landing screen whatever this says.
    private(set) var phase: Phase = .landing
    /// The account whose onboarding stays on screen once its setup has finished (first task, ready), until Enter.
    private(set) var holding: Address?
    /// How the account just signed in, for the "Signed in with …" card when Setting up comes on.
    var connected: Session.Method?

    /// Whether onboarding shows for `account`: while it isn't set up on this iPhone, and after its setup until the user
    /// enters the app.
    func shows(for account: Session.Account) -> Bool {
        holding == account.address || !StellarSessions.isSetUp(account)
    }

    /// The screen to show: the landing screen until someone is signed in, then this account's step.
    func screen(signedIn: Bool) -> Phase {
        guard signedIn else { return .landing }
        return phase == .landing ? .settingUp : phase
    }

    /// Setting up has come on for `owner`: onboarding stays on screen for it until the user enters the app.
    func began(for owner: Address) {
        holding = owner
        if phase == .landing { phase = .settingUp }
    }

    /// The setup finished: the first task when there is one, else Ready.
    func setUpFinished(canClaim: Bool) {
        guard phase == .settingUp else { return }
        phase = canClaim ? .firstTask : .ready
    }

    /// The first task is done or put off: Ready.
    func firstTaskDone() {
        if phase == .firstTask { phase = .ready }
    }

    /// Enter DyorHQ: onboarding goes, and the account's app comes on.
    func finish() {
        holding = nil
        phase = .landing
        connected = nil
    }

    /// Signed out: onboarding starts over.
    func reset() { finish() }

    // MARK: - The setup

    /// Runs the account's setup through to the end: the session's own run (its check, its sign-in, its read of the
    /// account), then its setup at once where it waits for one. The tap that signed in was the user's consent to it,
    /// and it costs them nothing (DyorHQ pays the account, its reserves and the fee). Nothing for a run under way or one
    /// that finished; a failed one is tried again from its failed step.
    static func drive(_ session: StellarSetupDriving) async {
        switch session.state {
        case .running, .ready: return
        case .failed, .unavailable: await session.retry()
        case .idle, .waiting: await session.run()
        }
        if case .waiting(.setUp) = session.state { await session.setUp(invite: nil) }
        // A setup that stopped part-way: the account is read again, so the checklist says what is on the ledger now
        // (an account created before a later step failed shows as created).
        if case .failed = session.state { await session.readAccount() }
    }

    // MARK: - The checklist

    enum RowState: Equatable {
        case pending, running, done, failed
    }

    /// The checklist's rows (§2.5), each from the session's own state: never from a timer.
    struct Rows: Equatable {
        /// "Creating your account": done once the account is on the ledger.
        var account: RowState
        /// "Adding USDC": done once USDC is enabled on it.
        var usdc: RowState
        /// "Fees are on us": done once the setup's transactions, as the phone decoded them, cost the user nothing.
        var fees: RowState

        var allDone: Bool { account == .done && usdc == .done && fees == .done }
    }

    static func rows(for session: StellarSetupDriving) -> Rows {
        let failed: Bool
        let working: Bool
        switch session.state {
        case .failed, .unavailable: failed = true; working = false
        case .running, .waiting: failed = false; working = true
        case .idle, .ready: failed = false; working = false
        }
        let ready = session.state == .ready
        let account: RowState = session.accountExists == true ? .done : failed ? .failed : working ? .running : .pending
        let usdc: RowState = session.usdcEnabled ? .done : failed ? (account == .done ? .failed : .pending)
            : (working ? .running : .pending)
        // DyorHQ pays the setup when its plan's transactions, as decoded, declare no fee of the user's; an account that
        // was set up already needed no setup, so nothing of it was the user's to pay either.
        let decoded = session.setupFee.map { $0.steps.contains(where: \.built) && $0.paidByDyorHQ } ?? false
        let fees: RowState = decoded || (ready && account == .done && usdc == .done) ? .done
            : failed ? .failed : working ? .running : .pending
        return Rows(account: account, usdc: usdc, fees: fees)
    }

    /// What went wrong, in the app's words; nil while nothing has.
    static func failure(of session: StellarSetupDriving) -> String? {
        switch session.state {
        case .failed(_, let failure), .unavailable(let failure): return LiteErrorText.describe(failure)
        default: return nil
        }
    }
}
#endif
