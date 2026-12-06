import SwiftUI
import UniformTypeIdentifiers
import WebKit

@main
struct GlassHTMLStudioApp: App {
    var body: some Scene {
        WindowGroup { StudioView() }
    }
}

@MainActor
final class StudioModel: ObservableObject {
    @Published var title = "Untitled.html"
    @Published var source = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><style>body{font:18px system-ui;padding:30px;background:#eef8f7;color:#12383b}button{padding:12px;border-radius:12px;background:#086d70;color:white;border:0}</style></head><body><h1>Welcome to Glass HTML Studio</h1><p>Import an HTML file from iCloud Drive, or edit this page.</p><button onclick="document.querySelector('p').textContent='JavaScript works!'">Test JavaScript</button></body></html>
    """
    @Published var allowJS = false
    @Published var allowNetwork = false
    @Published var error: String?
    @Published var refreshID = UUID()
    @Published var status = "Local preview • offline by default"
    @Published var rootURL: URL?
    @Published var currentURL: URL?
    private let maxBytes = 12 * 1024 * 1024
    var fileName: String { title.isEmpty ? "Untitled.html" : title }

    func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else { throw StudioError.invalidFile }
            guard (values.fileSize ?? 0) <= maxBytes else { throw StudioError.tooLarge }
            let data = try Data(contentsOf: url)
            guard data.count <= maxBytes, let text = String(data: data, encoding: .utf8) else { throw StudioError.invalidEncoding }
            source = text
            title = url.lastPathComponent
            currentURL = nil
            rootURL = nil
            status = "Imported \(title) • local copy"
            refreshID = UUID()
        } catch { self.error = error.localizedDescription }
    }

    func saveCopy() -> URL? {
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GlassHTMLExports", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let safeName = URL(fileURLWithPath: fileName).lastPathComponent
            let name = safeName.lowercased().hasSuffix(".html") || safeName.lowercased().hasSuffix(".htm") ? safeName : safeName + ".html"
            let target = folder.appendingPathComponent(name)
            try source.write(to: target, atomically: true, encoding: .utf8)
            return target
        } catch { self.error = error.localizedDescription; return nil }
    }
    func preview() { refreshID = UUID(); status = allowJS ? "JavaScript enabled for this document" : "JavaScript disabled" }
}

enum StudioError: LocalizedError {
    case invalidFile, tooLarge, invalidEncoding
    var errorDescription: String? {
        switch self {
        case .invalidFile: return "Select a regular HTML file."
        case .tooLarge: return "File exceeds the 12 MB safety limit."
        case .invalidEncoding: return "This version accepts UTF-8 HTML files."
        }
    }
}

struct StudioView: View {
    @StateObject private var model = StudioModel()
    @State private var importing = false
    @State private var mode: Mode = .preview
    @State private var showingSettings = false
    @State private var find = ""
    @State private var replace = ""
    @State private var exportURL: URL?
    @State private var showShare = false
    @State private var showBrowsers = false
    enum Mode: String, CaseIterable { case preview = "Preview", code = "Code" }
    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(red: 0.055, green: 0.14, blue: 0.2), Color(red: 0.11, green: 0.3, blue: 0.34)], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text.fill").foregroundStyle(.mint)
                        Text(model.title).lineLimit(1).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 4)
                        Label(model.allowNetwork ? "Online" : "Offline", systemImage: model.allowNetwork ? "network" : "lock.shield")
                            .font(.caption).foregroundStyle(model.allowNetwork ? .orange : .mint)
                    }.padding(12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    Picker("View", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    if mode == .preview {
                        PreviewView(html: model.source, js: model.allowJS, network: model.allowNetwork, revision: model.refreshID)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.15)))
                    } else {
                        VStack(spacing: 8) {
                            HStack {
                                TextField("Find text", text: $find).textInputAutocapitalization(.never).autocorrectionDisabled()
                                TextField("Replace with", text: $replace).textInputAutocapitalization(.never).autocorrectionDisabled()
                                Button("Replace all") { if !find.isEmpty { model.source = model.source.replacingOccurrences(of: find, with: replace) } }
                                    .disabled(find.isEmpty).buttonStyle(.bordered)
                            }.font(.caption).padding(8).background(.white, in: RoundedRectangle(cornerRadius: 12))
                            TextEditor(text: $model.source)
                                .font(.system(size: 13, design: .monospaced))
                                .autocorrectionDisabled().textInputAutocapitalization(.never)
                                .scrollContentBackground(.hidden).padding(10)
                                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
                    HStack {
                        Text(model.status).lineLimit(1).font(.caption).foregroundStyle(.white.opacity(0.8))
                        Spacer()
                        Button { model.preview(); mode = .preview } label: { Label("Run preview", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                    }
                }.padding(14)
            }
            .navigationTitle("Glass HTML Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { importing = true } label: { Label("Import", systemImage: "folder") } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { exportURL = model.saveCopy(); showShare = exportURL != nil } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Export HTML")
                    Button { showBrowsers = true } label: { Image(systemName: "safari") }.accessibilityLabel("Open in external browser")
                    Button { showingSettings = true } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("Security settings")
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.html, .plainText], allowsMultipleSelection: false) { result in
                switch result { case .success(let urls): if let url = urls.first { model.importFile(url) }; case .failure(let error): model.error = error.localizedDescription }
            }
            .sheet(isPresented: $showingSettings) { SettingsView(model: model) }
            .sheet(isPresented: $showBrowsers) { ExternalBrowserView(model: model) }
            .sheet(isPresented: $showShare) { if let exportURL { ShareSheet(items: [exportURL]) } }
            .alert("Unable to complete", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
        }.tint(.cyan)
    }
}

struct SettingsView: View {
    @ObservedObject var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Execution permissions") {
                    Toggle("Allow JavaScript", isOn: $model.allowJS)
                    Toggle("Allow network requests", isOn: $model.allowNetwork)
                    Text("Both are OFF by default. Enable only for HTML files you trust. Reload preview after changing a setting.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Privacy") {
                    Label("No accounts, analytics or telemetry in this project", systemImage: "hand.raised")
                    Label("Imported source remains in app memory until exported", systemImage: "lock.doc")
                    Text("This prototype does not guarantee complete containment of malicious HTML. Only open trusted files. External links require network permission and open outside the app.")
                        .font(.footnote)
                }
            }.navigationTitle("Security & Privacy")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.preview(); dismiss() } } }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}


struct ExternalBrowserView: View {
    @ObservedObject var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var publishedURL = ""
    @State private var notice = ""
    private var validated: URL? { Self.validatedHTTPSURL(publishedURL) }

    /// Accepts only absolute HTTPS URLs with a host and no embedded credentials.
    nonisolated static func validatedHTTPSURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Open in an external browser") {
                    Text("Safari, Chrome and Firefox cannot reliably open an app's private local HTML file directly. For full JavaScript support, first publish a trusted, non-sensitive HTML page to an HTTPS URL.")
                        .font(.subheadline)
                    TextField("https://your-site.example/index.html", text: $publishedURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Open website in default browser") {
                        if let url = validated { UIApplication.shared.open(url) }
                    }.disabled(validated == nil)
                    Button("Open website in Chrome") {
                        guard let url = validated else { return }
                        let chrome = url.absoluteString.replacingOccurrences(of: "https://", with: "googlechromes://")
                        if let deepLink = URL(string: chrome), UIApplication.shared.canOpenURL(deepLink) {
                            UIApplication.shared.open(deepLink)
                        } else { notice = "Chrome is not available through its URL scheme. Use the default-browser option or copy the link into Chrome." }
                    }.disabled(validated == nil)
                    Button("Copy website URL") {
                        if let url = validated { UIPasteboard.general.string = url.absoluteString; notice = "Link copied. Paste into Safari, Chrome or Firefox." }
                    }.disabled(validated == nil)
                    if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Local HTML file") {
                    Text("Use Export HTML in the main toolbar to share or save your edited file. iOS may not offer Safari or Chrome as a destination for local HTML attachments. This is an iOS limitation, not an app permission.")
                    Text("Publishing is never automatic. Do not upload private files to a public hosting service.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("External browsers")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
