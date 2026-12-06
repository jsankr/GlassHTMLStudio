import Foundation

/// How a document entered the library.
enum DocumentOrigin: String, Codable, Hashable {
    case file, folder, paste, blank, adopted
}

/// What a document may reach on the network. Offline is the default for every document.
enum NetworkAccess: String, Codable, CaseIterable, Hashable, Identifiable {
    case offline, localDevices, internet
    var id: String { rawValue }
    var title: String {
        switch self {
        case .offline: return "Offline"
        case .localDevices: return "Local devices only"
        case .internet: return "Internet"
        }
    }
    var detail: String {
        switch self {
        case .offline: return "All remote requests are blocked."
        case .localDevices: return "Only private network addresses (smart home, heating, routers, NAS) are reachable. The internet stays blocked."
        case .internet: return "The document may contact any server. Use only for trusted files."
        }
    }
}

/// Per-document execution permissions. Everything is off until the user turns it on for that document.
struct DocumentPermissions: Codable, Hashable {
    var allowJavaScript = false
    var network: NetworkAccess = .offline
    var allowNotifications = false

    init(allowJavaScript: Bool = false, network: NetworkAccess = .offline, allowNotifications: Bool = false) {
        self.allowJavaScript = allowJavaScript
        self.network = network
        self.allowNotifications = allowNotifications
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allowJavaScript = try c.decodeIfPresent(Bool.self, forKey: .allowJavaScript) ?? false
        network = (try? c.decodeIfPresent(NetworkAccess.self, forKey: .network)) ?? .offline
        allowNotifications = try c.decodeIfPresent(Bool.self, forKey: .allowNotifications) ?? false
    }
}

/// Metadata stored in each document folder as `.glassstudio.json`.
struct DocumentMeta: Codable, Hashable, Identifiable {
    var id: UUID
    var name: String
    /// Relative path (inside the document folder) of the page that opens first.
    var entry: String
    var origin: DocumentOrigin
    var isFavorite: Bool
    var created: Date
    var modified: Date
    var lastOpened: Date?
    var permissions: DocumentPermissions
    /// Name of the folder inside the library. Derived from disk, never stored.
    var folderName: String = ""

    var isMultiFile: Bool { origin == .folder || origin == .adopted }

    init(id: UUID = UUID(), name: String, entry: String, origin: DocumentOrigin, isFavorite: Bool = false,
         created: Date = Date(), modified: Date = Date(), lastOpened: Date? = nil,
         permissions: DocumentPermissions = DocumentPermissions(), folderName: String = "") {
        self.id = id; self.name = name; self.entry = entry; self.origin = origin; self.isFavorite = isFavorite
        self.created = created; self.modified = modified; self.lastOpened = lastOpened
        self.permissions = permissions; self.folderName = folderName
    }

    enum CodingKeys: String, CodingKey {
        case id, name, entry, origin, isFavorite, created, modified, lastOpened, permissions
    }

    // Tolerant decoding so files written by other app versions (or other devices via iCloud) still open.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled"
        entry = try c.decodeIfPresent(String.self, forKey: .entry) ?? "index.html"
        origin = (try? c.decodeIfPresent(DocumentOrigin.self, forKey: .origin)) ?? .file
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? created
        lastOpened = try c.decodeIfPresent(Date.self, forKey: .lastOpened)
        permissions = (try? c.decodeIfPresent(DocumentPermissions.self, forKey: .permissions)) ?? DocumentPermissions()
    }
}

/// What happens when a preview tries to open a website. Websites never load inside the preview
/// (no in-app web browsing); only pages of local-network devices can, when the document allows it.
/// A stored value from older versions ("inApp") decodes to `.ask`.
enum ExternalLinkBehavior: String, Codable, CaseIterable, Identifiable {
    case ask, systemBrowser, block
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ask: return "Ask every time"
        case .systemBrowser: return "Open in default browser"
        case .block: return "Block external links"
        }
    }
}

enum StorageLocation: String, Codable, CaseIterable, Identifiable {
    case onDevice, iCloud
    var id: String { rawValue }
    var title: String { self == .onDevice ? "On this device" : "iCloud Drive" }
}

/// App-wide settings ("Advanced Settings").
struct AppSettings: Codable, Equatable {
    static let zoomRange: ClosedRange<Double> = 0.5...3.0

    var pageZoom: Double = 1.0
    var alwaysAllowPinchZoom = true
    var externalLinks: ExternalLinkBehavior = .ask
    var storage: StorageLocation = .onDevice
    var syntaxHighlighting = true
    var editorFontSize: Double = 13
    var searchIncludesCSSAndJS = false
    var defaultPermissions = DocumentPermissions()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pageZoom = AppSettings.clampZoom(try c.decodeIfPresent(Double.self, forKey: .pageZoom) ?? 1.0)
        alwaysAllowPinchZoom = try c.decodeIfPresent(Bool.self, forKey: .alwaysAllowPinchZoom) ?? true
        externalLinks = (try? c.decodeIfPresent(ExternalLinkBehavior.self, forKey: .externalLinks)) ?? .ask
        storage = (try? c.decodeIfPresent(StorageLocation.self, forKey: .storage)) ?? .onDevice
        syntaxHighlighting = try c.decodeIfPresent(Bool.self, forKey: .syntaxHighlighting) ?? true
        editorFontSize = min(28, max(9, try c.decodeIfPresent(Double.self, forKey: .editorFontSize) ?? 13))
        searchIncludesCSSAndJS = try c.decodeIfPresent(Bool.self, forKey: .searchIncludesCSSAndJS) ?? false
        defaultPermissions = (try? c.decodeIfPresent(DocumentPermissions.self, forKey: .defaultPermissions)) ?? DocumentPermissions()
    }

    static func clampZoom(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(zoomRange.upperBound, max(zoomRange.lowerBound, value))
    }

    static func load(from defaults: UserDefaults = .standard, key: String = "GlassStudio.settings") -> AppSettings {
        guard let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    func save(to defaults: UserDefaults = .standard, key: String = "GlassStudio.settings") {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
    }
}
