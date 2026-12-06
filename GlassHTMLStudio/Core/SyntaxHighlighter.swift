import Foundation

/// Lightweight, regex-based syntax highlighting for HTML, CSS and JavaScript.
/// Produces ranges only; the editor maps kinds to colours. Later tokens override earlier ones.
enum SyntaxHighlighter {
    enum Kind: String, CaseIterable { case tag, attribute, string, comment, doctype, entity, keyword, property, number }
    enum Language { case html, css, javascript, plain }

    struct Token: Equatable { let range: NSRange; let kind: Kind }

    /// Files larger than this are shown without highlighting to keep typing responsive.
    static let maxLength = 400_000

    static func language(forFileName name: String) -> Language {
        switch (name as NSString).pathExtension.lowercased() {
        case "html", "htm", "xhtml", "svg", "xml": return .html
        case "css": return .css
        case "js", "mjs", "cjs", "json", "ts": return .javascript
        default: return .plain
        }
    }

    static func tokens(for text: String, language: Language) -> [Token] {
        let length = NSString(string: text).length
        guard length > 0, length <= maxLength else { return [] }
        let all = NSRange(location: 0, length: length)
        var out: [Token] = []
        switch language {
        case .plain: return []
        case .css: out += css(text, in: all)
        case .javascript: out += javascript(text, in: all)
        case .html:
            out += matches(Patterns.tagName, text, all, .tag)
            for tag in Patterns.openTag.matches(in: text, options: [], range: all).map(\.range) {
                out += matches(Patterns.attribute, text, tag, .attribute, group: 1)
                out += matches(Patterns.attrValue, text, tag, .string)
            }
            out += matches(Patterns.entity, text, all, .entity)
            for r in innerRanges(Patterns.styleBlock, text, all) { out += css(text, in: r) }
            for r in innerRanges(Patterns.scriptBlock, text, all) { out += javascript(text, in: r) }
            out += matches(Patterns.doctype, text, all, .doctype)
            out += matches(Patterns.htmlComment, text, all, .comment)
        }
        return out
    }

    private static func css(_ text: String, in range: NSRange) -> [Token] {
        matches(Patterns.cssProperty, text, range, .property, group: 1)
            + matches(Patterns.number, text, range, .number)
            + matches(Patterns.quoted, text, range, .string)
            + matches(Patterns.blockComment, text, range, .comment)
    }

    private static func javascript(_ text: String, in range: NSRange) -> [Token] {
        matches(Patterns.jsKeyword, text, range, .keyword)
            + matches(Patterns.number, text, range, .number)
            + matches(Patterns.jsString, text, range, .string)
            + matches(Patterns.blockComment, text, range, .comment)
            + matches(Patterns.lineComment, text, range, .comment)
    }

    private static func matches(_ re: NSRegularExpression, _ text: String, _ range: NSRange, _ kind: Kind, group: Int = 0) -> [Token] {
        re.matches(in: text, options: [], range: range).compactMap { m in
            let r = m.range(at: group)
            return r.location == NSNotFound || r.length == 0 ? nil : Token(range: r, kind: kind)
        }
    }

    private static func innerRanges(_ re: NSRegularExpression, _ text: String, _ range: NSRange) -> [NSRange] {
        re.matches(in: text, options: [], range: range).map { $0.range(at: 1) }.filter { $0.location != NSNotFound && $0.length > 0 }
    }

    private enum Patterns {
        static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
            try! NSRegularExpression(pattern: p, options: o)
        }
        static let openTag = re("<[A-Za-z][^<>]*>")
        static let tagName = re("</?[A-Za-z][A-Za-z0-9:-]*|/?>")
        static let attribute = re("(?<=[\\s\"'])([A-Za-z_:@][-A-Za-z0-9_:.@]*)(?=\\s*=)")
        static let attrValue = re("(?<==)\\s*(\"[^\"]*\"|'[^']*')")
        static let entity = re("&(#[0-9]+|#x[0-9A-Fa-f]+|[A-Za-z][A-Za-z0-9]*);")
        static let doctype = re("<!doctype[^>]*>", [.caseInsensitive])
        static let htmlComment = re("<!--[\\s\\S]*?(-->|$)")
        static let styleBlock = re("<style\\b[^>]*>([\\s\\S]*?)</style>", [.caseInsensitive])
        static let scriptBlock = re("<script\\b[^>]*>([\\s\\S]*?)</script>", [.caseInsensitive])
        static let cssProperty = re("(?<=[{;\\s])(-?-?[A-Za-z][-A-Za-z0-9]*)\\s*:(?![^{]*\\{)")
        static let number = re("(?<![A-Za-z0-9_#.-])-?[0-9]+(\\.[0-9]+)?(px|em|rem|%|vh|vw|s|ms|deg)?\\b")
        static let quoted = re("\"[^\"\\n]*\"|'[^'\\n]*'")
        static let jsString = re("\"(\\\\.|[^\"\\\\\\n])*\"|'(\\\\.|[^'\\\\\\n])*'|`(\\\\.|[^`\\\\])*`")
        static let blockComment = re("/\\*[\\s\\S]*?(\\*/|$)")
        static let lineComment = re("(?<![:\"'\\\\])//[^\\n]*")
        static let jsKeyword = re("\\b(async|await|break|case|catch|class|const|continue|default|delete|do|else|export|extends|false|finally|for|function|if|import|in|instanceof|let|new|null|of|return|super|switch|this|throw|true|try|typeof|undefined|var|void|while|yield)\\b")
    }
}
