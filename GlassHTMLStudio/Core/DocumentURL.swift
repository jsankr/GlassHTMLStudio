import Foundation

/// URLs of the form `glass-doc://<document-id>/<relative/path>`, served by a WKURLSchemeHandler.
/// Each document gets its own origin, so relative CSS, JavaScript and images in a folder
/// resolve naturally while documents stay isolated from one another.
enum DocumentURL {
    static let scheme = "glass-doc"

    static func url(documentID: UUID, path: String) -> URL? {
        let encoded = path.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? ""
        }.joined(separator: "/")
        return URL(string: "\(scheme)://\(documentID.uuidString.lowercased())/\(encoded)")
    }

    /// Returns the document ID and decoded relative path, or nil if the URL is not a document URL.
    static func parse(_ url: URL) -> (documentID: UUID, path: String)? {
        guard url.scheme?.lowercased() == scheme, let host = url.host, let id = UUID(uuidString: host) else { return nil }
        var path = url.path
        while path.hasPrefix("/") { path.removeFirst() }
        return (id, path)
    }

    private static let pathAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#;%")
        return set
    }()
}

enum MIMEType {
    static func forPath(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html"
        case "xhtml": return "application/xhtml+xml"
        case "css": return "text/css"
        case "js", "mjs", "cjs": return "text/javascript"
        case "json", "map": return "application/json"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "heic": return "image/heic"
        case "ico": return "image/x-icon"
        case "bmp": return "image/bmp"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "ogg": return "audio/ogg"
        case "pdf": return "application/pdf"
        case "txt", "md": return "text/plain"
        case "csv": return "text/csv"
        case "xml": return "application/xml"
        case "wasm": return "application/wasm"
        default: return "application/octet-stream"
        }
    }

    static func isText(_ mime: String) -> Bool {
        mime.hasPrefix("text/") || ["application/json", "application/xml", "image/svg+xml", "application/xhtml+xml"].contains(mime)
    }
}
