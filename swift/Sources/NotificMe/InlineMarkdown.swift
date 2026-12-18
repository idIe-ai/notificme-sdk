import Foundation

/// Light Markdown of the card protocol: what the `text` block and a question's
/// `context` may use.
///
/// Inline marks:
/// - `**bold**`, `*italic*` (or `_italic_`), `` `code` ``;
/// - `[label](https://…)` and a bare http(s) address, which becomes a link;
/// - `\` before one of those marks shows the mark as text;
/// - line breaks are kept.
///
/// Blocks, read line by line (split on `\n`), before the inline marks ([blocks]):
/// - `- item` at column 0: a bullet item;
/// - `1. item` or `1) item` (1 to 3 digits) at column 0: a numbered item, the
///   number kept as written (never renumbered);
/// - `>` at column 0, then an optional space: a quote line;
/// - consecutive lines of the same kind form one list or one quote; an empty
///   line, or a line of another kind, ends it;
/// - any other line is paragraph text (line breaks and empty lines kept);
///   `\- `, `\>` and `\1. ` at the start show the marker as text.
///
/// Nothing else: no HTML, no images, no headings, no tables, no nesting.
/// Links only with http or https; any other scheme shows just the label, as
/// text. A notification `summary` is not Markdown: with `markdown: false` only
/// bare addresses become links, and there are no blocks.
///
/// The same algorithm runs on the web (`packages/ui/src/lib/inlineMarkdown.ts`),
/// on the server (`server/internal/protocol/markdown.go`) and in the Kotlin
/// client: change them together.
public enum InlineMarkdown {
    /// Splits [text] into spans, without the block rules.
    public static func parse(_ text: String, markdown: Bool = true) -> [InlineSpan] {
        var p = InlineParser(text, markdown: markdown)
        return p.run()
    }

    /// Splits [text] into paragraphs, lists and quotes, each with its inline
    /// spans. With [markdown] false (a notification summary) the whole text is
    /// one [MdBlock.text] of [parse].
    public static func blocks(_ text: String, markdown: Bool = true) -> [MdBlock] {
        markdown ? BlockParser.run(text) : [.text(parse(text, markdown: false))]
    }

    /// Clean text without marks (`[x](url)` → `x`), for push, full-screen
    /// alerts and list previews. A bullet item becomes `• item`, a numbered
    /// one `3. item` (the number as written) and a quote line just its text;
    /// lines stay separated by `\n`.
    public static func plain(_ text: String) -> String {
        blocks(text).map { block -> String in
            switch block {
            case .text(let spans):
                return plain(spans)
            case .list(_, let items):
                return items.map { ($0.number.map { "\($0). " } ?? "• ") + plain($0.spans) }.joined(separator: "\n")
            case .quote(let lines):
                return lines.map(plain).joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    private static func plain(_ spans: [InlineSpan]) -> String { spans.map(\.text).joined() }

    /// Normalized http(s) URL, or nil for any other scheme or an invalid one.
    public static func safeUrl(_ url: String) -> String? {
        let t = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: { $0.isWhitespace }) else { return nil }
        guard let c = URLComponents(string: t), let scheme = c.scheme?.lowercased() else { return nil }
        guard scheme == "http" || scheme == "https" else { return nil }
        guard let host = c.host, !host.allSatisfy(\.isWhitespace) else { return nil }
        return c.url?.absoluteString ?? t
    }

    static func hostOf(_ url: String) -> String { URLComponents(string: url)?.host ?? "" }
}

/// A block of [InlineMarkdown] text ([InlineMarkdown.blocks]).
public enum MdBlock: Equatable, Sendable {
    /// Paragraph text: one or more lines, joined by `\n` and parsed together
    /// (an empty line is kept, as spacing).
    case text([InlineSpan])
    /// A bullet list ([ordered] false) or a numbered one. No nesting.
    case list(ordered: Bool, items: [Item])
    /// A quote: its lines without the `>`, each with its spans.
    case quote([[InlineSpan]])

    /// One list item: [number] as written (`3`, `10`), nil in a bullet list.
    public struct Item: Equatable, Sendable {
        public var number: String?
        public var spans: [InlineSpan]

        public init(number: String?, spans: [InlineSpan]) {
            self.number = number
            self.spans = spans
        }
    }
}

/// A piece of [InlineMarkdown] text.
public enum InlineSpan: Equatable, Sendable {
    case text(String, bold: Bool = false, italic: Bool = false)
    case code(String)
    /// A link. [host] is the destination's domain; [showHost] says the label
    /// does not reveal the destination, so the domain should be shown next to it.
    case link(text: String, url: String, host: String, showHost: Bool, bold: Bool = false, italic: Bool = false)

    /// The text shown.
    public var text: String {
        switch self {
        case .text(let t, _, _): return t
        case .code(let t): return t
        case .link(let t, _, _, _, _, _): return t
        }
    }
}

/// Groups the lines of a text into [MdBlock]s; the spans of each come from [InlineParser].
private enum BlockParser {
    private enum Line {
        case para(String)
        case item(number: String?, text: String)
        case quote(String)
    }

    /// `^(\d{1,3})[.)] `: the number and where the item's text starts.
    private static func numbered(_ line: String) -> (String, String)? {
        let chars = Array(line)
        var i = 0
        while i < chars.count, i < 4, let a = chars[i].asciiValue, a >= 0x30, a <= 0x39 { i += 1 }
        guard (1...3).contains(i), i + 1 < chars.count, chars[i] == "." || chars[i] == ")", chars[i + 1] == " " else { return nil }
        return (String(chars[0..<i]), String(chars[(i + 2)...]))
    }

    private static func classify(_ line: String) -> Line {
        if line.hasPrefix("- ") { return .item(number: nil, text: String(line.dropFirst(2))) }
        if let m = numbered(line) { return .item(number: m.0, text: m.1) }
        if line.hasPrefix(">") { return .quote(String(line.dropFirst(line.hasPrefix("> ") ? 2 : 1))) }
        // `\- x`, `\> x`, `\1. x`: the marker shown as text, without the backslash.
        if line.hasPrefix("\\") {
            let rest = String(line.dropFirst())
            if case .para = classify(rest) {} else { return .para(rest) }
        }
        return .para(line)
    }

    private static func inline(_ text: String) -> [InlineSpan] { InlineMarkdown.parse(text, markdown: true) }

    static func run(_ text: String) -> [MdBlock] {
        var out: [MdBlock] = []
        var para: [String] = []
        var items: [MdBlock.Item] = []
        var quote: [[InlineSpan]] = []

        func flush() {
            if !para.isEmpty { out.append(.text(inline(para.joined(separator: "\n")))) }
            if let first = items.first { out.append(.list(ordered: first.number != nil, items: items)) }
            if !quote.isEmpty { out.append(.quote(quote)) }
            para.removeAll()
            items.removeAll()
            quote.removeAll()
        }

        for raw in text.components(separatedBy: "\n") {
            switch classify(raw) {
            case .para(let t):
                if !items.isEmpty || !quote.isEmpty { flush() }
                para.append(t)
            case .item(let number, let t):
                // A bullet after a numbered item (or the other way round) starts another list.
                let sameList = !items.isEmpty && (items[0].number != nil) == (number != nil)
                if !sameList { flush() }
                items.append(MdBlock.Item(number: number, spans: inline(t)))
            case .quote(let t):
                if !para.isEmpty || !items.isEmpty { flush() }
                quote.append(inline(t))
            }
        }
        flush()
        return out
    }
}

private struct InlineParser {
    private let s: [Character]
    private let markdown: Bool
    private var out: [InlineSpan] = []
    private var buf = ""
    private var bold = false
    private var italic = false
    private var italicMark: Character = " "

    private static let escapable: Set<Character> = ["\\", "*", "_", "`", "[", "]", "(", ")"]
    private static let trailingPunct: Set<Character> = [".", ",", ";", ":", "!", "?", "'", "\""]

    init(_ text: String, markdown: Bool) {
        s = Array(text)
        self.markdown = markdown
    }

    private func at(_ i: Int) -> Character? { i >= 0 && i < s.count ? s[i] : nil }

    private func index(of c: Character, from: Int) -> Int? {
        var j = max(from, 0)
        while j < s.count {
            if s[j] == c { return j }
            j += 1
        }
        return nil
    }

    private func index(of mark: [Character], from: Int) -> Int? {
        guard !mark.isEmpty, s.count >= mark.count else { return nil }
        var j = max(from, 0)
        while j + mark.count <= s.count {
            if Array(s[j..<(j + mark.count)]) == mark { return j }
            j += 1
        }
        return nil
    }

    mutating func run() -> [InlineSpan] {
        var i = 0
        while i < s.count {
            let c = s[i]
            if markdown, c == "\\", i + 1 < s.count, Self.escapable.contains(s[i + 1]) {
                buf.append(s[i + 1])
                i += 2
                continue
            }
            if markdown, c == "`", let end = index(of: "`", from: i + 1), end > i + 1 {
                flush()
                out.append(.code(String(s[(i + 1)..<end])))
                i = end + 1
                continue
            }
            if markdown, c == "[", let link = labeledLink(i) {
                flush()
                if let url = InlineMarkdown.safeUrl(link.url) {
                    out.append(linkSpan(link.label, url))
                } else if !link.label.isEmpty {
                    out.append(.text(link.label, bold: bold, italic: italic))
                }
                i = link.end
                continue
            }
            if markdown, c == "*", at(i + 1) == "*" {
                if bold || (hasCloser(i + 2, ["*", "*"]) && !(at(i + 2) ?? " ").isWhitespace) {
                    flush()
                    bold.toggle()
                    i += 2
                    continue
                }
            }
            if markdown, c == "*" || c == "_" {
                if italic, c == italicMark {
                    flush()
                    italic = false
                    i += 1
                    continue
                }
                let prev = at(i - 1) ?? " "
                let next = at(i + 1) ?? " "
                let opensWord = c == "*" || !(prev.isLetter || prev.isNumber)
                if !italic, opensWord, !next.isWhitespace, next != c, hasCloser(i + 1, [c]) {
                    flush()
                    italic = true
                    italicMark = c
                    i += 1
                    continue
                }
            }
            if c == "h" || c == "H", startsUrl(i), let raw = bareUrl(i), let url = InlineMarkdown.safeUrl(raw) {
                flush()
                out.append(.link(text: raw, url: url, host: InlineMarkdown.hostOf(url), showHost: false, bold: bold, italic: italic))
                i += raw.count
                continue
            }
            buf.append(c)
            i += 1
        }
        flush()
        return out
    }

    private mutating func flush() {
        if buf.isEmpty { return }
        out.append(.text(buf, bold: bold, italic: italic))
        buf = ""
    }

    private func linkSpan(_ label: String, _ url: String) -> InlineSpan {
        let host = InlineMarkdown.hostOf(url)
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = trimmed.isEmpty ? url : trimmed
        return .link(text: shown, url: url, host: host, showHost: !Self.labelShowsDestination(shown, url, host), bold: bold, italic: italic)
    }

    private func hasCloser(_ from: Int, _ mark: [Character]) -> Bool {
        guard let at = index(of: mark, from: from), at > from else { return false }
        return !s[at - 1].isWhitespace
    }

    private struct Labeled {
        var label: String
        var url: String
        var end: Int
    }

    private func labeledLink(_ start: Int) -> Labeled? {
        guard let close = index(of: ["]", "("], from: start + 1) else { return nil }
        let label = String(s[(start + 1)..<close])
        if label.contains("\n") || label.contains("[") { return nil }
        var depth = 0
        var j = close + 2
        while j < s.count {
            let ch = s[j]
            if ch.isWhitespace { return nil }
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                if depth == 0 {
                    let url = String(s[(close + 2)..<j])
                    return url.isEmpty ? nil : Labeled(label: label, url: url, end: j + 1)
                }
                depth -= 1
            }
            j += 1
        }
        return nil
    }

    private func startsUrl(_ i: Int) -> Bool {
        if let prev = at(i - 1), prev.isLetter || prev.isNumber || prev == "_" || prev == "/" { return false }
        let head = String(s[i..<min(s.count, i + 8)]).lowercased()
        return head.hasPrefix("http://") || head.hasPrefix("https://")
    }

    private func bareUrl(_ start: Int) -> String? {
        var end = start
        while end < s.count, !s[end].isWhitespace, !"<>\"".contains(s[end]) { end += 1 }
        var url = Array(s[start..<end])
        while let last = url.last {
            if Self.trailingPunct.contains(last) {
                url.removeLast()
            } else if last == ")", url.filter({ $0 == "(" }).count < url.filter({ $0 == ")" }).count {
                url.removeLast()
            } else {
                break
            }
        }
        let text = String(url)
        return text.range(of: "^https?://[^/]", options: [.regularExpression, .caseInsensitive]) != nil ? text : nil
    }

    private static func labelShowsDestination(_ label: String, _ url: String, _ host: String) -> Bool {
        let l = trimEnd(label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), "/")
        let u = trimEnd(url.lowercased(), "/")
        let noScheme = u.hasPrefix("https://") ? String(u.dropFirst(8)) : u.hasPrefix("http://") ? String(u.dropFirst(7)) : u
        let noWww = noScheme.hasPrefix("www.") ? String(noScheme.dropFirst(4)) : noScheme
        return l == u || l == noScheme || l == host.lowercased() || l == noWww
    }

    private static func trimEnd(_ s: String, _ c: Character) -> String {
        var out = s
        while out.last == c { out.removeLast() }
        return out
    }
}
