import Foundation

/// launchpad-v2's record of a launch (`DataKey::Launch(token)`, persistent storage), as the phone reads it on the pinned
/// RPC to hold a launch-liquidity step to the launch's own pool (docs/DESIGN-launch-liquidity.md §6).
///
/// The verifier takes an add or a removal only into the pair Soroswap's pinned factory derives for the launch token and
/// a pinned quote (TxVerifier's `launchPool`). Which pinned quote is the server's word, so the phone reads the launch's
/// own from launchpad v2: a record's `quote` never changes, and the factory's pair for the token and that quote is the
/// pool the launch graduated into. A server can't then steer an add into a pair of the coin with another quote asset,
/// which anyone may create and price.
public enum LaunchRecordV2 {
    /// LedgerKey::ContractData { launchpad, Vec[Symbol("Launch"), Address(token)], PERSISTENT }, base64: the key
    /// `#[contracttype] enum DataKey { Launch(Address) }` stores the record under.
    public static func key(launchpad: String, token: String) throws -> String {
        var w = XDRWriter()
        w.uint32(6) // CONTRACT_DATA
        w.uint32(1) // SC_ADDRESS_TYPE_CONTRACT
        w.raw(try StrKey.decode(.contract, launchpad))
        w.uint32(16) // SCV_VEC
        w.uint32(1) // present
        w.uint32(2)
        w.uint32(15) // SCV_SYMBOL
        w.variable(Array("Launch".utf8))
        w.uint32(18) // SCV_ADDRESS
        w.uint32(1) // SC_ADDRESS_TYPE_CONTRACT
        w.raw(try StrKey.decode(.contract, token))
        w.uint32(1) // PERSISTENT
        return Data(w.bytes).base64EncodedString()
    }

    /// The launch's quote asset (its contract) from the record's entry (`LedgerEntryData` XDR, as getLedgerEntries
    /// returns it). Nil unless the entry is `launchpad`'s record of `token`, keyed as `key` keys it, and names that
    /// token and an asset contract as its quote.
    public static func quote(ofEntry bytes: [UInt8], launchpad: String, token: String) throws -> String? {
        var r = XDRReader(bytes)
        guard try r.int32() == 6 else { return nil } // CONTRACT_DATA
        _ = try r.int32() // ext
        guard case let .contract(id) = try XDRDecode.scAddress(&r), id == launchpad else { return nil }
        guard try XDRDecode.scVal(&r) == .vec([.symbol("Launch"), .address(.contract(token))]) else { return nil }
        guard try r.int32() == 1 else { return nil } // PERSISTENT
        guard case let .map(fields?) = try XDRDecode.scVal(&r) else { return nil }
        let field = { (name: String) in fields.first { $0.0 == .symbol(name) }?.1 }
        guard case .address(.contract(token))? = field("token"), case let .address(.contract(quote))? = field("quote") else { return nil }
        return quote
    }
}
