import Foundation

/// Decides which hosts count as "local devices": private, link-local and loopback addresses,
/// and local-only host names such as `thermostat.local` or `router.home.arpa`.
enum LocalNetworkHost {
    static let localSuffixes = [".local", ".home.arpa", ".lan", ".internal", ".localdomain"]

    static func isLocal(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased().trimmingCharacters(in: .whitespaces)
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        if let octets = ipv4Octets(host) { return isPrivateIPv4(octets) }
        if host.contains(":") { return isLocalIPv6(host) }
        // Host names: allowed only with local-only suffixes, or unqualified single labels (e.g. "nas").
        guard host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else { return false }
        if localSuffixes.contains(where: { host.hasSuffix($0) }) { return true }
        // Reject single labels the system resolver would read as a number (e.g. "134744072" or
        // "0x08080808" both mean 8.8.8.8), which would otherwise smuggle an internet address through.
        if !host.contains("."), !host.allSatisfy(\.isNumber), !host.hasPrefix("0x") { return true }
        return false
    }

    static func isLocal(url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "ws", "wss"].contains(scheme),
              let host = url.host, url.user == nil, url.password == nil else { return false }
        return isLocal(host)
    }

    /// Strict dotted-quad parser: exactly four decimal octets, no leading zeros, no hex/octal tricks.
    static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            if p.count > 1 && p.hasPrefix("0") { return nil }
            guard let v = Int(p), v <= 255 else { return nil }
            octets.append(v)
        }
        return octets
    }

    static func isPrivateIPv4(_ o: [Int]) -> Bool {
        switch (o[0], o[1]) {
        case (10, _), (127, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (169, 254): return true
        default: return false
        }
    }

    static func isLocalIPv6(_ host: String) -> Bool {
        let h = host.split(separator: "%").first.map(String.init) ?? host  // drop zone id (fe80::1%en0)
        if h == "::1" { return true }
        guard let first = h.split(separator: ":", omittingEmptySubsequences: true).first,
              let value = UInt16(first, radix: 16), !h.hasPrefix("::") else { return false }
        if value & 0xFFC0 == 0xFE80 { return true }   // fe80::/10 link-local
        if value & 0xFE00 == 0xFC00 { return true }   // fc00::/7 unique local
        return false
    }
}

/// Generates WebKit content-blocking rules (WKContentRuleList JSON) for a network access level.
/// WebKit's rule regex has no alternation or counted repetition, so each allowed pattern is its own rule.
enum ContentRules {
    static let remoteSchemes = ["https?", "wss?"]

    /// Host patterns, after `^scheme://`, that identify local devices. Must stay in step with `LocalNetworkHost`.
    static let localHostPatterns: [String] = [
        "localhost[:/]",
        "[^/:]*\\.localhost[:/]",
        "127\\.",
        "10\\.",
        "192\\.168\\.",
        "169\\.254\\.",
        "172\\.1[6-9]\\.",
        "172\\.2[0-9]\\.",
        "172\\.3[0-1]\\.",
        "\\[::1\\]",
        "\\[fe[89ab][0-9a-f]:",
        "\\[f[cd][0-9a-f][0-9a-f]:",
        "[^/:.]*[a-z][^/:.]*[:/]",          // unqualified single-label names such as http://nas/
        "[^/:]*\\.local[:/]",
        "[^/:]*\\.home\\.arpa[:/]",
        "[^/:]*\\.lan[:/]",
        "[^/:]*\\.internal[:/]",
        "[^/:]*\\.localdomain[:/]",
    ]

    /// `nil` means no rules are needed (full internet access).
    static func json(for access: NetworkAccess) -> String? {
        var rules: [[String: Any]] = []
        switch access {
        case .internet:
            return nil
        case .offline:
            for s in remoteSchemes { rules.append(block("^\(s)://")) }
        case .localDevices:
            for s in remoteSchemes { rules.append(block("^\(s)://")) }
            for s in remoteSchemes {
                for p in localHostPatterns {
                    rules.append(["trigger": ["url-filter": "^\(s)://\(p)"], "action": ["type": "ignore-previous-rules"]])
                }
            }
        }
        let data = try! JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func identifier(for access: NetworkAccess) -> String { "GlassStudio.\(access.rawValue).v2" }

    /// URL filters in the rule list for a level, for tests that compare against `LocalNetworkHost`.
    static func allowedLocalRegexes() -> [String] {
        remoteSchemes.flatMap { s in localHostPatterns.map { "^\(s)://\($0)" } }
    }

    private static func block(_ filter: String) -> [String: Any] {
        ["trigger": ["url-filter": filter], "action": ["type": "block"]]
    }
}
