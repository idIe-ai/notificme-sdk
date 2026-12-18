import Foundation

/// The device proof of [AuthMethod.biometric] (or [AuthMethod.devicePin] when
/// the device passcode unlocked the key): the answer signed by the device key
/// (ES256, P-256 with SHA-256, kept by the app — on iOS in the Secure
/// Enclave), which only signs after Face ID or the passcode. The server checks
/// the signature, so a level 2 question is answered with the key alone,
/// without an authenticator code; the receipt records which unlock it was. Only where
/// [QuestionSet.answerableWithBiometrics] is true. Both fields are base64url
/// without padding.
///
/// ```swift
/// let proof = try await ReplyDeviceProof.sign(
///     questionSet: qs, answers: answers, deviceId: device.id, keyId: keyId
/// ) { payload in
///     // ECDSA over SHA-256 of payload, DER (X9.62) encoded:
///     try secureEnclaveKey.signature(for: payload).derRepresentation
/// }
/// try await client.reply(qs, answers: answers, authMethod: .biometric, deviceProof: proof)
/// ```
public struct ReplyDeviceProof: Codable, Equatable, Sendable {
    /// The exact signed bytes ([payloadOf]), base64url.
    public var payload: String
    /// The ECDSA signature of [payload], DER encoded, base64url.
    public var signature: String

    public init(payload: String, signature: String) {
        self.payload = payload
        self.signature = signature
    }

    /// The proof of [payload] (the exact bytes of [payloadOf] that were
    /// signed) and its ECDSA [signature] in DER (X9.62), as the server's
    /// `ecdsa.VerifyASN1` expects: `SecKeyCreateSignature` with
    /// `.ecdsaSignatureMessageX962SHA256`, or CryptoKit's `derRepresentation`.
    /// A raw 64-byte `r || s` signature is not accepted.
    public static func of(payload: Data, signature: Data) -> ReplyDeviceProof {
        ReplyDeviceProof(payload: base64URL(payload), signature: base64URL(signature))
    }

    /// The bytes the device key signs (ECDSA with SHA-256) for [answers] to
    /// [questionSet]: what the person saw ([QuestionSet.contentHash]), what
    /// they answered, and the device ([deviceId], [keyId]) that signs. Send
    /// the same [answers] in [NotificClient.reply].
    ///
    /// A compact JSON object with the keys in the Kotlin client's order:
    /// `type`, `v`, `alg`, `question_set_id`, `version`, `content_hash`,
    /// `answers`, `device_id`, `key_id`, `signed_at`.
    public static func payloadOf(
        questionSet: QuestionSet,
        answers: [Answer],
        deviceId: String,
        keyId: String,
        signedAt: Date = Date()
    ) -> Data {
        var out = "{"
        out += "\"type\":" + CompactJSON.string("notificme.reply_signature")
        out += ",\"v\":1"
        out += ",\"alg\":\"ES256\""
        out += ",\"question_set_id\":" + CompactJSON.string(questionSet.id)
        out += ",\"version\":\(questionSet.version)"
        out += ",\"content_hash\":" + (questionSet.contentHash.map(CompactJSON.string) ?? "null")
        out += ",\"answers\":[" + answers.map(CompactJSON.answer).joined(separator: ",") + "]"
        out += ",\"device_id\":" + CompactJSON.string(deviceId)
        out += ",\"key_id\":" + CompactJSON.string(keyId)
        out += ",\"signed_at\":" + CompactJSON.string(Timestamps.iso8601(signedAt))
        out += "}"
        return Data(out.utf8)
    }

    /// Builds the payload, has [signer] sign it (it must return the DER
    /// ECDSA signature, see [of]) and returns the proof.
    public static func sign(
        questionSet: QuestionSet,
        answers: [Answer],
        deviceId: String,
        keyId: String,
        signedAt: Date = Date(),
        signer: (Data) async throws -> Data
    ) async throws -> ReplyDeviceProof {
        let payload = payloadOf(questionSet: questionSet, answers: answers, deviceId: deviceId, keyId: keyId, signedAt: signedAt)
        return of(payload: payload, signature: try await signer(payload))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// JSON written by hand, so the signed bytes keep a fixed key order (the
/// server reads the payload back and compares the answers canonically).
private enum CompactJSON {
    static func answer(_ a: Answer) -> String {
        var out = "{\"question_id\":" + string(a.questionId)
        if let v = a.value, v != .null { out += ",\"value\":" + value(v) }
        if let t = a.freeText { out += ",\"free_text\":" + string(t) }
        if let r = a.audioRef { out += ",\"audio_ref\":" + string(r) }
        return out + "}"
    }

    static func value(_ v: JSONValue) -> String {
        switch v {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return number(n)
        case .string(let s): return string(s)
        case .array(let a): return "[" + a.map(value).joined(separator: ",") + "]"
        case .object(let o):
            return "{" + o.keys.sorted().map { string($0) + ":" + value(o[$0] ?? .null) }.joined(separator: ",") + "}"
        }
    }

    static func number(_ n: Double) -> String {
        if n.rounded() == n, abs(n) < 1e15 { return String(Int64(n)) }
        return n.isFinite ? "\(n)" : "null"
    }

    static func string(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 {
                    out += String(format: "\\u%04x", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }
}
