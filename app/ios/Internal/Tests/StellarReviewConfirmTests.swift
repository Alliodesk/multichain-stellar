// Every action reviews before it signs (docs/DESIGN-stellar-native.md §2.5): each screen that starts one opens the review
// sheet (`StellarConfirmationSheet`, or Claim All's own), which builds the plan and reads the account, and signs and
// sends nothing until its Confirm. Face ID, the passcode or the passkey is asked then, once per action.
@testable import DyorHQ
import DyorKit
import DyorLite
import StellarKit
import SwiftUI
import UIKit
import XCTest

@MainActor
final class StellarReviewConfirmTests: XCTestCase {
    // MARK: - Every entry point

    /// The Lite screens' sources, read from this checkout.
    private func lite(_ path: String) throws -> String {
        var folder = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { folder.deleteLastPathComponent() } // StellarReviewConfirmTests.swift → Tests → Internal → ios
        return try String(contentsOf: folder.appendingPathComponent("DyorHQ/Lite/\(path)"), encoding: .utf8)
    }

    /// Every Lite source, by its path below DyorHQ/Lite.
    private func liteSources() throws -> [(path: String, text: String)] {
        var folder = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { folder.deleteLastPathComponent() }
        let root = folder.appendingPathComponent("DyorHQ/Lite")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return try files.filter { $0.pathExtension == "swift" }.map { url in
            (String(url.path.dropFirst(root.path.count + 1)), try String(contentsOf: url, encoding: .utf8))
        }
    }

    /// Each action's screen opens the review sheet: Send, Transfer, Enable a token, Swap (the starter swap opens Swap
    /// itself), Earn's deposit and withdrawal, Disperse, a launch's creation, every launch action (buy, sell, refund,
    /// graduate, a delay, refunds opened, claims, the fee recipient's change, its veto and its apply), a single claim on
    /// My Launchpad, and Claim All with its own review.
    func testEveryActionOpensTheReviewSheet() throws {
        let screens: [(path: String, sheets: Int, actions: String)] = [
            ("Wallet/StellarSendSheet.swift", 1, "Send"),
            ("Wallet/StellarTransferSheet.swift", 1, "Transfer"),
            ("Wallet/StellarReceiveSheet.swift", 1, "Enable a token"),
            ("Trade/StellarSwapView.swift", 1, "Swap, the starter swap too"),
            ("Trade/StellarEarnView.swift", 1, "Earn deposit and withdrawal"),
            ("Disperse/StellarDisperseView.swift", 1, "Disperse"),
            ("Launch/StellarCreateLaunchView.swift", 1, "Launch create"),
            ("Launch/StellarLaunchDetailView.swift", 11, "a launch's buy, sell, refund, graduate, delay, refunds, claims and recipient changes"),
            ("Launch/StellarLaunchpadProfileView.swift", 1, "a single claim"),
        ]
        for screen in screens {
            let text = try lite(screen.path)
            XCTAssertEqual(text.components(separatedBy: "StellarConfirmationSheet(").count - 1, screen.sheets, screen.actions)
        }
        XCTAssertTrue(try lite("Launch/StellarLaunchpadProfileView.swift").contains("private struct StellarClaimAllSheet: View {"), "Claim All's own review")
    }

    /// Nothing but the review runs a plan: only the review sheet's run and Claim All's (each claim's own) start one, and
    /// only the sheet's run hands it to the store. A screen that ran a plan itself would sign without a review.
    func testOnlyTheReviewRunsAPlan() throws {
        for (path, text) in try liteSources() {
            let runs = text.components(separatedBy: "StellarReviewRun()").count - 1
            switch path {
            case "Wallet/StellarConfirmationSheet.swift", "Launch/StellarLaunchpadProfileView.swift": XCTAssertEqual(runs, 1, path)
            default: XCTAssertEqual(runs, 0, path)
            }
            let storeRuns = ["store.run(", "store?.run(", "PlanRunner(", ".execute("].map { text.components(separatedBy: $0).count - 1 }.reduce(0, +)
            XCTAssertEqual(storeRuns, path == "Wallet/StellarConfirmationSheet.swift" ? 1 : 0, path)
        }
        // The sheet runs the plan from Confirm alone: its tasks build the plan and read the account.
        let sheet = try lite("Wallet/StellarConfirmationSheet.swift")
        XCTAssertEqual(sheet.components(separatedBy: "await confirm()").count - 1, 1, "Confirm's button")
        XCTAssertTrue(sheet.contains("do { action = try await build() } catch { buildError = LiteErrorText.describe(error) }"))
        XCTAssertTrue(sheet.contains(".task { await readAccount() }"))
    }

    // MARK: - The sheet waits for Confirm

    /// The review sheet, hosted against a Lite server: it builds the plan and reads the account, and then waits. Nothing
    /// asks the server to build the step, nothing is signed and nothing is submitted while Confirm hasn't been tapped. A
    /// sheet that ran on its own would ask for the step's build, and sign it, here.
    func testTheReviewSignsAndSendsNothingBeforeConfirm() async throws {
        let server = ReviewServer()
        let seed = (0..<32).map { _ in UInt8.random(in: 0...255) }
        let address = try StellarSigner(seed: seed).address
        server.account = address
        let signs = Counter()
        UserDefaults.standard.set(true, forKey: LiteSession.activatedKey(address))
        addTeardownBlock {
            server.stop()
            StellarKeychain.erase(account: address)
            UserDefaults.standard.removeObject(forKey: LiteSession.activatedKey(address))
        }
        let keys = GatedSeedKeyProvider(address: address, methodLabel: "Email & Password", network: "testnet", seed: {
            signs.add()
            return seed
        }, ownerCheck: StellarOwnerCheck(canAuthenticate: { true }, authenticate: { _ in true }))
        let session = LiteSession(env: server.environment, stellarAddress: address, monad: nil, keys: keys)
        addTeardownBlock { withExtendedLifetime(session) {} }
        await session.resumeAtLaunch()
        let store = try XCTUnwrap(session.store)
        let signedBefore = signs.value
        let seenBefore = server.requests.count

        let to = StrKey.accountID([UInt8](repeating: 9, count: 32))
        let blank = AppConfig.current
        let config = AppConfig(privyAppID: "", privyClientID: "", rpcURLs: blank.rpcURLs, enableSocialLogins: false, enablePasskeys: false,
                               perplBuilderID: blank.perplBuilderID, launchpad: blank.launchpad, moments: blank.moments,
                               supabaseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:9")), supabaseKey: "", walletExportURL: nil,
                               auroraFeeRecipient: nil)
        let app = Session(config: config, backend: SocialSession(config: config))
        let sheet = StellarConfirmationSheet(title: "Review Send", confirmTitle: "Send", build: {
            try await store.sendPlan(asset: "XLM", to: to, amount: 10_000_000, memo: nil)
        }, onDone: {}) { EmptyView() }
            .environment(\.stellarSession, session)
            .environment(app)
            .environment(Router())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "no window scene")
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: sheet)
        window.windowLevel = .normal + 1
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // The review: its plan built and the account read.
        let deadline = Date().addingTimeInterval(20)
        func asked(_ method: String, _ path: String) -> Bool { server.requests.dropFirst(seenBefore).contains { $0.method == method && $0.path == path } }
        while Date() < deadline, !(asked("POST", "/v1/send") && asked("GET", "/v1/account")) {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(asked("POST", "/v1/send"), "the review built its plan")
        XCTAssertTrue(asked("GET", "/v1/account"), "and read the account")
        // Then it waits for Confirm, however long.
        try await Task.sleep(for: .seconds(3))
        let after = server.requests.dropFirst(seenBefore).map { "\($0.method) \($0.path)" }
        XCTAssertFalse(after.contains { $0.contains("/steps/") || $0.contains("/tx/submit") }, "nothing built for signing or sent: \(after)")
        XCTAssertEqual(signs.value, signedBefore, "the key was never asked for")
    }
}

/// Counts calls, from any thread.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

/// A Lite server for the review's test, on a host of its own under `.stellar-earn.test` (`EarnStub` answers those): the
/// config, the fees, a seed account's sign-in, the account (`account`'s, from StellarKit's fixture), and a send's plan of
/// one step not built yet. It keeps every request; anything else is a 404.
private final class ReviewServer: @unchecked Sendable {
    let host = "lite-\(UUID().uuidString.lowercased()).stellar-earn.test"
    private let lock = NSLock()
    private var seen: [EarnServer.Request] = []
    private var address = ""

    init() {
        URLProtocol.registerClass(EarnStub.self)
        EarnStub.serve(host: host) { [self] in answer($0) }
    }

    var environment: LiteEnvironment { LiteEnvironment(apiURL: URL(string: "https://\(host)/lite")!, pinned: .testnet, buildNumber: 1000) }
    var requests: [EarnServer.Request] { lock.withLock { seen } }
    var account: String {
        get { lock.withLock { address } }
        set { lock.withLock { address = newValue } }
    }

    func stop() { EarnStub.serve(host: host, nil) }

    private func answer(_ request: EarnServer.Request) -> (status: Int, body: Data) {
        let address = lock.withLock {
            seen.append(request)
            return self.address
        }
        switch (request.method, request.path) {
        case ("GET", "/v1/config"): return (200, Data(Self.config.utf8))
        case ("GET", "/v1/fees"): return (200, Self.fixture("fees"))
        case ("POST", "/v1/auth/challenge"):
            let nonce = "review-nonce-0123456789"
            let message = ["DyorHQ Lite sign-in", "Network: testnet", "Address: \(address)", "Nonce: \(nonce)", "Issued: \(Self.time(0))"].joined(separator: "\n")
            return (200, try! JSONSerialization.data(withJSONObject: ["nonce": nonce, "message": message, "expiresAt": Self.time(300)]))
        case ("POST", "/v1/auth/verify"):
            let body: [String: Any] = ["token": "jwt-review", "expiresAt": Self.time(3600), "refreshToken": "lrt_review", "refreshExpiresAt": Self.time(30 * 86_400),
                                       "tester": ["address": "G", "label": NSNull()]]
            return (200, try! JSONSerialization.data(withJSONObject: body))
        case ("GET", "/v1/account"):
            guard var json = (try? JSONSerialization.jsonObject(with: Self.fixture("account"))) as? [String: Any] else { return (500, Data()) }
            json["address"] = address
            return (200, (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
        case ("POST", "/v1/send"):
            let step: [String: Any] = ["id": "s1", "label": "Send XLM", "status": "pending", "stepKind": "payment", "maxFee": "100", "feePayer": "user",
                                       "reserveDelta": 0]
            let plan: [String: Any] = ["planId": "review-plan", "kind": "send", "expiresAt": Self.time(600), "steps": [step],
                                       "fees": ["userMax": "100", "sponsored": false, "newReserves": 0]]
            return (200, try! JSONSerialization.data(withJSONObject: plan))
        default:
            return (404, try! JSONSerialization.data(withJSONObject: ["error": ["code": "not_found", "message": "No such route."]]))
        }
    }

    /// StellarKit's API fixture `name`.
    private static func fixture(_ name: String) -> Data {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() } // the file → Tests → Internal → ios → app → the checkout
        return (try? Data(contentsOf: root.appending(path: "ios/Packages/StellarKit/Tests/LiteClientTests/Fixtures/\(name).json"))) ?? Data()
    }

    private static let config = """
        {"network":"testnet","passphrase":"Test SDF Network ; September 2015","rpcUrl":"http://127.0.0.1:9/rpc",
         "horizonUrl":"http://127.0.0.1:9/horizon","activation":"friendbot","sponsor":"\(PinnedContracts.testnet.sponsor)",
         "assets":[{"id":"XLM","code":"XLM","name":"Stellar Lumens","decimals":7,"contract":"CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC","classic":"native","note":null}],
         "contracts":{"launchpad":null,"soroswapRouter":"C","blendPools":[]},"allowlist":{},
         "bridge":{"routes":[],"monad":null},"flags":{"enabled":true},"minBuild":1,"inviteRequired":false,"faucet":{"amount":"10000"}}
        """

    /// `seconds` from now, as the API writes times.
    private static func time(_ seconds: TimeInterval) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(seconds)) }
}
