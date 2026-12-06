import SwiftUI
import UIKit
import WebKit

/// What happens when a document tries to leave itself (a link to a website, mailto:, tel: …).
enum ExternalNavigation {
    case ask(URL, canOpenInPreview: Bool)
    case blocked(URL, reason: String)
}

/// Renders a library document in an isolated, non-persistent WKWebView.
///
/// * Files are served from the document folder through the `glass-doc://` scheme, so multi-file
///   projects (CSS, JavaScript, images, fonts, other pages) work with relative paths.
/// * Network access follows the document's permission (offline / local devices / internet), enforced
///   with WebKit content-blocking rules that fail closed.
/// * JavaScript, notifications and local-device access are per-document permissions.
///
/// The parent recreates the view (via `.id`) when permissions change, because WebKit fixes scheme
/// handlers, scripts and content rules when the view is created.
@MainActor
struct PreviewWebView: UIViewRepresentable {
    let document: DocumentMeta
    let store: LibraryStore
    /// Unsaved editor text per relative path, served instead of the file on disk.
    let overrides: [String: String]
    let settings: AppSettings
    let reloadToken: UUID
    /// A link the user approved to open inside the preview; changing `approvedToken` loads it.
    var approvedURL: URL? = nil
    var approvedToken: UUID? = nil
    var onExternalNavigation: (ExternalNavigation) -> Void = { _ in }
    var onLoadFailure: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let web = Self.makeWebView(for: self, coordinator: context.coordinator)
        context.coordinator.load(reloadToken: reloadToken)
        return web
    }

    /// Builds the configured web view. Separate from `makeUIView` so tests can exercise the real setup.
    static func makeWebView(for view: PreviewWebView, coordinator: Coordinator) -> WKWebView {
        let document = view.document
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = document.permissions.allowJavaScript
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        config.ignoresViewportScaleLimits = view.settings.alwaysAllowPinchZoom
        config.allowsInlineMediaPlayback = true
        config.dataDetectorTypes = []
        config.setURLSchemeHandler(coordinator.schemeHandler, forURLScheme: DocumentURL.scheme)

        if document.permissions.allowJavaScript {
            let ucc = config.userContentController
            ucc.addUserScript(WKUserScript(source: BridgeScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            ucc.addScriptMessageHandler(coordinator.bridge, contentWorld: .page, name: BridgeScript.handlerName)
        }

        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: config)
        web.navigationDelegate = coordinator
        web.uiDelegate = coordinator
        web.isInspectable = false
        web.isOpaque = false
        web.backgroundColor = .white
        web.allowsLinkPreview = false
        web.pageZoom = AppSettings.clampZoom(view.settings.pageZoom)
        coordinator.webView = web
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        let zoom = AppSettings.clampZoom(settings.pageZoom)
        if abs(web.pageZoom - zoom) > 0.001 { web.pageZoom = zoom }
        context.coordinator.load(reloadToken: reloadToken)
        if let token = approvedToken, token != context.coordinator.approvedToken, let url = approvedURL {
            context.coordinator.approvedToken = token
            context.coordinator.loadApproved(url)
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        coordinator.schemeHandler.cancelAll()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: PreviewWebView
        weak var webView: WKWebView?
        let schemeHandler: DocumentSchemeHandler
        let bridge: BridgeHandler
        private var loadedToken: UUID?
        var approvedToken: UUID?
        /// Hosts the user chose to open inside the preview; later navigations there don't ask again.
        private var approvedHosts = Set<String>()

        init(parent: PreviewWebView) {
            self.parent = parent
            self.schemeHandler = DocumentSchemeHandler()
            self.bridge = BridgeHandler()
            super.init()
            schemeHandler.owner = self
            bridge.owner = self
        }

        var document: DocumentMeta { parent.document }

        func load(reloadToken: UUID) {
            guard loadedToken != reloadToken, let web = webView else { return }
            loadedToken = reloadToken
            let access = document.permissions.network
            guard let json = ContentRules.json(for: access) else {
                web.configuration.userContentController.removeAllContentRuleLists()
                loadEntry(in: web)
                return
            }
            Task { [weak self, weak web] in
                let list = try? await WKContentRuleListStore.default()
                    .compileContentRuleList(forIdentifier: ContentRules.identifier(for: access), encodedContentRuleList: json)
                guard let self, let web, self.loadedToken == reloadToken else { return }
                web.configuration.userContentController.removeAllContentRuleLists()
                if let list {
                    web.configuration.userContentController.add(list)
                    self.loadEntry(in: web)
                } else {
                    // Fail closed: never render a document without its network filter.
                    web.loadHTMLString("<p style='font:16px system-ui;padding:24px'>The network filter could not be prepared, so the preview was blocked.</p>", baseURL: nil)
                    self.parent.onLoadFailure("Network filter unavailable; preview blocked.")
                }
            }
        }

        private func loadEntry(in web: WKWebView) {
            guard let url = DocumentURL.url(documentID: document.id, path: document.entry) else { return }
            web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        }

        // MARK: Navigation policy

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            let scheme = url.scheme?.lowercased() ?? ""
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

            switch scheme {
            case DocumentURL.scheme:
                // Pages of this document only; never another document's files.
                return DocumentURL.parse(url)?.documentID == document.id ? .allow : .cancel
            case "about", "blob", "data":
                return isMainFrame && scheme == "data" ? .cancel : .allow
            case "http", "https":
                if !isMainFrame { return .allow }   // iframes: the content rules decide
                if let host = url.host?.lowercased(), approvedHosts.contains(host), canOpenInPreview(url) { return .allow }
                return handleExternal(url, userInitiated: navigationAction.navigationType == .linkActivated
                                      || navigationAction.navigationType == .formSubmitted)
            case "mailto", "tel", "sms", "facetime", "maps":
                guard isMainFrame else { return .cancel }
                return handleExternal(url, userInitiated: navigationAction.navigationType == .linkActivated)
            default:
                return .cancel
            }
        }

        private func handleExternal(_ url: URL, userInitiated: Bool) -> WKNavigationActionPolicy {
            let web = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            let openableHere = web && canOpenInPreview(url)
            switch parent.settings.externalLinks {
            case .block:
                parent.onExternalNavigation(.blocked(url, reason: "External links are blocked in Advanced Settings."))
                return .cancel
            case .systemBrowser where userInitiated:
                UIApplication.shared.open(url)
                return .cancel
            case .systemBrowser, .ask:
                // Scripted redirects are never opened without asking.
                parent.onExternalNavigation(.ask(url, canOpenInPreview: openableHere))
                return .cancel
            }
        }

        func networkAllows(_ url: URL) -> Bool {
            switch document.permissions.network {
            case .internet: return true
            case .localDevices: return LocalNetworkHost.isLocal(url: url)
            case .offline: return false
            }
        }

        /// Only pages of devices on the local network may replace the document in the preview, and
        /// only when the document is allowed to reach them. Websites always open outside the app.
        func canOpenInPreview(_ url: URL) -> Bool {
            LocalNetworkHost.isLocal(url: url) && networkAllows(url)
        }

        /// Opens a local device page the user approved in the "open link" dialog inside the preview.
        func loadApproved(_ url: URL) {
            guard canOpenInPreview(url) else { return }
            if let host = url.host?.lowercased() { approvedHosts.insert(host) }
            webView?.load(URLRequest(url: url))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }  // frame load interrupted by policy change
            parent.onLoadFailure(error.localizedDescription)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            loadedToken = nil
            load(reloadToken: parent.reloadToken)
        }

        // MARK: Windows and JavaScript dialogs

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // target="_blank" / window.open(): same document opens in place, anything else follows link rules.
            if let url = navigationAction.request.url {
                if DocumentURL.parse(url)?.documentID == document.id {
                    webView.load(navigationAction.request)
                } else if ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") {
                    if handleExternal(url, userInitiated: navigationAction.navigationType == .linkActivated) == .allow {
                        webView.load(navigationAction.request)
                    }
                }
            }
            return nil
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async {
            _ = await presentDialog(message: message, actions: [("OK", .default, true)])
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async -> Bool {
            await presentDialog(message: message, actions: [("Cancel", .cancel, false), ("OK", .default, true)]) ?? false
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo) async -> String? {
            guard let presenter = topViewController() else { return nil }
            return await withCheckedContinuation { continuation in
                let alert = UIAlertController(title: document.name, message: prompt, preferredStyle: .alert)
                alert.addTextField { $0.text = defaultText }
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: nil) })
                alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                    continuation.resume(returning: alert?.textFields?.first?.text ?? "")
                })
                presenter.present(alert, animated: true)
            }
        }

        private func presentDialog<T>(message: String, actions: [(String, UIAlertAction.Style, T)]) async -> T? {
            guard let presenter = topViewController() else { return nil }
            return await withCheckedContinuation { continuation in
                let alert = UIAlertController(title: document.name, message: String(message.prefix(2000)), preferredStyle: .alert)
                for (title, style, value) in actions {
                    alert.addAction(UIAlertAction(title: title, style: style) { _ in continuation.resume(returning: value) })
                }
                presenter.present(alert, animated: true)
            }
        }

        private func topViewController() -> UIViewController? {
            var top = webView?.window?.rootViewController
            while let presented = top?.presentedViewController { top = presented }
            return top
        }
    }
}

/// Serves a document's files to WebKit. Requests are limited to the document that owns the view;
/// path resolution in `LibraryStore` rejects `..`, absolute paths and symlinks leaving the folder.
@MainActor
final class DocumentSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var owner: PreviewWebView.Coordinator?
    private var active = Set<ObjectIdentifier>()

    func cancelAll() { active.removeAll() }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let key = ObjectIdentifier(task)
        active.insert(key)
        guard let owner, let url = task.request.url, let parsed = DocumentURL.parse(url),
              parsed.documentID == owner.document.id else {
            finish(task, key, status: 403, body: Data("Forbidden".utf8), mime: "text/plain", url: task.request.url)
            return
        }
        let document = owner.document
        let store = owner.parent.store
        let path = parsed.path.isEmpty ? document.entry : parsed.path
        let override = owner.parent.overrides[path]
        let rangeHeader = task.request.value(forHTTPHeaderField: "Range")
        let offline = document.permissions.network == .offline

        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Data, Error>
            if let override {
                result = .success(Data(override.utf8))
            } else {
                result = Result { try store.readData(path, in: document) }
            }
            await self?.complete(task, key, result: result, path: path, url: url, range: rangeHeader, offline: offline)
        }
    }

    private func complete(_ task: WKURLSchemeTask, _ key: ObjectIdentifier, result: Result<Data, Error>, path: String,
                          url: URL, range: String?, offline: Bool) {
        switch result {
        case .success(let data):
            finish(task, key, status: 200, body: data, mime: MIMEType.forPath(path), url: url, range: range, offline: offline)
        case .failure(let error):
            let status = (error as? LibraryError) == .unsafePath ? 403 : 404
            finish(task, key, status: status, body: Data("Not found: \(path)".utf8), mime: "text/plain", url: url)
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }

    private func finish(_ task: WKURLSchemeTask, _ key: ObjectIdentifier, status: Int, body: Data, mime: String, url: URL?,
                        range: String? = nil, offline: Bool = false) {
        guard active.contains(key) else { return }   // WebKit already stopped this task
        active.remove(key)
        let url = url ?? URL(string: "\(DocumentURL.scheme)://invalid/")!
        var payload = body
        var code = status
        var headers: [String: String] = [
            "Content-Type": MIMEType.isText(mime) ? "\(mime); charset=utf-8" : mime,
            "Cache-Control": "no-store",
            "Accept-Ranges": "bytes",
            "X-Content-Type-Options": "nosniff",
        ]
        if offline, mime == "text/html" || mime == "application/xhtml+xml" {
            // Defense in depth on top of the content rules: offline documents may load only their own files.
            headers["Content-Security-Policy"] = "default-src \(DocumentURL.scheme): data: blob: 'unsafe-inline' 'unsafe-eval'"
        }
        if status == 200, let range, let r = Self.byteRange(range, length: body.count) {
            payload = body.subdata(in: r)
            code = 206
            headers["Content-Range"] = "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(body.count)"
        }
        headers["Content-Length"] = String(payload.count)
        guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        task.didReceive(response)
        task.didReceive(payload)
        task.didFinish()
    }

    /// Parses a single `bytes=a-b`, `bytes=a-` or `bytes=-n` range (enough for audio/video playback).
    nonisolated static func byteRange(_ header: String, length: Int) -> Range<Int>? {
        guard length > 0, header.hasPrefix("bytes="), !header.contains(",") else { return nil }
        let spec = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard spec.count == 2 else { return nil }
        let start: Int, end: Int
        if spec[0].isEmpty {
            guard let n = Int(spec[1]), n > 0 else { return nil }
            start = max(0, length - n); end = length - 1
        } else {
            guard let s = Int(spec[0]), s < length else { return nil }
            start = s
            end = spec[1].isEmpty ? length - 1 : min(Int(spec[1]) ?? (length - 1), length - 1)
        }
        guard start <= end else { return nil }
        return start..<(end + 1)
    }
}

/// Receives `GlassStudio.*` calls from the page. Every call is re-checked against the document's
/// permissions and must come from the document's own main frame.
@MainActor
final class BridgeHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: PreviewWebView.Coordinator?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let owner else { return (nil, "The document is closed.") }
        let document = owner.document
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == DocumentURL.scheme,
              origin.host.lowercased() == document.id.uuidString.lowercased() else {
            return (nil, "GlassStudio is only available to the document itself.")
        }
        guard let body = message.body as? [String: Any], let action = body["action"] as? String else {
            return (nil, "Invalid request.")
        }
        do {
            return (try await handle(action, body, document: document), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private func handle(_ action: String, _ body: [String: Any], document: DocumentMeta) async throws -> Any {
        let permissions = document.permissions
        let iso = ISO8601DateFormatter()
        switch action {
        case "scheduleReminder", "cancelReminder", "listReminders":
            guard permissions.allowNotifications else {
                throw BridgeError.denied("Notifications are off for this document. Turn them on in Document Settings.")
            }
            if action == "scheduleReminder" {
                let request = try ReminderRequest.parse(body)
                let next = try await ReminderCenter.shared.schedule(request, for: document)
                return ["id": request.id, "fireDate": iso.string(from: next ?? request.fireDate)] as [String: Any]
            }
            if action == "cancelReminder" {
                guard let id = body["id"] as? String, !id.isEmpty else { throw BridgeError.invalid("Missing id.") }
                ReminderCenter.shared.cancel(reminderID: id, for: document.id)
                return true
            }
            return await ReminderCenter.shared.pending(for: document.id).map { p -> [String: Any] in
                ["id": p.id, "title": p.title, "body": p.body, "repeats": p.repeats,
                 "fireDate": p.nextFire.map { iso.string(from: $0) } ?? NSNull()]
            }
        case "localFetch":
            guard permissions.network != .offline else {
                throw BridgeError.denied("Local device access is off. Set Network to \"Local devices only\" in Document Settings.")
            }
            return try await LocalFetcher.perform(try LocalFetchRequest.parse(body))
        default:
            throw BridgeError.invalid("Unknown action \(action).")
        }
    }
}
