import Foundation

/// The app's outside links: the website, the docs (the Help Center and every "Learn more"), the Terms of Use, the Privacy
/// Policy, the support address and the X profile. The owner can change them from the backend, without a new build, in the
/// optional `links` object of the public, read-only `app_config` row 'ios', read with the minimum build and the switches
/// (`SupabaseClient.iosAppConfig`, by the app's `UpdateGate`):
///
///     {"min_build": 0, "message": "", "url": "…", "links": {"x": "https://x.com/alliodesk", "docs": "https://alliodesk.gitbook.io/docs"}}
///
/// Each link stands alone, and every one is built in (`builtIn`): a row without `links`, a link left out, and a value that
/// doesn't check out (below) all give the built-in link. So shipping writes nothing to production, and a typo in the row
/// changes nothing. A link the row sets is used from the read that finds it, and kept on this iPhone for the next launch
/// (`adopt(_:defaults:)`, `restore(from:)`); a read that fails keeps what the app had.
///
/// What checks out (every row is public, and only the service role and the dashboard can write it, migration 28):
/// - `website`, `terms`, `privacy`: an https URL with a host name (no IP address, user, password or port), at most 500
///   characters, no spaces.
/// - `docs`: the same, without a query or fragment; a trailing slash is dropped (GitBook redirects one). Each docs page is
///   this address plus the page's path (`DocsLinks`), so a new address must publish the same paths.
/// - `x`: an x.com or twitter.com profile (`https://x.com/<handle>`, handle 1–15 letters, digits or _). The app opens
///   `https://x.com/<handle>` and shows `@<handle>`.
/// - `supportEmail`: one plain address (`name@domain.tld`), at most 254 characters.
///
/// Set a link (dashboard SQL editor, as postgres), and take it back to the built-in one:
///
///     update public.app_config set value = jsonb_set(value, '{links}', coalesce(value->'links', '{}') || '{"x": "https://x.com/alliodesk"}') where key = 'ios';
///     update public.app_config set value = value #- '{links,x}' where key = 'ios';
public struct AppLinks: Equatable, Sendable {
    public let website: URL
    /// The docs home, with no trailing slash.
    public let docs: String
    public let terms: URL
    public let privacy: URL
    public let supportEmail: String
    /// The X handle, without the @.
    public let xHandle: String
    /// The links a row set and that checked out, as the row gave them (by key): all that is kept on this iPhone, so a
    /// later build's built-in links are never replaced by an earlier build's.
    let set: [String: String]

    public init(website: URL, docs: String, terms: URL, privacy: URL, supportEmail: String, xHandle: String) {
        self.init(website: website, docs: docs, terms: terms, privacy: privacy, supportEmail: supportEmail, xHandle: xHandle, set: [:])
    }

    init(website: URL, docs: String, terms: URL, privacy: URL, supportEmail: String, xHandle: String, set: [String: String]) {
        self.website = website
        self.docs = docs
        self.terms = terms
        self.privacy = privacy
        self.supportEmail = supportEmail
        self.xHandle = xHandle
        self.set = set
    }

    /// The X profile.
    public var x: URL { URL(string: "https://x.com/\(xHandle)")! }
    /// The handle as the app shows it: `@alliodesk`.
    public var xDisplay: String { "@\(xHandle)" }

    // not localized: addresses
    /// The links this build ships with: what the app uses until a row sets one.
    public static let builtIn = AppLinks(
        website: URL(string: "https://alliodesk.com")!,
        docs: "https://alliodesk.gitbook.io/docs",
        terms: URL(string: "https://alliodesk.com/terms")!,
        privacy: URL(string: "https://alliodesk.com/privacy")!,
        supportEmail: "team@alliodesk.com",
        xHandle: "alliodesk")

    // MARK: Reading the row

    /// The links in PostgREST's answer to `app_config?key=eq.ios&select=value` (`[{"value": {...}}]`), each one the row
    /// sets and that checks out, the built-in one otherwise. Anything that isn't that answer, or a `links` that isn't an
    /// object, is every link built in.
    public static func parse(_ data: Data) -> AppLinks {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], rows.count == 1,
              let value = rows[0]["value"] as? [String: Any], let links = value["links"] as? [String: Any] else { return .builtIn }
        return from(links)
    }

    /// The links in a `links` object (or the ones kept on this iPhone): each that checks out, the built-in one otherwise.
    public static func from(_ links: [String: Any]) -> AppLinks {
        let fallback = builtIn
        let website = webURL(links["website"]), docs = docsBase(links["docs"]), terms = webURL(links["terms"])
        let privacy = webURL(links["privacy"]), supportEmail = email(links["supportEmail"]), handle = xHandle(links["x"])
        var set: [String: String] = [:]
        if let website { set["website"] = website.absoluteString }
        if let docs { set["docs"] = docs }
        if let terms { set["terms"] = terms.absoluteString }
        if let privacy { set["privacy"] = privacy.absoluteString }
        if let supportEmail { set["supportEmail"] = supportEmail }
        if let handle { set["x"] = "https://x.com/\(handle)" }
        return AppLinks(website: website ?? fallback.website, docs: docs ?? fallback.docs, terms: terms ?? fallback.terms,
                        privacy: privacy ?? fallback.privacy, supportEmail: supportEmail ?? fallback.supportEmail,
                        xHandle: handle ?? fallback.xHandle, set: set)
    }

    /// An address without its scheme or a trailing slash, as a row shows it under its title: `alliodesk.com/terms`.
    public static func display(_ url: URL) -> String {
        var text = url.absoluteString
        for scheme in ["https://", "http://"] where text.lowercased().hasPrefix(scheme) { text.removeFirst(scheme.count) }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    // MARK: Checks

    static let maxURLLength = 500
    static let maxEmailLength = 254

    /// An https URL with a host name: no IP address, user, password or port, no spaces, at most 500 characters.
    static func webURL(_ value: Any?) -> URL? {
        guard let text = value as? String, !text.isEmpty, text.count <= maxURLLength,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: text), components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil, components.port == nil,
              let host = components.host?.lowercased(), isHostName(host), let url = components.url else { return nil }
        return url
    }

    /// The docs home: an https URL as `webURL` takes it, without a query or fragment, its trailing slashes dropped.
    static func docsBase(_ value: Any?) -> String? {
        guard let url = webURL(value), let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil else { return nil }
        var text = url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return webURL(text) == nil ? nil : text
    }

    /// The handle of an x.com or twitter.com profile URL (`https://x.com/alliodesk`, `www.` allowed, one path part, no
    /// query or fragment).
    static func xHandle(_ value: Any?) -> String? {
        guard let url = webURL(value), let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil,
              ["x.com", "www.x.com", "twitter.com", "www.twitter.com"].contains(components.host?.lowercased() ?? "") else { return nil }
        // The path as written: a percent-escaped handle ("%61lliodesk") is refused, never decoded into another one.
        let parts = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 1, let handle = parts.first.map(String.init), isHandle(handle) else { return nil }
        return handle
    }

    /// One plain address: `name@domain.tld`, at most 254 characters, nothing a mail link would read as more.
    static func email(_ value: Any?) -> String? {
        guard let text = value as? String, text.count <= maxEmailLength else { return nil }
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0].count <= 64,
              parts[0].unicodeScalars.allSatisfy({ localAllowed.contains($0) }),
              !parts[0].hasPrefix("."), !parts[0].hasSuffix("."), !parts[0].contains(".."),
              isHostName(String(parts[1]).lowercased()) else { return nil }
        return text
    }

    private static let localAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._%+-")
    private static let labelAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    private static let handleAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")

    /// A DNS host name of two or more labels (letters, digits, hyphens; none starting or ending with a hyphen) whose last
    /// label has a letter and isn't a number: never an IP address. A browser reads a host whose last label is a number as
    /// IPv4 (the URL Standard's "ends in a number"), hex included: `0x7f.0x1` is 127.0.0.1, so `0x…` is refused too.
    static func isHostName(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, labels.count >= 2, let last = labels.last,
              last.unicodeScalars.contains(where: { CharacterSet.lowercaseLetters.contains($0) }),
              !isIPv4Number(String(last)) else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.unicodeScalars.allSatisfy { labelAllowed.contains($0) }
        }
    }

    /// A label the URL Standard parses as an IPv4 number: decimal (`127`), octal (`0177`) or hex (`0x7f`, `0x`).
    static func isIPv4Number(_ label: String) -> Bool {
        if label.allSatisfy({ $0.isASCII && $0.isWholeNumber }) { return true }
        guard label.hasPrefix("0x") else { return false }
        return label.dropFirst(2).allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    static func isHandle(_ handle: String) -> Bool {
        (1...15).contains(handle.count) && handle.unicodeScalars.allSatisfy { handleAllowed.contains($0) }
    }

    // MARK: The links in use

    /// The key the links a row set are kept under on this iPhone.
    public static let storageKey = "app.links.v1" // not localized: a storage key

    /// The links the app uses now: the ones kept on this iPhone from the last read, or the built-in ones before any.
    public static var current: AppLinks { store.withLock { $0 } }

    /// Uses `links` from now on and keeps them on this iPhone for the next launch (the gate's read of the row).
    /// Only the links the row set are kept (`set`): a link it left out is this build's built-in one at every launch.
    public static func adopt(_ links: AppLinks, defaults: UserDefaults = .standard) {
        store.withLock { $0 = links }
        defaults.set(links.set, forKey: storageKey)
    }

    /// The links kept on this iPhone, checked again as a row's are, the rest built in; nil before the first read.
    public static func restore(from defaults: UserDefaults) -> AppLinks? {
        guard let kept = defaults.dictionary(forKey: storageKey) else { return nil }
        return from(kept)
    }

    private static let store = LockedLinks(restore(from: .standard) ?? .builtIn)
}

/// The links in use behind a lock: read from any thread (a mail link, a docs URL), written by the gate.
private final class LockedLinks: @unchecked Sendable {
    private let lock = NSLock()
    private var value: AppLinks

    init(_ value: AppLinks) { self.value = value }

    func withLock<T>(_ body: (inout AppLinks) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
