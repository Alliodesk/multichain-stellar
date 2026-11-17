// How the app's Stellar key providers ask for the device owner (docs/DESIGN-stellar-parity.md §1.1 decision 6, §5.8, §7.2,
// §8.7; docs/DESIGN-stellar-native.md §2.4): never to sign the sign-in, once per confirmed action whatever App Lock says
// (nothing on a phone with no passcode, whose actions sign on their Confirm), always to show the secret key, and a
// passkey account its passkey instead.
@testable import DyorHQ
import DyorKit
import DyorLite
import StellarKit
import XCTest

@MainActor
final class StellarKeysTests: XCTestCase {
    /// What the providers asked for, counted.
    @MainActor
    final class Asked {
        /// The owner's prompts (Face ID or the passcode).
        var prompts = 0
        /// Whether a passcode is set, asked.
        var passcodeChecks = 0
        /// Passkey ceremonies.
        var ceremonies = 0
    }

    private let seed = [UInt8](repeating: 3, count: 32)
    private var address: String { try! StellarSigner(seed: seed).address }

    private func seedKeys(passcode: Bool = true, allow: Bool = true, asked: Asked) -> GatedSeedKeyProvider {
        GatedSeedKeyProvider(
            address: address, methodLabel: "Email & Password", network: "testnet",
            seed: { [seed] in seed },
            ownerCheck: StellarOwnerCheck(canAuthenticate: { asked.passcodeChecks += 1; return passcode },
                                          authenticate: { _ in asked.prompts += 1; return allow }))
    }

    // MARK: Privy accounts' kept wallet

    private func privyDefaults() -> UserDefaults {
        let name = "StellarKeysTests.privy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testAPrivyAccountsWalletIsKeptInOneKeyAndReadFromTheEarlierBuildsForm() throws {
        let evm = Address(literal: "0x00000000000000000000000000000000000000aa")
        let defaults = privyDefaults()
        let wallet = PrivyStellarWallet(walletId: "wl1", address: address)
        XCTAssertNil(DyorHQLiteKeys.keptPrivyWallet(for: evm, defaults: defaults))
        XCTAssertTrue(DyorHQLiteKeys.keep(wallet, for: evm, epoch: PrivyLookupEpochs.shared.epoch(evm), defaults: defaults))
        XCTAssertEqual(defaults.dictionary(forKey: DyorHQLiteKeys.privyKey(evm)) as? [String: String], ["walletId": "wl1", "address": address])
        XCTAssertEqual(DyorHQLiteKeys.keptPrivyWallet(for: evm, defaults: defaults), wallet)
        XCTAssertEqual(DyorHQLiteKeys.stellarAddress(for: evm, defaults: defaults), address)

        // Internal builds before 2026-10-17: the id alone, beside the account's Stellar address.
        let earlier = privyDefaults()
        earlier.set("wl1", forKey: DyorHQLiteKeys.privyKey(evm))
        XCTAssertNil(DyorHQLiteKeys.keptPrivyWallet(for: evm, defaults: earlier), "no address, no wallet")
        DyorHQLiteKeys.store(address, for: evm, defaults: earlier)
        XCTAssertEqual(DyorHQLiteKeys.keptPrivyWallet(for: evm, defaults: earlier), wallet)
    }

    func testAPrivyLookupKeepsNothingOverAnotherWalletOrAfterTheAccountWasForgotten() throws {
        let evm = Address(literal: "0x00000000000000000000000000000000000000bb")
        let wallet = PrivyStellarWallet(walletId: "wl1", address: address)
        let other = PrivyStellarWallet(walletId: "wl2", address: try StellarSigner(seed: [UInt8](repeating: 9, count: 32)).address)

        // Another wallet already kept, or another Stellar address: never swapped.
        let kept = privyDefaults()
        XCTAssertTrue(DyorHQLiteKeys.keep(other, for: evm, epoch: PrivyLookupEpochs.shared.epoch(evm), defaults: kept))
        XCTAssertFalse(DyorHQLiteKeys.keep(wallet, for: evm, epoch: PrivyLookupEpochs.shared.epoch(evm), defaults: kept))
        XCTAssertEqual(DyorHQLiteKeys.keptPrivyWallet(for: evm, defaults: kept), other)
        let addressed = privyDefaults()
        DyorHQLiteKeys.store(other.address, for: evm, defaults: addressed)
        XCTAssertFalse(DyorHQLiteKeys.keep(wallet, for: evm, epoch: PrivyLookupEpochs.shared.epoch(evm), defaults: addressed))
        XCTAssertNil(DyorHQLiteKeys.keptPrivyWallet(for: evm, defaults: addressed))

        // A sign-out or erase while the lookup ran: what it found isn't written back.
        let forgotten = privyDefaults()
        let began = PrivyLookupEpochs.shared.epoch(evm)
        PrivyLookupEpochs.shared.forgot(evm)
        XCTAssertFalse(DyorHQLiteKeys.keep(wallet, for: evm, epoch: began, defaults: forgotten))
        XCTAssertNil(DyorHQLiteKeys.keptPrivyWallet(for: evm, defaults: forgotten))
        XCTAssertNil(DyorHQLiteKeys.stellarAddress(for: evm, defaults: forgotten))
    }

    /// The sign-in challenge as the API writes it (§5.8).
    private var challenge: String {
        "DyorHQ Lite sign-in\nNetwork: testnet\nAddress: \(address)\nNonce: abcdefghijklmnop1234\nIssued: 2026-10-15T09:41:00.000Z"
    }

    func testTheSignInIsSignedWithNoPrompt() async throws {
        let asked = Asked()
        let keys = seedKeys(asked: asked)
        XCTAssertTrue(keys.signsInSilently)
        let signature = try await keys.signInSignature(for: challenge)
        XCTAssertTrue(StellarSigner.verifyMessage(challenge, signature: signature, address: address), "a SEP-53 signature of the challenge")
        XCTAssertEqual(asked.prompts, 0, "the sign-in never asks for the owner")
    }

    func testAnActionAsksOnceWhateverAppLockSays() async throws {
        let on = Asked()
        let keys = seedKeys(asked: on)
        XCTAssertTrue(keys.approvalAuthenticates, "a phone with a passcode: every action asks")
        let run = try await keys.beginSigning(reason: "Confirm Swap")
        XCTAssertEqual(on.prompts, 1, "Face ID or the passcode once, at Confirm, App Lock on or off")
        for step in ["Enable USDC", "Swap", "Deposit"] {
            let signer = try await run.signer(reason: step)
            XCTAssertEqual(signer.address, address)
        }
        XCTAssertEqual(on.prompts, 1, "every step of the action signs with no prompt of its own")

        run.end()
        do {
            _ = try await run.signer(reason: "After")
            XCTFail("a run that ended gives no signer")
        } catch {
            XCTAssertEqual(error as? LiteSession.Failure, .cancelled)
        }

        // The next action asks again: once per confirmed action, nothing kept between them.
        _ = try await seedKeys(asked: on).beginSigning(reason: "Confirm Send")
        XCTAssertEqual(on.prompts, 2)
    }

    func testWithoutADevicePasscodeAnActionSignsOnItsConfirmAndSaysSo() async throws {
        let asked = Asked()
        let keys = seedKeys(passcode: false, asked: asked)
        XCTAssertFalse(keys.approvalAuthenticates, "the screens show the review and wait for Confirm")
        let run = try await keys.beginSigning(reason: "Confirm Swap")
        let signer = try await run.signer(reason: "Swap")
        XCTAssertEqual(signer.address, address)
        XCTAssertEqual(asked.prompts, 0, "nothing can check the owner: the Confirm is the approval")
    }

    func testACancelledPromptSignsNothing() async {
        let asked = Asked()
        do {
            _ = try await seedKeys(allow: false, asked: asked).beginSigning(reason: "Confirm Swap")
            XCTFail("a cancelled prompt starts no run")
        } catch {
            XCTAssertEqual(error as? LiteSession.Failure, .cancelled)
            XCTAssertTrue(StellarReviewRun.isCancellation(error), "the review leaves itself as it was: nothing was sent")
        }
        XCTAssertEqual(asked.prompts, 1)
    }

    func testShowingTheSecretKeyAlwaysAsks() async throws {
        let asked = Asked()
        let secret = try await seedKeys(asked: asked).revealSecret(reason: "Show Stellar secret key")
        XCTAssertEqual(secret, try StellarSigner(seed: seed).secret)
        XCTAssertEqual(asked.prompts, 1)
        let refused = Asked()
        do {
            _ = try await seedKeys(allow: false, asked: refused).revealSecret(reason: "Show Stellar secret key")
            XCTFail("a cancelled prompt shows nothing")
        } catch {
            XCTAssertEqual(error as? LiteSession.Failure, .cancelled)
        }
    }

    func testAnotherAccountsSeedSignsNothing() async throws {
        let asked = Asked()
        let keys = GatedSeedKeyProvider(address: address, methodLabel: "Imported wallet", network: "testnet",
                                        seed: { [UInt8](repeating: 4, count: 32) }, ownerCheck: StellarOwnerCheck(canAuthenticate: { true }, authenticate: { _ in true }))
        do {
            _ = try await keys.signInSignature(for: challenge)
            XCTFail("another account's seed")
        } catch {
            XCTAssertEqual(error as? KeyError, .badSeed)
        }
        let missing = GatedSeedKeyProvider(address: address, methodLabel: "Imported wallet", network: "testnet",
                                           seed: { nil }, ownerCheck: StellarOwnerCheck(canAuthenticate: { true }, authenticate: { _ in true }))
        let run = try await missing.beginSigning(reason: "Confirm Swap")
        do {
            _ = try await run.signer(reason: "Swap")
            XCTFail("no seed on this iPhone")
        } catch {
            XCTAssertEqual(error as? LiteSession.Failure, .keyNotOnDevice)
        }
        XCTAssertEqual(asked.prompts, 0)
    }

    func testThePasskeyProviderAsksItsPasskeyOncePerAction() async throws {
        let words = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
        let stellar = try StellarDerivation.sep5(mnemonic: words).address
        let asked = Asked()
        let keys = try XCTUnwrap(DyorHQLiteKeys.make(method: .meraPasskey, stellar: stellar,
                                                     phrase: { _ in
                                                         await MainActor.run { asked.ceremonies += 1 }
                                                         return words
                                                     }))
        XCTAssertFalse(keys.signsInSilently)
        XCTAssertFalse(keys is GatedSeedKeyProvider)

        let run = try await keys.beginSigning(reason: "Confirm Swap")
        XCTAssertEqual(asked.ceremonies, 0, "starting the action asks nothing")
        for step in ["Enable USDC", "Swap"] {
            let signer = try await run.signer(reason: step)
            XCTAssertEqual(signer.address, stellar)
        }
        XCTAssertEqual(asked.ceremonies, 1, "the passkey once for the action: the run holds its key until it ends")
        XCTAssertEqual(asked.prompts, 0, "a passkey account's prompt is its passkey")
        XCTAssertTrue(keys.approvalAuthenticates)

        // The sign-in can't be signed silently: it needs the passkey (`LiteSession.signIn()`).
        do {
            _ = try await keys.signInSignature(for: challenge)
            XCTFail("a passkey account's sign-in needs its passkey")
        } catch {
            XCTAssertEqual(error as? LiteSession.Failure, LiteSession.Failure.needsPasskey)
        }
        XCTAssertEqual(asked.ceremonies, 1)
    }

    func testEachSignInMethodGetsItsProvider() {
        let none: @Sendable (String) async throws -> String = { _ in "" }
        for method in [Session.Method.emailPassword, .imported] {
            XCTAssertTrue(DyorHQLiteKeys.make(method: method, stellar: address, phrase: none) is GatedSeedKeyProvider, "\(method)")
        }
        XCTAssertTrue(DyorHQLiteKeys.make(method: .meraPasskey, stellar: address, phrase: none) is PhraseKeyProvider)
        for method in [Session.Method.apple, .google, .email, .passkey] {
            XCTAssertNil(DyorHQLiteKeys.make(method: method, stellar: address, phrase: none), "\(method): Privy's wallet")
        }
        let watched = DyorHQLiteKeys.make(method: .watchOnly, stellar: address, phrase: none)
        XCTAssertTrue(watched is WatchOnlyKeyProvider, "a watched address reads in the public view")
        XCTAssertEqual(watched?.canSign, false)
    }
}
