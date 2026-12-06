# Glass HTML Studio — iPhone/iPad native app source

A SwiftUI + WKWebView prototype inspired by the **use cases** of HTML Viewer apps and code editors. Original code, not a copy of Sitecase or Textastic.

## Included now
- Import UTF-8 `.html`/`.htm` from Files or iCloud Drive via system file picker, security-scoped access released immediately after reading.
- Native HTML/CSS preview in an ephemeral `WKWebView`.
- Explicit JavaScript toggle, **off by default**.
- Remote network blocking with WebKit content rules, **off by default**. Fail closed if rule compilation fails.
- Source editor with find and replace-all, plus manual preview refresh.
- Export edited HTML via iOS Share Sheet / Save to Files.
- External browser panel: paste a **published HTTPS URL** and open it in the default browser, try Chrome through its URL scheme, or copy it for Firefox/Safari. The app never uploads HTML automatically.
- Share/export the local HTML file using the iOS Share Sheet; direct local-file opening in Safari/Chrome is **not guaranteed or implemented**.
- Dark glass UI, adaptive layout, no custom telemetry or accounts.

## Build and install on an iPhone
1. On a **Mac**, install the current Xcode version compatible with your iOS SDK.
2. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen), then run `xcodegen generate` in this folder to create `GlassHTMLStudio.xcodeproj`.
3. Open the generated project in Xcode. In **Signing & Capabilities**, change the example bundle identifier to a unique one and choose your Apple development team.
4. Connect your iPhone (or select an available simulator), build and run. Enable Developer Mode on the iPhone if prompted.
5. In the app, tap Import → Files → iCloud Drive → choose your HTML file. For trusted interactive documents, enable JavaScript in Security & Privacy and tap Run preview.
6. To install on **other iPhones**, distribute a signed build via TestFlight or the App Store, subject to Apple's developer requirements. A ZIP or HTML file cannot install an iOS native app.

## Security boundaries and current limitations
- The HTML renderer is Apple's WebKit. It is **not** a separately audited secure sandbox and should not be used for hostile HTML. Opening malicious documents still carries risk.
- No remote file upload, server, or app analytics is included. Enabling network access lets document content make network requests; review documents before enabling.
- External browser buttons require a **hosted HTTPS page**, not a local iCloud file. Chrome URL-scheme handling requires device testing. Firefox is supported via copy/paste of the HTTPS URL; no direct Firefox deep-link integration.
- HTML is rendered using `loadHTMLString` with no base URL: **relative CSS, JS, image files and multi-file projects are not yet supported**. This is a single-file HTML MVP.
- Source editing is plain-text, **not syntax-highlighted**, and no SSH/SFTP, Git, tabs, file tree, code completion, JavaScript console, project folders, PDF export, encryption-at-rest beyond platform protections, biometric lock, or cloud sync is implemented.
- Files are loaded into app memory, and exports are written to a temporary app directory. No persistent document library yet.
- The network blocker uses `WKContentRuleList` and navigation policy; this is a defense-in-depth feature, not a guarantee against all network activity or OS-level exploits.
- JavaScript is disabled by default. Enabling JavaScript on a document means its inline scripts can run.
- Tested: generated source files and archive structure. **Not compiled, installed or tested on an iPhone/iOS 27** because this environment does not have Xcode or an Apple signing identity.

## Recommended next engineering milestones
1. Import complete project folders with scoped directory access and resource isolation.
2. Syntax highlighting, diagnostics, autocomplete, multi-tab editor and JS console.
3. Stronger per-document permission profiles, CSP, URL/domain allowlisting, audit and regression tests.
4. Optional local biometric lock and encrypted document vault, tested on device.
5. Xcode UI tests, accessibility and security assessment, TestFlight beta, App Store review.

## Reference documentation
- [Apple WKWebView file loading](https://developer.apple.com/documentation/webkit/wkwebview/loadfileurl(_:allowingreadaccessto:))
- [Apple file importer](https://developer.apple.com/documentation/swiftui/view/fileimporter(ispresented:allowedcontenttypes:oncompletion:))
- [Apple WebKit JavaScript preferences](https://developer.apple.com/documentation/webkit/wkwebpagepreferences/allowscontentjavascript)
