import Foundation

/// Links in a text and which of them point to a document (docs/28, E19). The
/// same rule as `findDocumentLinks` in `packages/api-types` and the server
/// (`contacts/doclinks.go`):
///
/// - on a questionnaire that asks for the signature, a document link in the
///   title or text shows "To sign a document, send it as an envelope" (never
///   blocks);
/// - on the screen of whoever signs, every link ([find]) shows "This link is
///   not part of what you sign".
///
/// The signature covers only the text shown: a link and the file behind it
/// are never part of what was signed.
public enum DocumentLinks {
    /// Extensions that make a link a document link, at the end of the path (before `?` and `#`), ignoring case.
    public static let extensions: [String] = [".pdf", ".docx", ".doc", ".odt", ".rtf", ".pages"]

    /// Hosts of document storage and e-signature services: the host itself or any subdomain of it.
    public static let hosts: [String] = [
        "docs.google.com",
        "drive.google.com",
        "dropbox.com",
        "dropboxusercontent.com",
        "onedrive.live.com",
        "1drv.ms",
        "sharepoint.com",
        "box.com",
        "icloud.com",
        "docusign.com",
        "docusign.net",
        "clicksign.com",
        "zapsign.com.br",
        "d4sign.com.br",
        "autentique.com.br",
        "adobesign.com",
        "echosign.com",
        "hellosign.com",
        "dropboxsign.com",
        "pandadoc.com",
        "signnow.com",
        "docsend.com",
    ]

    // `\s` is any Unicode space in ICU, as in JavaScript.
    private static let link: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"https?://[^\s<>()"'`]+"#, options: [.caseInsensitive]
    )

    private static let trailing: Set<Character> = [".", ",", ";", ":", "!", "?"]

    /// Every `http`/`https` link in [text], in order and without repeats (trailing punctuation left out).
    public static func find(_ text: String) -> [String] {
        guard let link else { return [] }
        var out: [String] = []
        var seen = Set<String>()
        let ns = text as NSString
        for m in link.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var url = ns.substring(with: m.range)
            while let last = url.last, trailing.contains(last) { url.removeLast() }
            if !url.isEmpty, seen.insert(url).inserted { out.append(url) }
        }
        return out
    }

    /// The document links in [text], in order and without repeats.
    public static func findDocuments(_ text: String) -> [String] { find(text).filter(isDocument) }

    /// Whether one URL is a document link (by host or by extension).
    public static func isDocument(_ url: String) -> Bool {
        guard let sep = url.range(of: "://") else { return false }
        let scheme = url[..<sep.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { return false }
        let rest = url[sep.upperBound...]
        let authority = rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != "\\" }
        var host = (authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority).lowercased()
        if host.hasPrefix("[") {
            host = (host.firstIndex(of: "]").map { String(host[..<$0]) } ?? host) + "]"
        } else if let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        if host.isEmpty { return false }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if hosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) { return true }
        var path = rest.dropFirst(authority.count)
        if let hash = path.firstIndex(of: "#") { path = path[..<hash] }
        if let query = path.firstIndex(of: "?") { path = path[..<query] }
        let lower = path.lowercased()
        return extensions.contains { lower.hasSuffix($0) }
    }
}
