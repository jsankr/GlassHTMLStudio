import Foundation

/// Validated request from a document's JavaScript to schedule a local notification.
/// Called from `GlassStudio.scheduleReminder({...})` in the page.
struct ReminderRequest: Equatable {
    enum Repeat: String, Equatable { case none, daily, weekly }

    static let maxTitle = 120
    static let maxBody = 1000
    static let maxHorizon: TimeInterval = 366 * 24 * 3600
    static let maxPerDocument = 20
    static let maxTotal = 60   // iOS keeps at most 64 pending local notifications per app

    var id: String
    var title: String
    var body: String
    var fireDate: Date
    var repeats: Repeat

    static func notificationIdentifier(documentID: UUID, reminderID: String) -> String {
        "glass.\(documentID.uuidString.lowercased()).\(reminderID)"
    }

    static func documentID(fromNotificationIdentifier identifier: String) -> UUID? {
        let parts = identifier.split(separator: ".", maxSplits: 2)
        guard parts.count == 3, parts[0] == "glass" else { return nil }
        return UUID(uuidString: String(parts[1]))
    }

    static func parse(_ payload: [String: Any], now: Date = Date()) throws -> ReminderRequest {
        let title = (payload["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw BridgeError.invalid("A reminder needs a title.") }
        guard title.count <= maxTitle else { throw BridgeError.invalid("Title is longer than \(maxTitle) characters.") }
        let body = (payload["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count <= maxBody else { throw BridgeError.invalid("Body is longer than \(maxBody) characters.") }

        let id: String
        if let raw = payload["id"] as? String {
            guard !raw.isEmpty, raw.count <= 64,
                  raw.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" })
            else { throw BridgeError.invalid("id may contain only letters, digits, - and _ (max 64).") }
            id = raw
        } else {
            id = UUID().uuidString.lowercased()
        }

        let fire: Date
        if let delay = number(payload["delaySeconds"]) {
            guard delay.isFinite, delay >= 1 else { throw BridgeError.invalid("delaySeconds must be at least 1.") }
            fire = now.addingTimeInterval(delay)
        } else if let ms = number(payload["date"]) {
            guard ms.isFinite else { throw BridgeError.invalid("date is not a valid time.") }
            fire = Date(timeIntervalSince1970: ms / 1000)
        } else if let iso = payload["date"] as? String, let parsed = parseISODate(iso) {
            fire = parsed
        } else {
            throw BridgeError.invalid("Provide delaySeconds or date (ISO 8601 string or milliseconds).")
        }
        guard fire > now else { throw BridgeError.invalid("The reminder time is in the past.") }
        guard fire.timeIntervalSince(now) <= maxHorizon else { throw BridgeError.invalid("Reminders can be at most one year ahead.") }

        let repeats: Repeat
        switch payload["repeats"] {
        case nil, is NSNull: repeats = .none
        case let s as String:
            guard let r = Repeat(rawValue: s.lowercased()) else { throw BridgeError.invalid("repeats must be \"daily\", \"weekly\" or omitted.") }
            repeats = r
        default: throw BridgeError.invalid("repeats must be \"daily\", \"weekly\" or omitted.")
        }
        return ReminderRequest(id: id, title: title, body: body, fireDate: fire, repeats: repeats)
    }

    static func parseISODate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func number(_ value: Any?) -> Double? {
        switch value {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber where !(n is Bool): return n.doubleValue
        default: return nil
        }
    }
}

/// Validated request from `GlassStudio.localFetch(url, options)`: a native HTTP call that may reach
/// only local network devices. It exists because devices rarely send CORS headers, so a page's own
/// `fetch()` to a thermostat or smart plug usually fails.
struct LocalFetchRequest: Equatable {
    static let allowedMethods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"]
    static let maxRequestBody = 1 * 1024 * 1024
    static let maxResponseBody = 5 * 1024 * 1024
    static let forbiddenHeaders: Set<String> = ["host", "content-length", "connection", "cookie", "transfer-encoding"]

    var url: URL
    var method: String
    var headers: [String: String]
    var body: Data?
    var timeout: TimeInterval

    static func parse(_ payload: [String: Any]) throws -> LocalFetchRequest {
        guard let raw = payload["url"] as? String, let url = URL(string: raw.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { throw BridgeError.invalid("localFetch needs an http:// or https:// URL.") }
        guard LocalNetworkHost.isLocal(url: url) else {
            throw BridgeError.denied("localFetch may only reach devices on your local network (private addresses, .local names).")
        }
        let method = (payload["method"] as? String ?? "GET").uppercased()
        guard allowedMethods.contains(method) else { throw BridgeError.invalid("Unsupported method \(method).") }

        var headers: [String: String] = [:]
        if let h = payload["headers"] as? [String: Any] {
            guard h.count <= 50 else { throw BridgeError.invalid("Too many headers.") }
            for (k, v) in h {
                guard let value = v as? String, !k.isEmpty, k.count <= 100, value.count <= 4096,
                      !k.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == ":" || $0 == "\0" }),
                      !value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else { throw BridgeError.invalid("Invalid header \(k).") }
                guard !forbiddenHeaders.contains(k.lowercased()) else { continue }
                headers[k] = value
            }
        }
        var body: Data?
        if let b = payload["body"] as? String {
            let data = Data(b.utf8)
            guard data.count <= maxRequestBody else { throw BridgeError.invalid("Request body is larger than 1 MB.") }
            guard method != "GET" && method != "HEAD" else { throw BridgeError.invalid("\(method) requests cannot have a body.") }
            body = data
        }
        let timeout = min(30, max(1, ReminderRequest.number(payload["timeout"]) ?? 15))
        return LocalFetchRequest(url: url, method: method, headers: headers, body: body, timeout: timeout)
    }

    /// Redirects are followed only while they stay on the local network.
    static func allowsRedirect(to url: URL?) -> Bool {
        guard let url else { return false }
        return LocalNetworkHost.isLocal(url: url)
    }

    static func responsePayload(status: Int, headers: [AnyHashable: Any], body: Data, url: URL?) -> [String: Any] {
        var h: [String: String] = [:]
        for (k, v) in headers { if let k = k as? String { h[k.lowercased()] = "\(v)" } }
        let text = String(data: body, encoding: .utf8)
        var payload: [String: Any] = ["status": status, "ok": (200...299).contains(status), "headers": h, "url": url?.absoluteString ?? ""]
        if let text { payload["body"] = text } else { payload["bodyBase64"] = body.base64EncodedString() }
        return payload
    }
}

enum BridgeError: LocalizedError, Equatable {
    case invalid(String), denied(String), limit(String)
    var errorDescription: String? {
        switch self { case .invalid(let m), .denied(let m), .limit(let m): return m }
    }
}

/// JavaScript injected into documents that have JavaScript enabled. It exposes a small, explicit API;
/// each capability is still checked natively against the document's permissions.
enum BridgeScript {
    static let handlerName = "glassStudio"
    static let source = """
    (() => {
      if (window.GlassStudio) return;
      const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
      if (!h) return;
      const call = (action, payload) => h.postMessage(Object.assign({}, payload || {}, { action }));
      Object.defineProperty(window, 'GlassStudio', { value: Object.freeze({
        version: 1,
        scheduleReminder: (o) => call('scheduleReminder', o),
        cancelReminder: (id) => call('cancelReminder', { id: String(id) }),
        listReminders: () => call('listReminders'),
        localFetch: (url, o) => call('localFetch', Object.assign({}, o || {}, { url: String(url) })),
      }), writable: false, configurable: false });
    })();
    """
}
