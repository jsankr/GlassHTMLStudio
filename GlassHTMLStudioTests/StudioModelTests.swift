import XCTest
@testable import GlassHTMLStudio

@MainActor
final class StudioModelTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassHTMLStudioTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func write(_ data: Data, named name: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: Secure defaults

    func testJavaScriptAndNetworkAreOffByDefault() {
        let model = StudioModel()
        XCTAssertFalse(model.allowJS)
        XCTAssertFalse(model.allowNetwork)
        XCTAssertNil(model.error)
    }

    // MARK: Import

    func testImportValidUTF8HTMLReplacesSourceAndTitle() throws {
        let html = "<!doctype html><html><body><h1>Héllo ✓</h1></body></html>"
        let url = try write(Data(html.utf8), named: "page.html")
        let model = StudioModel()
        let before = model.refreshID

        model.importFile(url)

        XCTAssertNil(model.error)
        XCTAssertEqual(model.source, html)
        XCTAssertEqual(model.title, "page.html")
        XCTAssertNotEqual(model.refreshID, before, "Import should trigger a preview refresh")
        XCTAssertTrue(model.status.contains("page.html"))
    }

    func testImportRejectsFilesOverTwelveMegabytes() throws {
        let url = try write(Data(repeating: 0x61, count: 12 * 1024 * 1024 + 1), named: "big.html")
        let model = StudioModel()
        let original = model.source

        model.importFile(url)

        XCTAssertEqual(model.error, StudioError.tooLarge.errorDescription)
        XCTAssertEqual(model.source, original, "Rejected import must not change the document")
    }

    func testImportAcceptsFileExactlyAtLimit() throws {
        let url = try write(Data(repeating: 0x61, count: 12 * 1024 * 1024), named: "limit.html")
        let model = StudioModel()
        model.importFile(url)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.source.utf8.count, 12 * 1024 * 1024)
    }

    func testImportRejectsNonUTF8Content() throws {
        let url = try write(Data([0x3C, 0x70, 0x3E, 0xFF, 0xFE, 0xC3, 0x28]), named: "latin.html")
        let model = StudioModel()
        let original = model.source

        model.importFile(url)

        XCTAssertEqual(model.error, StudioError.invalidEncoding.errorDescription)
        XCTAssertEqual(model.source, original)
    }

    func testImportRejectsDirectory() throws {
        let dir = tempDir.appendingPathComponent("folder.html", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = StudioModel()

        model.importFile(dir)

        XCTAssertEqual(model.error, StudioError.invalidFile.errorDescription)
    }

    func testImportMissingFileReportsError() {
        let model = StudioModel()
        model.importFile(tempDir.appendingPathComponent("missing.html"))
        XCTAssertNotNil(model.error)
    }

    // MARK: Export

    func testSaveCopyWritesSourceWithHTMLExtension() throws {
        let model = StudioModel()
        model.title = "notes"
        model.source = "<p>exported</p>"

        let url = try XCTUnwrap(model.saveCopy())

        XCTAssertEqual(url.lastPathComponent, "notes.html")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "<p>exported</p>")
        XCTAssertNil(model.error)
    }

    func testSaveCopyKeepsExistingHtmAndHtmlExtensions() throws {
        let model = StudioModel()
        model.title = "Legacy.HTM"
        XCTAssertEqual(try XCTUnwrap(model.saveCopy()).lastPathComponent, "Legacy.HTM")
        model.title = "index.html"
        XCTAssertEqual(try XCTUnwrap(model.saveCopy()).lastPathComponent, "index.html")
    }

    func testSaveCopyCannotEscapeExportFolder() throws {
        let model = StudioModel()
        model.title = "../../../evil.html"

        let url = try XCTUnwrap(model.saveCopy())

        XCTAssertEqual(url.lastPathComponent, "evil.html")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "GlassHTMLExports")
    }

    func testSaveCopyUsesUntitledWhenTitleEmpty() throws {
        let model = StudioModel()
        model.title = ""
        XCTAssertEqual(try XCTUnwrap(model.saveCopy()).lastPathComponent, "Untitled.html")
    }

    // MARK: Preview status

    func testPreviewRefreshesAndReportsJavaScriptState() {
        let model = StudioModel()
        let before = model.refreshID
        model.preview()
        XCTAssertNotEqual(model.refreshID, before)
        XCTAssertEqual(model.status, "JavaScript disabled")
        model.allowJS = true
        model.preview()
        XCTAssertEqual(model.status, "JavaScript enabled for this document")
    }
}

final class ExternalURLValidationTests: XCTestCase {
    func testAcceptsHTTPSWithHost() {
        XCTAssertEqual(ExternalBrowserView.validatedHTTPSURL("  https://example.com/index.html \n")?.absoluteString,
                       "https://example.com/index.html")
        XCTAssertNotNil(ExternalBrowserView.validatedHTTPSURL("HTTPS://Example.com"))
    }

    func testRejectsNonHTTPSSchemes() {
        for s in ["http://example.com", "file:///etc/passwd", "javascript:alert(1)",
                  "data:text/html,<p>x</p>", "googlechromes://example.com", "ftp://example.com"] {
            XCTAssertNil(ExternalBrowserView.validatedHTTPSURL(s), s)
        }
    }

    func testRejectsEmbeddedCredentialsAndMissingHost() {
        XCTAssertNil(ExternalBrowserView.validatedHTTPSURL("https://user:pass@example.com"))
        XCTAssertNil(ExternalBrowserView.validatedHTTPSURL("https://user@example.com"))
        XCTAssertNil(ExternalBrowserView.validatedHTTPSURL("https://"))
        XCTAssertNil(ExternalBrowserView.validatedHTTPSURL(""))
        XCTAssertNil(ExternalBrowserView.validatedHTTPSURL("not a url"))
    }
}
