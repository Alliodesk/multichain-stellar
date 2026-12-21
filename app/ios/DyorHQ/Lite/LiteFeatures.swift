// Features of the Stellar app that are built but not ready to ship. Internal builds only (STELLAR_LITE).
#if STELLAR_LITE

enum LiteFeatures {
    /// Home's Mainnet | Testnet switch. Not ready yet: flip to true to bring it back.
    static let networkSwitch = false
    /// Swap's Instant | Limit switch and the limit order form under it. Off hides the switch: Swap is instant only.
    static let limitOrders = true
}
#endif
