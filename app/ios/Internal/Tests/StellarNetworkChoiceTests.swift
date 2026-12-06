// The network the app is on, Mainnet or Testnet (docs/DESIGN-stellar-native.md §2.6): the pick and what this build can
// run on, one account set up once for both networks, each network's saved figures, and this build's view of Mainnet
// before its pins exist.
@testable import DyorHQ
import DyorKit
import DyorLite
import StellarKit
import XCTest

@MainActor
final class StellarNetworkChoiceTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "StellarNetworkChoiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private static let address = "GCLJHV6QFZD33A3CI3K2VYK2H4MWXZCNPL45WIEVSQXOJXJVB6PRI2NT"

    // MARK: - The pick

    func testTheAppOpensOnMainnetWhenItCanAndNeverOnANetworkItCantRunOn() {
        let both: [StellarNetwork] = [.mainnet, .testnet]
        XCTAssertEqual(LiteNetworkChoice.resolve(stored: nil, available: both), .mainnet, "nothing picked: Mainnet first")
        XCTAssertEqual(LiteNetworkChoice.resolve(stored: "testnet", available: both), .testnet)
        XCTAssertEqual(LiteNetworkChoice.resolve(stored: "mainnet", available: both), .mainnet)
        XCTAssertEqual(LiteNetworkChoice.resolve(stored: "futurenet", available: both), .mainnet, "a pick no build knows")
        XCTAssertEqual(LiteNetworkChoice.resolve(stored: "mainnet", available: [.testnet]), .testnet, "Mainnet not in this build")
        XCTAssertEqual(LiteNetworkChoice.resolve(stored: nil, available: [.testnet]), .testnet)
        XCTAssertEqual(LiteNetworkChoice.resolve(stored: nil, available: []), .testnet)
    }

    func testASwitchIsKeptAndOnlyToANetworkTheBuildCanRunOn() {
        let defaults = defaults()
        var available: [StellarNetwork] = [.testnet]
        let choice = LiteNetworkChoice(defaults: defaults, available: { available })
        XCTAssertEqual(choice.selected, .testnet)
        XCTAssertFalse(choice.canSelect(.mainnet))
        XCTAssertFalse(choice.select(.mainnet), "no Mainnet pins or API in this build")
        XCTAssertEqual(choice.selected, .testnet)
        XCTAssertNil(defaults.string(forKey: LiteNetworkChoice.key), "a refused switch keeps nothing")

        available = [.mainnet, .testnet]
        XCTAssertTrue(choice.select(.mainnet))
        XCTAssertEqual(choice.selected, .mainnet)
        XCTAssertEqual(defaults.string(forKey: LiteNetworkChoice.key), "mainnet")
        // The next launch opens where the last one was.
        XCTAssertEqual(LiteNetworkChoice(defaults: defaults, available: { available }).selected, .mainnet)
        XCTAssertTrue(choice.select(.testnet))
        XCTAssertEqual(LiteNetworkChoice(defaults: defaults, available: { available }).selected, .testnet)
    }

    func testTheFirstSwitchToTestnetSaysFirstThatTestAssetsHaveNoValueOnce() {
        let choice = LiteNetworkChoice(defaults: defaults(), available: { [.mainnet, .testnet] })
        XCTAssertFalse(choice.needsTestnetNote(for: .mainnet))
        XCTAssertTrue(choice.needsTestnetNote(for: .testnet))
        choice.noteTestnetSeen()
        XCTAssertFalse(choice.needsTestnetNote(for: .testnet), "once per iPhone")
    }

    // MARK: - This build

    func testThisBuildRunsOnTestnetOnlyUntilMainnetsPinsAndAPIAreIn() throws {
        #if STELLAR_MAINNET_PINS
        throw XCTSkip("this build has Mainnet's pins")
        #else
        XCTAssertNil(LiteGate.pins(for: .mainnet), "no Mainnet pins are generated yet")
        XCTAssertFalse(LiteGate.isAvailable(.mainnet))
        XCTAssertNil(LiteGate.environment(for: .mainnet))
        XCTAssertEqual(LiteGate.available, [.testnet])
        XCTAssertEqual(LiteGate.network, .testnet)
        XCTAssertEqual(LiteGate.pinned, LiteGate.testnetPins)
        XCTAssertTrue(LiteGate.isTestnet)
        XCTAssertEqual(LiteGate.pins(for: .testnet), LiteGate.testnetPins)
        XCTAssertNil(LiteGate.apiURL(for: .mainnet), "LITE_API_URL_MAINNET is empty until the mainnet service is deployed")
        XCTAssertEqual(LiteGate.apiURL(for: .testnet), LiteGate.apiURL)
        #endif
    }

    func testTheNetworkSwitchListsMainnetThenTestnet() {
        XCTAssertEqual(LiteGate.networks, [.mainnet, .testnet])
    }

    // MARK: - One account, two modes

    func testAnAccountSetUpOnceIsSetUpOnBothNetworksSoASwitchShowsNoSetup() {
        XCTAssertEqual(LiteSession.activatedKey(Self.address), "lite.activated.\(Self.address)", "the key earlier builds wrote")

        let defaults = defaults()
        let account = Session.Account(address: StellarOnlyStore.internalID(for: Self.address), method: .imported, label: nil,
                                      stellar: Self.address)
        XCTAssertFalse(StellarSessions.isSetUp(account, defaults: defaults), "not set up yet: onboarding shows")
        defaults.set(true, forKey: LiteSession.activatedKey(Self.address))
        XCTAssertTrue(StellarSessions.isSetUp(account, defaults: defaults), "set up once, whichever network it was on")
    }

    /// A testnet reset found the account gone from Testnet's ledger (`LiteSession.setUpGoneKey`): onboarding's setup on
    /// Testnet, and Mainnet keeps the account set up. Testnet's next setup ends the note; sign-out removes it.
    func testAnAccountGoneFromTestnetsLedgerStaysSetUpOnMainnet() {
        let defaults = defaults()
        let account = Session.Account(address: StellarOnlyStore.internalID(for: Self.address), method: .imported, label: nil,
                                      stellar: Self.address)
        defaults.set(true, forKey: LiteSession.activatedKey(Self.address))
        defaults.set(true, forKey: LiteSession.setUpGoneKey(Self.address, network: .testnet))
        XCTAssertFalse(StellarSessions.isSetUp(account, network: .testnet, defaults: defaults), "Testnet runs its setup again")
        XCTAssertTrue(StellarSessions.isSetUp(account, network: .mainnet, defaults: defaults), "Mainnet still has it")
        XCTAssertEqual(LiteSession.setUpGoneKey(Self.address, network: .testnet), "lite.setUpGone.testnet.\(Self.address)")
        XCTAssertTrue(LiteSession.setUpGoneKey(Self.address, network: .mainnet).hasPrefix("lite."), "every Lite default starts with lite.")
    }

    func testOnlyTestnetSendsAnAccountTheLedgerLostBackToItsSetup() {
        XCTAssertTrue(LiteSession.forgetsSetUpWhenGone(on: .testnet), "a testnet reset removes every account")
        XCTAssertFalse(LiteSession.forgetsSetUpWhenGone(on: .mainnet), "not funded yet: Home's Add funds, not the setup")
    }

    func testAWatchedAddressHasNothingToSetUp() {
        let defaults = defaults()
        let account = StellarOnlyStore.watch(Self.address, defaults: defaults)
        XCTAssertTrue(StellarSessions.isSetUp(account, defaults: defaults))
    }

    // MARK: - Per network

    func testEachNetworkSavesItsOwnFigures() {
        XCTAssertTrue(StellarSaved.shared === StellarSaved.shared(for: LiteGate.network), "the network the app is on")
        XCTAssertTrue(StellarSaved.shared(for: .testnet) === StellarSaved.shared(for: .testnet), "made once")
        XCTAssertFalse(StellarSaved.shared(for: .mainnet) === StellarSaved.shared(for: .testnet), "never the other network's")
    }

    // MARK: - Each network's session

    /// A stand-in for Mainnet's environment in a build without Mainnet's pins: Testnet's pins under Mainnet's name, and
    /// an API nothing answers on.
    static func mainnetStandIn() throws -> LiteEnvironment {
        let t = PinnedContracts.testnet
        let pins = PinnedContracts(network: .mainnet, sponsor: t.sponsor, launchTokenWasmHash: t.launchTokenWasmHash, roles: t.roles,
                                   setupAsset: t.setupAsset, feePolicy: t.feePolicy, rpcURL: t.rpcURL,
                                   runtimeWasmHashes: t.runtimeWasmHashes, durations: t.durations,
                                   maxLaunchFeeStroops: t.maxLaunchFeeStroops)
        return LiteEnvironment(apiURL: try XCTUnwrap(URL(string: "http://127.0.0.1:9/lite")), pinned: pins, buildNumber: 1)
    }

    /// The session made for a network is that network's, whatever network the app is on: it signs with that network's
    /// pins and API, in this build or one with Mainnet's pins. In a build that can't run on Mainnet, no Mainnet session
    /// is made at all.
    func testASessionIsMadeWithTheNetworkItIsAskedFor() throws {
        let app = Session(config: .current, backend: SocialSession(config: .current))
        let sessions = StellarSessions()
        defer { sessions.drop() }
        let account = Session.Account(address: StellarOnlyStore.internalID(for: Self.address), method: .watchOnly, label: nil,
                                      stellar: Self.address)
        let settings = AppSettings(defaults: defaults())
        let mainnet = try Self.mainnetStandIn()
        let both: (StellarNetwork) -> LiteEnvironment? = { $0 == .mainnet ? mainnet : LiteGate.environment(for: $0) }

        let onMainnet = try XCTUnwrap(sessions.session(for: account, app: app, settings: settings, network: .mainnet, environment: both))
        XCTAssertEqual(onMainnet.env.pinned.network, .mainnet)
        XCTAssertEqual(onMainnet.env.apiURL, mainnet.apiURL)
        let onTestnet = try XCTUnwrap(sessions.session(for: account, app: app, settings: settings, network: .testnet, environment: both))
        XCTAssertEqual(onTestnet.env.pinned.network, .testnet)
        XCTAssertEqual(onTestnet.env.apiURL, LiteGate.apiURL(for: .testnet))
        XCTAssertFalse(onTestnet === onMainnet, "a switch of network makes the new network's session")

        #if !STELLAR_MAINNET_PINS
        XCTAssertNil(sessions.session(for: account, app: app, settings: settings, network: .mainnet), "no Mainnet in this build")
        #endif
    }

    /// A network's session hands that network to its key provider, whatever network the app is on: a key kept on this
    /// iPhone signs for the session's network. With an owner check that finds no passcode, the Mainnet session's provider
    /// refuses an action before the key is read, and the Testnet session's signs on the Confirm, never asking.
    func testASessionsKeyKeptOnThisIPhoneSignsForTheSessionsNetwork() async throws {
        let app = Session(config: .current, backend: SocialSession(config: .current))
        let evm = Address(literal: "0x00000000000000000000000000000000000000ee")
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: "lite.stellar.\(evm)") }
        DyorHQLiteKeys.store(Self.address, for: evm)
        let account = Session.Account(address: evm, method: .imported, label: nil, stellar: Self.address)
        let settings = AppSettings(defaults: defaults())
        let mainnet = try Self.mainnetStandIn()
        let plan = try JSONDecoder().decode(PlanView.self, from: Data(#"{"planId": "p1", "kind": "swap", "expiresAt": "2026-10-15T09:56:00.000Z", "steps": []}"#.utf8))
        let noPasscode = StellarOwnerCheck(canAuthenticate: { false }, authenticate: { _ in false })

        let onMainnet = StellarSessions.make(for: account, app: app, settings: settings, env: mainnet, ownerCheck: noPasscode)
        XCTAssertEqual(onMainnet.env.pinned.network, .mainnet)
        XCTAssertTrue(onMainnet.canSign, "the key kept on this iPhone")
        do {
            _ = try await onMainnet.approve(plan, reason: "Confirm Swap")
            XCTFail("on Mainnet, nothing signs without a device passcode")
        } catch {
            XCTAssertEqual(error as? LiteSession.Failure, .ownerCheckUnavailable)
        }

        let onTestnet = StellarSessions.make(for: account, app: app, settings: settings, env: try XCTUnwrap(LiteGate.environment(for: .testnet)),
                                             ownerCheck: noPasscode)
        XCTAssertEqual(onTestnet.env.pinned.network, .testnet)
        let approval = try await onTestnet.approve(plan, reason: "Confirm Swap")
        approval.end()
    }
}
