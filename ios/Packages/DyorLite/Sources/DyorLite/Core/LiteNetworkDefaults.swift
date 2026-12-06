import Foundation
import StellarKit

/// Where a per-account setting is kept on this iPhone for each network (docs/DESIGN-stellar-native.md §2.6). One account
/// opens on Mainnet and Testnet, but what it chose or was told on one network is that network's: a slippage tried on
/// Testnet, a card closed there, its public profile and blocks on Testnet's server.
///
/// Testnet keeps the name builds before the network switch wrote (`<base>.<address>`), since every one of them ran on
/// Testnet only: nothing saved before the switch is lost or carried to Mainnet. Every other network adds its own name
/// (`<base>.<network>.<address>`).
public enum LiteNetworkDefaults {
    /// The UserDefaults name of `base`'s setting for `address` on `network`.
    public static func name(_ base: String, _ address: String, network: StellarNetwork) -> String {
        network == .testnet ? "\(base).\(address)" : "\(base).\(network.name).\(address)"
    }
}
