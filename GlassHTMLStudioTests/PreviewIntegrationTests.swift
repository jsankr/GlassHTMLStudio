import XCTest
import WebKit
@testable import GlassHTMLStudio

/// Runs the real preview stack (scheme handler, content rules, JavaScript bridge) in WKWebView.
@MainActor
final class PreviewIntegrationTests: XCTestCase {
    private var tmp: URL!
    private var store: LibraryStore!
    private var coordinators: [PreviewWebView.Coordinator] = []

    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("preview-\(UUID().uuidString)", isDirectory: true)
        store = try LibraryStore(root: tmp.appendingPathComponent("Library"))
    }

    override func tearDown() async throws {
        coordinators = []
        try? FileManager.default.removeItem(at: tmp)
    }

    private func makeFolderDocument(_ files: [String: String], permissions: DocumentPermissions) throws -> DocumentMeta {
        let src = tmp.appendingPathComponent("src-\(UUID().uuidString)")
        for (path, text) in files {
            let url = src.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let meta = try store.importFolder(at: src).meta
        return try store.update(meta) { $0.permissions = permissions }
    }

    /// Loads the document and waits until the page sets a title other than "start".
    private func render(_ meta: DocumentMeta, overrides: [String: String] = [:], timeout: TimeInterval = 15) async throws -> String {
        let view = PreviewWebView(document: meta, store: store, overrides: overrides, settings: AppSettings(), reloadToken: UUID())
        let coordinator = view.makeCoordinator()
        coordinators.append(coordinator)
        let web = PreviewWebView.makeWebView(for: view, coordinator: coordinator)
        coordinator.load(reloadToken: view.reloadToken)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            if let title = web.title, !title.isEmpty, title != "start" { return title }
        }
        return web.title ?? ""
    }

    private let js = DocumentPermissions(allowJavaScript: true)

    func testFolderProjectLoadsRelativeCSSAndJavaScript() async throws {
        let meta = try makeFolderDocument([
            "index.html": "<html><head><title>start</title><link rel='stylesheet' href='css/site.css'></head><body><h1>Hi</h1><script src='js/app.js'></script></body></html>",
            "css/site.css": "h1 { color: rgb(255, 0, 0); }",
            "js/app.js": "document.title = getComputedStyle(document.querySelector('h1')).color;",
        ], permissions: js)
        let title = try await render(meta)
        XCTAssertEqual(title, "rgb(255, 0, 0)")
    }

    func testInlineScriptDoesNotRunWithJavaScriptOff() async throws {
        let meta = try makeFolderDocument(["index.html": "<title>original</title><script>document.title='script-ran'</script>"],
                                          permissions: DocumentPermissions())
        let title = try await render(meta)  // waits for the page to load (no short timeout: slower simulators flaked)
        XCTAssertEqual(title, "original")
    }

    func testUnsavedEditsAreServedToThePreview() async throws {
        let meta = try makeFolderDocument(["index.html": "<title>on disk</title>"], permissions: DocumentPermissions())
        let title = try await render(meta, overrides: ["index.html": "<title>unsaved edit</title>"])
        XCTAssertEqual(title, "unsaved edit")
    }

    func testMissingFilesReturn404AndOtherDocumentsAreUnreachable() async throws {
        let other = try makeFolderDocument(["index.html": "<title>secret</title>"], permissions: DocumentPermissions())
        let otherURL = DocumentURL.url(documentID: other.id, path: "index.html")!.absoluteString
        let meta = try makeFolderDocument(["index.html": """
            <title>start</title><script>
            Promise.all([
              fetch('missing.css').then(r => r.status),
              fetch('../../../etc/hosts').then(r => r.status, () => 'err'),
              fetch('\(otherURL)').then(r => r.text()).then(t => t.includes('secret') ? 'LEAK' : 'other-blocked', () => 'other-blocked'),
            ]).then(v => document.title = v.join(','));
            </script>
            """], permissions: js)
        let title = try await render(meta)
        let parts = title.split(separator: ",").map(String.init)
        XCTAssertEqual(parts.first, "404")
        XCTAssertNotEqual(parts.dropFirst().first, "200")
        XCTAssertEqual(parts.last, "other-blocked")
    }

    func testOfflineDocumentCannotLoadRemoteImages() async throws {
        let meta = try makeFolderDocument(["index.html": """
            <title>start</title>
            <img src="https://www.apple.com/favicon.ico" onload="document.title='leak'" onerror="document.title='blocked'">
            """], permissions: js)
        let title = try await render(meta)
        XCTAssertEqual(title, "blocked")
    }

    func testBridgeIsAvailableOnlyWithJavaScriptAndChecksPermissions() async throws {
        let meta = try makeFolderDocument(["index.html": """
            <title>start</title><script>
            GlassStudio.scheduleReminder({ title: 'x', delaySeconds: 60 })
              .then(() => document.title = 'scheduled', e => document.title = 'denied: ' + e.message);
            </script>
            """], permissions: js)
        let title = try await render(meta)
        XCTAssertTrue(title.hasPrefix("denied: Notifications are off"), title)
    }

    func testLocalFetchRefusesInternetAndOfflineDocuments() async throws {
        let script = """
            <title>start</title><script>
            GlassStudio.localFetch('https://example.com/').then(() => document.title = 'LEAK', e => document.title = 'denied: ' + e.message);
            </script>
            """
        let local = try makeFolderDocument(["index.html": script],
                                           permissions: DocumentPermissions(allowJavaScript: true, network: .localDevices))
        let localTitle = try await render(local)
        XCTAssertTrue(localTitle.hasPrefix("denied: localFetch may only reach devices on your local network"), localTitle)

        let offline = try makeFolderDocument(["index.html": script], permissions: js)
        let offlineTitle = try await render(offline)
        XCTAssertTrue(offlineTitle.hasPrefix("denied: Local device access is off"), offlineTitle)
    }

    func testByteRangeParsing() {
        XCTAssertEqual(DocumentSchemeHandler.byteRange("bytes=0-99", length: 1000), 0..<100)
        XCTAssertEqual(DocumentSchemeHandler.byteRange("bytes=900-", length: 1000), 900..<1000)
        XCTAssertEqual(DocumentSchemeHandler.byteRange("bytes=-100", length: 1000), 900..<1000)
        XCTAssertEqual(DocumentSchemeHandler.byteRange("bytes=0-5000", length: 1000), 0..<1000)
        XCTAssertNil(DocumentSchemeHandler.byteRange("bytes=2000-", length: 1000))
        XCTAssertNil(DocumentSchemeHandler.byteRange("bytes=0-1,5-6", length: 1000))
        XCTAssertNil(DocumentSchemeHandler.byteRange("items=0-1", length: 1000))
    }
}

@MainActor
final class LibraryModelTests: XCTestCase {
    private var tmp: URL!

    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("model-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: tmp) }

    func testPasteFavoriteSearchAndOpen() async throws {
        let model = LibraryModel(settings: AppSettings(), root: tmp)
        let doc = try XCTUnwrap(model.createFromPaste("<title>Thermostat</title><p>Set temperature</p>", name: nil))
        XCTAssertEqual(model.documents.map(\.name), ["Thermostat"])

        model.toggleFavorite(doc)
        XCTAssertEqual(model.favorites.map(\.id), [doc.id])

        let hits = await model.search("temperature", caseSensitive: false)
        XCTAssertEqual(hits.count, 1)

        model.openDocument(doc.id, jump: EditorJump(documentID: doc.id, file: "index.html", range: NSRange(location: 0, length: 1)))
        XCTAssertEqual(model.path, [doc.id])
        XCTAssertEqual(model.pendingJump?.file, "index.html")
    }

    func testImportItemsHandlesFilesAndFolders() async throws {
        let model = LibraryModel(settings: AppSettings(), root: tmp.appendingPathComponent("lib"))
        let src = tmp.appendingPathComponent("in")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Site/css"), withIntermediateDirectories: true)
        try Data("<p>a</p>".utf8).write(to: src.appendingPathComponent("a.html"))
        try Data("<p>s</p>".utf8).write(to: src.appendingPathComponent("Site/index.html"))
        try Data("p{}".utf8).write(to: src.appendingPathComponent("Site/css/x.css"))
        await model.importItems([src.appendingPathComponent("a.html"), src.appendingPathComponent("Site")])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(Set(model.documents.map(\.name)), ["a", "Site"])
        XCTAssertEqual(model.documents.first { $0.name == "Site" }?.isMultiFile, true)
    }

    func testDefaultPermissionsApplyToNewDocuments() throws {
        var settings = AppSettings()
        settings.defaultPermissions = DocumentPermissions(allowJavaScript: true, network: .localDevices)
        let model = LibraryModel(settings: settings, root: tmp)
        let doc = try XCTUnwrap(model.createBlank(name: "Panel"))
        XCTAssertEqual(doc.permissions, DocumentPermissions(allowJavaScript: true, network: .localDevices))
    }
}

final class ExternalURLValidationTests: XCTestCase {
    func testAcceptsOnlyHTTPSWithoutCredentials() {
        XCTAssertNotNil(ExternalBrowserView.validatedHTTPSURL(" https://example.com/index.html \n"))
        for s in ["http://example.com", "file:///etc/passwd", "javascript:alert(1)", "https://u:p@example.com", "https://", ""] {
            XCTAssertNil(ExternalBrowserView.validatedHTTPSURL(s), s)
        }
    }

    @MainActor
    func testChromeURLConversion() {
        XCTAssertEqual(DocumentScreen.chromeURL(for: URL(string: "https://example.com/a?b=1")!)?.absoluteString, "googlechromes://example.com/a?b=1")
        XCTAssertEqual(DocumentScreen.chromeURL(for: URL(string: "http://192.168.1.2/")!)?.absoluteString, "googlechrome://192.168.1.2/")
        XCTAssertNil(DocumentScreen.chromeURL(for: URL(string: "mailto:a@b.c")!))
    }
}
