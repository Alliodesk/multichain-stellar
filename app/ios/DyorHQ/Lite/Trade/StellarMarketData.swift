// Price candles and the order book of a Stellar market (DyorHQ on Stellar). Internal builds only (STELLAR_LITE).
#if STELLAR_LITE
import DyorKit
import DyorLite
import Foundation
import StellarKit

/// A classic Stellar asset as Horizon's queries name it: XLM, or a code and its issuer.
struct StellarDexAsset: Hashable, Sendable {
    let code: String
    /// Nil for XLM.
    let issuer: String?

    static let xlm = StellarDexAsset(code: "XLM", issuer: nil)

    /// From the app's classic id: "native", or "CODE:G…". Nil for anything else (a token that lives only on Soroban).
    init?(classic: String?) {
        guard let classic else { return nil }
        if classic == "native" { self = .xlm; return }
        let parts = classic.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...12).contains(parts[0].count), parts[1].count == 56, parts[1].hasPrefix("G") else { return nil }
        code = String(parts[0])
        issuer = String(parts[1])
    }

    private init(code: String, issuer: String?) {
        self.code = code
        self.issuer = issuer
    }

    /// Horizon's three query fields for the asset, each named with `prefix` ("base", "counter", "selling", "buying").
    func query(_ prefix: String) -> [URLQueryItem] {
        guard let issuer else { return [URLQueryItem(name: "\(prefix)_asset_type", value: "native")] }
        return [URLQueryItem(name: "\(prefix)_asset_type", value: code.count <= 4 ? "credit_alphanum4" : "credit_alphanum12"),
                URLQueryItem(name: "\(prefix)_asset_code", value: code),
                URLQueryItem(name: "\(prefix)_asset_issuer", value: issuer)]
    }
}

/// How long one candle covers.
enum StellarCandleSpan: String, CaseIterable, Identifiable, Sendable {
    case m5, m15, h1, d1, w1
    var id: String { rawValue }

    var seconds: Int {
        switch self {
        case .m5: 300
        case .m15: 900
        case .h1: 3600
        case .d1: 86_400
        case .w1: 604_800
        }
    }

    /// The chip's text in the app's language, as trading charts write it.
    var label: String {
        switch self {
        case .m5: tr(LocalizedStringResource("5m", table: "StellarSwap", comment: "Chart timeframe: five minutes. [tight]"))
        case .m15: tr(LocalizedStringResource("15m", table: "StellarSwap", comment: "Chart timeframe: fifteen minutes. [tight]"))
        case .h1: tr(LocalizedStringResource("1h", table: "StellarSwap", comment: "Chart timeframe: one hour. [tight]"))
        case .d1: tr(LocalizedStringResource("1D", table: "StellarSwap", comment: "Chart timeframe: one day. [tight]"))
        case .w1: tr(LocalizedStringResource("1W", table: "StellarSwap", comment: "Chart timeframe: one week. [tight]"))
        }
    }
}

/// Where a chart's candles come from.
enum StellarChartSource: Hashable, Sendable {
    /// Trades of `base` for `counter` on Stellar's own exchange on `network`, priced in `counter` per `base`.
    case dex(network: StellarNetwork, base: StellarDexAsset, counter: StellarDexAsset)

    var spans: [StellarCandleSpan] { [.m5, .m15, .h1, .d1, .w1] }

    /// Circle's USDC on Stellar's mainnet: what a major asset's real market is priced in.
    static let mainnetUSDC = StellarDexAsset(classic: "USDC:GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN")!

    /// The candlestick chart for an asset's page, or nil for an asset that keeps its price line (an Alliodesk coin, a
    /// stablecoin, a token that lives only on Soroban).
    /// - A major asset (`major`: its dollar price is a real market's) is charted from that real market, XLM against
    ///   USDC on Stellar's mainnet exchange, on testnet too: the same market its price comes from.
    /// - An asset Alliodesk doesn't list (`listed` false) is charted from its trades against XLM on the app's network,
    ///   the only price history it has.
    static func forAsset(classic: String?, major: Bool, listed: Bool, network: StellarNetwork) -> StellarChartSource? {
        guard let asset = StellarDexAsset(classic: classic) else { return nil }
        if major { return asset == .xlm ? .dex(network: .mainnet, base: .xlm, counter: mainnetUSDC) : nil }
        if listed || asset == .xlm { return nil }
        return .dex(network: network, base: asset, counter: .xlm)
    }
}

/// One price level of an order book: `size` of the base asset at `price` of the counter asset each.
struct StellarBookLevel: Identifiable, Equatable, Sendable {
    let price: Double
    let size: Double
    /// The price as Horizon wrote it, for a price field.
    let priceText: String
    /// The exact price as the network stores it (Horizon's `price_r`): an ask's own fraction, a bid's inverted. Nil
    /// where Horizon didn't give one.
    var fraction: StellarPrice? = nil
    var id: String { priceText }
}

/// A market's resting orders: bids high to low, asks low to high.
struct StellarBook: Equatable, Sendable {
    var bids: [StellarBookLevel] = []
    var asks: [StellarBookLevel] = []
    var isEmpty: Bool { bids.isEmpty && asks.isEmpty }
    /// The gap between the best ask and the best bid, as a share of their midpoint.
    var spreadPercent: Double? {
        guard let bid = bids.first?.price, let ask = asks.first?.price, bid > 0, ask >= bid else { return nil }
        return (ask - bid) / ((ask + bid) / 2) * 100
    }
}

/// Public market reads from the network's Horizon: no key, no account, nothing signed. Prices here are for looking at;
/// an order is still built by the server and checked by the phone before it is signed.
enum StellarMarketData {
    /// The network's public Horizon.
    static func horizon(_ network: StellarNetwork) -> URL {
        URL(string: network == .mainnet ? "https://horizon.stellar.org" : "https://horizon-testnet.stellar.org")!
    }

    static func candlesURL(_ network: StellarNetwork, base: StellarDexAsset, counter: StellarDexAsset, span: StellarCandleSpan, limit: Int = 200) -> URL {
        var parts = URLComponents(url: horizon(network).appendingPathComponent("trade_aggregations"), resolvingAgainstBaseURL: false)!
        parts.queryItems = base.query("base") + counter.query("counter") + [
            URLQueryItem(name: "resolution", value: String(span.seconds * 1000)),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        return parts.url!
    }

    static func bookURL(_ network: StellarNetwork, base: StellarDexAsset, counter: StellarDexAsset, limit: Int) -> URL {
        var parts = URLComponents(url: horizon(network).appendingPathComponent("order_book"), resolvingAgainstBaseURL: false)!
        parts.queryItems = base.query("selling") + counter.query("buying") + [URLQueryItem(name: "limit", value: String(limit))]
        return parts.url!
    }

    /// The pair's latest candles, oldest first; empty when it has never traded.
    static func candles(_ network: StellarNetwork, base: StellarDexAsset, counter: StellarDexAsset, span: StellarCandleSpan) async throws -> [PerpCandle] {
        try parseCandles(await get(candlesURL(network, base: base, counter: counter, span: span)))
    }

    static func book(_ network: StellarNetwork, base: StellarDexAsset, counter: StellarDexAsset, limit: Int = 20) async throws -> StellarBook {
        try parseBook(await get(bookURL(network, base: base, counter: counter, limit: limit)))
    }

    private static func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private struct Aggregations: Decodable {
        struct Embedded: Decodable { let records: [Record] }
        struct Record: Decodable {
            let timestamp: String
            let trade_count: String
            let base_volume: String
            let open: String
            let high: String
            let low: String
            let close: String
        }
        let _embedded: Embedded
    }

    /// Horizon's trade aggregations as candles, oldest first; a row with no real price is left out.
    static func parseCandles(_ data: Data) throws -> [PerpCandle] {
        try JSONDecoder().decode(Aggregations.self, from: data)._embedded.records.compactMap { row -> PerpCandle? in
            guard let ms = Double(row.timestamp), let open = Double(row.open), let high = Double(row.high), let low = Double(row.low),
                  let close = Double(row.close), [open, high, low, close].allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
            return PerpCandle(time: Date(timeIntervalSince1970: ms / 1000), open: open, high: high, low: low, close: close,
                              volume: Double(row.base_volume) ?? 0, trades: Int(row.trade_count) ?? 0)
        }
        .sorted { $0.time < $1.time }
    }

    private struct Book: Decodable {
        struct Level: Decodable {
            struct Fraction: Decodable {
                let n: Int64
                let d: Int64
            }
            let price: String
            let amount: String
            let price_r: Fraction?
        }
        let bids: [Level]
        let asks: [Level]
    }

    /// Horizon's order book, every size in the base asset: an ask's amount already is, a bid's is what its maker pays in
    /// the counter asset, so it is divided by the price.
    static func parseBook(_ data: Data) throws -> StellarBook {
        let book = try JSONDecoder().decode(Book.self, from: data)
        func level(_ row: Book.Level, bid: Bool) -> StellarBookLevel? {
            guard let price = Double(row.price), let amount = Double(row.amount), price.isFinite, price > 0, amount.isFinite, amount > 0 else { return nil }
            let fraction = row.price_r.flatMap { $0.n > 0 && $0.d > 0 ? StellarPrice(n: $0.n, d: $0.d) : nil }
            return StellarBookLevel(price: price, size: bid ? amount / price : amount, priceText: trimmed(row.price), fraction: fraction)
        }
        return StellarBook(bids: book.bids.compactMap { level($0, bid: true) }.sorted { $0.price > $1.price },
                           asks: book.asks.compactMap { level($0, bid: false) }.sorted { $0.price < $1.price })
    }

    /// A decimal as Horizon writes it without its trailing zeros ("0.1080000" reads "0.108").
    static func trimmed(_ text: String) -> String {
        guard text.contains(".") else { return text }
        var out = text
        while out.hasSuffix("0") { out.removeLast() }
        if out.hasSuffix(".") { out.removeLast() }
        return out
    }
}
#endif
