import Foundation

// How the Kotlin client reads JSON (ignoreUnknownKeys, coerceInputValues,
// explicitNulls = false), for the inbox models: unknown keys are ignored, and
// a missing, null or unknown value becomes the field's default, so a newer
// server never breaks an older app. Encoding writes every non-nil field.

extension KeyedDecodingContainer {
    /// An enum field: missing, null or a value this version does not know → [fallback].
    func coerced<T: RawRepresentable>(_ key: Key, or fallback: T) -> T where T.RawValue == String {
        coerced(key) ?? fallback
    }

    /// An optional enum field: missing, null or a value this version does not know → nil.
    func coerced<T: RawRepresentable>(_ key: Key) -> T? where T.RawValue == String {
        guard let raw = try? decodeIfPresent(String.self, forKey: key) else { return nil }
        return T(rawValue: raw)
    }

    /// A whole number, also when sent as text (`"version": "0"`); missing,
    /// null or unreadable → [fallback].
    func wholeNumber<T: FixedWidthInteger & Decodable>(_ key: Key, or fallback: T) -> T {
        wholeNumber(key) ?? fallback
    }

    /// A whole number, also when sent as text; nil when missing, null or unreadable.
    func wholeNumber<T: FixedWidthInteger & Decodable>(_ key: Key) -> T? {
        if let v = try? decodeIfPresent(T.self, forKey: key) { return v }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return T(s.trimmingCharacters(in: .whitespaces)) }
        if let d = try? decodeIfPresent(Double.self, forKey: key), d.rounded() == d { return T(exactly: d) }
        return nil
    }
}

extension JSONValue {
    /// This value read as [T] (the `data` of a sync change).
    func decoded<T: Decodable>(as type: T.Type) throws -> T {
        try Wire.decoder().decode(T.self, from: Wire.encoder().encode(self))
    }
}

extension Timestamps {
    /// [date] as the API writes it: RFC 3339 in UTC, with milliseconds.
    static func iso8601(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }
}
