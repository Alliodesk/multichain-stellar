@testable import StellarCore
import XCTest

/// What Mainnet is offered with: pins that name the Soroswap aggregator (a contract) and DyorHQ's partner account.
final class PinnedContractsTests: XCTestCase {
    private let contract = StrKey.contractID([UInt8](repeating: 9, count: 32))
    private let account = StrKey.accountID([UInt8](repeating: 7, count: 32))

    private func pins(aggregator: String?, partner: String?) -> PinnedContracts {
        let base = PinnedContracts.testnet
        return PinnedContracts(network: .mainnet, sponsor: base.sponsor, launchTokenWasmHash: base.launchTokenWasmHash, roles: base.roles,
                               setupAsset: base.setupAsset, feePolicy: base.feePolicy, aggregator: aggregator, partner: partner)
    }

    func testOnlyPinsNamingTheAggregatorAndThePartnerCarryTheSwapPartner() {
        XCTAssertTrue(pins(aggregator: contract, partner: account).namesSwapPartner)
        let missing: [(String?, String?, String)] = [
            (nil, nil, "neither"),
            (nil, account, "no aggregator"),
            (contract, nil, "no partner"),
            ("", "", "both empty"),
            (account, account, "the aggregator isn't a contract"),
            (contract, contract, "the partner isn't an account"),
            (String(contract.dropLast()) + (contract.hasSuffix("A") ? "B" : "A"), account, "the aggregator's checksum is wrong"),
        ]
        for (aggregator, partner, why) in missing {
            XCTAssertFalse(pins(aggregator: aggregator, partner: partner).namesSwapPartner, why)
        }
        XCTAssertNil(PinnedContracts.testnet.aggregator)
        XCTAssertNil(PinnedContracts.testnet.partner)
        XCTAssertFalse(PinnedContracts.testnet.namesSwapPartner, "Testnet's pins name neither")
    }
}
