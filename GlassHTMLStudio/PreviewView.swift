import SwiftUI
import WebKit

struct PreviewView: UIViewRepresentable {
    let html: String
    let js: Bool
    let network: Bool
    let revision: UUID

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = js
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isInspectable = false
        web.isOpaque = false
        web.backgroundColor = .white
        context.coordinator.configure(web: web, html: html, js: js, network: network, revision: revision)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.configure(web: web, html: html, js: js, network: network, revision: revision)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private var lastRevision: UUID?
        private var networkEnabled = false
        private var jsEnabled = false
        private var ruleList: WKContentRuleList?

        func configure(web: WKWebView, html: String, js: Bool, network: Bool, revision: UUID) {
            guard lastRevision != revision else { return }
            lastRevision = revision
            networkEnabled = network
            jsEnabled = js
            web.configuration.defaultWebpagePreferences.allowsContentJavaScript = js
            web.configuration.userContentController.removeAllContentRuleLists()
            if !network {
                // WKContentRuleList blocks remote HTTP(S) resources, including scripts, images,
                // stylesheets, frames and fetch/XHR. Do not rely solely on navigation policy.
                let json = """
                [{"trigger":{"url-filter":"^https?://.*"},"action":{"type":"block"}}]
                """
                WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "BlockRemoteResources", encodedContentRuleList: json) { [weak self, weak web] list, error in
                    guard let self, let web, self.lastRevision == revision else { return }
                    if let list {
                        web.configuration.userContentController.add(list)
                        self.ruleList = list
                        web.loadHTMLString(html, baseURL: nil)
                    } else {
                        // Fail closed: do not render untrusted HTML if the network blocking rule fails.
                        web.loadHTMLString("<p>Offline security filter unavailable. Preview blocked.</p>", baseURL: nil)
                    }
                }
            } else {
                web.loadHTMLString(html, baseURL: nil)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     preferences: WKWebpagePreferences,
                     decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
            preferences.allowsContentJavaScript = jsEnabled
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow, preferences); return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "about" || scheme == "data" {
                decisionHandler(.allow, preferences); return
            }
            if (scheme == "https" || scheme == "http"), networkEnabled,
               navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel, preferences)
        }
    }
}
