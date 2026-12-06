# Glass HTML Studio — iPhone/iPad HTML viewer and editor

SwiftUI + WKWebView app for opening, previewing and editing HTML on iOS. Original code (inspired by the use cases of HTML viewer apps, not a copy of any of them). Local, private, no tracking.

## Features

| Feature | What it does |
|---|---|
| **Open entire folders** | Import a whole project (HTML, CSS, JavaScript, images, fonts, other pages). Files are served through a per-document `glass-doc://` origin, so relative paths work. The entry page is the shallowest `index.html` (or the shallowest HTML file). |
| **Paste Code** | Create a document from the clipboard with the system Paste button (no paste prompt). The name comes from `<title>` when there is one. |
| **Unlimited files** | No cap on the number of documents. Import several files at once. |
| **iCloud Drive** | Keep the library on the device or in iCloud Drive. In iCloud, files sync to all devices and show in the Files app as *Glass HTML Studio*. HTML files or folders you drop there appear in the library automatically. Switching storage can move existing documents. |
| **Source Code View** | Editor with HTML/CSS/JS syntax highlighting, find (match case, next/previous, match count), replace and replace-all, go to line, line/column display, a coding key row, a file switcher for folder projects, save/discard. The preview shows unsaved edits. |
| **Local Devices** | A per-document network level: *Offline* (default), *Local devices only* (private IPs, `.local`, `.home.arpa`, `localhost`; the internet stays blocked) or *Internet*. `GlassStudio.localFetch()` lets a page call devices that don't send CORS headers, such as smart home hubs and heating controllers. |
| **Notifications** | Pages with JavaScript and reminders allowed can schedule local notifications with `GlassStudio.scheduleReminder()`. Tapping one opens the document. Reminders can be listed and cancelled per document. |
| **Favorites** | Star documents. Favorites appear at the top of the library. |
| **Search in HTML** | Search text across every HTML file in the library (optionally CSS/JS too). Results show file:line with context, and tapping one opens the editor at the match. |
| **Advanced Settings** | Page zoom (50–300%), always-allow pinch zoom, external link behaviour (ask / default browser / inside preview / block), editor font size, highlighting, and default permissions for new documents. |

Also: rename, delete, filter by name, share a page or a whole folder, "Open in Glass HTML Studio" from Files/Mail/Safari, JavaScript `alert`/`confirm`/`prompt`, and audio/video byte-range support.

## Security model

- Each document has its own permissions: **JavaScript off**, **network offline** and **reminders off** by default.
- Network levels are enforced with WebKit content-blocking rules compiled before the page loads. If compilation fails the preview is blocked (fail closed). Offline pages also get a Content-Security-Policy limiting them to their own files.
- The `glass-doc://` handler serves only the open document's folder. `..`, absolute paths, symlinks leaving the folder and the metadata file are refused. Another document's files return 403.
- The JavaScript bridge is injected only when JavaScript is on. It answers only the document's own main frame, and every call is re-checked against the document's permissions.
- `localFetch` accepts only local-network hosts (strict IPv4 parsing, so tricks like `0x08080808` are rejected), strips cookie/host headers, rejects header injection, follows redirects only while they stay local, and caps bodies at 1 MB in and 5 MB out.
- Previews use a non-persistent website data store. There are no accounts, analytics or telemetry.
- WebKit is not a separately audited sandbox. Only enable JavaScript or network access for documents you trust.

## JavaScript API (`window.GlassStudio`)

Available when the document's JavaScript is on. All calls return Promises.

```js
// Requires "Allow reminders"
await GlassStudio.scheduleReminder({ id: 'boiler', title: 'Boiler service', body: 'Check pressure',
                                     delaySeconds: 3600 /* or date: '2027-01-15T08:00:00Z' */, repeats: 'daily' /* 'weekly' or omit */ });
await GlassStudio.listReminders();        // [{ id, title, body, fireDate, repeats }]
await GlassStudio.cancelReminder('boiler');

// Requires network "Local devices only" or "Internet". Local addresses only.
const r = await GlassStudio.localFetch('http://192.168.1.40/api/status', { method: 'GET', headers: {}, timeout: 10 });
// r = { status, ok, headers, body | bodyBase64, url }
```

Limits: titles ≤ 120 characters, bodies ≤ 1000, at most one year ahead, 20 reminders per document and 60 in total. See `Examples/Heating Panel/index.html`.

## Project layout

```
GlassHTMLStudio/Core/   Platform-independent logic: library, search, network policy, bridge validation, highlighting
GlassHTMLStudio/UI/     SwiftUI screens, WKWebView preview + scheme handler + bridge, code editor, notifications
GlassHTMLStudio/App.swift
Tests/GlassCoreTests/   Core tests (run with `swift test` on macOS or Linux, and in Xcode)
GlassHTMLStudioTests/   iOS tests: real WKWebView integration (folders, JS toggle, offline blocking, bridge permissions)
project.yml             XcodeGen spec (Info.plist + entitlements are generated into Config/)
```

## Build and install on an iPhone

1. On a Mac with Xcode 16 or later, install [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and run `xcodegen generate` in this folder.
2. Open `GlassHTMLStudio.xcodeproj`. Signing is preset: team `59U2R33MN6`, bundle ID `com.glassstudio`, iCloud container `iCloud.com.glassstudio`. With automatic signing, Xcode registers the App ID and the iCloud container the first time you build to a device. If Apple says the bundle ID or container is taken, change `com.glassstudio` everywhere in `project.yml` (bundle ID, `NSUbiquitousContainers` and the entitlements) and run `xcodegen generate` again.
3. If iCloud doesn't turn on automatically, open the target's **Signing & Capabilities**, check that *iCloud → iCloud Documents* is ticked with `iCloud.com.glassstudio` selected, and press the refresh button under Containers.
4. Build and run on your iPhone (enable Developer Mode if asked). Other people's iPhones need TestFlight or the App Store.

Run the tests with `swift test` (core) and `xcodebuild test -scheme GlassHTMLStudio -destination 'platform=iOS Simulator,name=iPhone 16'` (everything), or let the GitHub Actions workflow run both.

## Known limitations

- Local-network access needs the user to approve iOS's Local Network prompt. A page's own `fetch()` to a device still needs CORS from the device, which is why `localFetch` exists.
- Unqualified host names (e.g. `http://nas/`) count as local and are resolved by your network's DNS.
- iCloud files that aren't downloaded are fetched when a document opens. When importing a folder from iCloud Drive, files that aren't downloaded may be skipped; the app says how many.
- No Git/FTP/SSH, autocompletion, JavaScript console or biometric lock.
