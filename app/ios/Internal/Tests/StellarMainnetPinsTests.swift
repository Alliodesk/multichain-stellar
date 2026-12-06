// Mainnet is available only with pins that name the Soroswap aggregator and DyorHQ's partner account (LiteGate.mainnetPins).
@testable import DyorHQ
import StellarKit
import XCTest

@MainActor
final class StellarMainnetPinsTests: XCTestCase {
    private let contract = StrKey.contractID([UInt8](repeating: 9, count: 32))
    private let account = StrKey.accountID([UInt8](repeating: 7, count: 32))

    private func pins(_ network: StellarNetwork = .mainnet, aggregator: String?, partner: String?) -> PinnedContracts {
        let base = PinnedContracts.testnet
        return PinnedContracts(network: network, sponsor: base.sponsor, launchTokenWasmHash: base.launchTokenWasmHash, roles: base.roles,
                               setupAsset: base.setupAsset, feePolicy: base.feePolicy, aggregator: aggregator, partner: partner)
    }

    func testMainnetsPinsCountOnlyWhenTheyNameTheAggregatorAndThePartner() {
        let full = pins(aggregator: contract, partner: account)
        XCTAssertEqual(LiteGate.mainnetPins(full), full)
        XCTAssertNil(LiteGate.mainnetPins(nil), "no Mainnet pins in this build")
        XCTAssertNil(LiteGate.mainnetPins(pins(aggregator: nil, partner: nil)), "pins as generated today")
        XCTAssertNil(LiteGate.mainnetPins(pins(aggregator: nil, partner: account)), "no aggregator")
        XCTAssertNil(LiteGate.mainnetPins(pins(aggregator: contract, partner: nil)), "no partner")
        XCTAssertNil(LiteGate.mainnetPins(pins(aggregator: account, partner: contract)), "each in the other's place")
        XCTAssertNil(LiteGate.mainnetPins(pins(.testnet, aggregator: contract, partner: account)), "another network's pins")
        // This build: no Mainnet, and Testnet as before.
        XCTAssertFalse(LiteGate.isAvailable(.mainnet))
        XCTAssertEqual(LiteGate.pins(for: .testnet), LiteGate.testnetPins)
    }
}
