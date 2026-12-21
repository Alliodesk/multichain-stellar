import XCTest
@testable import DyorKit

/// The app's outside links (`AppLinks`): the optional `links` of the public `app_config` row 'ios', read with the minimum
/// build and the switches. Each link is built in and stands alone: a row that is missing, malformed or mistyped gives the
/// built-in link, so nothing is written to production to ship, and a value that doesn't check out never reaches a screen.
final class AppLinksTests: XCTestCase {
    private let base = "https://fmnjqrguvopusfufmirs.supabase.co"
    private lazy var backend = SupabaseClient(url: URL(string: base)!, anonKey: "sb_publishable_test", session: WalletAuthCapture.session())
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        WalletAuthCapture.reset()
        suite = "AppLinksTests.\(name)"
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        AppLinks.adopt(.builtIn, defaults: defaults)
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func parse(_ json: String) -> AppLinks { AppLinks.parse(Data(json.utf8)) }
    private func links(_ object: String) -> AppLinks { parse(#"[{"value":{"min_build":0,"message":"","url":"https://testflight.apple.com","links":"# + object + "}}]") }

    // MARK: The built-in links

    /// The links this build ships with, and what the screens show for them.
    func testTheBuiltInLinks() {
        let links = AppLinks.builtIn
        XCTAssertEqual(links.website.absoluteString, "https://alliodesk.com")
        XCTAssertEqual(links.docs, "https://alliodesk.gitbook.io/docs")
        XCTAssertEqual(links.terms.absoluteString, "https://alliodesk.com/terms")
        XCTAssertEqual(links.privacy.absoluteString, "https://alliodesk.com/privacy")
        XCTAssertEqual(links.supportEmail, "team@alliodesk.com")
        XCTAssertEqual(links.x.absoluteString, "https://x.com/alliodesk")
        XCTAssertEqual(links.xDisplay, "@alliodesk")
        XCTAssertEqual(AppLinks.display(links.website), "alliodesk.com")
        XCTAssertEqual(AppLinks.display(links.terms), "alliodesk.com/terms")
        XCTAssertEqual(AppLinks.display(links.privacy), "alliodesk.com/privacy")
        XCTAssertEqual(AppLinks.display(URL(string: "https://alliodesk.com/")!), "alliodesk.com")
    }

    /// No row, no links object, a links that isn't an object, an empty one, or an answer that isn't PostgREST's: built in.
    func testAnythingButLinksIsBuiltIn() {
        for json in ["", "null", "{}", "[]", #"[{"value":{}}]"#, #"[{"value":{"min_build":16}}]"#, #"[{"value":{"links":null}}]"#,
                     #"[{"value":{"links":"https://x.com/alliodesk"}}]"#, #"[{"value":{"links":["https://x.com/a"]}}]"#,
                     #"[{"value":{"links":{}}}]"#, #"[{"value":{"links":{"x":"https://x.com/a"}}},{"value":{"links":{}}}]"#] {
            XCTAssertEqual(parse(json), .builtIn, json)
        }
    }

    // MARK: A row that sets links

    /// Each link the row sets and that checks out is used; the ones it leaves out stay built in.
    func testEachLinkStandsAlone() {
        let x = links(#"{"x":"https://x.com/AllioDesk_2"}"#)
        XCTAssertEqual(x.xHandle, "AllioDesk_2")
        XCTAssertEqual(x.x.absoluteString, "https://x.com/AllioDesk_2")
        XCTAssertEqual(x.xDisplay, "@AllioDesk_2")
        XCTAssertEqual(x.website, AppLinks.builtIn.website)
        XCTAssertEqual(x.docs, AppLinks.builtIn.docs)
        XCTAssertEqual(x.supportEmail, AppLinks.builtIn.supportEmail)

        let all = links(#"{"website":"https://www.alliodesk.app","docs":"https://docs.alliodesk.app/","terms":"https://www.alliodesk.app/legal/terms","privacy":"https://www.alliodesk.app/legal/privacy","supportEmail":"help@alliodesk.app","x":"https://twitter.com/alliodesk"}"#)
        XCTAssertEqual(all.website.absoluteString, "https://www.alliodesk.app")
        XCTAssertEqual(all.docs, "https://docs.alliodesk.app", "a trailing slash is dropped")
        XCTAssertEqual(all.terms.absoluteString, "https://www.alliodesk.app/legal/terms")
        XCTAssertEqual(all.privacy.absoluteString, "https://www.alliodesk.app/legal/privacy")
        XCTAssertEqual(all.supportEmail, "help@alliodesk.app")
        XCTAssertEqual(all.x.absoluteString, "https://x.com/alliodesk", "twitter.com opens as x.com")

        // One bad link doesn't spoil the others.
        let mixed = links(#"{"website":"http://alliodesk.com","x":"https://x.com/alliodesk_new"}"#)
        XCTAssertEqual(mixed.website, AppLinks.builtIn.website)
        XCTAssertEqual(mixed.xHandle, "alliodesk_new")
    }

    /// Web links: https with a host name only. No other scheme, no IP address, user, password or port, no spaces or
    /// control characters, nothing longer than 500 characters, nothing that isn't a string.
    func testAWebLinkMustCheckOut() {
        let refused: [Any] = ["http://alliodesk.com", "javascript:alert(1)", "data:text/html,hi", "file:///etc/hosts", "alliodesk.com",
                              "//alliodesk.com", "https://", "https://localhost", "https://127.0.0.1/terms", "https://[::1]/terms",
                              "https://10.0.0.1", "https://user@alliodesk.com", "https://user:pw@alliodesk.com", "https://alliodesk.com:8443",
                              "https://allio desk.com", "https://alliodesk.com/ terms", "https://alliodesk.com/\nterms", "https://alliodesk.com/\u{7}",
                              "https://-alliodesk.com", "https://alliodesk-.com", "https://allio_desk.com", "https://alliodesk.123",
                              // Hosts a browser reads as IPv4 ("ends in a number"): hex and octal last labels.
                              "https://0x7f.0x1/terms", "https://1.0x7f", "https://127.0.0.0x1", "https://alliodesk.0x", "https://a.0xff",
                              "https://" + String(repeating: "a", count: 490) + ".com", "", 1, true, NSNull(), ["https://alliodesk.com"]]
        for value in refused {
            XCTAssertNil(AppLinks.webURL(value), "\(value)")
            XCTAssertEqual(AppLinks.from(["website": value, "terms": value, "privacy": value, "docs": value]), .builtIn, "\(value)")
        }
        // Over 500 characters, with every label a valid one: refused for its length alone.
        let long = "https://alliodesk.com/" + String(repeating: "a", count: 478)
        XCTAssertEqual(long.count, 500)
        XCTAssertNotNil(AppLinks.webURL(long))
        XCTAssertNil(AppLinks.webURL(long + "a"))
        XCTAssertNotNil(AppLinks.webURL("https://0xcafe.com"), "a hex-looking label that isn't the last one is a name")
        XCTAssertNotNil(AppLinks.webURL("https://docs.0x.co"))
        XCTAssertEqual(AppLinks.webURL("HTTPS://Alliodesk.com/Terms")?.absoluteString, "HTTPS://Alliodesk.com/Terms")
        XCTAssertNotNil(AppLinks.webURL("https://alliodesk.com/terms?lang=en#top"))
    }

    /// The docs home: also no query or fragment, since every page is the home plus a path.
    func testTheDocsHomeHasNoQueryOrFragment() {
        XCTAssertNil(AppLinks.docsBase("https://alliodesk.gitbook.io/docs?x=1"))
        XCTAssertNil(AppLinks.docsBase("https://alliodesk.gitbook.io/docs#top"))
        XCTAssertEqual(AppLinks.docsBase("https://alliodesk.gitbook.io/docs//"), "https://alliodesk.gitbook.io/docs")
        XCTAssertEqual(AppLinks.docsBase("https://help.alliodesk.com"), "https://help.alliodesk.com")
    }

    /// X: an x.com or twitter.com profile, one handle of 1–15 letters, digits or _, nothing after it.
    func testAnXLinkMustBeAProfile() {
        for value in ["https://x.com/alliodesk", "https://www.x.com/alliodesk", "https://twitter.com/alliodesk", "https://www.twitter.com/alliodesk",
                      "https://X.com/alliodesk", "https://x.com/alliodesk/"] {
            XCTAssertEqual(AppLinks.xHandle(value), "alliodesk", value)
        }
        for value: Any in ["@alliodesk", "alliodesk", "x.com/alliodesk", "http://x.com/alliodesk", "https://x.com", "https://x.com/",
                           "https://x.com/alliodesk/status/1", "https://x.com/alliodesk?ref=app", "https://x.com/alliodesk#a",
                           "https://x.com/allio-desk", "https://x.com/allio.desk", "https://x.com/" + String(repeating: "a", count: 16),
                           "https://x.com.evil.com/alliodesk", "https://evilx.com/alliodesk", "https://mobile.twitter.com/alliodesk",
                           "https://x.com/%61lliodesk", 7] {
            XCTAssertNil(AppLinks.xHandle(value), "\(value)")
        }
    }

    /// The support address: one plain address, nothing a mail link would read as a second recipient or a header.
    func testTheSupportAddressMustBeOneAddress() {
        for value in ["team@alliodesk.com", "support+ios@alliodesk.com", "first.last@help.alliodesk.app"] {
            XCTAssertEqual(AppLinks.email(value), value)
        }
        for value: Any in ["", "team", "@alliodesk.com", "team@", "team@alliodesk", "team@@alliodesk.com", "a@b@alliodesk.com",
                           "team@alliodesk.com,evil@x.com", "team@alliodesk.com?cc=evil@x.com", "team@alliodesk.com\nBcc: evil@x.com",
                           "mailto:team@alliodesk.com", "te am@alliodesk.com", ".team@alliodesk.com", "team.@alliodesk.com",
                           "te..am@alliodesk.com", "team@127.0.0.1", "team@[127.0.0.1]", "team@0x7f.0x1", String(repeating: "a", count: 65) + "@alliodesk.com",
                           // One @, with more after the domain: the domain's own check refuses them.
                           "team@alliodesk.com?cc=x", "team@alliodesk.com,x", "team@alliodesk.com\nBcc: x", "team@alliodesk.com&body=x",
                           "team@alliodesk.com/x", "team@alliodesk.com:25", "team@alliodesk.com ", 5] {
            XCTAssertNil(AppLinks.email(value), "\(value)")
        }
    }

    // MARK: Kept on this iPhone

    /// The links adopted are used at once and kept for the next launch; what is kept is checked again as a row's are.
    func testAdoptedLinksAreUsedAndKept() {
        XCTAssertNil(AppLinks.restore(from: defaults), "nothing kept before the first read")
        let new = links(#"{"x":"https://x.com/alliodesk_hq","docs":"https://docs.alliodesk.app"}"#)
        AppLinks.adopt(new, defaults: defaults)
        XCTAssertEqual(AppLinks.current, new)
        XCTAssertEqual(DocsLinks.base, "https://docs.alliodesk.app")
        XCTAssertEqual(DocsLinks.quickstart.url.absoluteString, "https://docs.alliodesk.app/getting-started/quickstart")
        XCTAssertEqual(AppLinks.restore(from: defaults), new)

        defaults.set(["x": "javascript:alert(1)", "supportEmail": "a@b.co,evil@x.com", "website": "https://alliodesk.app"], forKey: AppLinks.storageKey)
        let kept = AppLinks.restore(from: defaults)
        XCTAssertEqual(kept?.xHandle, AppLinks.builtIn.xHandle)
        XCTAssertEqual(kept?.supportEmail, AppLinks.builtIn.supportEmail)
        XCTAssertEqual(kept?.website.absoluteString, "https://alliodesk.app")

        AppLinks.adopt(.builtIn, defaults: defaults)
        XCTAssertEqual(DocsLinks.base, "https://alliodesk.gitbook.io/docs")
    }

    /// Only the links the row set are kept: one it left out is this build's built-in link at every launch, so a later
    /// build's built-in links are never replaced by an earlier build's.
    func testOnlyTheLinksTheRowSetAreKept() {
        AppLinks.adopt(links(#"{"x":"https://twitter.com/alliodesk_hq","website":"ftp://alliodesk.com"}"#), defaults: defaults)
        XCTAssertEqual(defaults.dictionary(forKey: AppLinks.storageKey) as? [String: String], ["x": "https://x.com/alliodesk_hq"])
        AppLinks.adopt(parse(#"[{"value":{"min_build":0,"message":"","url":"https://testflight.apple.com"}}]"#), defaults: defaults)
        XCTAssertEqual(defaults.dictionary(forKey: AppLinks.storageKey) as? [String: String], [:], "a row without links keeps none")
        XCTAssertEqual(AppLinks.restore(from: defaults), .builtIn)
    }

    /// A row that drops its links takes the app back to the built-in ones.
    func testARowWithoutLinksGoesBackToTheBuiltInOnes() {
        AppLinks.adopt(links(#"{"x":"https://x.com/someone_else"}"#), defaults: defaults)
        AppLinks.adopt(parse(#"[{"value":{"min_build":0,"message":"","url":"https://testflight.apple.com"}}]"#), defaults: defaults)
        XCTAssertEqual(AppLinks.current, .builtIn)
    }

    // MARK: The read and the app

    /// The links come from the same one read as the minimum and the switches.
    func testOneReadGivesTheLinksToo() async throws {
        WalletAuthCapture.replies = [(200, #"[{"value":{"min_build":16,"message":"","url":"https://testflight.apple.com","flags":{"dyorBadges":false},"links":{"x":"https://x.com/alliodesk_hq"}}}]"#)]
        let config = try await backend.iosAppConfig()
        XCTAssertEqual(config.minimum?.minBuild, 16)
        XCTAssertEqual(config.flags, RemoteFlags(dyorVenuePrices: true, dyorBadges: false))
        XCTAssertEqual(config.links.xHandle, "alliodesk_hq")
        XCTAssertEqual(config.links.docs, AppLinks.builtIn.docs)
        XCTAssertEqual(WalletAuthCapture.requests.count, 1)
        XCTAssertEqual(WalletAuthCapture.requests.first?.url?.absoluteString, "\(base)/rest/v1/app_config?key=eq.ios&select=value")
    }

    /// The gate adopts the links of every read of the row (a failed read keeps them), and every outside link the app
    /// shows or opens comes from `AppLinks.current`: Get Help's and Profile's rows, the support address, the docs.
    func testTheAppUsesTheLinksInUse() throws {
        let gate = try DocsLinksTests.appSource("App/UpdateGate.swift")
        XCTAssertTrue(gate.contains("guard let config = try? await client.iosAppConfig() else { return }\n        flags = config.flags\n        onFlags?(config.flags)\n        AppLinks.adopt(config.links)"))

        // The Stellar app's root never runs the gate: it reads the links itself, at launch and on returning to the
        // foreground, and adopts nothing else of the row.
        let root = try DocsLinksTests.appSource("Lite/Shell/StellarAppRoot.swift")
        XCTAssertTrue(root.contains(".task { await AppLinksRead.refresh(client: env.social.client) }"))
        XCTAssertTrue(root.contains("sessions.current?.session.appDidBecomeActive()\n                Task { await AppLinksRead.refresh(client: env.social.client) }"))
        let read = try DocsLinksTests.appSource("App/AppLinksRead.swift")
        XCTAssertTrue(read.contains("guard let config = try? await client.iosAppConfig() else { return }\n        AppLinks.adopt(config.links)\n    }"))
        XCTAssertTrue(read.contains("private static let interval: TimeInterval = 10 * 60"))
        XCTAssertFalse(read.contains("config.flags") || read.contains("config.minimum"), "the links only")

        let help = try DocsLinksTests.appSource("Support/GetHelpView.swift")
        for part in ["static var site: URL { AppLinks.current.website }", "static var terms: URL { AppLinks.current.terms }",
                     "static var privacy: URL { AppLinks.current.privacy }", "static var supportEmail: String { AppLinks.current.supportEmail }",
                     "static var xHandle: String { AppLinks.current.xDisplay }", "static var x: URL? { AppLinks.current.x }",
                     "static var helpCenter: URL { DocsLinks.home.url }"] {
            XCTAssertTrue(help.contains(part), part)
        }
        for address in ["\"https://alliodesk.com", "\"team@alliodesk.com\"", "\"https://x.com/", "\"@alliodesk\"", "Text(verbatim: \"alliodesk.com"] {
            XCTAssertFalse(help.contains(address), "\(address): built into AppLinks, not Get Help")
        }
        let docs = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/DyorKit/Core/DocsLinks.swift"), encoding: .utf8)
        XCTAssertTrue(docs.contains("public static var base: String { AppLinks.current.docs }"))
    }
}
