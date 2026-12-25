import Foundation

/// launchpad-v2's records of a launch, as the phone reads them on the pinned RPC to hold a launch-liquidity step to the
/// pool the launch graduated into (docs/DESIGN-launch-liquidity.md §6): `DataKey::Launch(token)`, whose `quote` never
/// changes, and `DataKey::Curve(token)`, whose `pool` launchpad v2 sets once, when the launch graduates, to the pool it
/// graduated into, with `phase` Graduated.
///
/// The verifier takes an add or a removal only into the pair Soroswap's pinned factory derives for the launch token and
/// a pinned quote (TxVerifier's `launchPool`), and which quote, and that the launch graduated there at all, is the
/// server's word. A rescued launch, or one graduated to another venue, has its token unlocked too, and anyone may then
/// create the factory's pair for it and price it. So the phone requires both: the step's quote is the launch's own, and
/// its pair is the pool launchpad v2 recorded at a graduation.
public enum LaunchRecordV2 {
    /// What the phone holds a liquidity step to.
    public struct Pool: Equatable, Sendable {
        /// The launch's quote asset (its contract).
        public let quote: String
        /// The pool the launch graduated into; nil while it hasn't (on its curve, completed, rescued).
        public let pool: String?

        public init(quote: String, pool: String?) {
            self.quote = quote
            self.pool = pool
        }
    }

    /// LedgerKey::ContractData { launchpad, Vec[Symbol("Launch"), Address(token)], PERSISTENT }, base64.
    public static func key(launchpad: String, token: String) throws -> String {
        try key(launchpad: launchpad, variant: "Launch", token: token)
    }

    /// LedgerKey::ContractData { launchpad, Vec[Symbol("Curve"), Address(token)], PERSISTENT }, base64.
    public static func curveKey(launchpad: String, token: String) throws -> String {
        try key(launchpad: launchpad, variant: "Curve", token: token)
    }

    /// The key `#[contracttype] enum DataKey { <variant>(Address) }` stores a launch's record under.
    private static func key(launchpad: String, variant: String, token: String) throws -> String {
        var w = XDRWriter()
        w.uint32(6) // CONTRACT_DATA
        w.uint32(1) // SC_ADDRESS_TYPE_CONTRACT
        w.raw(try StrKey.decode(.contract, launchpad))
        w.uint32(16) // SCV_VEC
        w.uint32(1) // present
        w.uint32(2)
        w.uint32(15) // SCV_SYMBOL
        w.variable(Array(variant.utf8))
        w.uint32(18) // SCV_ADDRESS
        w.uint32(1) // SC_ADDRESS_TYPE_CONTRACT
        w.raw(try StrKey.decode(.contract, token))
        w.uint32(1) // PERSISTENT
        return Data(w.bytes).base64EncodedString()
    }

    /// The fields of `launchpad`'s `variant` record of `token` from its entry (`LedgerEntryData` XDR, as
    /// getLedgerEntries returns it); nil unless the entry is that record, keyed as `key` keys it.
    private static func fields(ofEntry bytes: [UInt8], launchpad: String, variant: String, token: String) throws -> [(SCVal, SCVal)]? {
        var r = XDRReader(bytes)
        guard try r.int32() == 6 else { return nil } // CONTRACT_DATA
        _ = try r.int32() // ext
        guard case let .contract(id) = try XDRDecode.scAddress(&r), id == launchpad else { return nil }
        guard try XDRDecode.scVal(&r) == .vec([.symbol(variant), .address(.contract(token))]) else { return nil }
        guard try r.int32() == 1 else { return nil } // PERSISTENT
        guard case let .map(fields?) = try XDRDecode.scVal(&r) else { return nil }
        return fields
    }

    /// The launch's quote asset (its contract) from its Launch record's entry; nil unless the entry is `launchpad`'s
    /// record of `token` and names that token and an asset contract as its quote.
    public static func quote(ofEntry bytes: [UInt8], launchpad: String, token: String) throws -> String? {
        guard let fields = try fields(ofEntry: bytes, launchpad: launchpad, variant: "Launch", token: token) else { return nil }
        let field = { (name: String) in fields.first { $0.0 == .symbol(name) }?.1 }
        guard case .address(.contract(token))? = field("token"), case let .address(.contract(quote))? = field("quote") else { return nil }
        return quote
    }

    /// The pool the launch graduated into, from its Curve record's entry: its `pool` while its `phase` is Graduated
    /// (2); nil for any other phase, no pool, or an entry that isn't `launchpad`'s Curve record of `token`.
    public static func graduatedPool(ofCurveEntry bytes: [UInt8], launchpad: String, token: String) throws -> String? {
        guard let fields = try fields(ofEntry: bytes, launchpad: launchpad, variant: "Curve", token: token) else { return nil }
        let field = { (name: String) in fields.first { $0.0 == .symbol(name) }?.1 }
        guard case .u32(2)? = field("phase"), case let .address(.contract(pool))? = field("pool") else { return nil }
        return pool
    }
}
