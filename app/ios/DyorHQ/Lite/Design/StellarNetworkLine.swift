// "◉ Stellar [Testnet]": the network a review or a page is about (docs/DESIGN-stellar-parity.md §8.1). Internal builds
// only (STELLAR_LITE).
#if STELLAR_LITE
import DyorLite
import StellarKit
import SwiftUI

/// Stellar's mark and name, with the network's badge: the review sheet's first section header, so every Stellar
/// transaction says which network it is on. Testnet's badge in the attention colour; Mainnet's in the secondary one.
/// The network is the one of the session the screen was opened from (`stellarSession`), so a sheet that outlived a
/// switch of network still names its own; the app's (`StellarChain.isTestnet`) only where there is no session.
struct StellarNetworkLine: View {
    /// The mark grows with the name's text.
    @ScaledMetric(relativeTo: .footnote) private var markSize: CGFloat = 14
    @Environment(\.stellarSession) private var session

    var body: some View {
        HStack(spacing: 6) {
            StellarMark(size: markSize)
            Text(verbatim: StellarChain.name)
            if Self.isTestnet(session: session?.env.pinned.network) { TestnetBadge() } else { MainnetBadge() }
        }
        .accessibilityElement(children: .combine)
    }

    /// Whether the line names Testnet: the session's network when there is one, else the app's.
    static func isTestnet(session network: StellarNetwork?, app: Bool = StellarChain.isTestnet) -> Bool {
        network.map { $0 != .mainnet } ?? app
    }
}

/// "Mainnet", after Stellar's name where a review names the network: the look of `TestnetBadge`, in the secondary colour.
struct MainnetBadge: View {
    var body: some View {
        Text(verbatim: liteTr(StellarNetworkPill.mainnetResource))
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Color.secondary.opacity(0.14), in: Capsule())
    }
}
#endif
