import XCTest
import WebKit
@testable import GlassHTMLStudio

/// Exercises the real WKWebView configuration used by PreviewView to confirm that the
/// JavaScript toggle actually controls whether document scripts run.
@MainActor
final class PreviewSecurityTests: XCTestCase {
    private let html = """
    <!doctype html><html><head><title>original</title>
    <script>document.title = 'script-ran';</script></head><body>x</body></html>
    """

    private func renderTitle(js: Bool, network: Bool) async throws -> String? {
        let coordinator = PreviewView.Coordinator()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = js
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: config)
        web.navigationDelegate = coordinator
        coordinator.configure(web: web, html: html, js: js, network: network, revision: UUID())

        // Wait (up to 15 s) for the document to finish loading.
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            if !web.isLoading, let title = web.title, !title.isEmpty { break }
        }
        // Give any inline script a moment to run if it is allowed to.
        try await Task.sleep(nanoseconds: 300_000_000)
        return web.title
    }

    func testInlineScriptDoesNotRunWhenJavaScriptDisabled() async throws {
        let title = try await renderTitle(js: false, network: false)
        XCTAssertEqual(title, "original")
    }

    func testInlineScriptRunsWhenJavaScriptEnabled() async throws {
        let title = try await renderTitle(js: true, network: false)
        XCTAssertEqual(title, "script-ran")
    }

    func testOfflineModeStillRendersLocalDocument() async throws {
        // With network off the content-blocking rule must compile and the document must load
        // (the fail-closed placeholder has no <title>, so a title proves the real HTML rendered).
        let title = try await renderTitle(js: false, network: false)
        XCTAssertNotNil(title)
        XCTAssertFalse(title?.isEmpty ?? true)
    }
}
