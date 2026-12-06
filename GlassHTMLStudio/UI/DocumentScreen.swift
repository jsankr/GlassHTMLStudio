import SwiftUI
import UIKit

struct PendingLink: Equatable {
    let url: URL
    let canOpenInPreview: Bool
}

struct DocumentScreen: View {
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.scenePhase) private var scenePhase
    let documentID: UUID

    enum Mode: String, CaseIterable { case preview = "Preview", code = "Code" }

    @State private var meta: DocumentMeta?
    @State private var mode: Mode = .preview
    @State private var files: [String] = []
    @State private var currentFile = ""
    @State private var text = ""
    @State private var savedText = ""
    @State private var stashedEdits: [String: String] = [:]
    @State private var reloadToken = UUID()
    @State private var loadError: String?
    @State private var isLoading = true

    // Find & replace
    @State private var showFind = false
    @State private var query = ""
    @State private var replacement = ""
    @State private var caseSensitive = false
    @State private var matches: [NSRange] = []
    @State private var currentMatch: Int?
    @State private var jumpRange: NSRange?
    @State private var jumpToken: UUID?
    @State private var cursorLine = 1
    @State private var cursorColumn = 1
    @State private var showGoToLine = false
    @State private var goToLineText = ""

    // Sheets and dialogs
    @State private var showSettings = false
    @State private var showBrowsers = false
    @State private var shareItems: [URL] = []
    @State private var showShare = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var pendingLink: PendingLink?
    @State private var approvedURL: URL?
    @State private var approvedToken: UUID?
    @State private var banner: String?

    private var isDirty: Bool { text != savedText || !stashedEdits.isEmpty }

    /// Unsaved text served to the preview instead of the files on disk.
    private var previewOverrides: [String: String] {
        var o = stashedEdits
        if text != savedText, !currentFile.isEmpty { o[currentFile] = text }
        return o
    }

    var body: some View {
        Group {
            if let meta, let store = library.store {
                content(meta: meta, store: store)
            } else if isLoading {
                ProgressView("Opening…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Document unavailable", systemImage: "doc.questionmark",
                                       description: Text(loadError ?? "It may have been deleted or moved."))
            }
        }
        .background(GlassBackground())
        .navigationTitle(meta?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: documentID) { await open() }
        .onDisappear { saveAll() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveAll() } }
        .onChange(of: library.pendingJump) { _, jump in if let jump, jump.documentID == documentID, meta != nil { applyJump(jump) } }
        .onChange(of: library.requestedSheet, initial: true) { _, sheet in
            if sheet == .documentSettings { library.requestedSheet = nil; showSettings = true }
        }
    }

    @ViewBuilder
    private func content(meta: DocumentMeta, store: LibraryStore) -> some View {
        VStack(spacing: 10) {
            header(meta)
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { _, newMode in if newMode == .preview { reloadToken = UUID() } }

            if let banner {
                HStack(alignment: .top) {
                    Image(systemName: "info.circle")
                    Text(banner).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                    Button { self.banner = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Dismiss")
                }
                .padding(10)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }

            if mode == .preview {
                PreviewWebView(document: meta, store: store, overrides: previewOverrides, settings: library.settings,
                               reloadToken: reloadToken, approvedURL: approvedURL, approvedToken: approvedToken,
                               onExternalNavigation: handleExternal, onLoadFailure: { banner = $0 })
                    .id("\(meta.id)-\(meta.permissions.allowJavaScript)-\(meta.permissions.network.rawValue)-\(meta.permissions.allowNotifications)-\(library.settings.alwaysAllowPinchZoom)")
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.15)))
            } else {
                codePane(meta)
            }

            HStack(spacing: 10) {
                Text(statusText(meta)).lineLimit(1).font(.caption).foregroundStyle(.white.opacity(0.85))
                Spacer()
                if mode == .code && isDirty {
                    Button("Save") { saveAll() }.buttonStyle(.bordered).tint(.mint)
                }
                Button { reloadToken = UUID(); mode = .preview } label: { Label("Run", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .toolbar { toolbar(meta) }
        .sheet(isPresented: $showSettings) {
            DocumentSettingsSheet(meta: meta) { updated in
                if let saved = library.updatePermissions(meta, updated) { self.meta = saved; reloadToken = UUID() }
            }
        }
        .sheet(isPresented: $showBrowsers) { ExternalBrowserView() }
        .sheet(isPresented: $showShare) { ShareSheet(items: shareItems) }
        .alert("Rename", isPresented: $showRename) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                saveAll()
                library.rename(meta, to: renameText)
                self.meta = library.document(documentID)
            }
        }
        .alert("Go to line", isPresented: $showGoToLine) {
            TextField("Line number", text: $goToLineText).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Go") { goToLine() }
        }
        .confirmationDialog("Leave this document?", isPresented: Binding(get: { pendingLink != nil }, set: { if !$0 { pendingLink = nil } }),
                            titleVisibility: .visible, presenting: pendingLink) { link in
            Button("Open in default browser") { UIApplication.shared.open(link.url) }
            if let chrome = Self.chromeURL(for: link.url), UIApplication.shared.canOpenURL(chrome) {
                Button("Open in Chrome") { UIApplication.shared.open(chrome) }
            }
            if link.canOpenInPreview {
                Button("Open device page in preview") { approvedURL = link.url; approvedToken = UUID() }
            }
            Button("Copy link") { UIPasteboard.general.url = link.url }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text(link.url.absoluteString)
        }
    }

    private func header(_ meta: DocumentMeta) -> some View {
        HStack(spacing: 8) {
            Image(systemName: meta.isMultiFile ? "folder.fill" : "doc.text.fill").foregroundStyle(.mint)
            Text(meta.isMultiFile ? "\(meta.name) — \(meta.entry)" : meta.name)
                .lineLimit(1).font(.subheadline.weight(.semibold))
            Spacer(minLength: 4)
            PermissionBadges(permissions: meta.permissions)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func codePane(_ meta: DocumentMeta) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if files.count > 1 {
                    Menu {
                        ForEach(files, id: \.self) { file in
                            Button { switchTo(file) } label: {
                                Label(file + (stashedEdits[file] != nil || (file == currentFile && text != savedText) ? " •" : ""),
                                      systemImage: file == currentFile ? "checkmark" : "doc")
                            }
                        }
                    } label: {
                        Label(currentFile, systemImage: "doc.text").lineLimit(1).font(.caption.weight(.semibold))
                    }
                    .accessibilityLabel("Choose file to edit")
                } else {
                    Text(currentFile).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { withAnimation { showFind.toggle() } } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel("Find and replace")
                Button { goToLineText = ""; showGoToLine = true } label: { Image(systemName: "arrow.down.to.line") }
                    .accessibilityLabel("Go to line")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))

            if showFind { findBar }

            CodeEditorView(text: $text, fileName: currentFile, fontSize: CGFloat(library.settings.editorFontSize),
                           highlighting: library.settings.syntaxHighlighting, matches: matches, currentMatch: currentMatch,
                           jumpRange: jumpRange, jumpToken: jumpToken) { range in
                let lc = TextSearch.lineAndColumn(of: range.location, lineStarts: TextSearch.lineStarts(in: text))
                cursorLine = lc.line; cursorColumn = lc.column
            }
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .onChange(of: text) { _, _ in recomputeMatches(keepIndex: true) }
        }
    }

    private var findBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                TextField("Find", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit { step(1) }
                Text(matches.isEmpty ? (query.isEmpty ? "" : "0") : "\((currentMatch ?? 0) + 1)/\(matches.count)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { caseSensitive.toggle() } label: { Text("Aa").fontWeight(caseSensitive ? .bold : .regular) }
                    .buttonStyle(.bordered).tint(caseSensitive ? .cyan : .gray)
                    .accessibilityLabel(caseSensitive ? "Case sensitive on" : "Case sensitive off")
                Button { step(-1) } label: { Image(systemName: "chevron.up") }.disabled(matches.isEmpty).accessibilityLabel("Previous match")
                Button { step(1) } label: { Image(systemName: "chevron.down") }.disabled(matches.isEmpty).accessibilityLabel("Next match")
            }
            HStack(spacing: 6) {
                TextField("Replace with", text: $replacement)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Replace") { replaceCurrent() }.disabled(currentMatch == nil)
                Button("All") { replaceAll() }.disabled(matches.isEmpty)
            }
        }
        .font(.callout)
        .buttonStyle(.bordered)
        .padding(8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onChange(of: query) { _, _ in recomputeMatches(keepIndex: false) }
        .onChange(of: caseSensitive) { _, _ in recomputeMatches(keepIndex: false) }
    }

    @ToolbarContentBuilder
    private func toolbar(_ meta: DocumentMeta) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { library.toggleFavorite(meta); self.meta = library.document(documentID) } label: {
                Image(systemName: meta.isFavorite ? "star.fill" : "star")
            }
            .accessibilityLabel(meta.isFavorite ? "Remove from favorites" : "Add to favorites")

            Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel("Document settings")

            Menu {
                Button { share(entryOnly: true) } label: { Label(meta.isMultiFile ? "Share page" : "Share / Save to Files", systemImage: "square.and.arrow.up") }
                if meta.isMultiFile {
                    Button { share(entryOnly: false) } label: { Label("Share whole folder", systemImage: "folder") }
                }
                Button { showBrowsers = true } label: { Label("Open in external browser", systemImage: "safari") }
                Divider()
                Button { renameText = meta.name; showRename = true } label: { Label("Rename", systemImage: "pencil") }
                if isDirty {
                    Button(role: .destructive) { revert() } label: { Label("Discard unsaved changes", systemImage: "arrow.uturn.backward") }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .accessibilityLabel("More")
        }
    }

    private func statusText(_ meta: DocumentMeta) -> String {
        if mode == .code {
            return "Ln \(cursorLine), Col \(cursorColumn)" + (isDirty ? " • Edited" : " • Saved")
        }
        var parts = [meta.permissions.allowJavaScript ? "JavaScript on" : "JavaScript off", meta.permissions.network.title]
        if isDirty { parts.append("Unsaved edits shown") }
        return parts.joined(separator: " • ")
    }

    // MARK: Loading and saving

    private func open() async {
        isLoading = true
        defer { isLoading = false }
        library.reload()
        guard let m = library.document(documentID), let store = library.store else {
            loadError = "This document is no longer in the library."
            meta = nil
            return
        }
        await library.ensureDownloaded(m)
        meta = m
        files = store.editableFiles(in: m)
        library.markOpened(m)
        if currentFile.isEmpty || !files.contains(currentFile) { loadFile(files.first ?? m.entry) }
        if let jump = library.pendingJump, jump.documentID == documentID { applyJump(jump) }
    }

    private func loadFile(_ file: String) {
        guard let meta, let store = library.store else { return }
        do {
            let disk = try store.readText(file, in: meta)
            currentFile = file
            savedText = disk
            text = stashedEdits.removeValue(forKey: file) ?? disk
            loadError = nil
        } catch {
            banner = "\(file): \(error.localizedDescription)"
        }
        recomputeMatches(keepIndex: false)
    }

    private func switchTo(_ file: String) {
        guard file != currentFile else { return }
        if text != savedText { stashedEdits[currentFile] = text }
        loadFile(file)
    }

    private func saveAll() {
        guard var m = meta else { return }
        var edits = stashedEdits
        if text != savedText, !currentFile.isEmpty { edits[currentFile] = text }
        guard !edits.isEmpty else { return }
        for (file, content) in edits {
            guard let updated = library.save(content, file: file, in: m) else { return }
            m = updated
        }
        stashedEdits = [:]
        savedText = text
        meta = m
    }

    private func revert() {
        stashedEdits = [:]
        loadFile(currentFile)
        reloadToken = UUID()
    }

    private func share(entryOnly: Bool) {
        saveAll()
        guard let meta, let store = library.store else { return }
        let url = entryOnly ? (try? store.resolve(meta.entry, in: meta)) : store.folderURL(for: meta)
        guard let url else { return }
        shareItems = [url]
        showShare = true
    }

    // MARK: Find

    private func recomputeMatches(keepIndex: Bool) {
        matches = showFind || !query.isEmpty ? TextSearch.ranges(of: query, in: text, caseSensitive: caseSensitive, limit: 5000) : []
        if matches.isEmpty { currentMatch = nil }
        else if !keepIndex || (currentMatch ?? 0) >= matches.count { currentMatch = 0 }
    }

    private func step(_ delta: Int) {
        guard !matches.isEmpty else { return }
        let next = ((currentMatch ?? -1) + delta + matches.count) % matches.count
        currentMatch = next
        jumpRange = matches[next]
        jumpToken = UUID()
    }

    private func replaceCurrent() {
        guard let index = currentMatch, index < matches.count else { return }
        let ns = NSMutableString(string: text)
        ns.replaceCharacters(in: matches[index], with: replacement)
        text = String(ns)
        recomputeMatches(keepIndex: true)
        if let i = currentMatch, i < matches.count { jumpRange = matches[i]; jumpToken = UUID() }
    }

    private func replaceAll() {
        let result = TextSearch.replaceAll(query, with: replacement, in: text, caseSensitive: caseSensitive)
        text = result.text
        banner = "Replaced \(result.count) occurrence\(result.count == 1 ? "" : "s")."
        recomputeMatches(keepIndex: false)
    }

    private func goToLine() {
        guard let line = Int(goToLineText.trimmingCharacters(in: .whitespaces)) else { return }
        let offset = TextSearch.offset(ofLine: line, lineStarts: TextSearch.lineStarts(in: text))
        jumpRange = NSRange(location: offset, length: 0)
        jumpToken = UUID()
    }

    private func applyJump(_ jump: EditorJump) {
        library.pendingJump = nil
        mode = .code
        if jump.file != currentFile {
            if text != savedText { stashedEdits[currentFile] = text }
            loadFile(jump.file)
        }
        if let q = jump.query, !q.isEmpty {
            query = q
            caseSensitive = false
            showFind = true
            recomputeMatches(keepIndex: false)
            currentMatch = matches.firstIndex(of: jump.range) ?? currentMatch
        }
        jumpRange = jump.range
        jumpToken = UUID()
    }

    private func handleExternal(_ event: ExternalNavigation) {
        switch event {
        case .ask(let url, let canOpenInPreview): pendingLink = PendingLink(url: url, canOpenInPreview: canOpenInPreview)
        case .blocked(let url, let reason): banner = "\(reason) (\(url.host ?? url.absoluteString))"
        }
    }

    static func chromeURL(for url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.scheme = scheme == "https" ? "googlechromes" : "googlechrome"
        return c?.url
    }
}

struct PermissionBadges: View {
    let permissions: DocumentPermissions
    var body: some View {
        HStack(spacing: 6) {
            if permissions.allowJavaScript { Image(systemName: "curlybraces").foregroundStyle(.yellow).accessibilityLabel("JavaScript on") }
            if permissions.allowNotifications { Image(systemName: "bell.fill").foregroundStyle(.orange).accessibilityLabel("Notifications on") }
            switch permissions.network {
            case .offline: Label("Offline", systemImage: "lock.shield").foregroundStyle(.mint)
            case .localDevices: Label("Local", systemImage: "house").foregroundStyle(.cyan)
            case .internet: Label("Online", systemImage: "network").foregroundStyle(.orange)
            }
        }
        .font(.caption)
    }
}

/// Per-document permissions and the reminders the document has scheduled.
struct DocumentSettingsSheet: View {
    let meta: DocumentMeta
    var onSave: (DocumentPermissions) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var permissions: DocumentPermissions
    @State private var reminders: [ReminderCenter.Pending] = []

    init(meta: DocumentMeta, onSave: @escaping (DocumentPermissions) -> Void) {
        self.meta = meta
        self.onSave = onSave
        _permissions = State(initialValue: meta.permissions)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Allow JavaScript", isOn: $permissions.allowJavaScript)
                } header: { Text("Scripts") } footer: {
                    Text("Off by default. Turn on only for documents you trust. Inline and linked scripts in the document can then run.")
                }
                Section {
                    Picker("Network", selection: $permissions.network) {
                        ForEach(NetworkAccess.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text("Network") } footer: {
                    Text(permissions.network.detail + (permissions.network == .localDevices
                        ? " With JavaScript on, the page can also call GlassStudio.localFetch() to reach devices that don't send CORS headers. iOS asks once for Local Network permission."
                        : ""))
                }
                Section {
                    Toggle("Allow reminders", isOn: $permissions.allowNotifications)
                        .disabled(!permissions.allowJavaScript)
                    if reminders.isEmpty {
                        Text("No reminders scheduled").foregroundStyle(.secondary)
                    } else {
                        ForEach(reminders) { r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title).font(.body.weight(.semibold))
                                if !r.body.isEmpty { Text(r.body).font(.caption).foregroundStyle(.secondary) }
                                if let next = r.nextFire {
                                    Text((r.repeats ? "Repeats • next " : "") + next.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("Cancel", role: .destructive) {
                                    ReminderCenter.shared.cancel(reminderID: r.id, for: meta.id)
                                    reminders.removeAll { $0.id == r.id }
                                }
                            }
                        }
                        Button("Cancel all reminders", role: .destructive) {
                            Task { await ReminderCenter.shared.cancelAll(for: meta.id); reminders = [] }
                        }
                    }
                } header: { Text("Notifications") } footer: {
                    Text("Needs JavaScript. The page schedules reminders with GlassStudio.scheduleReminder({ title, body, delaySeconds | date, repeats }). Tapping a reminder opens this document.")
                }
                .onChange(of: permissions.allowJavaScript) { _, on in if !on { permissions.allowNotifications = false } }
            }
            .navigationTitle("Document Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if permissions != meta.permissions { onSave(permissions) }
                        dismiss()
                    }
                }
            }
            .task { reminders = await ReminderCenter.shared.pending(for: meta.id) }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct GlassBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.055, green: 0.14, blue: 0.2), Color(red: 0.11, green: 0.3, blue: 0.34)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
    }
}
