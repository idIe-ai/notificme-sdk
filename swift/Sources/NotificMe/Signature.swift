import CryptoKit
import Foundation

/// How a signature was made. Unknown values from newer servers arrive as [unknown].
public enum SignatureMethod: String, Codable, Sendable, CaseIterable {
    /// The full name typed and drawn in one of the cursive [SignatureStyle]s.
    case typed
    /// Drawn by finger or mouse.
    case drawn
    case unknown

    public init(from decoder: Decoder) throws {
        self = SignatureMethod(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// Cursive styles of a typed signature. Each is an OFL font the clients embed
/// (Great Vibes, Dancing Script, Sacramento and Mr Dafoe). [wire] is the
/// value the API uses.
public enum SignatureStyle: String, Codable, Sendable, CaseIterable {
    case greatVibes = "great-vibes"
    case dancingScript = "dancing-script"
    case sacramento = "sacramento"
    case mrDafoe = "mr-dafoe"

    public var wire: String { rawValue }

    /// The style of a [wire] value; nil when unknown.
    public static func of(_ wire: String?) -> SignatureStyle? { wire.flatMap(SignatureStyle.init(rawValue:)) }
}

/// A visible electronic signature: the image of the signature and of the
/// initials, as the person adopted them on their account (`GET /v0/me/signature`)
/// or as they were applied to an answer.
///
/// The images are PNGs with a transparent background and dark ink, in
/// standard base64 ([signaturePng], [initialsPng]); `*Sha256` is
/// `"sha256:" + hex(SHA-256(png bytes))`.
public struct ESignature: Codable, Equatable, Hashable, Sendable {
    /// Full name the person adopted.
    public var name: String
    public var initials: String
    public var method: SignatureMethod
    /// Cursive style of a [SignatureMethod.typed] signature.
    public var style: SignatureStyle?
    public var signaturePng: String
    public var signatureSha256: String
    public var initialsPng: String
    public var initialsSha256: String
    /// Version of the consent text the person accepted when adopting.
    public var consentVersion: String?
    public var adoptedAt: String

    enum CodingKeys: String, CodingKey {
        case name, initials, method, style
        case signaturePng = "signature_png"
        case signatureSha256 = "signature_sha256"
        case initialsPng = "initials_png"
        case initialsSha256 = "initials_sha256"
        case consentVersion = "consent_version"
        case adoptedAt = "adopted_at"
    }

    public init(
        name: String = "", initials: String = "", method: SignatureMethod = .unknown, style: SignatureStyle? = nil,
        signaturePng: String = "", signatureSha256: String = "", initialsPng: String = "", initialsSha256: String = "",
        consentVersion: String? = nil, adoptedAt: String = ""
    ) {
        self.name = name
        self.initials = initials
        self.method = method
        self.style = style
        self.signaturePng = signaturePng
        self.signatureSha256 = signatureSha256
        self.initialsPng = initialsPng
        self.initialsSha256 = initialsSha256
        self.consentVersion = consentVersion
        self.adoptedAt = adoptedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.value(.name, or: "")
        initials = try c.value(.initials, or: "")
        method = try c.value(.method, or: .unknown)
        // An unknown style arrives as nil.
        style = SignatureStyle.of(try? c.decodeIfPresent(String.self, forKey: .style))
        signaturePng = try c.value(.signaturePng, or: "")
        signatureSha256 = try c.value(.signatureSha256, or: "")
        initialsPng = try c.value(.initialsPng, or: "")
        initialsSha256 = try c.value(.initialsSha256, or: "")
        consentVersion = try c.decodeIfPresent(String.self, forKey: .consentVersion)
        adoptedAt = try c.value(.adoptedAt, or: "")
    }

    /// The signature PNG bytes; empty when missing or not valid base64.
    public func signatureBytes() -> Data { Self.decode(signaturePng) }

    /// The initials PNG bytes; empty when missing or not valid base64.
    public func initialsBytes() -> Data { Self.decode(initialsPng) }

    /// Both images match their hashes (what a verifier recomputes).
    public func hashesMatch() -> Bool {
        !signaturePng.isEmpty && !initialsPng.isEmpty &&
            Self.sha256Of(signatureBytes()) == signatureSha256 && Self.sha256Of(initialsBytes()) == initialsSha256
    }

    /// `"sha256:" + lowercase hex` of [bytes], the format of [signatureSha256].
    public static func sha256Of(_ bytes: Data) -> String {
        "sha256:" + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func decode(_ b64: String) -> Data {
        b64.isEmpty ? Data() : (Data(base64Encoded: b64) ?? Data())
    }
}

/// The signed-in person's own account settings that are not about a device:
/// the electronic signature they adopt once and apply to answers that ask for
/// one (`require_signature` of a question set) and to envelopes.
///
/// The Kotlin SDK calls this namespace `Account`; Swift already has the
/// account models (`User`, `Me`…), so here it is `AccountSignature`, reached
/// as `client.account`.
///
/// These calls need the person's own sign-in: a delegated session issued by a
/// company gets `forbidden`.
public struct AccountSignature: Sendable {
    let client: NotificClient

    /// The adopted signature; nil when the person has none yet.
    public func signature() async throws -> ESignature? {
        try await client.call("GET", "/v0/me/signature", as: SignatureEnvelope.self).signature
    }

    /// Adopts (or replaces) the person's signature. Call it only after the
    /// person read and accepted the consent text: it sends `consent: true`.
    ///
    /// The images are PNG bytes drawn by the app: transparent background,
    /// ink `#1D1D1F`, trimmed with a small margin. Limits: the signature up
    /// to 128 KiB and 1600×600 px, the initials up to 64 KiB and 800×400 px.
    /// [style] goes only with [SignatureMethod.typed]. Errors:
    /// `validation_failed` (paths in [NotificMeError.fieldErrors]),
    /// `consent_required`, `payload_too_large`.
    ///
    /// Answers already signed keep the signature they had.
    public func adoptSignature(
        name: String,
        initials: String,
        method: SignatureMethod,
        signaturePng: Data,
        initialsPng: Data,
        style: SignatureStyle? = nil
    ) async throws -> ESignature {
        let body = SignatureAdoption(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            initials: initials.trimmingCharacters(in: .whitespacesAndNewlines),
            method: method,
            style: method == .typed ? style : nil,
            signaturePng: signaturePng.base64EncodedString(),
            initialsPng: initialsPng.base64EncodedString(),
            consent: true
        )
        let res = try await client.call("PUT", "/v0/me/signature", as: SignatureEnvelope.self, body: body)
        guard let signature = res.signature else {
            throw NotificMeError(code: ErrorCodes.invalidResponse, message: "Adopting did not return the signature")
        }
        return signature
    }

    /// Removes the signature; the next answer that asks for one asks to adopt again.
    public func deleteSignature() async throws {
        _ = try await client.call("DELETE", "/v0/me/signature", as: JSONValue.self)
    }

    private struct SignatureEnvelope: Decodable {
        var signature: ESignature?
    }
}

extension NotificClient {
    /// The person's own account: the electronic signature they adopt and apply to answers.
    public var account: AccountSignature { AccountSignature(client: self) }
}

/// Body of `PUT /v0/me/signature`.
struct SignatureAdoption: Encodable {
    var name: String
    var initials: String
    var method: SignatureMethod
    var style: SignatureStyle?
    var signaturePng: String
    var initialsPng: String
    var consent: Bool

    enum CodingKeys: String, CodingKey {
        case name, initials, method, style, consent
        case signaturePng = "signature_png"
        case initialsPng = "initials_png"
    }
}

/// The signature a reply or an envelope applies: the hash of the one shown to the person.
struct ESignatureRef: Codable, Equatable, Sendable {
    var signatureSha256: String

    enum CodingKeys: String, CodingKey {
        case signatureSha256 = "signature_sha256"
    }
}
