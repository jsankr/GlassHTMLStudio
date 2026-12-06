import XCTest
#if SWIFT_PACKAGE
@testable import GlassCore
#else
@testable import GlassHTMLStudio
#endif

final class LocalNetworkHostTests: XCTestCase {
    func testLocalHosts() {
        for h in ["192.168.1.20", "10.0.0.1", "172.16.0.5", "172.31.255.255", "127.0.0.1", "169.254.10.1",
                  "localhost", "LOCALHOST", "thermostat.local", "hue-bridge.local.", "router.home.arpa", "nas.lan",
                  "boiler.internal", "nas", "[::1]", "fe80::1", "fe80::1%en0", "fd12:3456::1", "[fc00::2]", "api.localhost"] {
            XCTAssertTrue(LocalNetworkHost.isLocal(h), h)
        }
    }

    func testInternetAndTrickHosts() {
        for h in ["8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "example.com", "local.example.com",
                  "evil.com", "2001:db8::1", "::ffff:8.8.8.8", "0x08080808", "134744072", "010.0.0.1",
                  "192.168.1", "1.2.3.4.5", "", "bad host.local", "a_b.local"] {
            XCTAssertFalse(LocalNetworkHost.isLocal(h), h)
        }
    }

    func testURLChecks() {
        XCTAssertTrue(LocalNetworkHost.isLocal(url: URL(string: "http://192.168.0.10:8080/api")!))
        XCTAssertTrue(LocalNetworkHost.isLocal(url: URL(string: "ws://hub.local/socket")!))
        XCTAssertFalse(LocalNetworkHost.isLocal(url: URL(string: "http://user:pw@192.168.0.10/")!))
        XCTAssertFalse(LocalNetworkHost.isLocal(url: URL(string: "file:///etc/hosts")!))
        XCTAssertFalse(LocalNetworkHost.isLocal(url: URL(string: "https://example.com")!))
    }
}

final class ContentRulesTests: XCTestCase {
    private func rules(_ access: NetworkAccess) throws -> [[String: Any]] {
        let json = try XCTUnwrap(ContentRules.json(for: access))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
    }

    func testInternetHasNoRules() { XCTAssertNil(ContentRules.json(for: .internet)) }

    func testOfflineBlocksHTTPAndWebSockets() throws {
        let r = try rules(.offline)
        XCTAssertEqual(r.count, 2)
        XCTAssertTrue(r.allSatisfy { ($0["action"] as? [String: String])?["type"] == "block" })
    }

    func testLocalDevicesBlocksFirstThenAllowsLocal() throws {
        let r = try rules(.localDevices)
        XCTAssertEqual((r[0]["action"] as? [String: String])?["type"], "block")
        XCTAssertEqual((r.last?["action"] as? [String: String])?["type"], "ignore-previous-rules")
    }

    /// WebKit's rule syntax has no `|` or `{n}`; every filter must also be a valid regular expression.
    func testFiltersUseOnlyWebKitSupportedSyntax() throws {
        for access in [NetworkAccess.offline, .localDevices] {
            for rule in try rules(access) {
                let filter = try XCTUnwrap((rule["trigger"] as? [String: String])?["url-filter"])
                XCTAssertFalse(filter.contains("|"), filter)
                XCTAssertFalse(filter.contains("{"), filter)
                XCTAssertNoThrow(try NSRegularExpression(pattern: filter, options: [.caseInsensitive]))
            }
        }
    }

    /// The WebKit rules and the native host check must agree on what is local.
    func testRulePatternsAgreeWithHostCheck() throws {
        let regexes = try ContentRules.allowedLocalRegexes().map { try NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        func allowedByRules(_ s: String) -> Bool {
            regexes.contains { $0.firstMatch(in: s, range: NSRange(location: 0, length: NSString(string: s).length)) != nil }
        }
        let cases = ["http://192.168.1.4/", "https://10.1.2.3:8443/x", "http://172.20.0.1/", "http://localhost:3000/",
                     "http://thermo.local/", "ws://hub.home.arpa/s", "http://nas/", "http://[::1]:80/", "http://[fe80::1]/",
                     "http://[fd00::1]/", "http://8.8.8.8/", "https://example.com/", "http://172.32.0.1/",
                     "https://local.example.com/", "http://192.169.0.1/", "http://[2001:db8::1]/"]
        for c in cases {
            XCTAssertEqual(allowedByRules(c), LocalNetworkHost.isLocal(url: URL(string: c)!), c)
        }
    }
}

final class ReminderRequestTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testDelayReminder() throws {
        let r = try ReminderRequest.parse(["title": " Check heating ", "body": "Lower to 19°", "delaySeconds": 3600, "id": "heat-1"], now: now)
        XCTAssertEqual(r.title, "Check heating")
        XCTAssertEqual(r.fireDate, now.addingTimeInterval(3600))
        XCTAssertEqual(r.id, "heat-1")
        XCTAssertEqual(r.repeats, .none)
    }

    func testDateFormsAndRepeat() throws {
        let iso = try ReminderRequest.parse(["title": "t", "date": "2027-06-01T08:00:00Z", "repeats": "Daily"], now: now)
        XCTAssertEqual(iso.fireDate, ReminderRequest.parseISODate("2027-06-01T08:00:00Z"))
        XCTAssertEqual(iso.repeats, .daily)
        let ms = try ReminderRequest.parse(["title": "t", "date": (now.timeIntervalSince1970 + 60) * 1000], now: now)
        XCTAssertEqual(ms.fireDate.timeIntervalSince1970, now.timeIntervalSince1970 + 60, accuracy: 0.001)
        XCTAssertNotNil(ReminderRequest.parseISODate("2027-01-15T08:00:00.250+05:30"))
    }

    func testRejectsInvalidReminders() {
        let bad: [[String: Any]] = [
            ["delaySeconds": 10],
            ["title": "  ", "delaySeconds": 10],
            ["title": String(repeating: "x", count: 121), "delaySeconds": 10],
            ["title": "t", "body": String(repeating: "x", count: 1001), "delaySeconds": 10],
            ["title": "t"],
            ["title": "t", "delaySeconds": 0],
            ["title": "t", "delaySeconds": Double.infinity],
            ["title": "t", "date": "2020-01-01T00:00:00Z"],
            ["title": "t", "delaySeconds": 400 * 86400],
            ["title": "t", "delaySeconds": 5, "repeats": "hourly"],
            ["title": "t", "delaySeconds": 5, "id": "bad id!"],
            ["title": "t", "delaySeconds": 5, "id": String(repeating: "a", count: 65)],
        ]
        for p in bad { XCTAssertThrowsError(try ReminderRequest.parse(p, now: now), "\(p)") }
    }

    func testNotificationIdentifierRoundTrip() {
        let id = UUID()
        let ident = ReminderRequest.notificationIdentifier(documentID: id, reminderID: "a.b")
        XCTAssertEqual(ReminderRequest.documentID(fromNotificationIdentifier: ident), id)
        XCTAssertNil(ReminderRequest.documentID(fromNotificationIdentifier: "other.x.y"))
    }
}

final class LocalFetchRequestTests: XCTestCase {
    func testValidRequest() throws {
        let r = try LocalFetchRequest.parse(["url": "http://192.168.1.50/api/temp", "method": "post", "body": "{\"t\":21}",
                                             "headers": ["Content-Type": "application/json", "Host": "evil", "Cookie": "x"], "timeout": 99])
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.headers, ["Content-Type": "application/json"])
        XCTAssertEqual(r.body, Data("{\"t\":21}".utf8))
        XCTAssertEqual(r.timeout, 30)
    }

    func testRejectsInternetAndBadInput() {
        XCTAssertThrowsError(try LocalFetchRequest.parse(["url": "https://example.com/"])) {
            guard case .denied = $0 as? BridgeError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try LocalFetchRequest.parse(["url": "http://0x08080808/"]))
        XCTAssertThrowsError(try LocalFetchRequest.parse(["url": "file:///etc/passwd"]))
        XCTAssertThrowsError(try LocalFetchRequest.parse(["url": "http://nas.local/", "method": "TRACE"]))
        XCTAssertThrowsError(try LocalFetchRequest.parse(["url": "http://nas.local/", "body": "x"]), "GET with body")
        XCTAssertThrowsError(try LocalFetchRequest.parse(["url": "http://nas.local/", "headers": ["X": "a\r\nInjected: 1"]]))
    }

    func testRedirectsMustStayLocal() {
        XCTAssertTrue(LocalFetchRequest.allowsRedirect(to: URL(string: "http://10.0.0.2/login")))
        XCTAssertFalse(LocalFetchRequest.allowsRedirect(to: URL(string: "https://attacker.example/")))
        XCTAssertFalse(LocalFetchRequest.allowsRedirect(to: nil))
    }

    func testResponsePayload() {
        let p = LocalFetchRequest.responsePayload(status: 200, headers: ["Content-Type": "text/plain"], body: Data("ok".utf8), url: nil)
        XCTAssertEqual(p["body"] as? String, "ok")
        XCTAssertEqual(p["ok"] as? Bool, true)
        XCTAssertEqual((p["headers"] as? [String: String])?["content-type"], "text/plain")
        let bin = LocalFetchRequest.responsePayload(status: 500, headers: [:], body: Data([0xFF, 0xFE]), url: nil)
        XCTAssertEqual(bin["bodyBase64"] as? String, "//4=")
        XCTAssertEqual(bin["ok"] as? Bool, false)
    }
}

final class DocumentURLTests: XCTestCase {
    func testRoundTripWithSpacesAndUnicode() throws {
        let id = UUID()
        let url = try XCTUnwrap(DocumentURL.url(documentID: id, path: "img/my photo #1 ✓.png"))
        XCTAssertEqual(url.scheme, "glass-doc")
        let parsed = try XCTUnwrap(DocumentURL.parse(url))
        XCTAssertEqual(parsed.documentID, id)
        XCTAssertEqual(parsed.path, "img/my photo #1 ✓.png")
    }

    func testRelativeResolutionStaysInDocument() throws {
        let id = UUID()
        let page = try XCTUnwrap(DocumentURL.url(documentID: id, path: "pages/index.html"))
        let css = try XCTUnwrap(URL(string: "../css/site.css", relativeTo: page)?.absoluteURL)
        XCTAssertEqual(DocumentURL.parse(css)?.path, "css/site.css")
        XCTAssertNil(DocumentURL.parse(URL(string: "https://example.com/x")!))
        XCTAssertNil(DocumentURL.parse(URL(string: "glass-doc://not-a-uuid/x")!))
    }

    func testMIMETypes() {
        XCTAssertEqual(MIMEType.forPath("a/b.CSS"), "text/css")
        XCTAssertEqual(MIMEType.forPath("app.mjs"), "text/javascript")
        XCTAssertEqual(MIMEType.forPath("x.woff2"), "font/woff2")
        XCTAssertEqual(MIMEType.forPath("noext"), "application/octet-stream")
        XCTAssertTrue(MIMEType.isText("image/svg+xml"))
    }
}

final class TextSearchAndHighlightTests: XCTestCase {
    func testRangesAndReplace() {
        let text = "Café cafe CAFÉ café"
        XCTAssertEqual(TextSearch.ranges(of: "café", in: text, caseSensitive: false).count, 3)
        XCTAssertEqual(TextSearch.ranges(of: "café", in: text, caseSensitive: true).count, 1)
        let r = TextSearch.replaceAll("café", with: "tea", in: text, caseSensitive: false)
        XCTAssertEqual(r.text, "tea cafe tea tea")
        XCTAssertEqual(r.count, 3)
        XCTAssertEqual(TextSearch.replaceAll("zz", with: "y", in: text, caseSensitive: false).count, 0)
        XCTAssertEqual(TextSearch.ranges(of: "aa", in: "aaaa", caseSensitive: true).count, 2, "Non-overlapping")
    }

    func testLinesAndSnippets() {
        let text = "one\ntwo 😀 three\nfour"
        let starts = TextSearch.lineStarts(in: text)
        XCTAssertEqual(starts, [0, 4, 17])  // the emoji is two UTF-16 units
        let r = TextSearch.ranges(of: "three", in: text, caseSensitive: true)[0]
        let lc = TextSearch.lineAndColumn(of: r.location, lineStarts: starts)
        XCTAssertEqual(lc.line, 2)
        XCTAssertEqual(lc.column, 8)
        XCTAssertEqual(TextSearch.offset(ofLine: 3, lineStarts: starts), 17)
        XCTAssertEqual(TextSearch.offset(ofLine: 99, lineStarts: starts), 17)
        XCTAssertEqual(TextSearch.snippet(in: text, around: r), "two 😀 three")
        let long = String(repeating: "x", count: 100) + "needle" + String(repeating: "y", count: 100)
        let s = TextSearch.snippet(in: long, around: TextSearch.ranges(of: "needle", in: long, caseSensitive: true)[0], radius: 5)
        XCTAssertEqual(s, "…xxxxxneedleyyyyy…")
    }

    func testHTMLHighlighting() {
        let html = "<!doctype html><!-- note --><a href=\"x.html\" class='c'>Tom &amp; Jerry</a><script>const n = 1; // hi\n</script><style>body { color: red; }</style>"
        let tokens = SyntaxHighlighter.tokens(for: html, language: .html)
        let ns = NSString(string: html)
        func texts(_ k: SyntaxHighlighter.Kind) -> [String] { tokens.filter { $0.kind == k }.map { ns.substring(with: $0.range) } }
        XCTAssertTrue(texts(.doctype).contains("<!doctype html>"))
        XCTAssertTrue(texts(.comment).contains("<!-- note -->"))
        XCTAssertTrue(texts(.comment).contains("// hi"))
        XCTAssertTrue(texts(.tag).contains("<a"))
        XCTAssertEqual(Set(texts(.attribute)), ["href", "class"])
        XCTAssertTrue(texts(.string).contains { $0.contains("\"x.html\"") })
        XCTAssertTrue(texts(.entity).contains("&amp;"))
        XCTAssertTrue(texts(.keyword).contains("const"))
        XCTAssertTrue(texts(.property).contains("color"))
        XCTAssertTrue(SyntaxHighlighter.tokens(for: "plain", language: .plain).isEmpty)
        XCTAssertTrue(SyntaxHighlighter.tokens(for: String(repeating: "<a>", count: 200_000), language: .html).isEmpty, "Large files skip highlighting")
        XCTAssertEqual(SyntaxHighlighter.language(forFileName: "x/app.JS"), .javascript)
    }
}

final class SettingsTests: XCTestCase {
    func testDefaultsAreSafe() {
        let s = AppSettings()
        XCTAssertEqual(s.defaultPermissions, DocumentPermissions())
        XCTAssertEqual(s.externalLinks, .ask)
        XCTAssertEqual(s.pageZoom, 1.0)
        XCTAssertEqual(s.storage, .onDevice)
    }

    func testDecodingClampsAndFillsDefaults() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"pageZoom": 9, "externalLinks": "nonsense", "editorFontSize": 2}"#.utf8))
        XCTAssertEqual(s.pageZoom, 3.0)
        XCTAssertEqual(s.externalLinks, .ask)
        XCTAssertEqual(s.editorFontSize, 9)
        XCTAssertEqual(AppSettings.clampZoom(.nan), 1.0)
    }

    func testRemovedInAppLinkSettingFallsBackToAsk() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"externalLinks": "inApp"}"#.utf8))
        XCTAssertEqual(s.externalLinks, .ask)
        XCTAssertFalse(ExternalLinkBehavior.allCases.map(\.rawValue).contains("inApp"))
    }

    func testSaveAndLoadRoundTrip() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "glass-test-\(UUID())"))
        var s = AppSettings(); s.pageZoom = 1.5; s.externalLinks = .block; s.storage = .iCloud
        s.save(to: defaults)
        XCTAssertEqual(AppSettings.load(from: defaults), s)
    }
}

final class BridgeScriptTests: XCTestCase {
    func testScriptExposesExpectedAPI() {
        for name in ["scheduleReminder", "cancelReminder", "listReminders", "localFetch", BridgeScript.handlerName] {
            XCTAssertTrue(BridgeScript.source.contains(name), name)
        }
    }
}
