import Foundation
import SwiftUI

/// Where the code editor should jump when a document opens from "Search in HTML".
struct EditorJump: Equatable {
    let documentID: UUID
    let file: String
    let range: NSRange
    /// When set, the editor opens its find bar with this text so every match is highlighted.
    var query: String? = nil
}

/// A sheet another part of the app asks to show (e.g. demo mode, deep links).
enum AppSheet: Equatable {
    case search(String), settings, documentSettings
}

/// App-wide state: the document library, settings, storage location and navigation.
@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var documents: [DocumentMeta] = []
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            store?.defaultPermissions = settings.defaultPermissions
        }
    }
    @Published var path: [UUID] = []
    @Published var pendingJump: EditorJump?
    @Published var requestedSheet: AppSheet?
    @Published var errorMessage: String?
    @Published var notice: String?
    @Published private(set) var iCloudAvailable = false
    @Published private(set) var isBusy = false
    @Published private(set) var activeLocation: StorageLocation = .onDevice

    private(set) var store: LibraryStore?
    private var iCloudRoot: URL?
    private var metadataQuery: NSMetadataQuery?
    private var queryObservers: [NSObjectProtocol] = []
    private var pendingOpenURLs: [URL] = []

    static var onDeviceRoot: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("HTML Files", isDirectory: true)
    }

    init(settings: AppSettings = .load(), root: URL? = nil) {
        self.settings = settings
        #if DEBUG
        if root == nil, let screen = DemoContent.requestedScreen {
            self.settings = AppSettings()
            openStore(at: DemoContent.makeLibrary(), location: .onDevice)
            DemoContent.apply(screen, to: self)
            return
        }
        #endif
        if let root {
            // Fixed root, used by tests and previews.
            openStore(at: root, location: .onDevice)
        } else {
            openStore(at: Self.onDeviceRoot, location: .onDevice)
            Task { await self.configureStorage() }
        }
    }

    var favorites: [DocumentMeta] { documents.filter(\.isFavorite) }

    func document(_ id: UUID) -> DocumentMeta? { documents.first { $0.id == id } ?? store?.document(id: id) }

    // MARK: Storage (on device / iCloud Drive)

    /// Looks up the iCloud container off the main thread (Apple requires this) and opens the chosen library.
    func configureStorage() async {
        let container = await Task.detached(priority: .userInitiated) {
            FileManager.default.url(forUbiquityContainerIdentifier: nil)
        }.value
        iCloudRoot = container?.appendingPathComponent("Documents", isDirectory: true)
        iCloudAvailable = iCloudRoot != nil && FileManager.default.ubiquityIdentityToken != nil
        if settings.storage == .iCloud {
            if let root = iCloudRoot, iCloudAvailable {
                openStore(at: root, location: .iCloud)
            } else {
                notice = "iCloud Drive isn't available. Sign in to iCloud and turn on iCloud Drive for this app; files are kept on this device until then."
            }
        }
        processPendingOpenURLs()
    }

    /// Switches storage. With `moveDocuments`, existing documents are copied to the new place first and
    /// removed from the old one only after every copy succeeded.
    func changeStorage(to location: StorageLocation, moveDocuments: Bool) async {
        guard location != activeLocation else { settings.storage = location; return }
        let targetRoot: URL
        switch location {
        case .onDevice: targetRoot = Self.onDeviceRoot
        case .iCloud:
            if iCloudRoot == nil { await configureStorage() }
            guard let root = iCloudRoot, iCloudAvailable else {
                errorMessage = "iCloud Drive isn't available on this device."
                return
            }
            targetRoot = root
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let target = try LibraryStore(root: targetRoot)
            if moveDocuments, let current = store {
                let moved = try await Task.detached { try current.moveAllDocuments(to: target) }.value
                notice = "Moved \(moved) document\(moved == 1 ? "" : "s") to \(location.title)."
            }
            settings.storage = location
            openStore(at: targetRoot, location: location)
        } catch {
            errorMessage = "Could not switch storage: \(error.localizedDescription)"
        }
    }

    private func openStore(at root: URL, location: StorageLocation) {
        do {
            let s = try LibraryStore(root: root)
            s.defaultPermissions = settings.defaultPermissions
            store = s
            activeLocation = location
            path = []
            reload()
            if location == .iCloud { startICloudMonitoring() } else { stopICloudMonitoring() }
        } catch {
            errorMessage = "Could not open the library: \(error.localizedDescription)"
        }
    }

    func reload() {
        documents = store?.loadAll() ?? []
    }

    /// Watches the iCloud container so documents edited on other devices appear here, and asks iCloud
    /// to download anything that is only a placeholder.
    private func startICloudMonitoring() {
        stopICloudMonitoring()
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        let center = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            queryObservers.append(center.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleQueryUpdate() }
            })
        }
        metadataQuery = query
        query.start()
    }

    private func stopICloudMonitoring() {
        metadataQuery?.stop()
        metadataQuery = nil
        for observer in queryObservers { NotificationCenter.default.removeObserver(observer) }
        queryObservers = []
    }

    private func handleQueryUpdate() {
        guard let query = metadataQuery else { return }
        query.disableUpdates()
        for case let item as NSMetadataItem in query.results {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String,
                  status != NSMetadataUbiquitousItemDownloadingStatusCurrent else { continue }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
        query.enableUpdates()
        reload()
    }

    /// Makes sure every file of an iCloud document is downloaded before it is shown (waits up to 30 s).
    func ensureDownloaded(_ meta: DocumentMeta) async {
        guard activeLocation == .iCloud, let store else { return }
        let folder = store.folderURL(for: meta)
        for _ in 0..<60 {
            let pending = Self.notDownloadedItems(in: folder)
            if pending.isEmpty { return }
            for url in pending { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private static func notDownloadedItems(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.ubiquitousItemDownloadingStatusKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: []) else { return [] }
        var out: [URL] = []
        for case let url as URL in e {
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                // Legacy placeholder ".name.icloud" stands for "name".
                let real = String(name.dropFirst().dropLast(".icloud".count))
                out.append(url.deletingLastPathComponent().appendingPathComponent(real))
                continue
            }
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  let status = v.ubiquitousItemDownloadingStatus else { continue }
            if status != .current { out.append(url) }
        }
        return out
    }

    // MARK: Creating documents

    /// Imports files and folders picked in the Files app (iCloud Drive, On My iPhone, other providers).
    /// Each pick becomes its own document; there is no limit on how many.
    func importItems(_ urls: [URL]) async {
        guard let store else { return }
        isBusy = true
        defer { isBusy = false }
        var imported: [DocumentMeta] = []
        var problems: [String] = []
        var skipped = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                if isDir {
                    let report = try await Task.detached { try store.importFolder(at: url) }.value
                    imported.append(report.meta)
                    skipped += report.skippedNotDownloaded
                } else {
                    imported.append(try await Task.detached { try store.importFile(at: url) }.value)
                }
            } catch {
                problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        reload()
        if !problems.isEmpty { errorMessage = problems.joined(separator: "\n") }
        if skipped > 0 {
            notice = "\(skipped) file\(skipped == 1 ? " was" : "s were") not downloaded from iCloud and were skipped. In Files, choose Download Now on the folder, then import again."
        }
        if imported.count == 1, let only = imported.first, problems.isEmpty { path = [only.id] }
    }

    func createFromPaste(_ html: String, name: String?) -> DocumentMeta? {
        perform { try $0.createFromPaste(html, name: name) }
    }

    func createBlank(name: String) -> DocumentMeta? {
        perform { try $0.createBlank(name: name.isEmpty ? "Untitled" : name) }
    }

    /// Files shared to the app ("Open in Glass HTML Studio") or opened from the Files app.
    func handleOpenedURL(_ url: URL) {
        guard url.isFileURL else { return }
        if store == nil { pendingOpenURLs.append(url); return }
        Task { await importItems([url]) }
    }

    private func processPendingOpenURLs() {
        let urls = pendingOpenURLs
        pendingOpenURLs = []
        if !urls.isEmpty { Task { await importItems(urls) } }
    }

    // MARK: Updating documents

    func toggleFavorite(_ meta: DocumentMeta) {
        _ = perform { try $0.setFavorite(meta, !meta.isFavorite) }
    }

    func rename(_ meta: DocumentMeta, to name: String) {
        _ = perform { try $0.rename(meta, to: name) }
    }

    func delete(_ meta: DocumentMeta) {
        guard let store else { return }
        do {
            try store.delete(meta)
            Task { await ReminderCenter.shared.cancelAll(for: meta.id) }
            path.removeAll { $0 == meta.id }
            reload()
        } catch { errorMessage = error.localizedDescription }
    }

    @discardableResult
    func updatePermissions(_ meta: DocumentMeta, _ permissions: DocumentPermissions) -> DocumentMeta? {
        // Reminders already scheduled stay; the user can cancel them in Document Settings.
        perform { try $0.update(meta) { $0.permissions = permissions } }
    }

    func markOpened(_ meta: DocumentMeta) {
        guard let store else { return }
        _ = try? store.update(meta) { $0.lastOpened = Date() }
    }

    func save(_ text: String, file: String, in meta: DocumentMeta) -> DocumentMeta? {
        perform { try $0.writeText(text, to: file, in: meta) }
    }

    func openDocument(_ id: UUID, jump: EditorJump? = nil) {
        reload()
        guard document(id) != nil else { notice = "That document is no longer in the library."; return }
        pendingJump = jump
        path = [id]
    }

    // MARK: Search in HTML

    func search(_ query: String, caseSensitive: Bool) async -> [SearchHit] {
        guard let store else { return [] }
        let includeCode = settings.searchIncludesCSSAndJS
        return await Task.detached(priority: .userInitiated) {
            store.search(query, caseSensitive: caseSensitive, includeCSSAndJS: includeCode, isCancelled: { Task.isCancelled })
        }.value
    }

    // MARK: Helpers

    private func perform(_ work: (LibraryStore) throws -> DocumentMeta) -> DocumentMeta? {
        guard let store else { return nil }
        do {
            let result = try work(store)
            reload()
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
