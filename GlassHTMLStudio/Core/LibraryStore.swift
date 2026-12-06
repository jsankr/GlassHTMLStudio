import Foundation

enum LibraryError: LocalizedError, Equatable {
    case notARegularFile, tooLarge(limitMB: Int), notUTF8, emptyContent, noHTMLInFolder
    case folderTooLarge(limitMB: Int), tooManyFiles(limit: Int), unsafePath, notFound, notEditable

    var errorDescription: String? {
        switch self {
        case .notARegularFile: return "Select a regular file."
        case .tooLarge(let mb): return "The file is larger than the \(mb) MB limit."
        case .notUTF8: return "This file is not UTF-8 text."
        case .emptyContent: return "There is no HTML to add."
        case .noHTMLInFolder: return "That folder contains no .html file."
        case .folderTooLarge(let mb): return "The folder is larger than the \(mb) MB import limit."
        case .tooManyFiles(let n): return "The folder has more than \(n) files."
        case .unsafePath: return "That path is outside the document."
        case .notFound: return "The file could not be found. If it is in iCloud, wait for it to download."
        case .notEditable: return "Only text files can be edited."
        }
    }
}

struct LibraryLimits {
    var maxTextFileBytes = 12 * 1024 * 1024
    var maxFolderBytes = 512 * 1024 * 1024
    var maxFolderFiles = 10_000
    var maxServedFileBytes = 256 * 1024 * 1024
    var maxSearchFileBytes = 8 * 1024 * 1024
}

struct FolderImportReport: Equatable {
    var meta: DocumentMeta
    var copiedFiles: Int
    var skippedNotDownloaded: Int
    var skippedLinks: Int
}

struct SearchHit: Identifiable, Hashable {
    var id: String { "\(documentID)|\(file)|\(location)" }
    let documentID: UUID
    let documentName: String
    let file: String
    let line: Int
    let column: Int
    let location: Int
    let length: Int
    let snippet: String
}

/// File-system document library. Each document is a human-readable folder in the library root:
///
///     <root>/Weather Dashboard/
///         .glassstudio.json      ← DocumentMeta
///         index.html, css/, js/, img/ …
///
/// There is no limit on the number of documents. The same layout works on-device and in the app's
/// iCloud Drive container, so documents sync and are visible in the Files app.
final class LibraryStore {
    static let metaFileName = ".glassstudio.json"
    static let htmlExtensions: Set<String> = ["html", "htm", "xhtml"]
    static let textExtensions: Set<String> = ["html", "htm", "xhtml", "css", "js", "mjs", "cjs", "json", "svg", "txt", "md", "xml", "csv", "ts", "map"]

    let root: URL
    let limits: LibraryLimits
    private let fm = FileManager.default

    init(root: URL, limits: LibraryLimits = LibraryLimits()) throws {
        self.root = root.standardizedFileURL
        self.limits = limits
        try fm.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    // MARK: Listing

    /// Every document, newest first. Also adopts HTML files or folders that were dropped into the
    /// library folder from the Files app, and repairs duplicate IDs (e.g. a folder copied in Files).
    func loadAll() -> [DocumentMeta] {
        adoptLooseHTMLFiles()
        var seen = Set<UUID>()
        var docs: [DocumentMeta] = []
        for dir in subdirectories(of: root) {
            guard var meta = readMeta(in: dir) ?? adoptFolder(dir) else { continue }
            meta.folderName = dir.lastPathComponent
            if seen.contains(meta.id) {
                meta.id = UUID()
                try? writeMeta(meta)
            }
            seen.insert(meta.id)
            docs.append(meta)
        }
        return docs.sorted { ($0.modified, $0.name) > ($1.modified, $1.name) }
    }

    func document(id: UUID) -> DocumentMeta? { loadAll().first { $0.id == id } }

    func folderURL(for meta: DocumentMeta) -> URL { root.appendingPathComponent(meta.folderName, isDirectory: true) }

    // MARK: Creating documents

    func importFile(at source: URL) throws -> DocumentMeta {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw LibraryError.notARegularFile }
        guard (values.fileSize ?? 0) <= limits.maxTextFileBytes else { throw LibraryError.tooLarge(limitMB: limits.maxTextFileBytes >> 20) }
        let data = try FileIO.read(source)
        guard data.count <= limits.maxTextFileBytes else { throw LibraryError.tooLarge(limitMB: limits.maxTextFileBytes >> 20) }
        guard String(data: data, encoding: .utf8) != nil else { throw LibraryError.notUTF8 }

        var fileName = Self.sanitizeFileName(source.lastPathComponent)
        if !Self.htmlExtensions.contains((fileName as NSString).pathExtension.lowercased()) { fileName += ".html" }
        let name = (fileName as NSString).deletingPathExtension
        return try createDocument(name: name, origin: .file, entry: fileName) { folder in
            try FileIO.write(data, to: folder.appendingPathComponent(fileName))
        }
    }

    func importFolder(at source: URL) throws -> FolderImportReport {
        let base = source.standardizedFileURL.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(at: base, includingPropertiesForKeys: keys, options: []) else { throw LibraryError.notFound }

        var files: [(url: URL, relative: String)] = []
        var total = 0, notDownloaded = 0, links = 0
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let v = try url.resourceValues(forKeys: Set(keys))
            if name.hasPrefix(".") {
                if name.hasSuffix(".icloud") { notDownloaded += 1 }
                if v.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if v.isSymbolicLink == true { links += 1; if v.isDirectory == true { enumerator.skipDescendants() }; continue }
            guard v.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(basePath) else { links += 1; continue }
            let relative = String(full.dropFirst(basePath.count))
            total += v.fileSize ?? 0
            guard total <= limits.maxFolderBytes else { throw LibraryError.folderTooLarge(limitMB: limits.maxFolderBytes >> 20) }
            files.append((url, relative))
            guard files.count <= limits.maxFolderFiles else { throw LibraryError.tooManyFiles(limit: limits.maxFolderFiles) }
        }
        guard let entry = Self.chooseEntry(files.map(\.relative)) else { throw LibraryError.noHTMLInFolder }

        let meta = try createDocument(name: base.lastPathComponent, origin: .folder, entry: entry) { folder in
            for f in files {
                let target = folder.appendingPathComponent(f.relative)
                try self.fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileIO.copy(f.url, to: target)
            }
        }
        return FolderImportReport(meta: meta, copiedFiles: files.count, skippedNotDownloaded: notDownloaded, skippedLinks: links)
    }

    func createFromPaste(_ html: String, name: String? = nil, now: Date = Date()) throws -> DocumentMeta {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LibraryError.emptyContent }
        let data = Data(html.utf8)
        guard data.count <= limits.maxTextFileBytes else { throw LibraryError.tooLarge(limitMB: limits.maxTextFileBytes >> 20) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let title = name.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.titleFromHTML(html) ?? "Pasted \(f.string(from: now))"
        return try createDocument(name: title, origin: .paste, entry: "index.html") { folder in
            try FileIO.write(data, to: folder.appendingPathComponent("index.html"))
        }
    }

    func createBlank(name: String = "Untitled") throws -> DocumentMeta {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\(name)</title>
          <style>body { font: 17px system-ui; margin: 32px; }</style>
        </head>
        <body>
          <h1>\(name)</h1>
          <p>Start editing in the Code tab.</p>
        </body>
        </html>
        """
        return try createDocument(name: name, origin: .blank, entry: "index.html") { folder in
            try FileIO.write(Data(html.utf8), to: folder.appendingPathComponent("index.html"))
        }
    }

    // MARK: Updating documents

    @discardableResult
    func update(_ meta: DocumentMeta, _ change: (inout DocumentMeta) -> Void) throws -> DocumentMeta {
        var m = meta
        change(&m)
        try writeMeta(m)
        return m
    }

    @discardableResult
    func setFavorite(_ meta: DocumentMeta, _ favorite: Bool) throws -> DocumentMeta {
        try update(meta) { $0.isFavorite = favorite }
    }

    /// Renames the document and its folder.
    func rename(_ meta: DocumentMeta, to newName: String) throws -> DocumentMeta {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return meta }
        var m = meta
        m.name = clean
        m.modified = Date()
        let desired = Self.sanitizeFileName(clean)
        if desired != meta.folderName {
            let target = uniqueFolder(named: desired)
            try fm.moveItem(at: folderURL(for: meta), to: target)
            m.folderName = target.lastPathComponent
        }
        try writeMeta(m)
        return m
    }

    func delete(_ meta: DocumentMeta) throws {
        let url = folderURL(for: meta)
        guard url.deletingLastPathComponent().standardizedFileURL.path == root.path else { throw LibraryError.unsafePath }
        try fm.removeItem(at: url)
    }

    // MARK: Files inside a document

    /// Resolves a document-relative path, refusing anything that escapes the document folder
    /// (`..`, absolute paths, symlinks pointing outside) or touches the metadata file.
    func resolve(_ relative: String, in meta: DocumentMeta) throws -> URL {
        let components = relative.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, !relative.contains("\0"), !relative.hasPrefix("/") else { throw LibraryError.unsafePath }
        for c in components where c == ".." || c == "." || c.hasPrefix(".glassstudio") || c.contains("\\") {
            throw LibraryError.unsafePath
        }
        let folder = folderURL(for: meta).standardizedFileURL.resolvingSymlinksInPath()
        let url = components.reduce(folder) { $0.appendingPathComponent($1) }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard resolved.hasPrefix(folder.path + "/") else { throw LibraryError.unsafePath }
        return url
    }

    func readData(_ relative: String, in meta: DocumentMeta) throws -> Data {
        let url = try resolve(relative, in: meta)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw LibraryError.notFound }
        guard (values?.fileSize ?? 0) <= limits.maxServedFileBytes else { throw LibraryError.tooLarge(limitMB: limits.maxServedFileBytes >> 20) }
        return try FileIO.read(url)
    }

    func readText(_ relative: String, in meta: DocumentMeta) throws -> String {
        guard Self.isTextFile(relative) else { throw LibraryError.notEditable }
        let data = try readData(relative, in: meta)
        guard data.count <= limits.maxTextFileBytes else { throw LibraryError.tooLarge(limitMB: limits.maxTextFileBytes >> 20) }
        guard let text = String(data: data, encoding: .utf8) else { throw LibraryError.notUTF8 }
        return text
    }

    @discardableResult
    func writeText(_ text: String, to relative: String, in meta: DocumentMeta) throws -> DocumentMeta {
        guard Self.isTextFile(relative) else { throw LibraryError.notEditable }
        let data = Data(text.utf8)
        guard data.count <= limits.maxTextFileBytes else { throw LibraryError.tooLarge(limitMB: limits.maxTextFileBytes >> 20) }
        let url = try resolve(relative, in: meta)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileIO.write(data, to: url)
        return try update(meta) { $0.modified = Date() }
    }

    /// Text files in the document, entry page first, then alphabetical.
    func editableFiles(in meta: DocumentMeta) -> [String] {
        let files = allFiles(in: meta).filter(Self.isTextFile)
        return files.sorted { a, b in
            if a == meta.entry { return true }
            if b == meta.entry { return false }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    func allFiles(in meta: DocumentMeta) -> [String] {
        let folder = folderURL(for: meta).standardizedFileURL.resolvingSymlinksInPath()
        let prefix = folder.path + "/"
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let p = url.standardizedFileURL.resolvingSymlinksInPath().path
            if p.hasPrefix(prefix) { out.append(String(p.dropFirst(prefix.count))) }
        }
        return out
    }

    // MARK: Search in HTML

    func search(_ query: String, caseSensitive: Bool = false, includeCSSAndJS: Bool = false,
                maxHits: Int = 500, maxHitsPerFile: Int = 50, isCancelled: () -> Bool = { false }) -> [SearchHit] {
        let q = query.trimmingCharacters(in: .newlines)
        guard !q.isEmpty else { return [] }
        var exts = Self.htmlExtensions
        if includeCSSAndJS { exts.formUnion(["css", "js", "mjs", "svg"]) }
        var hits: [SearchHit] = []
        for doc in loadAll() {
            for file in editableFiles(in: doc) where exts.contains((file as NSString).pathExtension.lowercased()) {
                if isCancelled() || hits.count >= maxHits { return hits }
                guard let url = try? resolve(file, in: doc),
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limits.maxSearchFileBytes,
                      let text = try? readText(file, in: doc) else { continue }
                let ranges = TextSearch.ranges(of: q, in: text, caseSensitive: caseSensitive, limit: min(maxHitsPerFile, maxHits - hits.count))
                guard !ranges.isEmpty else { continue }
                let starts = TextSearch.lineStarts(in: text)
                for r in ranges {
                    let lc = TextSearch.lineAndColumn(of: r.location, lineStarts: starts)
                    hits.append(SearchHit(documentID: doc.id, documentName: doc.name, file: file, line: lc.line, column: lc.column,
                                          location: r.location, length: r.length, snippet: TextSearch.snippet(in: text, around: r)))
                }
            }
        }
        return hits
    }

    // MARK: Moving between on-device and iCloud

    /// Copies every document into `destination` (renaming on name clashes), then removes the originals
    /// only after all copies succeeded. Returns the number of documents moved.
    @discardableResult
    func moveAllDocuments(to destination: LibraryStore) throws -> Int {
        let docs = loadAll()
        var copied: [URL] = []
        for doc in docs {
            let target = destination.uniqueFolder(named: doc.folderName)
            try FileIO.copy(folderURL(for: doc), to: target)
            copied.append(folderURL(for: doc))
        }
        for url in copied { try? fm.removeItem(at: url) }
        return docs.count
    }

    // MARK: Helpers

    static func isTextFile(_ path: String) -> Bool { textExtensions.contains((path as NSString).pathExtension.lowercased()) }

    /// Picks the page to open first: the shallowest HTML file, preferring index.html at that depth.
    static func chooseEntry(_ paths: [String]) -> String? {
        func depth(_ p: String) -> Int { p.split(separator: "/").count }
        func indexRank(_ p: String) -> Int {
            ["index.html", "index.htm", "index.xhtml"].contains((p as NSString).lastPathComponent.lowercased()) ? 0 : 1
        }
        return paths
            .filter { htmlExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .min { a, b in (depth(a), indexRank(a), a.lowercased()) < (depth(b), indexRank(b), b.lowercased()) }
    }

    static func sanitizeFileName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        var cleaned = String(String.UnicodeScalarView(name.unicodeScalars.map { bad.contains($0) ? "-" : $0 }))
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 80 { cleaned = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces) }
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    static func titleFromHTML(_ html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "<title[^>]*>([^<]{1,120})</title>", options: [.caseInsensitive]),
              let m = re.firstMatch(in: html, range: NSRange(location: 0, length: NSString(string: html).length)) else { return nil }
        let t = NSString(string: html).substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    func uniqueFolder(named name: String) -> URL {
        let base = Self.sanitizeFileName(name)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: candidate.path) || fm.fileExists(atPath: root.appendingPathComponent(".\(candidate.lastPathComponent).icloud").path) {
            candidate = root.appendingPathComponent("\(base) \(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }

    private func createDocument(name: String, origin: DocumentOrigin, entry: String, fill: (URL) throws -> Void) throws -> DocumentMeta {
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try fill(staging)
            let target = uniqueFolder(named: name)
            var meta = DocumentMeta(name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled" : name,
                                    entry: entry, origin: origin, permissions: defaultPermissions, folderName: target.lastPathComponent)
            try fm.moveItem(at: staging, to: target)
            meta.folderName = target.lastPathComponent
            try writeMeta(meta)
            return meta
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// Permissions applied to new documents (from Advanced Settings).
    var defaultPermissions = DocumentPermissions()

    private func readMeta(in dir: URL) -> DocumentMeta? {
        let url = dir.appendingPathComponent(Self.metaFileName)
        guard let data = try? FileIO.read(url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(DocumentMeta.self, from: data)
    }

    private func writeMeta(_ meta: DocumentMeta) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileIO.write(try encoder.encode(meta), to: folderURL(for: meta).appendingPathComponent(Self.metaFileName))
    }

    private func subdirectories(of url: URL) -> [URL] {
        let items = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// A folder added through the Files app without metadata becomes a document if it contains HTML.
    private func adoptFolder(_ dir: URL) -> DocumentMeta? {
        var meta = DocumentMeta(name: dir.lastPathComponent, entry: "", origin: .adopted, permissions: defaultPermissions, folderName: dir.lastPathComponent)
        guard let entry = Self.chooseEntry(allFiles(in: meta)) else { return nil }
        meta.entry = entry
        if entry.split(separator: "/").count == 1 && allFiles(in: meta).count == 1 { meta.origin = .file }
        try? writeMeta(meta)
        return meta
    }

    /// Single HTML files saved directly in the library root are wrapped in their own document folder.
    private func adoptLooseHTMLFiles() {
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        for file in items where Self.htmlExtensions.contains(file.pathExtension.lowercased()) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let name = file.deletingPathExtension().lastPathComponent
            let folder = uniqueFolder(named: name)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.moveItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
                try writeMeta(DocumentMeta(name: name, entry: file.lastPathComponent, origin: .file,
                                           permissions: defaultPermissions, folderName: folder.lastPathComponent))
            } catch { continue }
        }
    }
}

/// File reads and writes. On Apple platforms they are coordinated so iCloud Drive sees consistent files.
enum FileIO {
    static func read(_ url: URL) throws -> Data {
        #if canImport(Darwin)
        var result: Result<Data, Error> = .failure(LibraryError.notFound)
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            result = Result { try Data(contentsOf: u) }
        }
        if let coordError { throw coordError }
        return try result.get()
        #else
        return try Data(contentsOf: url)
        #endif
    }

    static func write(_ data: Data, to url: URL) throws {
        #if canImport(Darwin)
        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [.forReplacing], error: &coordError) { u in
            result = Result { try data.write(to: u, options: [.atomic]) }
        }
        if let coordError { throw coordError }
        try result.get()
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }

    static func copy(_ source: URL, to destination: URL) throws {
        #if canImport(Darwin)
        var result: Result<Void, Error> = .success(())
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], writingItemAt: destination, options: [.forReplacing], error: &coordError) { s, d in
            result = Result { try FileManager.default.copyItem(at: s, to: d) }
        }
        if let coordError { throw coordError }
        try result.get()
        #else
        try FileManager.default.copyItem(at: source, to: destination)
        #endif
    }
}
