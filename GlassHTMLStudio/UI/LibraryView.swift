import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryModel

    enum ImportKind { case files, folder }

    @State private var importKind: ImportKind = .files
    @State private var showImporter = false
    @State private var showPaste = false
    @State private var showSearch = false
    @State private var searchQuery = ""
    @State private var showSettings = false
    @State private var showNew = false
    @State private var newName = ""
    @State private var filter = ""
    @State private var renaming: DocumentMeta?
    @State private var renameText = ""
    @State private var deleting: DocumentMeta?

    private var filtered: [DocumentMeta] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? library.documents : library.documents.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    // The screen is assembled in stages so the compiler type-checks each part separately
    // (as one expression, Xcode 26 gave up on it: "unable to type-check in reasonable time").
    var body: some View {
        withAlerts(withSheets(navigation))
    }

    private var navigation: some View {
        NavigationStack(path: $library.path) {
            documentList
                .scrollContentBackground(.hidden)
                .background(GlassBackground())
                .searchable(text: $filter, prompt: "Filter by name")
                .navigationTitle("Glass HTML Studio")
                .navigationDestination(for: UUID.self) { DocumentScreen(documentID: $0) }
                .toolbar { toolbar }
                .refreshable { library.reload() }
                .overlay { busyOverlay }
        }
        .tint(.cyan)
    }

    private var documentList: some View {
        List {
            if library.documents.isEmpty {
                emptyState.listRowBackground(Color.clear)
            } else {
                documentSections
            }
        }
    }

    @ViewBuilder
    private var documentSections: some View {
        let docs = filtered
        let favorites = docs.filter(\.isFavorite)
        if !favorites.isEmpty {
            Section("Favorites") { ForEach(favorites) { row($0) } }
        }
        Section {
            ForEach(docs) { row($0) }
        } header: {
            Text(docs.count == 1 ? "1 document" : "\(docs.count) documents")
        } footer: {
            Text(storageFooter)
        }
    }

    private var storageFooter: String {
        let place = library.activeLocation == .iCloud ? "in iCloud Drive" : "on this device"
        return "Stored \(place) • Local • Private • No tracking"
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if library.isBusy {
            ProgressView()
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private var importTypes: [UTType] {
        importKind == .folder ? [.folder] : [.html, .xml, .plainText, .svg]
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls): Task { await library.importItems(urls) }
        case .failure(let error): library.errorMessage = error.localizedDescription
        }
    }

    private func handleRequestedSheet(_ sheet: AppSheet?) {
        switch sheet {
        case .search(let q): searchQuery = q; showSearch = true; library.requestedSheet = nil
        case .settings: showSettings = true; library.requestedSheet = nil
        default: break   // .documentSettings is handled by the open document
        }
    }

    private func withSheets<Content: View>(_ content: Content) -> some View {
        content
            .fileImporter(isPresented: $showImporter, allowedContentTypes: importTypes,
                          allowsMultipleSelection: importKind == .files, onCompletion: handleImport)
            .sheet(isPresented: $showPaste) { PasteCodeView() }
            .sheet(isPresented: $showSearch) { SearchScreen(initialQuery: searchQuery) }
            .sheet(isPresented: $showSettings) { SettingsScreen() }
            .onChange(of: library.requestedSheet, initial: true) { _, sheet in handleRequestedSheet(sheet) }
    }

    // MARK: Alerts

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }
    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
    private var hasError: Binding<Bool> {
        Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })
    }
    private var hasNotice: Binding<Bool> {
        Binding(get: { library.notice != nil }, set: { if !$0 { library.notice = nil } })
    }

    private func withAlerts<Content: View>(_ content: Content) -> some View {
        content
            .alert("New document", isPresented: $showNew) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create") { createBlank() }
            }
            .alert("Rename", isPresented: isRenaming) {
                TextField("Name", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { if let r = renaming { library.rename(r, to: renameText) } }
            }
            .confirmationDialog("Delete this document?", isPresented: isDeleting, titleVisibility: .visible, presenting: deleting) { doc in
                Button("Delete \(doc.name)", role: .destructive) { library.delete(doc) }
            } message: { doc in
                Text(doc.isMultiFile ? "The folder and all its files will be removed from the library." : "The file will be removed from the library.")
            }
            .alert("Unable to complete", isPresented: hasError) {
                Button("OK") { library.errorMessage = nil }
            } message: { Text(library.errorMessage ?? "") }
            .alert("Note", isPresented: hasNotice) {
                Button("OK") { library.notice = nil }
            } message: { Text(library.notice ?? "") }
    }

    private func createBlank() {
        if let m = library.createBlank(name: newName) { library.path = [m.id] }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { searchQuery = ""; showSearch = true } label: { Image(systemName: "text.magnifyingglass") }.accessibilityLabel("Search in HTML")
            addMenu
        }
    }

    private var addMenu: some View {
        Menu {
            Button { importKind = .files; showImporter = true } label: { Label("Import HTML files", systemImage: "doc.badge.plus") }
            Button { importKind = .folder; showImporter = true } label: { Label("Open entire folder", systemImage: "folder.badge.plus") }
            Button { showPaste = true } label: { Label("Paste code", systemImage: "doc.on.clipboard") }
            Button { newName = ""; showNew = true } label: { Label("New blank document", systemImage: "square.and.pencil") }
        } label: { Image(systemName: "plus.circle.fill").font(.title3) }
        .accessibilityLabel("Add")
    }

    private func row(_ doc: DocumentMeta) -> some View {
        NavigationLink(value: doc.id) {
            HStack(spacing: 12) {
                Image(systemName: doc.isMultiFile ? "folder.fill" : (doc.origin == .paste ? "doc.on.clipboard.fill" : "doc.text.fill"))
                    .font(.title3).foregroundStyle(.mint).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(doc.name).font(.body.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(doc.isMultiFile ? doc.entry : subtitle(doc))
                        Text("•")
                        Text(doc.modified, style: .relative)
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if doc.isFavorite { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption).accessibilityLabel("Favorite") }
            }
        }
        .swipeActions(edge: .leading) {
            Button { library.toggleFavorite(doc) } label: {
                Label(doc.isFavorite ? "Unfavorite" : "Favorite", systemImage: doc.isFavorite ? "star.slash" : "star")
            }.tint(.yellow)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deleting = doc } label: { Label("Delete", systemImage: "trash") }
        }
        .contextMenu {
            Button { library.toggleFavorite(doc) } label: { Label(doc.isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: "star") }
            Button { renameText = doc.name; renaming = doc } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { deleting = doc } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func subtitle(_ doc: DocumentMeta) -> String {
        switch doc.origin {
        case .paste: return "Pasted"
        case .blank: return "New"
        default: return doc.entry
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.richtext").font(.system(size: 44)).foregroundStyle(.mint)
            Text("No documents yet").font(.title3.weight(.semibold))
            Text("Import HTML files or a whole folder from iCloud Drive or Files, or paste code from the clipboard.")
                .font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
            VStack(spacing: 8) {
                Button { importKind = .files; showImporter = true } label: { Label("Import HTML files", systemImage: "doc.badge.plus").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button { importKind = .folder; showImporter = true } label: { Label("Open entire folder", systemImage: "folder.badge.plus").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { showPaste = true } label: { Label("Paste code", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 6)
        }
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity)
    }
}

/// "Paste Code": HTML straight from the clipboard. Uses PasteButton, so iOS doesn't show a paste prompt.
struct PasteCodeView: View {
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var html = ""
    @State private var name = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { html = first }
                    }
                    .buttonBorderShape(.capsule)
                    Spacer()
                    if !html.isEmpty { Button("Clear") { html = "" } }
                }
                TextField("Name (optional — uses the page <title>)", text: $name)
                    .textFieldStyle(.roundedBorder)
                TextEditor(text: $html)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topLeading) {
                        if html.isEmpty {
                            Text("Tap Paste, or type / paste HTML here").foregroundStyle(.secondary).padding(16).allowsHitTesting(false)
                        }
                    }
                Text(Int64(html.utf8.count).formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle("Paste Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        if let m = library.createFromPaste(html, name: name) {
                            dismiss()
                            library.path = [m.id]
                        }
                    }
                    .disabled(html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// "Search in HTML": finds text across every document in the library.
struct SearchScreen: View {
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var caseSensitive = false
    @State private var hits: [SearchHit] = []

    init(initialQuery: String = "") { _query = State(initialValue: initialQuery) }
    @State private var searching = false

    private var grouped: [(UUID, String, [SearchHit])] {
        var order: [UUID] = []
        var map: [UUID: [SearchHit]] = [:]
        for h in hits {
            if map[h.documentID] == nil { order.append(h.documentID) }
            map[h.documentID, default: []].append(h)
        }
        return order.map { ($0, map[$0]![0].documentName, map[$0]!) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Match case", isOn: $caseSensitive)
                    Toggle("Include CSS and JavaScript files", isOn: $library.settings.searchIncludesCSSAndJS)
                }
                if !query.isEmpty && !searching && hits.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                ForEach(grouped, id: \.0) { group in
                    Section("\(group.1) — \(group.2.count) match\(group.2.count == 1 ? "" : "es")") {
                        ForEach(group.2) { hit in
                            Button { open(hit) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(hit.file):\(hit.line)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    highlighted(hit.snippet).font(.callout.monospaced()).lineLimit(2)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
                if hits.count >= 500 {
                    Text("Showing the first 500 matches. Refine your search for more.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .overlay { if searching { ProgressView() } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find text in HTML files")
            .navigationTitle("Search in HTML")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: "\(query)|\(caseSensitive)|\(library.settings.searchIncludesCSSAndJS)") {
                let q = query
                guard !q.isEmpty else { hits = []; return }
                try? await Task.sleep(nanoseconds: 300_000_000)   // debounce typing
                guard !Task.isCancelled else { return }
                searching = true
                let result = await library.search(q, caseSensitive: caseSensitive)
                if !Task.isCancelled { hits = result }
                searching = false
            }
        }
    }

    private func highlighted(_ snippet: String) -> Text {
        guard let r = snippet.range(of: query, options: caseSensitive ? [] : [.caseInsensitive]) else { return Text(snippet) }
        return Text(snippet[..<r.lowerBound]) + Text(snippet[r]).bold().foregroundColor(.orange) + Text(snippet[r.upperBound...])
    }

    private func open(_ hit: SearchHit) {
        dismiss()
        library.openDocument(hit.documentID, jump: EditorJump(documentID: hit.documentID, file: hit.file,
                                                               range: NSRange(location: hit.location, length: hit.length), query: query))
    }
}
