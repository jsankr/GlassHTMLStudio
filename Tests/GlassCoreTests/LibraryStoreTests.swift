import XCTest
#if SWIFT_PACKAGE
@testable import GlassCore
#else
@testable import GlassHTMLStudio
#endif

final class LibraryStoreTests: XCTestCase {
    private var tmp: URL!
    private var store: LibraryStore!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID().uuidString)", isDirectory: true)
        store = try LibraryStore(root: tmp.appendingPathComponent("Library"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    private func file(_ relative: String, _ text: String, in base: URL) throws -> URL {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: Unlimited files

    func testNoLimitOnNumberOfDocuments() throws {
        for i in 0..<60 { _ = try store.createFromPaste("<p>\(i)</p>", name: "Doc \(i)") }
        XCTAssertEqual(store.loadAll().count, 60)
    }

    // MARK: Single files

    func testImportFileCopiesIntoOwnFolderWithMeta() throws {
        let src = try file("in/Report.html", "<h1>Hi ✓</h1>", in: tmp)
        let meta = try store.importFile(at: src)
        XCTAssertEqual(meta.name, "Report")
        XCTAssertEqual(meta.entry, "Report.html")
        XCTAssertEqual(meta.origin, .file)
        XCTAssertEqual(try store.readText(meta.entry, in: meta), "<h1>Hi ✓</h1>")
        XCTAssertEqual(store.loadAll().map(\.id), [meta.id])
        XCTAssertFalse(meta.permissions.allowJavaScript)
        XCTAssertEqual(meta.permissions.network, .offline)
    }

    func testImportFileRejectsNonUTF8AndOversize() throws {
        let bad = tmp.appendingPathComponent("bad.html")
        try Data([0x3C, 0xFF, 0xFE]).write(to: bad)
        XCTAssertThrowsError(try store.importFile(at: bad)) { XCTAssertEqual($0 as? LibraryError, .notUTF8) }

        var limits = LibraryLimits(); limits.maxTextFileBytes = 10
        let small = try LibraryStore(root: tmp.appendingPathComponent("Small"), limits: limits)
        let big = try file("big.html", String(repeating: "a", count: 11), in: tmp)
        XCTAssertThrowsError(try small.importFile(at: big)) { XCTAssertEqual($0 as? LibraryError, .tooLarge(limitMB: 0)) }
        XCTAssertTrue(small.loadAll().isEmpty, "Failed imports leave nothing behind")
    }

    func testImportPlainTextFileGetsHTMLExtension() throws {
        let src = try file("notes.txt", "<b>x</b>", in: tmp)
        let meta = try store.importFile(at: src)
        XCTAssertEqual(meta.entry, "notes.txt.html")
    }

    // MARK: Open entire folders

    func testImportFolderKeepsStructureAndPicksIndex() throws {
        let site = tmp.appendingPathComponent("My Site")
        _ = try file("index.html", "<link rel=stylesheet href=css/a.css><script src=js/app.js></script><img src=img/p.png>", in: site)
        _ = try file("about.html", "about", in: site)
        _ = try file("css/a.css", "body{color:red}", in: site)
        _ = try file("js/app.js", "console.log(1)", in: site)
        try FileManager.default.createDirectory(at: site.appendingPathComponent("img"), withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: site.appendingPathComponent("img/p.png"))
        _ = try file(".git/config", "secret", in: site)
        _ = try file(".DS_Store", "x", in: site)

        let report = try store.importFolder(at: site)
        let meta = report.meta
        XCTAssertEqual(meta.name, "My Site")
        XCTAssertEqual(meta.entry, "index.html")
        XCTAssertEqual(meta.origin, .folder)
        XCTAssertEqual(report.copiedFiles, 5)
        XCTAssertEqual(Set(store.allFiles(in: meta)), ["index.html", "about.html", "css/a.css", "js/app.js", "img/p.png"])
        XCTAssertEqual(try store.readData("img/p.png", in: meta), Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(store.editableFiles(in: meta).first, "index.html")
        XCTAssertFalse(store.editableFiles(in: meta).contains("img/p.png"))
    }

    func testImportFolderCountsICloudPlaceholdersAndRejectsFolderWithoutHTML() throws {
        let site = tmp.appendingPathComponent("Partial")
        _ = try file("pages/home.html", "home", in: site)
        _ = try file("pages/.photo.jpg.icloud", "", in: site)
        let report = try store.importFolder(at: site)
        XCTAssertEqual(report.meta.entry, "pages/home.html")
        XCTAssertEqual(report.skippedNotDownloaded, 1)

        let noHTML = tmp.appendingPathComponent("Assets")
        _ = try file("a.css", "x", in: noHTML)
        XCTAssertThrowsError(try store.importFolder(at: noHTML)) { XCTAssertEqual($0 as? LibraryError, .noHTMLInFolder) }
    }

    func testImportFolderSkipsSymlinksPointingOutside() throws {
        let site = tmp.appendingPathComponent("Linky")
        _ = try file("index.html", "x", in: site)
        let secret = try file("outside/secret.txt", "secret", in: tmp)
        try FileManager.default.createSymbolicLink(at: site.appendingPathComponent("leak.txt"), withDestinationURL: secret)
        let report = try store.importFolder(at: site)
        XCTAssertEqual(report.skippedLinks, 1)
        XCTAssertEqual(store.allFiles(in: report.meta), ["index.html"])
    }

    func testImportFolderEnforcesLimits() throws {
        var limits = LibraryLimits(); limits.maxFolderFiles = 2
        let s = try LibraryStore(root: tmp.appendingPathComponent("L2"), limits: limits)
        let site = tmp.appendingPathComponent("Many")
        for i in 0..<3 { _ = try file("p\(i).html", "x", in: site) }
        XCTAssertThrowsError(try s.importFolder(at: site)) { XCTAssertEqual($0 as? LibraryError, .tooManyFiles(limit: 2)) }
        XCTAssertTrue(s.loadAll().isEmpty)
    }

    func testChooseEntry() {
        XCTAssertEqual(LibraryStore.chooseEntry(["b.html", "index.html", "a/index.html"]), "index.html")
        XCTAssertEqual(LibraryStore.chooseEntry(["about.html", "sub/index.html"]), "about.html")
        XCTAssertEqual(LibraryStore.chooseEntry(["site/main.htm", "site/index.HTML", "x.css"]), "site/index.HTML")
        XCTAssertNil(LibraryStore.chooseEntry(["a.css", "b.js"]))
    }

    // MARK: Paste code

    func testPasteUsesTitleTagOrTimestamp() throws {
        let titled = try store.createFromPaste("<html><head><title> Heating Panel </title></head></html>")
        XCTAssertEqual(titled.name, "Heating Panel")
        XCTAssertEqual(titled.origin, .paste)
        XCTAssertEqual(titled.entry, "index.html")

        let date = Date(timeIntervalSince1970: 0)
        let untitled = try store.createFromPaste("<p>hello</p>", now: date)
        XCTAssertTrue(untitled.name.hasPrefix("Pasted 19"), untitled.name)
        XCTAssertThrowsError(try store.createFromPaste("   \n")) { XCTAssertEqual($0 as? LibraryError, .emptyContent) }
    }

    func testDuplicateNamesGetUniqueFolders() throws {
        let a = try store.createFromPaste("<p>1</p>", name: "Same")
        let b = try store.createFromPaste("<p>2</p>", name: "Same")
        XCTAssertEqual(a.folderName, "Same")
        XCTAssertEqual(b.folderName, "Same 2")
        XCTAssertEqual(try store.readText("index.html", in: b), "<p>2</p>")
    }

    // MARK: Favorites, rename, delete, edit

    func testFavoritesPersist() throws {
        let m = try store.createBlank(name: "Fav")
        try store.setFavorite(m, true)
        XCTAssertEqual(store.document(id: m.id)?.isFavorite, true)
        try store.setFavorite(m, false)
        XCTAssertEqual(store.document(id: m.id)?.isFavorite, false)
    }

    func testRenameMovesFolderAndKeepsContent() throws {
        let m = try store.createFromPaste("<p>x</p>", name: "Old")
        let r = try store.rename(m, to: "New / Name")
        XCTAssertEqual(r.name, "New / Name")
        XCTAssertEqual(r.folderName, "New - Name")
        XCTAssertEqual(try store.readText("index.html", in: r), "<p>x</p>")
        XCTAssertEqual(store.loadAll().map(\.folderName), ["New - Name"])
    }

    func testDeleteRemovesDocument() throws {
        let m = try store.createBlank()
        try store.delete(m)
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    func testWriteTextUpdatesFileAndModifiedDate() throws {
        let m = try store.createFromPaste("<p>a</p>", name: "Edit")
        let updated = try store.writeText("<p>b</p>", to: "index.html", in: m)
        XCTAssertEqual(try store.readText("index.html", in: updated), "<p>b</p>")
        XCTAssertGreaterThanOrEqual(updated.modified, m.modified)
        XCTAssertThrowsError(try store.writeText("x", to: "image.png", in: m)) { XCTAssertEqual($0 as? LibraryError, .notEditable) }
    }

    func testPermissionsAreStoredPerDocument() throws {
        let m = try store.createBlank(name: "Perm")
        try store.update(m) { $0.permissions = DocumentPermissions(allowJavaScript: true, network: .localDevices, allowNotifications: true) }
        let reloaded = try XCTUnwrap(store.document(id: m.id))
        XCTAssertEqual(reloaded.permissions, DocumentPermissions(allowJavaScript: true, network: .localDevices, allowNotifications: true))
        XCTAssertEqual(try XCTUnwrap(store.document(id: try store.createBlank(name: "Other").id)).permissions, DocumentPermissions())
    }

    // MARK: Path safety

    func testResolveRejectsEscapes() throws {
        let m = try store.createBlank(name: "Safe")
        for bad in ["../x", "a/../../x", "/etc/passwd", ".glassstudio.json", "a/./b", "", "x\0y", "a\\..\\b"] {
            XCTAssertThrowsError(try store.resolve(bad, in: m), bad)
        }
        XCTAssertNoThrow(try store.resolve("index.html", in: m))
        XCTAssertNoThrow(try store.resolve("sub/dir/file.css", in: m))
    }

    func testResolveRejectsSymlinkOutOfDocument() throws {
        let m = try store.createBlank(name: "Sym")
        let secret = try file("secret.txt", "s", in: tmp)
        try FileManager.default.createSymbolicLink(at: store.folderURL(for: m).appendingPathComponent("link.txt"), withDestinationURL: secret)
        XCTAssertThrowsError(try store.readText("link.txt", in: m))
    }

    // MARK: Files added through the Files app / iCloud Drive

    func testAdoptsFoldersAndLooseFilesDroppedIntoLibrary() throws {
        _ = try file("Dropped Site/index.html", "<p>d</p>", in: store.root)
        _ = try file("Loose Page.html", "<p>l</p>", in: store.root)
        _ = try file("Not a site/readme.md", "x", in: store.root)
        let docs = store.loadAll()
        XCTAssertEqual(Set(docs.map(\.name)), ["Dropped Site", "Loose Page"])
        let loose = try XCTUnwrap(docs.first { $0.name == "Loose Page" })
        XCTAssertEqual(try store.readText(loose.entry, in: loose), "<p>l</p>")
        XCTAssertEqual(store.loadAll().count, 2, "Adoption is stable across reloads")
    }

    func testDuplicateIDsFromCopiedFoldersAreRepaired() throws {
        let m = try store.createBlank(name: "Orig")
        try FileManager.default.copyItem(at: store.folderURL(for: m), to: store.root.appendingPathComponent("Orig copy"))
        let ids = store.loadAll().map(\.id)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertEqual(Set(store.loadAll().map(\.id)), Set(ids), "Repaired IDs are saved")
    }

    // MARK: Search in HTML

    func testSearchAcrossLibrary() throws {
        let a = try store.createFromPaste("<h1>Boiler</h1>\n<p>Set the boiler to 21°</p>", name: "A")
        let site = tmp.appendingPathComponent("S")
        _ = try file("index.html", "nothing", in: site)
        _ = try file("pages/b.html", "line1\nBOILER room", in: site)
        _ = try file("style.css", ".boiler{}", in: site)
        _ = try store.importFolder(at: site)

        let hits = store.search("boiler")
        XCTAssertEqual(hits.count, 3)
        let first = try XCTUnwrap(hits.first { $0.documentID == a.id && $0.line == 1 })
        XCTAssertEqual(first.column, 5)
        XCTAssertEqual(first.snippet, "<h1>Boiler</h1>")
        XCTAssertTrue(hits.contains { $0.file == "pages/b.html" && $0.line == 2 && $0.column == 1 })

        XCTAssertEqual(store.search("boiler", caseSensitive: true).count, 1)
        XCTAssertEqual(store.search("boiler", includeCSSAndJS: true).count, 4)
        XCTAssertEqual(store.search("boiler", maxHits: 2).count, 2)
        XCTAssertTrue(store.search("").isEmpty)
    }

    // MARK: iCloud move

    func testMoveAllDocumentsToAnotherLibrary() throws {
        _ = try store.createFromPaste("<p>1</p>", name: "One")
        let fav = try store.createFromPaste("<p>2</p>", name: "Two")
        try store.setFavorite(fav, true)
        let cloud = try LibraryStore(root: tmp.appendingPathComponent("Cloud"))
        _ = try cloud.createFromPaste("<p>c</p>", name: "One")

        XCTAssertEqual(try store.moveAllDocuments(to: cloud), 2)
        XCTAssertTrue(store.loadAll().isEmpty)
        let docs = cloud.loadAll()
        XCTAssertEqual(Set(docs.map(\.folderName)), ["One", "One 2", "Two"])
        XCTAssertEqual(docs.first { $0.name == "Two" }?.isFavorite, true)
    }

    // MARK: Metadata compatibility

    func testDecodesMetadataWithMissingFields() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old"}"#
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let m = try decoder.decode(DocumentMeta.self, from: Data(json.utf8))
        XCTAssertEqual(m.entry, "index.html")
        XCTAssertEqual(m.permissions, DocumentPermissions())
        XCTAssertFalse(m.isFavorite)
    }
}
