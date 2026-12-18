import Foundation

/// Canonical JSON of envelopes (server/docs/api-envelopes.md, "JSON canônico
/// que o aparelho assina"): the subset of JCS (RFC 8785) the device payload,
/// the field layout and the signing record use.
///
/// - keys of each object in ascending order of their UTF-8 bytes; no spaces;
/// - strings escape only `"`, `\` and U+0000..U+001F (`\b`, `\t`, `\n`, `\f`,
///   `\r`, the others as `\u00xx` in lowercase hex); everything else goes as
///   is in UTF-8 (`/`, `<`, `>`, `&`, accents, emoji, U+2028, U+2029). Text
///   is never normalized. (A Swift `String` cannot hold a lone surrogate, so
///   there is none to refuse here);
/// - numbers: integers only, up to ±(2^53 − 1); `true`, `false`, `null`.
///   [JSONValue] keeps numbers as `Double`, so an integer written with a
///   fraction (`1.0`) counts as the integer.
///
/// The server writes the same bytes (`internal/modules/envelopes/canon.go`);
/// both are tested against the same vectors.
public enum EnvelopeCanon {
    /// Biggest integer the canonical form takes (2^53 − 1, exact in a `Double`).
    public static let maxInteger: Double = 9_007_199_254_740_991

    /// The canonical text of [value]. Throws `invalid_request` on a fraction
    /// or a number past [maxInteger].
    public static func encode(_ value: JSONValue) throws -> String {
        var out = ""
        try write(value, &out)
        return out
    }

    /// The canonical UTF-8 bytes of [value].
    public static func bytes(_ value: JSONValue) throws -> Data { Data(try encode(value).utf8) }

    /// `"sha256:" + hex` of the canonical bytes of [value] (the `layout_sha256`, `record_sha256` format).
    public static func sha256(_ value: JSONValue) throws -> String { ESignature.sha256Of(try bytes(value)) }

    /// Compares two strings by their UTF-8 bytes (not by `String` order,
    /// which follows Unicode canonical equivalence). Negative, zero or positive.
    public static func compareUtf8(_ a: String, _ b: String) -> Int {
        var i = a.utf8.makeIterator()
        var j = b.utf8.makeIterator()
        while true {
            switch (i.next(), j.next()) {
            case (nil, nil): return 0
            case (nil, _): return -1
            case (_, nil): return 1
            case let (x?, y?): if x != y { return x < y ? -1 : 1 }
            }
        }
    }

    private static func write(_ v: JSONValue, _ out: inout String) throws {
        switch v {
        case .null:
            out += "null"
        case .bool(let b):
            out += b ? "true" : "false"
        case .number(let n):
            guard n.isFinite, n.rounded(.towardZero) == n, abs(n) <= maxInteger else {
                throw NotificMeError(code: "invalid_request", message: "canonical JSON takes integers only: \(n)")
            }
            out += String(Int64(n))
        case .string(let s):
            string(s, &out)
        case .array(let items):
            out += "["
            for (k, item) in items.enumerated() {
                if k > 0 { out += "," }
                try write(item, &out)
            }
            out += "]"
        case .object(let fields):
            out += "{"
            for (k, key) in fields.keys.sorted(by: { compareUtf8($0, $1) < 0 }).enumerated() {
                if k > 0 { out += "," }
                string(key, &out)
                out += ":"
                try write(fields[key] ?? .null, &out)
            }
            out += "}"
        }
    }

    private static let hex = Array("0123456789abcdef".unicodeScalars)

    private static func string(_ s: String, _ out: inout String) {
        var scalars = String.UnicodeScalarView()
        scalars.append("\"")
        for c in s.unicodeScalars {
            switch c {
            case "\"": scalars.append(contentsOf: "\\\"".unicodeScalars)
            case "\\": scalars.append(contentsOf: "\\\\".unicodeScalars)
            case "\u{08}": scalars.append(contentsOf: "\\b".unicodeScalars)
            case "\t": scalars.append(contentsOf: "\\t".unicodeScalars)
            case "\n": scalars.append(contentsOf: "\\n".unicodeScalars)
            case "\u{0C}": scalars.append(contentsOf: "\\f".unicodeScalars)
            case "\r": scalars.append(contentsOf: "\\r".unicodeScalars)
            default:
                if c.value < 0x20 {
                    scalars.append(contentsOf: "\\u00".unicodeScalars)
                    scalars.append(hex[Int(c.value >> 4)])
                    scalars.append(hex[Int(c.value & 0xF)])
                } else {
                    scalars.append(c)
                }
            }
        }
        scalars.append("\"")
        out.unicodeScalars.append(contentsOf: scalars)
    }
}
