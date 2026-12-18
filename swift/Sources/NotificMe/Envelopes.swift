import CryptoKit
import Foundation

/// Envelopes: documents sent for signature (docs/28,
/// server/docs/api-envelopes.md). This is the signer's side: the list of
/// envelopes waiting for the person, opening one, signing it (the official
/// app signs with the device key; see [EnvelopeDevicePayload]), declining it
/// and downloading the signed PDF and its receipt. Creating envelopes is done
/// on the web in v1.
///
/// A company-issued delegated session never signs (`step_up_required`).
public struct Envelopes: Sendable {
    let client: NotificClient

    /// With [EnvelopeRole.signer]: still waiting for the person's signature.
    public static let statusAction = "action"

    /// Biggest file [download] takes by default (50 MiB plan limit plus the signature page).
    public static let maxDownloadBytes: Int64 = 80 << 20

    /// Most characters of a `text` field.
    public static let textMax = 200
    /// Most characters of a decline reason.
    public static let reasonMax = 500

    /// Envelopes of the person. [role] [EnvelopeRole.signer] lists what was
    /// sent to them to sign; [status] is a comma-separated [EnvelopeStatus]
    /// list, or [statusAction] (with the signer role): still waiting for the
    /// person's signature.
    public func list(
        role: EnvelopeRole = .signer,
        status: String? = nil,
        from: String? = nil,
        cursor: String? = nil,
        limit: Int? = nil
    ) async throws -> EnvelopeListPage {
        var query = ["role": role.wire]
        if let status { query["status"] = status }
        if let from { query["from"] = from.hasPrefix("@") ? String(from.dropFirst()) : from }
        if let cursor { query["cursor"] = cursor }
        if let limit { query["limit"] = String(limit) }
        return try await client.call("GET", "/v0/me/envelopes", as: EnvelopeListPage.self, query: query)
    }

    /// "To sign": envelopes still waiting for the person's signature (`role=signer&status=action`).
    public func toSign(cursor: String? = nil, limit: Int? = nil) async throws -> EnvelopeListPage {
        try await list(role: .signer, status: Self.statusAction, cursor: cursor, limit: limit)
    }

    /// One envelope (the person sent it or signs it). `envelope_not_found` otherwise.
    public func get(id: String) async throws -> Envelope {
        try await client.call("GET", "/v0/me/envelopes/\(id.pathEncoded)", as: Envelope.self)
    }

    /// Opens an envelope to sign: what the person signs (document, layout,
    /// fields), the methods that work here and, with [EnvelopeSignMethod.deviceKey],
    /// a fresh single-use challenge (5 minutes). The first open records the
    /// `opened` step. A signer who already signed or declined gets the view
    /// without methods. Errors: `envelope_not_open`, `envelope_expired`.
    public func open(id: String) async throws -> EnvelopeSigningView {
        try await client.call("POST", "/v0/me/envelopes/\(id.pathEncoded)/open", as: EnvelopeSigningView.self)
    }

    /// Sends the 6-digit code ([EnvelopeSignMethod.emailCode]) to the account's e-mail. 10 minutes, 5 per hour.
    public func sendCode(id: String) async throws -> EnvelopeCodeResponse {
        try await client.call("POST", "/v0/me/envelopes/\(id.pathEncoded)/code", as: EnvelopeCodeResponse.self)
    }

    /// Signs what [view] showed. [values] are the person's `text` fields
    /// (field id → text, exactly as typed; every text field of the signer
    /// goes, an empty optional one as `""`: see [EnvelopeSigningView.textValues]).
    /// [signature] is the adopted signature shown ([AccountSignature.signature]).
    ///
    /// Give exactly the proof of [method]: [deviceProof] (the app, see
    /// [EnvelopeDevicePayload]), [totpCode] or [emailCode]. Call it only after
    /// the person accepted the consent text: it sends `consent: true`.
    ///
    /// Errors worth handling: `document_changed` (open again), `challenge_invalid`
    /// (open again for a new challenge), `signature_changed`,
    /// `signature_not_adopted`, `device_key_not_registered`,
    /// `device_signature_invalid`, `totp_invalid`, `invalid_code`,
    /// `envelope_already_signed`, `envelope_not_open`, `envelope_expired`.
    /// Safe to retry with the same [idempotencyKey].
    public func sign(
        view: EnvelopeSigningView,
        values: [String: String],
        method: EnvelopeSignMethod,
        signature: ESignature?,
        deviceProof: EnvelopeDeviceProof? = nil,
        totpCode: String? = nil,
        emailCode: String? = nil,
        idempotencyKey: String = UUID().uuidString.lowercased(),
        clientAt: Date = Date()
    ) async throws -> SignEnvelopeResponse {
        let body = SignEnvelopeRequest(
            documentSha256: view.envelope.document.sha256,
            layoutSha256: view.envelope.layoutSha256,
            values: values,
            method: method,
            eSignature: signature.map { ESignatureRef(signatureSha256: $0.signatureSha256) },
            consent: true,
            deviceProof: deviceProof,
            totpCode: totpCode?.trimmingCharacters(in: .whitespacesAndNewlines),
            emailCode: emailCode?.trimmingCharacters(in: .whitespacesAndNewlines),
            clientAt: Self.isoTimestamp(clientAt),
            idempotencyKey: idempotencyKey
        )
        return try await client.call(
            "POST", "/v0/me/envelopes/\(view.envelope.id.pathEncoded)/sign", as: SignEnvelopeResponse.self, body: body, retry: true
        )
    }

    /// Declines with a reason (1 to 500 characters). It ends the envelope for
    /// everyone: the sender and the other signers are told.
    public func decline(id: String, reason: String) async throws -> DeclineEnvelopeResponse {
        struct Body: Encodable { var reason: String }
        let body = Body(reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))
        return try await client.call("POST", "/v0/me/envelopes/\(id.pathEncoded)/decline", as: DeclineEnvelopeResponse.self, body: body)
    }

    /// Claims an e-mail signing link (`nm_esg_…`, from the link fragment) for
    /// the signed-in account, when one of its verified e-mails is the one the
    /// invitation went to; returns the envelope id. Then sign as the account.
    /// Errors: `envelope_claim_email_mismatch`, `invalid_link`, `envelope_not_open`.
    public func claim(token: String) async throws -> String {
        struct Body: Encodable { var token: String }
        struct Claimed: Decodable {
            var envelopeId: String
            enum CodingKeys: String, CodingKey { case envelopeId = "envelope_id" }
        }
        let body = Body(token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        return try await client.call("POST", "/v0/me/envelopes/claim", as: Claimed.self, body: body).envelopeId
    }

    /// A short-lived URL (about 10 minutes) of a file of the envelope:
    /// [EnvelopeFileKind.document] while signing, [EnvelopeFileKind.signed]
    /// and [EnvelopeFileKind.certificate] once it is completed. Errors:
    /// `file_not_ready` (the final PDF is being generated), `envelope_not_open`,
    /// `vault_expired`.
    public func file(id: String, kind: EnvelopeFileKind) async throws -> EnvelopeFileLink {
        try await client.call("GET", "/v0/me/envelopes/\(id.pathEncoded)/files/\(kind.wire)", as: EnvelopeFileLink.self)
    }

    /// Downloads a file URL ([EnvelopeFileLink.url], [EnvelopeSigningDocument.url])
    /// into the file at [destination] (replaced when it exists), streaming,
    /// and returns it with its `sha256:<hex>`: compare that with the hash the
    /// server gave before showing or keeping the file. The URL is signed: no
    /// token goes with it. Stops with `content_too_large` past [maxBytes] and
    /// `timeout` past [timeout] seconds; nothing is left at [destination]
    /// when it fails.
    public func download(
        url: String,
        to destination: URL,
        maxBytes: Int64 = Envelopes.maxDownloadBytes,
        timeout: TimeInterval = 300
    ) async throws -> EnvelopeDownload {
        guard let full = client.urlOf(url) else {
            throw NotificMeError(code: "content_unavailable", message: "The file has no URL")
        }
        var request = URLRequest(url: full, timeoutInterval: min(timeout, client.config.requestTimeout))
        request.httpMethod = "GET"
        request.setValue(client.config.userAgent, forHTTPHeaderField: "User-Agent")
        let deadline = Date().addingTimeInterval(timeout)
        let fm = FileManager.default
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: partial) }
        do {
            let (bytes, response) = try await client.http.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw NotificMeError(code: ErrorCodes.invalidResponse, message: "Not an HTTP response")
            }
            guard (200...299).contains(http.statusCode) else {
                var body = Data()
                for try await b in bytes {
                    body.append(b)
                    if body.count >= 64 << 10 { break }
                }
                throw NotificMeError.api(
                    status: http.statusCode, body: body,
                    retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                    requestIdHeader: http.value(forHTTPHeaderField: "X-Request-Id")
                )
            }
            if http.expectedContentLength > maxBytes { throw Self.tooLarge(maxBytes) }
            guard fm.createFile(atPath: partial.path, contents: nil) else {
                throw NotificMeError(code: "file_error", message: "Could not create \(partial.path)")
            }
            let handle = try FileHandle(forWritingTo: partial)
            var closed = false
            defer { if !closed { try? handle.close() } }
            var hasher = SHA256()
            let chunk = 64 << 10
            var buffer: [UInt8] = []
            buffer.reserveCapacity(chunk)
            var total: Int64 = 0
            func flush() throws {
                guard !buffer.isEmpty else { return }
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if Date() > deadline { throw Self.timedOut() }
            }
            for try await b in bytes {
                total += 1
                if total > maxBytes { throw Self.tooLarge(maxBytes) }
                buffer.append(b)
                if buffer.count >= chunk { try flush() }
            }
            try flush()
            try handle.close()
            closed = true
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: partial, to: destination)
            let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return EnvelopeDownload(fileURL: destination, sha256: "sha256:" + hex, bytes: total)
        } catch let e as NotificMeError {
            throw e
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                throw CancellationError()
            }
            if (error as? URLError)?.code == .timedOut { throw Self.timedOut() }
            throw NotificMeError(code: ErrorCodes.networkError, message: error.localizedDescription)
        }
    }

    /// Registers this device's signing key (`PUT /v0/devices/current/signing-key`):
    /// [publicKeySpki] is the P-256 public key as SubjectPublicKeyInfo DER
    /// (`SecureEnclave.P256.Signing.PrivateKey.publicKey.derRepresentation`).
    /// Replaces the previous key; open challenges of this device stop
    /// working. Needs a session tied to a registered device.
    public func registerSigningKey(publicKeySpki: Data) async throws -> DeviceSigningKey {
        struct Body: Encodable {
            var alg: String
            var publicKey: String
            enum CodingKeys: String, CodingKey {
                case alg
                case publicKey = "public_key"
            }
        }
        let body = Body(alg: "ES256", publicKey: publicKeySpki.base64EncodedString())
        return try await client.call("PUT", "/v0/devices/current/signing-key", as: DeviceSigningKey.self, body: body)
    }

    private static func tooLarge(_ maxBytes: Int64) -> NotificMeError {
        NotificMeError(code: "content_too_large", message: "The file has more than \(maxBytes) bytes")
    }

    private static func timedOut() -> NotificMeError {
        NotificMeError(code: ErrorCodes.timeout, message: "Download timed out")
    }

    /// [at] as RFC 3339 UTC with milliseconds, for `client_at`.
    private static func isoTimestamp(_ at: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: at)
    }
}

extension NotificClient {
    /// Envelopes: documents sent to the person to sign (list, open, sign, decline, download).
    public var envelopes: Envelopes { Envelopes(client: self) }
}

/// A file [Envelopes.download] saved.
public struct EnvelopeDownload: Equatable, Hashable, Sendable {
    /// Where the file is (the destination asked for).
    public var fileURL: URL
    /// `sha256:<hex>` of the bytes saved.
    public var sha256: String
    public var bytes: Int64

    public init(fileURL: URL, sha256: String, bytes: Int64) {
        self.fileURL = fileURL
        self.sha256 = sha256
        self.bytes = bytes
    }
}

// MARK: - Enums
//
// Unknown values from newer servers arrive as `unknown`.

/// State of an envelope.
public enum EnvelopeStatus: String, Codable, Sendable, CaseIterable {
    case draft
    case inProgress = "in_progress"
    /// Everyone signed; the final PDF is being generated.
    case completing
    case completed
    case declined
    case voided
    case expired
    case unknown

    public var wire: String { rawValue }

    public init(from decoder: Decoder) throws {
        self = EnvelopeStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    /// Over: nothing more happens (signed by all, declined, voided or expired).
    public var closed: Bool { self == .completed || self == .declined || self == .voided || self == .expired }
}

public enum EnvelopeSignerStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case opened
    case signed
    case declined
    case unknown

    public init(from decoder: Decoder) throws {
        self = EnvelopeSignerStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    /// Still has to sign (or decline).
    public var waiting: Bool { self == .pending || self == .opened }
}

/// `signature` and `initials` (the signer's adopted images), `date` and
/// `name` (filled by the server), `text` (typed by the signer).
public enum EnvelopeFieldType: String, Codable, Sendable, CaseIterable {
    case signature
    case initials
    case date
    case name
    case text
    case unknown

    public init(from decoder: Decoder) throws {
        self = EnvelopeFieldType(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// How the signer proves it is them.
public enum EnvelopeSignMethod: String, Codable, Sendable, CaseIterable {
    /// The app's device key, unlocked by biometrics (level 3).
    case deviceKey = "device_key"
    /// Authenticator code on the web (level 3).
    case totp
    /// 6-digit code sent by e-mail (level 1, simple signature).
    case emailCode = "email_code"
    case unknown

    public var wire: String { rawValue }

    public init(from decoder: Decoder) throws {
        self = EnvelopeSignMethod.of(try decoder.singleValueContainer().decode(String.self))
    }

    public static func of(_ wire: String?) -> EnvelopeSignMethod { wire.flatMap(EnvelopeSignMethod.init(rawValue:)) ?? .unknown }
}

public enum EnvelopeRole: String, Sendable, CaseIterable {
    case sender
    case signer

    public var wire: String { rawValue }
}

public enum EnvelopeFileKind: String, Sendable, CaseIterable {
    /// The uploaded file (sender only).
    case original
    /// The PDF everyone signs.
    case document
    /// The final PDF: stamps, signature page and seal.
    case signed
    /// The signed JSON receipt.
    case certificate

    public var wire: String { rawValue }
}

// MARK: - Models

/// A page as displayed (rotation applied), in points (1/72 inch).
public struct EnvelopePage: Codable, Equatable, Hashable, Sendable {
    public var number: Int
    public var width: Double
    public var height: Double
    public var rotate: Int

    enum CodingKeys: String, CodingKey { case number, width, height, rotate }

    public init(number: Int = 1, width: Double = 612, height: Double = 792, rotate: Int = 0) {
        self.number = number
        self.width = width
        self.height = height
        self.rotate = rotate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.value(.number, or: 1)
        width = try c.value(.width, or: 612)
        height = try c.value(.height, or: 792)
        rotate = try c.value(.rotate, or: 0)
    }

    /// Width over height of the displayed page.
    public var aspect: Double { height > 0 ? width / height : 0.773 }
}

public struct EnvelopeDocumentError: Codable, Equatable, Hashable, Sendable {
    public var code: String
    public var message: String

    enum CodingKeys: String, CodingKey { case code, message }

    public init(code: String = "", message: String = "") {
        self.code = code
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.value(.code, or: "")
        message = try c.value(.message, or: "")
    }
}

public struct EnvelopeDocument: Codable, Equatable, Hashable, Sendable {
    /// `none`, `processing`, `ready` or `failed`.
    public var status: String
    /// `pdf`, `docx` or `markdown`.
    public var format: String?
    public var filename: String?
    public var originalBytes: Int64?
    public var originalSha256: String?
    /// `sha256:<hex>` of the PDF everyone signs.
    public var sha256: String?
    public var bytes: Int64?
    public var pages: [EnvelopePage]
    public var hasForms: Bool
    public var hasJavascript: Bool
    public var error: EnvelopeDocumentError?
    public var uploadedAt: String?

    enum CodingKeys: String, CodingKey {
        case status, format, filename, sha256, bytes, pages, error
        case originalBytes = "original_bytes"
        case originalSha256 = "original_sha256"
        case hasForms = "has_forms"
        case hasJavascript = "has_javascript"
        case uploadedAt = "uploaded_at"
    }

    public init(
        status: String = "none", format: String? = nil, filename: String? = nil, originalBytes: Int64? = nil, originalSha256: String? = nil,
        sha256: String? = nil, bytes: Int64? = nil, pages: [EnvelopePage] = [], hasForms: Bool = false, hasJavascript: Bool = false,
        error: EnvelopeDocumentError? = nil, uploadedAt: String? = nil
    ) {
        self.status = status
        self.format = format
        self.filename = filename
        self.originalBytes = originalBytes
        self.originalSha256 = originalSha256
        self.sha256 = sha256
        self.bytes = bytes
        self.pages = pages
        self.hasForms = hasForms
        self.hasJavascript = hasJavascript
        self.error = error
        self.uploadedAt = uploadedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.value(.status, or: "none")
        format = try c.decodeIfPresent(String.self, forKey: .format)
        filename = try c.decodeIfPresent(String.self, forKey: .filename)
        originalBytes = try c.decodeIfPresent(Int64.self, forKey: .originalBytes)
        originalSha256 = try c.decodeIfPresent(String.self, forKey: .originalSha256)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes)
        pages = try c.value(.pages, or: [])
        hasForms = try c.value(.hasForms, or: false)
        hasJavascript = try c.value(.hasJavascript, or: false)
        error = try c.decodeIfPresent(EnvelopeDocumentError.self, forKey: .error)
        uploadedAt = try c.decodeIfPresent(String.self, forKey: .uploadedAt)
    }
}

public struct EnvelopeSigner: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var position: Int
    public var routingOrder: Int
    /// The account, for a signer by @handle (or an e-mail signer who claimed the link).
    public var person: Person?
    /// The e-mail the invitation went to; nil for a signer by @handle.
    public var email: String?
    public var name: String
    public var status: EnvelopeSignerStatus
    public var openedAt: String?
    public var signedAt: String?
    public var declinedAt: String?
    public var declineReason: String?
    /// `device_key`, `totp` or `email_code`, once signed (see [method]).
    public var methodWire: String?
    public var levelUsed: Int?
    /// This signer is the viewer.
    public var isMe: Bool

    enum CodingKeys: String, CodingKey {
        case id, position, person, email, name, status
        case routingOrder = "routing_order"
        case openedAt = "opened_at"
        case signedAt = "signed_at"
        case declinedAt = "declined_at"
        case declineReason = "decline_reason"
        case methodWire = "method"
        case levelUsed = "level_used"
        case isMe = "is_me"
    }

    public init(
        id: String, position: Int = 1, routingOrder: Int = 1, person: Person? = nil, email: String? = nil, name: String = "",
        status: EnvelopeSignerStatus = .unknown, openedAt: String? = nil, signedAt: String? = nil, declinedAt: String? = nil,
        declineReason: String? = nil, methodWire: String? = nil, levelUsed: Int? = nil, isMe: Bool = false
    ) {
        self.id = id
        self.position = position
        self.routingOrder = routingOrder
        self.person = person
        self.email = email
        self.name = name
        self.status = status
        self.openedAt = openedAt
        self.signedAt = signedAt
        self.declinedAt = declinedAt
        self.declineReason = declineReason
        self.methodWire = methodWire
        self.levelUsed = levelUsed
        self.isMe = isMe
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        position = try c.value(.position, or: 1)
        routingOrder = try c.value(.routingOrder, or: 1)
        person = try c.decodeIfPresent(Person.self, forKey: .person)
        email = try c.decodeIfPresent(String.self, forKey: .email)
        name = try c.value(.name, or: "")
        status = try c.value(.status, or: .unknown)
        openedAt = try c.decodeIfPresent(String.self, forKey: .openedAt)
        signedAt = try c.decodeIfPresent(String.self, forKey: .signedAt)
        declinedAt = try c.decodeIfPresent(String.self, forKey: .declinedAt)
        declineReason = try c.decodeIfPresent(String.self, forKey: .declineReason)
        methodWire = try c.decodeIfPresent(String.self, forKey: .methodWire)
        levelUsed = try c.decodeIfPresent(Int.self, forKey: .levelUsed)
        isMe = try c.value(.isMe, or: false)
    }

    /// How they signed, once signed.
    public var method: EnvelopeSignMethod? { methodWire.map { EnvelopeSignMethod.of($0) } }
}

/// A field on a page. [x], [y], [width] and [height] are fractions (0..1) of
/// the displayed page, origin at the top-left corner, [y] growing down.
public struct EnvelopeField: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var signerId: String
    public var type: EnvelopeFieldType
    public var page: Int
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var required: Bool
    /// `text` only: the hint shown to the signer ("Company").
    public var label: String
    /// Created by "initials on every page" when sending.
    public var auto: Bool
    /// After that signer signed: the text, name or date stamped.
    public var value: String?

    enum CodingKeys: String, CodingKey {
        case id, type, page, x, y, width, height, required, label, auto, value
        case signerId = "signer_id"
    }

    public init(
        id: String, signerId: String = "", type: EnvelopeFieldType = .unknown, page: Int = 1, x: Double = 0, y: Double = 0,
        width: Double = 0, height: Double = 0, required: Bool = true, label: String = "", auto: Bool = false, value: String? = nil
    ) {
        self.id = id
        self.signerId = signerId
        self.type = type
        self.page = page
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.required = required
        self.label = label
        self.auto = auto
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        signerId = try c.value(.signerId, or: "")
        type = try c.value(.type, or: .unknown)
        page = try c.value(.page, or: 1)
        x = try c.value(.x, or: 0)
        y = try c.value(.y, or: 0)
        width = try c.value(.width, or: 0)
        height = try c.value(.height, or: 0)
        required = try c.value(.required, or: true)
        label = try c.value(.label, or: "")
        auto = try c.value(.auto, or: false)
        value = try c.decodeIfPresent(String.self, forKey: .value)
    }
}

public struct EnvelopeWorkspace: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var handle: String
    public var name: String
    public var kind: String

    enum CodingKeys: String, CodingKey { case id, handle, name, kind }

    public init(id: String = "", handle: String = "", name: String = "", kind: String = "") {
        self.id = id
        self.handle = handle
        self.name = name
        self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        handle = try c.value(.handle, or: "")
        name = try c.value(.name, or: "")
        kind = try c.value(.kind, or: "")
    }
}

public struct EnvelopeCounts: Codable, Equatable, Hashable, Sendable {
    public var signers: Int
    public var opened: Int
    public var signed: Int

    enum CodingKeys: String, CodingKey { case signers, opened, signed }

    public init(signers: Int = 0, opened: Int = 0, signed: Int = 0) {
        self.signers = signers
        self.opened = opened
        self.signed = signed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signers = try c.value(.signers, or: 0)
        opened = try c.value(.opened, or: 0)
        signed = try c.value(.signed, or: 0)
    }
}

public struct EnvelopeService: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var slug: String
    public var name: String

    enum CodingKeys: String, CodingKey { case id, slug, name }

    public init(id: String = "", slug: String = "", name: String = "") {
        self.id = id
        self.slug = slug
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        slug = try c.value(.slug, or: "")
        name = try c.value(.name, or: "")
    }
}

/// `GET /v0/me/envelopes/{id}`: the envelope as its sender or one of its signers sees it.
public struct Envelope: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var workspace: EnvelopeWorkspace
    /// The person who sent; nil when a service sent it by the API ([senderService]).
    public var sender: Person?
    public var senderService: EnvelopeService?
    public var title: String
    /// Note to the signers. Links in it are not part of what is signed.
    public var message: String
    public var status: EnvelopeStatus
    public var level: Int
    public var locale: String
    public var timezone: String
    public var expiresInDays: Int
    public var expiresAt: String?
    public var initialsOnEveryPage: Bool
    public var initialsPosition: String
    public var document: EnvelopeDocument
    public var signers: [EnvelopeSigner]
    public var fields: [EnvelopeField]
    public var counts: EnvelopeCounts
    public var createdAt: String
    public var updatedAt: String
    public var sentAt: String?
    public var completedAt: String?
    public var declinedAt: String?
    public var voidedAt: String?
    public var voidReason: String?
    public var expiredAt: String?
    public var layoutSha256: String?
    public var verifyCode: String?
    public var verifyUrl: String?
    public var signedSha256: String?
    public var vaultUntil: String?
    /// `sender` and/or `signer`.
    public var roles: [String]
    public var sentId: String?

    enum CodingKeys: String, CodingKey {
        case id, workspace, sender, title, message, status, level, locale, timezone, document, signers, fields, counts, roles
        case senderService = "sender_service"
        case expiresInDays = "expires_in_days"
        case expiresAt = "expires_at"
        case initialsOnEveryPage = "initials_on_every_page"
        case initialsPosition = "initials_position"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case sentAt = "sent_at"
        case completedAt = "completed_at"
        case declinedAt = "declined_at"
        case voidedAt = "voided_at"
        case voidReason = "void_reason"
        case expiredAt = "expired_at"
        case layoutSha256 = "layout_sha256"
        case verifyCode = "verify_code"
        case verifyUrl = "verify_url"
        case signedSha256 = "signed_sha256"
        case vaultUntil = "vault_until"
        case sentId = "sent_id"
    }

    public init(
        id: String, workspace: EnvelopeWorkspace = EnvelopeWorkspace(), sender: Person? = nil, senderService: EnvelopeService? = nil,
        title: String = "", message: String = "", status: EnvelopeStatus = .unknown, level: Int = 1, locale: String = "en",
        timezone: String = "UTC", expiresInDays: Int = 30, expiresAt: String? = nil, initialsOnEveryPage: Bool = false,
        initialsPosition: String = "bottom_right", document: EnvelopeDocument = EnvelopeDocument(), signers: [EnvelopeSigner] = [],
        fields: [EnvelopeField] = [], counts: EnvelopeCounts = EnvelopeCounts(), createdAt: String = "", updatedAt: String = "",
        sentAt: String? = nil, completedAt: String? = nil, declinedAt: String? = nil, voidedAt: String? = nil, voidReason: String? = nil,
        expiredAt: String? = nil, layoutSha256: String? = nil, verifyCode: String? = nil, verifyUrl: String? = nil,
        signedSha256: String? = nil, vaultUntil: String? = nil, roles: [String] = [], sentId: String? = nil
    ) {
        self.id = id
        self.workspace = workspace
        self.sender = sender
        self.senderService = senderService
        self.title = title
        self.message = message
        self.status = status
        self.level = level
        self.locale = locale
        self.timezone = timezone
        self.expiresInDays = expiresInDays
        self.expiresAt = expiresAt
        self.initialsOnEveryPage = initialsOnEveryPage
        self.initialsPosition = initialsPosition
        self.document = document
        self.signers = signers
        self.fields = fields
        self.counts = counts
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sentAt = sentAt
        self.completedAt = completedAt
        self.declinedAt = declinedAt
        self.voidedAt = voidedAt
        self.voidReason = voidReason
        self.expiredAt = expiredAt
        self.layoutSha256 = layoutSha256
        self.verifyCode = verifyCode
        self.verifyUrl = verifyUrl
        self.signedSha256 = signedSha256
        self.vaultUntil = vaultUntil
        self.roles = roles
        self.sentId = sentId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        workspace = try c.value(.workspace, or: EnvelopeWorkspace())
        sender = try c.decodeIfPresent(Person.self, forKey: .sender)
        senderService = try c.decodeIfPresent(EnvelopeService.self, forKey: .senderService)
        title = try c.value(.title, or: "")
        message = try c.value(.message, or: "")
        status = try c.value(.status, or: .unknown)
        level = try c.value(.level, or: 1)
        locale = try c.value(.locale, or: "en")
        timezone = try c.value(.timezone, or: "UTC")
        expiresInDays = try c.value(.expiresInDays, or: 30)
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
        initialsOnEveryPage = try c.value(.initialsOnEveryPage, or: false)
        initialsPosition = try c.value(.initialsPosition, or: "bottom_right")
        document = try c.value(.document, or: EnvelopeDocument())
        signers = try c.value(.signers, or: [])
        fields = try c.value(.fields, or: [])
        counts = try c.value(.counts, or: EnvelopeCounts())
        createdAt = try c.value(.createdAt, or: "")
        updatedAt = try c.value(.updatedAt, or: "")
        sentAt = try c.decodeIfPresent(String.self, forKey: .sentAt)
        completedAt = try c.decodeIfPresent(String.self, forKey: .completedAt)
        declinedAt = try c.decodeIfPresent(String.self, forKey: .declinedAt)
        voidedAt = try c.decodeIfPresent(String.self, forKey: .voidedAt)
        voidReason = try c.decodeIfPresent(String.self, forKey: .voidReason)
        expiredAt = try c.decodeIfPresent(String.self, forKey: .expiredAt)
        layoutSha256 = try c.decodeIfPresent(String.self, forKey: .layoutSha256)
        verifyCode = try c.decodeIfPresent(String.self, forKey: .verifyCode)
        verifyUrl = try c.decodeIfPresent(String.self, forKey: .verifyUrl)
        signedSha256 = try c.decodeIfPresent(String.self, forKey: .signedSha256)
        vaultUntil = try c.decodeIfPresent(String.self, forKey: .vaultUntil)
        roles = try c.value(.roles, or: [])
        sentId = try c.decodeIfPresent(String.self, forKey: .sentId)
    }

    /// The viewer as signer, when they sign it.
    public var me: EnvelopeSigner? { signers.first { $0.isMe } }

    /// Who sent it: the person (name, else `@handle`), or the service.
    public var senderName: String {
        if let name = sender?.displayName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        if let handle = sender?.handle, !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "@\(handle)" }
        return senderService?.name ?? ""
    }
}

/// An item of `GET /v0/me/envelopes`.
public struct EnvelopeListItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var workspace: EnvelopeWorkspace
    public var sender: Person?
    public var title: String
    public var status: EnvelopeStatus
    public var filename: String?
    public var pages: Int
    public var counts: EnvelopeCounts
    public var createdAt: String
    public var sentAt: String?
    public var completedAt: String?
    public var expiresAt: String?
    public var roles: [String]
    /// The viewer's own status when they sign it.
    public var myStatus: EnvelopeSignerStatus?

    enum CodingKeys: String, CodingKey {
        case id, workspace, sender, title, status, filename, pages, counts, roles
        case createdAt = "created_at"
        case sentAt = "sent_at"
        case completedAt = "completed_at"
        case expiresAt = "expires_at"
        case myStatus = "my_status"
    }

    public init(
        id: String, workspace: EnvelopeWorkspace = EnvelopeWorkspace(), sender: Person? = nil, title: String = "",
        status: EnvelopeStatus = .unknown, filename: String? = nil, pages: Int = 0, counts: EnvelopeCounts = EnvelopeCounts(),
        createdAt: String = "", sentAt: String? = nil, completedAt: String? = nil, expiresAt: String? = nil, roles: [String] = [],
        myStatus: EnvelopeSignerStatus? = nil
    ) {
        self.id = id
        self.workspace = workspace
        self.sender = sender
        self.title = title
        self.status = status
        self.filename = filename
        self.pages = pages
        self.counts = counts
        self.createdAt = createdAt
        self.sentAt = sentAt
        self.completedAt = completedAt
        self.expiresAt = expiresAt
        self.roles = roles
        self.myStatus = myStatus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        workspace = try c.value(.workspace, or: EnvelopeWorkspace())
        sender = try c.decodeIfPresent(Person.self, forKey: .sender)
        title = try c.value(.title, or: "")
        status = try c.value(.status, or: .unknown)
        filename = try c.decodeIfPresent(String.self, forKey: .filename)
        pages = try c.value(.pages, or: 0)
        counts = try c.value(.counts, or: EnvelopeCounts())
        createdAt = try c.value(.createdAt, or: "")
        sentAt = try c.decodeIfPresent(String.self, forKey: .sentAt)
        completedAt = try c.decodeIfPresent(String.self, forKey: .completedAt)
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
        roles = try c.value(.roles, or: [])
        myStatus = try c.decodeIfPresent(EnvelopeSignerStatus.self, forKey: .myStatus)
    }

    /// Still waiting for the viewer's signature.
    public var waitsForMe: Bool { status == .inProgress && myStatus?.waiting == true }
}

public struct EnvelopeListPage: Codable, Equatable, Hashable, Sendable {
    public var items: [EnvelopeListItem]
    public var nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
    }

    public init(items: [EnvelopeListItem] = [], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.value(.items, or: [])
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}

/// Who sent the envelope, as the signer sees it.
public struct EnvelopeSigningSender: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var handle: String?
    public var workspaceName: String
    public var workspaceLogoUrl: String

    enum CodingKeys: String, CodingKey {
        case name, handle
        case workspaceName = "workspace_name"
        case workspaceLogoUrl = "workspace_logo_url"
    }

    public init(name: String = "", handle: String? = nil, workspaceName: String = "", workspaceLogoUrl: String = "") {
        self.name = name
        self.handle = handle
        self.workspaceName = workspaceName
        self.workspaceLogoUrl = workspaceLogoUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.value(.name, or: "")
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        workspaceName = try c.value(.workspaceName, or: "")
        workspaceLogoUrl = try c.value(.workspaceLogoUrl, or: "")
    }
}

/// The PDF the signer signs, with a short-lived URL (about 15 minutes).
public struct EnvelopeSigningDocument: Codable, Equatable, Hashable, Sendable {
    public var filename: String
    /// `sha256:<hex>`: what everyone signs. Check the downloaded file against it before showing it.
    public var sha256: String
    public var bytes: Int64
    public var pages: [EnvelopePage]
    public var url: String
    public var urlExpiresAt: String

    enum CodingKeys: String, CodingKey {
        case filename, sha256, bytes, pages, url
        case urlExpiresAt = "url_expires_at"
    }

    public init(filename: String = "", sha256: String = "", bytes: Int64 = 0, pages: [EnvelopePage] = [], url: String = "", urlExpiresAt: String = "") {
        self.filename = filename
        self.sha256 = sha256
        self.bytes = bytes
        self.pages = pages
        self.url = url
        self.urlExpiresAt = urlExpiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filename = try c.value(.filename, or: "")
        sha256 = try c.value(.sha256, or: "")
        bytes = try c.value(.bytes, or: 0)
        pages = try c.value(.pages, or: [])
        url = try c.value(.url, or: "")
        urlExpiresAt = try c.value(.urlExpiresAt, or: "")
    }
}

/// The envelope as a signer sees it while signing.
public struct EnvelopeSigningEnvelope: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var message: String
    public var status: EnvelopeStatus
    public var level: Int
    public var locale: String
    public var timezone: String
    public var expiresAt: String?
    public var sender: EnvelopeSigningSender
    public var document: EnvelopeSigningDocument
    public var layoutSha256: String

    enum CodingKeys: String, CodingKey {
        case id, title, message, status, level, locale, timezone, sender, document
        case expiresAt = "expires_at"
        case layoutSha256 = "layout_sha256"
    }

    public init(
        id: String, title: String = "", message: String = "", status: EnvelopeStatus = .unknown, level: Int = 1, locale: String = "en",
        timezone: String = "UTC", expiresAt: String? = nil, sender: EnvelopeSigningSender = EnvelopeSigningSender(),
        document: EnvelopeSigningDocument = EnvelopeSigningDocument(), layoutSha256: String = ""
    ) {
        self.id = id
        self.title = title
        self.message = message
        self.status = status
        self.level = level
        self.locale = locale
        self.timezone = timezone
        self.expiresAt = expiresAt
        self.sender = sender
        self.document = document
        self.layoutSha256 = layoutSha256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.value(.title, or: "")
        message = try c.value(.message, or: "")
        status = try c.value(.status, or: .unknown)
        level = try c.value(.level, or: 1)
        locale = try c.value(.locale, or: "en")
        timezone = try c.value(.timezone, or: "UTC")
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
        sender = try c.value(.sender, or: EnvelopeSigningSender())
        document = try c.value(.document, or: EnvelopeSigningDocument())
        layoutSha256 = try c.value(.layoutSha256, or: "")
    }
}

/// A single-use challenge for the device key: goes as is in the signed payload.
public struct EnvelopeChallenge: Codable, Equatable, Hashable, Sendable {
    public var value: String
    public var expiresAt: String

    enum CodingKeys: String, CodingKey {
        case value
        case expiresAt = "expires_at"
    }

    public init(value: String = "", expiresAt: String = "") {
        self.value = value
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = try c.value(.value, or: "")
        expiresAt = try c.value(.expiresAt, or: "")
    }
}

/// A signer's name and status, as every signer sees it (no e-mails).
public struct EnvelopeSignerBrief: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var status: EnvelopeSignerStatus

    enum CodingKeys: String, CodingKey { case id, name, status }

    public init(id: String, name: String = "", status: EnvelopeSignerStatus = .unknown) {
        self.id = id
        self.name = name
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.value(.name, or: "")
        status = try c.value(.status, or: .unknown)
    }
}

/// `POST /v0/me/envelopes/{id}/open`: what the signer signs, and how they can sign it here.
public struct EnvelopeSigningView: Codable, Equatable, Hashable, Sendable {
    public var envelope: EnvelopeSigningEnvelope
    /// The viewer as signer.
    public var signer: EnvelopeSigner
    public var signers: [EnvelopeSignerBrief]
    /// Every field; the viewer's are [myFields].
    public var fields: [EnvelopeField]
    /// Methods that work here and now, in the order to offer (see [signMethods]).
    public var methodsWire: [String]
    /// Why there is no method: `strong_auth_required`, `device_key_not_registered`
    /// (register the device key and open again) or `delegated_session`.
    public var blocked: String?
    /// The account's adopted signature (nil = adopt one first).
    public var signature: ESignature?
    public var account: Bool
    /// Only with [EnvelopeSignMethod.deviceKey] in the methods.
    public var challenge: EnvelopeChallenge?
    public var emailHint: String?
    public var consentVersion: String

    enum CodingKeys: String, CodingKey {
        case envelope, signer, signers, fields, blocked, signature, account, challenge
        case methodsWire = "methods"
        case emailHint = "email_hint"
        case consentVersion = "consent_version"
    }

    public init(
        envelope: EnvelopeSigningEnvelope, signer: EnvelopeSigner, signers: [EnvelopeSignerBrief] = [], fields: [EnvelopeField] = [],
        methodsWire: [String] = [], blocked: String? = nil, signature: ESignature? = nil, account: Bool = true,
        challenge: EnvelopeChallenge? = nil, emailHint: String? = nil, consentVersion: String = ""
    ) {
        self.envelope = envelope
        self.signer = signer
        self.signers = signers
        self.fields = fields
        self.methodsWire = methodsWire
        self.blocked = blocked
        self.signature = signature
        self.account = account
        self.challenge = challenge
        self.emailHint = emailHint
        self.consentVersion = consentVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        envelope = try c.decode(EnvelopeSigningEnvelope.self, forKey: .envelope)
        signer = try c.decode(EnvelopeSigner.self, forKey: .signer)
        signers = try c.value(.signers, or: [])
        fields = try c.value(.fields, or: [])
        methodsWire = try c.value(.methodsWire, or: [])
        blocked = try c.decodeIfPresent(String.self, forKey: .blocked)
        signature = try c.decodeIfPresent(ESignature.self, forKey: .signature)
        account = try c.value(.account, or: true)
        challenge = try c.decodeIfPresent(EnvelopeChallenge.self, forKey: .challenge)
        emailHint = try c.decodeIfPresent(String.self, forKey: .emailHint)
        consentVersion = try c.value(.consentVersion, or: "")
    }

    /// The known methods, in order.
    public var signMethods: [EnvelopeSignMethod] { methodsWire.map { EnvelopeSignMethod.of($0) }.filter { $0 != .unknown } }

    /// The viewer's fields, in reading order (page, top, left).
    public var myFields: [EnvelopeField] {
        fields.filter { $0.signerId == signer.id }.sorted { a, b in
            if a.page != b.page { return a.page < b.page }
            if a.y != b.y { return a.y < b.y }
            return a.x < b.x
        }
    }

    /// The viewer's `text` fields with what goes for each: the typed text, `""` when left empty.
    public func textValues(_ typed: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for f in fields where f.signerId == signer.id && f.type == .text { out[f.id] = typed[f.id] ?? "" }
        return out
    }

    /// The viewer can sign now (the envelope is open and they still have to sign).
    public var canSign: Bool {
        envelope.status == .inProgress && signer.status.waiting && blocked == nil && !signMethods.isEmpty
    }

    /// The payload the device key signs ([EnvelopeSignMethod.deviceKey]):
    /// what this view showed, with [signature] (the adopted one shown), the
    /// text [values] (see [textValues]), the session's [deviceId] and the
    /// [keyId] of [Envelopes.registerSigningKey]. Nil without a challenge.
    public func devicePayload(
        deviceId: String,
        keyId: String,
        signature: ESignature,
        values: [String: String],
        signedAt: Date = Date()
    ) -> EnvelopeDevicePayload? {
        guard let challenge else { return nil }
        let mine = fields.filter { $0.signerId == signer.id && $0.type == .text }
        return EnvelopeDevicePayload(
            challenge: challenge.value,
            consentVersion: consentVersion,
            deviceId: deviceId,
            documentSha256: envelope.document.sha256,
            envelopeId: envelope.id,
            fields: mine.map { EnvelopeDevicePayload.FieldValue(id: $0.id, value: values[$0.id] ?? "") },
            initialsSha256: signature.initialsSha256,
            keyId: keyId,
            layoutSha256: envelope.layoutSha256,
            signatureSha256: signature.signatureSha256,
            signedAt: EnvelopeDevicePayload.timestamp(signedAt),
            signerId: signer.id
        )
    }
}

/// `POST …/code`: where the code went and how long it lasts.
public struct EnvelopeCodeResponse: Codable, Equatable, Hashable, Sendable {
    public var emailHint: String
    public var expiresAt: String
    public var codeLength: Int

    enum CodingKeys: String, CodingKey {
        case emailHint = "email_hint"
        case expiresAt = "expires_at"
        case codeLength = "code_length"
    }

    public init(emailHint: String = "", expiresAt: String = "", codeLength: Int = 6) {
        self.emailHint = emailHint
        self.expiresAt = expiresAt
        self.codeLength = codeLength
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emailHint = try c.value(.emailHint, or: "")
        expiresAt = try c.value(.expiresAt, or: "")
        codeLength = try c.value(.codeLength, or: 6)
    }
}

/// The device proof of [EnvelopeSignMethod.deviceKey]: both base64url without padding.
public struct EnvelopeDeviceProof: Codable, Equatable, Hashable, Sendable {
    public var payload: String
    public var signature: String

    public init(payload: String, signature: String) {
        self.payload = payload
        self.signature = signature
    }

    /// The proof of [payload] (the canonical bytes that were signed) and its
    /// ECDSA P-256 signature in DER (`P256.Signing.ECDSASignature.derRepresentation`,
    /// what a Secure Enclave key gives), the same encoding the Android
    /// `SHA256withECDSA` signature has.
    public static func of(payload: Data, signature: Data) -> EnvelopeDeviceProof {
        EnvelopeDeviceProof(payload: payload.envelopeBase64URL, signature: signature.envelopeBase64URL)
    }
}

/// The JSON the device key signs (server/docs/api-envelopes.md, "JSON
/// canônico que o aparelho assina"). Sign [canonicalBytes] with the device's
/// P-256 key (ECDSA over SHA-256, e.g. `SecureEnclave.P256.Signing.PrivateKey.signature(for:)`)
/// after the biometric prompt, then send [EnvelopeDeviceProof.of] (the same
/// bytes and the DER signature).
public struct EnvelopeDevicePayload: Equatable, Hashable, Sendable {
    public struct FieldValue: Equatable, Hashable, Sendable {
        public var id: String
        public var value: String

        public init(id: String, value: String) {
            self.id = id
            self.value = value
        }
    }

    /// The `type` of the payload.
    public static let payloadType = "notificme.envelope_signature"

    public var challenge: String
    public var consentVersion: String
    public var deviceId: String
    public var documentSha256: String
    public var envelopeId: String
    /// The signer's `text` fields; sorted by id when serialized.
    public var fields: [FieldValue]
    public var initialsSha256: String
    public var keyId: String
    public var layoutSha256: String
    public var signatureSha256: String
    /// UTC with milliseconds, `yyyy-MM-dd'T'HH:mm:ss.SSS'Z'` ([timestamp]).
    public var signedAt: String
    public var signerId: String

    public init(
        challenge: String, consentVersion: String, deviceId: String, documentSha256: String, envelopeId: String, fields: [FieldValue],
        initialsSha256: String, keyId: String, layoutSha256: String, signatureSha256: String, signedAt: String, signerId: String
    ) {
        self.challenge = challenge
        self.consentVersion = consentVersion
        self.deviceId = deviceId
        self.documentSha256 = documentSha256
        self.envelopeId = envelopeId
        self.fields = fields
        self.initialsSha256 = initialsSha256
        self.keyId = keyId
        self.layoutSha256 = layoutSha256
        self.signatureSha256 = signatureSha256
        self.signedAt = signedAt
        self.signerId = signerId
    }

    /// The payload as a JSON object (every key of the contract).
    public func toJson() -> JSONValue {
        let sorted = fields.sorted { EnvelopeCanon.compareUtf8($0.id, $1.id) < 0 }
        return .object([
            "alg": .string("ES256"),
            "auth_method": .string("device_key"),
            "challenge": .string(challenge),
            "consent_version": .string(consentVersion),
            "device_id": .string(deviceId),
            "document_sha256": .string(documentSha256),
            "envelope_id": .string(envelopeId),
            "fields": .array(sorted.map { .object(["id": .string($0.id), "value": .string($0.value)]) }),
            "initials_sha256": .string(initialsSha256),
            "key_id": .string(keyId),
            "layout_sha256": .string(layoutSha256),
            "signature_sha256": .string(signatureSha256),
            "signed_at": .string(signedAt),
            "signer_id": .string(signerId),
            "type": .string(Self.payloadType),
            "v": .number(1),
        ])
    }

    /// The exact UTF-8 bytes the device signs and sends (canonical JSON).
    public func canonicalBytes() -> Data {
        // Only strings and the integer 1: the canonical form cannot refuse it.
        (try? EnvelopeCanon.bytes(toJson())) ?? Data()
    }

    /// [at] as the payload writes it: `2026-11-13T17:03:11.123Z` (UTC, milliseconds truncated).
    public static func timestamp(_ at: Date) -> String {
        // Whole microseconds first, so a Double like .122999… still reads .123.
        let micros = (at.timeIntervalSince1970 * 1_000_000).rounded()
        let millis = (micros / 1000).rounded(.down)
        let seconds = (millis / 1000).rounded(.down)
        let ms = Int(millis - seconds * 1000)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: seconds)) + String(format: ".%03dZ", ms)
    }
}

/// Body of `POST /v0/me/envelopes/{id}/sign`.
struct SignEnvelopeRequest: Encodable {
    var documentSha256: String
    var layoutSha256: String
    var values: [String: String]
    var method: EnvelopeSignMethod
    var eSignature: ESignatureRef?
    var consent: Bool
    var deviceProof: EnvelopeDeviceProof?
    var totpCode: String?
    var emailCode: String?
    var clientAt: String?
    var idempotencyKey: String?

    enum CodingKeys: String, CodingKey {
        case values, method, consent
        case documentSha256 = "document_sha256"
        case layoutSha256 = "layout_sha256"
        case eSignature = "e_signature"
        case deviceProof = "device_proof"
        case totpCode = "totp_code"
        case emailCode = "email_code"
        case clientAt = "client_at"
        case idempotencyKey = "idempotency_key"
    }
}

public struct SignEnvelopeResponse: Codable, Equatable, Hashable, Sendable {
    public var status: String
    public var signer: EnvelopeSigner?
    public var envelopeStatus: EnvelopeStatus
    /// `sha256:<hex>` of the signing record.
    public var recordSha256: String

    enum CodingKeys: String, CodingKey {
        case status, signer
        case envelopeStatus = "envelope_status"
        case recordSha256 = "record_sha256"
    }

    public init(status: String = "signed", signer: EnvelopeSigner? = nil, envelopeStatus: EnvelopeStatus = .unknown, recordSha256: String = "") {
        self.status = status
        self.signer = signer
        self.envelopeStatus = envelopeStatus
        self.recordSha256 = recordSha256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.value(.status, or: "signed")
        signer = try c.decodeIfPresent(EnvelopeSigner.self, forKey: .signer)
        envelopeStatus = try c.value(.envelopeStatus, or: .unknown)
        recordSha256 = try c.value(.recordSha256, or: "")
    }
}

public struct DeclineEnvelopeResponse: Codable, Equatable, Hashable, Sendable {
    public var envelopeStatus: EnvelopeStatus

    enum CodingKeys: String, CodingKey {
        case envelopeStatus = "envelope_status"
    }

    public init(envelopeStatus: EnvelopeStatus = .declined) {
        self.envelopeStatus = envelopeStatus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        envelopeStatus = try c.value(.envelopeStatus, or: .declined)
    }
}

/// `PUT /v0/devices/current/signing-key`.
public struct DeviceSigningKey: Codable, Equatable, Hashable, Sendable {
    public var deviceId: String
    public var alg: String
    /// base64url (no padding) of SHA-256(SPKI DER).
    public var keyId: String

    enum CodingKeys: String, CodingKey {
        case alg
        case deviceId = "device_id"
        case keyId = "key_id"
    }

    public init(deviceId: String = "", alg: String = "ES256", keyId: String = "") {
        self.deviceId = deviceId
        self.alg = alg
        self.keyId = keyId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try c.value(.deviceId, or: "")
        alg = try c.value(.alg, or: "ES256")
        keyId = try c.value(.keyId, or: "")
    }

    /// The key id the server derives from [publicKeySpki]: base64url(SHA-256(SPKI DER)), no padding.
    public static func keyIdOf(_ publicKeySpki: Data) -> String {
        Data(SHA256.hash(data: publicKeySpki)).envelopeBase64URL
    }
}

/// A file of an envelope with a short-lived URL.
public struct EnvelopeFileLink: Codable, Equatable, Hashable, Sendable {
    /// `original`, `document`, `signed` or `certificate`.
    public var kind: String
    public var filename: String
    public var contentType: String
    public var bytes: Int64
    public var sha256: String
    public var url: String
    public var urlExpiresAt: String

    enum CodingKeys: String, CodingKey {
        case kind, filename, bytes, sha256, url
        case contentType = "content_type"
        case urlExpiresAt = "url_expires_at"
    }

    public init(
        kind: String = "", filename: String = "", contentType: String = "", bytes: Int64 = 0, sha256: String = "", url: String = "",
        urlExpiresAt: String = ""
    ) {
        self.kind = kind
        self.filename = filename
        self.contentType = contentType
        self.bytes = bytes
        self.sha256 = sha256
        self.url = url
        self.urlExpiresAt = urlExpiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: "")
        filename = try c.value(.filename, or: "")
        contentType = try c.value(.contentType, or: "")
        bytes = try c.value(.bytes, or: 0)
        sha256 = try c.value(.sha256, or: "")
        url = try c.value(.url, or: "")
        urlExpiresAt = try c.value(.urlExpiresAt, or: "")
    }
}

extension Data {
    /// base64url without padding (RFC 4648 §5).
    fileprivate var envelopeBase64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
