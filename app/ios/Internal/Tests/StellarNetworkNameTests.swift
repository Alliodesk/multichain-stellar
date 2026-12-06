// Stellar's name, where the app names the network (Profile's Network row, a review's network line), stays whole at every text size (docs/DESIGN-stellar-parity.md §8.14, §11):
// Stellar's Testnet badge goes below the name where it doesn't fit beside it.
@testable import DyorHQ
import DyorKit
import StellarKit
import SwiftUI
import UIKit
import XCTest

@MainActor
final class StellarNetworkNameTests: XCTestCase {
    private func size(_ view: some View, width: CGFloat = .greatestFiniteMagnitude) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    /// At the accessibility sizes the network's row read "Stel / lar": the badge kept its width beside the name and
    /// the name broke. Where name and badge don't fit on one line, the badge goes below and the name stays whole.
    func testTheNameStaysWholeAndTheBadgeGoesBelowWhereBothDontFit() {
        for type in [DynamicTypeSize.large, .accessibility1, .accessibility3, .accessibility5] {
            let name = size(Text(verbatim: StellarChain.name).font(.body.weight(.semibold)).dynamicTypeSize(type))
            let badge = size(TestnetBadge().dynamicTypeSize(type))
            let line = StellarNameLine().dynamicTypeSize(type)
            let oneLine = size(line)
            XCTAssertEqual(oneLine.width, name.width + 6 + badge.width, accuracy: 1, "room for both: one line at \(type)")
            XCTAssertEqual(oneLine.height, max(name.height, badge.height), accuracy: 1, "\(type)")
            // Room for the name and a little more, not for the badge beside it.
            let stacked = size(line, width: name.width + 10)
            XCTAssertLessThanOrEqual(stacked.width, name.width + 10.5, "\(type)")
            XCTAssertEqual(stacked.height, name.height + 4 + badge.height, accuracy: 1, "the name whole, the badge below, at \(type)")
        }
    }

    /// A review names the network of the session it was opened from, not the app's: a sheet that outlived a switch of
    /// network still says its own. With no session, the app's network.
    func testTheNetworkLineNamesItsSessionsNetwork() {
        XCTAssertFalse(StellarNetworkLine.isTestnet(session: .mainnet, app: true), "a Mainnet session's review says Mainnet")
        XCTAssertTrue(StellarNetworkLine.isTestnet(session: .testnet, app: false), "a Testnet session's review says Testnet")
        XCTAssertTrue(StellarNetworkLine.isTestnet(session: nil, app: true))
        XCTAssertFalse(StellarNetworkLine.isTestnet(session: nil, app: false))
    }
}
