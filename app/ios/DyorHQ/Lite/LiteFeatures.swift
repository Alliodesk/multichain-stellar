// Features of the Stellar app that are built but not ready to ship. Internal builds only (STELLAR_LITE).
#if STELLAR_LITE

enum LiteFeatures {
    /// Home's Mainnet | Testnet switch. Not ready yet: flip to true to bring it back.
    static let networkSwitch = false
    /// Swap's Limit Order button and sheet. Not ready yet: flip to true to bring it back.
    static let limitOrders = false
}
#endif
