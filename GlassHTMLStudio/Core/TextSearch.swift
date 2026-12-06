import Foundation

/// Plain-text search helpers shared by the source editor and the library-wide "Search in HTML".
enum TextSearch {
    /// UTF-16 ranges (suitable for UITextView / NSString) of every occurrence of `query`.
    static func ranges(of query: String, in text: String, caseSensitive: Bool, limit: Int = 10_000) -> [NSRange] {
        guard !query.isEmpty, !text.isEmpty, limit > 0 else { return [] }
        let ns = NSString(string: text)
        var options: NSString.CompareOptions = [.literal]
        if !caseSensitive { options.insert(.caseInsensitive) }
        var result: [NSRange] = []
        var searchRange = NSRange(location: 0, length: ns.length)
        while searchRange.length > 0 {
            let found = ns.range(of: query, options: options, range: searchRange)
            if found.location == NSNotFound || found.length == 0 { break }
            result.append(found)
            if result.count >= limit { break }
            let next = found.location + found.length
            searchRange = NSRange(location: next, length: ns.length - next)
        }
        return result
    }

    /// Replaces every occurrence and reports how many were replaced.
    static func replaceAll(_ query: String, with replacement: String, in text: String, caseSensitive: Bool) -> (text: String, count: Int) {
        let found = ranges(of: query, in: text, caseSensitive: caseSensitive, limit: .max)
        guard !found.isEmpty else { return (text, 0) }
        let ns = NSMutableString(string: text)
        for r in found.reversed() { ns.replaceCharacters(in: r, with: replacement) }
        return (String(describing: ns), found.count)
    }

    /// Offsets (UTF-16) where each line starts. Line 1 starts at 0.
    static func lineStarts(in text: String) -> [Int] {
        var starts = [0]
        var offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 10 { starts.append(offset) }
        }
        return starts
    }

    /// 1-based line and column for a UTF-16 offset.
    static func lineAndColumn(of location: Int, lineStarts: [Int]) -> (line: Int, column: Int) {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= location { lo = mid } else { hi = mid - 1 }
        }
        return (lo + 1, location - lineStarts[lo] + 1)
    }

    /// UTF-16 offset where a 1-based line starts, clamped to the text.
    static func offset(ofLine line: Int, lineStarts: [Int]) -> Int {
        let index = min(max(line, 1), lineStarts.count) - 1
        return lineStarts[index]
    }

    /// A single-line excerpt around a match, for result lists.
    static func snippet(in text: String, around range: NSRange, radius: Int = 40) -> String {
        let ns = NSString(string: text)
        let lineRange = ns.lineRange(for: NSRange(location: range.location, length: 0))
        let start = max(lineRange.location, range.location - radius)
        let end = min(lineRange.location + lineRange.length, range.location + range.length + radius)
        guard end > start else { return "" }
        var piece = ns.substring(with: NSRange(location: start, length: end - start))
        piece = piece.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if start > lineRange.location { piece = "…" + piece }
        if end < lineRange.location + lineRange.length, !piece.hasSuffix("\n") { piece += "…" }
        return piece
    }
}
