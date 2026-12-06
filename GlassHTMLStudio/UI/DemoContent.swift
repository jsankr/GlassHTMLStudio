#if DEBUG
import Foundation

/// Debug-only demo mode used to capture App Store–style screenshots in CI.
/// Launch with `-demoScreen <name>` (e.g. `xcrun simctl launch <udid> com.jsankr.glassstudio -demoScreen code`).
/// It uses a throwaway library in the temporary directory and never touches real documents.
enum DemoScreen: String {
    case library, preview, folder, code, search, settings, documentSettings
}

enum DemoContent {
    static var requestedScreen: DemoScreen? {
        UserDefaults.standard.string(forKey: "demoScreen").flatMap(DemoScreen.init(rawValue:))
    }

    /// Creates a fresh demo library and returns its root.
    static func makeLibrary() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DemoLibrary", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        guard let store = try? LibraryStore(root: root) else { return root }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("DemoStaging-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }

        func folder(_ name: String, _ files: [String: String]) -> DocumentMeta? {
            let dir = staging.appendingPathComponent(name)
            for (path, text) in files {
                let url = dir.appendingPathComponent(path)
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data(text.utf8).write(to: url)
            }
            return try? store.importFolder(at: dir).meta
        }

        _ = try? store.createFromPaste(recipe, name: "Masala Chai Recipe")
        _ = try? store.createBlank(name: "Meeting Notes")
        if let p = folder("Portfolio", ["index.html": portfolio, "css/site.css": portfolioCSS, "about.html": "<h1>About</h1>"]) {
            _ = try? store.update(p) { $0.permissions.allowJavaScript = false }
        }
        if let h = folder("Heating Panel", ["index.html": heatingHTML, "style.css": heatingCSS, "app.js": heatingJS]) {
            _ = try? store.update(h) {
                $0.isFavorite = true
                $0.permissions = DocumentPermissions(allowJavaScript: true, network: .localDevices, allowNotifications: true)
            }
        }
        if let w = try? store.createFromPaste(weather, name: "Weather Dashboard") {
            _ = try? store.update(w) { $0.isFavorite = true; $0.permissions.allowJavaScript = true }
        }
        return root
    }

    @MainActor
    static func apply(_ screen: DemoScreen, to model: LibraryModel) {
        model.reload()
        func doc(_ name: String) -> DocumentMeta? { model.documents.first { $0.name == name } }
        switch screen {
        case .library:
            break
        case .preview:
            if let d = doc("Weather Dashboard") { model.path = [d.id] }
        case .folder:
            if let d = doc("Portfolio") { model.path = [d.id] }
        case .code:
            if let d = doc("Heating Panel"), let store = model.store, let text = try? store.readText("app.js", in: d) {
                let range = (text as NSString).range(of: "localFetch")
                model.openDocument(d.id, jump: EditorJump(documentID: d.id, file: "app.js", range: range, query: "localFetch"))
            }
        case .search:
            model.requestedSheet = .search("temp")
        case .settings:
            model.requestedSheet = .settings
        case .documentSettings:
            if let d = doc("Heating Panel") { model.path = [d.id]; model.requestedSheet = .documentSettings }
        }
    }

    // MARK: Sample documents

    static let weather = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Weather Dashboard</title>
    <style>
    body{margin:0;font:16px -apple-system,system-ui;background:linear-gradient(160deg,#0f4c75,#3282b8 60%,#bbe1fa);color:#fff;min-height:100vh;padding:22px;box-sizing:border-box}
    h1{font-size:15px;letter-spacing:.12em;text-transform:uppercase;opacity:.8;margin:0}
    .now{display:flex;align-items:center;gap:14px;margin:14px 0 20px}.temp{font-size:68px;font-weight:200}
    .sun{width:58px;height:58px;border-radius:50%;background:radial-gradient(#ffe082,#ffb300);box-shadow:0 0 30px #ffca28}
    .card{background:rgba(255,255,255,.16);backdrop-filter:blur(12px);border:1px solid rgba(255,255,255,.25);border-radius:18px;padding:14px 16px;margin-bottom:12px}
    .row{display:flex;justify-content:space-between;padding:6px 0;border-bottom:1px solid rgba(255,255,255,.15)}.row:last-child{border:0}
    .grid{display:grid;grid-template-columns:1fr 1fr;gap:12px}.k{font-size:12px;opacity:.75;text-transform:uppercase}.v{font-size:24px;font-weight:600}
    </style></head><body>
    <h1>Chennai · Today</h1>
    <div class="now"><div class="sun"></div><div><div class="temp">31°</div><div>Sunny, light sea breeze</div></div></div>
    <div class="grid">
      <div class="card"><div class="k">Humidity</div><div class="v">68%</div></div>
      <div class="card"><div class="k">Wind</div><div class="v">14 km/h</div></div>
      <div class="card"><div class="k">UV index</div><div class="v">8</div></div>
      <div class="card"><div class="k">Feels like</div><div class="v">36°</div></div>
    </div>
    <div class="card">
      <div class="row"><span>Mon</span><span>☀️</span><span>32° / 25°</span></div>
      <div class="row"><span>Tue</span><span>⛅️</span><span>31° / 25°</span></div>
      <div class="row"><span>Wed</span><span>🌧</span><span>29° / 24°</span></div>
      <div class="row"><span>Thu</span><span>⛅️</span><span>30° / 24°</span></div>
    </div>
    <p style="font-size:12px;opacity:.7">Sample data · offline document</p>
    </body></html>
    """

    static let heatingHTML = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Heating Panel</title><link rel="stylesheet" href="style.css"></head><body>
    <h1>Heating Panel</h1>
    <section><h2>Living room</h2><div class="temp" id="temp">21.5°</div>
    <button id="read">Read thermostat</button><pre id="out">Ready</pre></section>
    <section><h2>Reminder</h2><button id="remind">Remind me in 1 hour</button><pre id="rem">–</pre></section>
    <script src="app.js"></script></body></html>
    """

    static let heatingCSS = """
    body { font: 16px system-ui; margin: 20px; background: #eef6f8; color: #12383b; }
    h1 { color: #086d70; }
    section { background: white; border-radius: 14px; padding: 14px 16px; margin: 14px 0; }
    .temp { font-size: 44px; font-weight: 300; }
    button { font: inherit; padding: 8px 14px; border: 0; border-radius: 10px; background: #086d70; color: white; }
    """

    static let heatingJS = """
    // Talks to a thermostat on the local network.
    const thermostat = 'http://192.168.1.40/api/status';
    const $ = (id) => document.getElementById(id);

    $('read').addEventListener('click', async () => {
      try {
        // Native request: local devices only, no CORS needed.
        const r = await GlassStudio.localFetch(thermostat, { timeout: 10 });
        const data = JSON.parse(r.body);
        $('temp').textContent = data.temperature.toFixed(1) + '°';
        $('out').textContent = `HTTP ${r.status} · target ${data.target}°`;
      } catch (e) {
        $('out').textContent = 'Error: ' + e.message;
      }
    });

    $('remind').addEventListener('click', async () => {
      const r = await GlassStudio.scheduleReminder({
        id: 'heating-check',
        title: 'Check the heating',
        body: 'Living room temperature check',
        delaySeconds: 3600,
      });
      $('rem').textContent = 'Scheduled for ' + new Date(r.fireDate).toLocaleTimeString();
    });
    """

    static let portfolio = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Portfolio</title><link rel="stylesheet" href="css/site.css"></head><body>
    <header><div class="logo">AK</div><nav><a href="index.html">Work</a><a href="about.html">About</a></nav></header>
    <h1>Design that feels<br><em>effortless.</em></h1>
    <p class="lede">Product designer crafting calm interfaces for mobile and the web.</p>
    <div class="tiles">
      <div class="tile t1"><span>Banking app</span></div><div class="tile t2"><span>Travel planner</span></div>
      <div class="tile t3"><span>Smart home</span></div><div class="tile t4"><span>Reading app</span></div>
    </div></body></html>
    """

    static let portfolioCSS = """
    body { margin: 0; padding: 22px; font: 16px Georgia, serif; background: #fbf7f2; color: #2b2622; }
    header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 28px; }
    .logo { width: 40px; height: 40px; border-radius: 12px; background: #2b2622; color: #fbf7f2; display: grid; place-items: center; font: 600 15px system-ui; }
    nav a { margin-left: 16px; color: #2b2622; font: 15px system-ui; text-decoration: none; }
    h1 { font-size: 38px; line-height: 1.1; margin: 0 0 12px; } em { color: #c2572b; }
    .lede { font: 16px/1.5 system-ui; color: #6b6158; }
    .tiles { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; margin-top: 22px; }
    .tile { height: 130px; border-radius: 18px; display: flex; align-items: flex-end; padding: 12px; color: white; font: 600 14px system-ui; }
    .t1 { background: linear-gradient(135deg, #c2572b, #e8a87c); } .t2 { background: linear-gradient(135deg, #41729f, #a7c5eb); }
    .t3 { background: linear-gradient(135deg, #3c6e47, #9dc88d); } .t4 { background: linear-gradient(135deg, #5d4a8a, #c3aed6); }
    """

    static let recipe = """
    <!doctype html><html><head><meta charset="utf-8"><title>Masala Chai</title></head><body>
    <h1>Masala Chai</h1><p>Simmer water with ginger, cardamom and cinnamon; add tea and milk at the right temperature.</p>
    <ul><li>2 cups water</li><li>1 cup milk</li><li>2 tsp tea</li></ul></body></html>
    """
}
#endif
