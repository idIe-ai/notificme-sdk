import Foundation

// The person's feed, question sets, replies, reactions and stored content.

extension NotificClient {
    /// The action of a "got it" reaction ([acknowledge]).
    public static let actionAcknowledged = "acknowledged"

    /// A new idempotency key for [reply].
    public static func newIdempotencyKey() -> String { UUID().uuidString.lowercased() }

    /// One page of the person's feed after [cursor] (0 = from the start).
    /// Apply the changes in order and continue from [SyncPage.nextCursor]
    /// while [SyncPage.hasMore].
    public func sync(cursor: Int64 = 0, limit: Int = 500) async throws -> SyncPage {
        try await call("GET", "/v0/sync", as: SyncPage.self, query: ["cursor": String(cursor), "limit": String(limit)])
    }

    /// Question sets addressed to the person; [status] nil = every status.
    public func questionSets(status: QuestionSetStatus? = .open) async throws -> [QuestionSet] {
        struct List: Decodable {
            var questionSets: [QuestionSet]?
            enum CodingKeys: String, CodingKey { case questionSets = "question_sets" }
        }
        let query = status.map { ["status": $0.rawValue] } ?? [:]
        return try await call("GET", "/v0/question-sets", as: List.self, query: query).questionSets ?? []
    }

    public func questionSet(id: String) async throws -> QuestionSet {
        try await call("GET", "/v0/question-sets/\(id.pathEncoded)", as: QuestionSet.self)
    }

    /// Answers a question set. Send every answer at once; questions left out
    /// stay unanswered (only `optional` ones may be).
    ///
    /// [authMethod] nil is [QuestionSet.defaultAuthMethod]: with a signed-in
    /// session the server accepts level 0 ([AuthMethod.tap]) and level 1
    /// ([AuthMethod.unlock]); levels 2 and 3 accept an authenticator code
    /// ([AuthMethod.totp] with [totpCode]) when [QuestionSet.answerableWithTotp].
    ///
    /// When [QuestionSet.requireSignature], pass the hash of the signature
    /// shown to the person as [eSignatureSha256]. Errors:
    /// `signature_not_adopted`, `signature_required`, `signature_changed` (409).
    ///
    /// When [QuestionSet.requireFace], pass the id of the face verification
    /// the person just passed for this question set as [faceVerificationId],
    /// or [faceFallback] with [AuthMethod.totp] and a fresh [totpCode] when
    /// the organization accepts the code instead (`FaceProof` in the Kotlin
    /// client). Errors: `face_required`, `face_verification_invalid` (409),
    /// `face_fallback_unavailable`, `face_disabled`.
    ///
    /// Where [QuestionSet.answerableWithBiometrics] (level 2 in the app),
    /// [AuthMethod.biometric] with a [deviceProof] answers with biometrics
    /// alone: sign [ReplyDeviceProof.payloadOf] with the device key. Errors:
    /// `device_key_not_registered`, `device_proof_invalid` (`details.reason`).
    ///
    /// Safe to retry: the same [idempotencyKey] never creates two replies.
    @discardableResult
    public func reply(
        _ questionSet: QuestionSet,
        answers: [Answer],
        authMethod: AuthMethod? = nil,
        totpCode: String? = nil,
        idempotencyKey: String = NotificClient.newIdempotencyKey(),
        eSignatureSha256: String? = nil,
        faceVerificationId: String? = nil,
        faceFallback: Bool = false,
        deviceProof: ReplyDeviceProof? = nil
    ) async throws -> ReplyAccepted {
        try await sendReply(
            questionSet, answers: answers, authMethod: authMethod ?? questionSet.defaultAuthMethod, totpCode: totpCode,
            idempotencyKey: idempotencyKey, eSignatureSha256: eSignatureSha256, faceVerificationId: faceVerificationId,
            faceFallback: faceFallback, deviceProof: deviceProof, answeredAt: Timestamps.iso8601()
        )
    }

    /// [reply] with the time the person answered ([answeredAt], ISO 8601: a
    /// reply answered offline goes later with the device's time of then).
    func sendReply(
        _ questionSet: QuestionSet,
        answers: [Answer],
        authMethod: AuthMethod,
        totpCode: String?,
        idempotencyKey: String,
        eSignatureSha256: String?,
        faceVerificationId: String?,
        faceFallback: Bool,
        deviceProof: ReplyDeviceProof?,
        answeredAt: String
    ) async throws -> ReplyAccepted {
        var face: ReplyRequest.FaceRef?
        if let faceVerificationId {
            face = ReplyRequest.FaceRef(verificationId: faceVerificationId)
        } else if faceFallback {
            face = ReplyRequest.FaceRef(fallback: true)
        }
        let body = ReplyRequest(
            questionSetId: questionSet.id,
            version: questionSet.version,
            answers: answers,
            idempotencyKey: idempotencyKey,
            authMethod: authMethod,
            totpCode: totpCode,
            contentHash: questionSet.contentHash,
            answeredAt: answeredAt,
            eSignature: eSignatureSha256.map(ReplyRequest.SignatureRef.init),
            face: face,
            deviceProof: deviceProof
        )
        return try await call("POST", "/v0/replies", as: ReplyAccepted.self, body: body, retry: true)
    }

    /// Records reactions (opened, dismissed, button actions…).
    public func react(_ reactions: [Reaction]) async throws {
        if reactions.isEmpty { return }
        struct Body: Encodable { var reactions: [Reaction] }
        let withPlatform = reactions.map { r -> Reaction in
            var r = r
            if r.platform == nil { r.platform = config.platform }
            return r
        }
        _ = try await call("POST", "/v0/reactions", as: JSONValue.self, body: Body(reactions: withPlatform))
    }

    /// Marks notifications as read: only when the person opened the card. It
    /// is evidence ("opened") and the sender sees "read". To tidy the inbox
    /// ("mark all as seen", archive) use [markInbox] or [markInboxAll], which
    /// create no evidence (docs/27, D1).
    public func markOpened(_ notificationIds: [String]) async throws {
        try await react(Self.now(.opened, notificationIds))
    }

    /// The person dismissed these notifications.
    public func dismiss(_ notificationIds: [String]) async throws {
        try await react(Self.now(.dismissed, notificationIds))
    }

    /// "Got it" on critical alerts or messages ([InboxNotification.asksForAck]):
    /// read, plus an action reaction [actionAcknowledged]. The server records
    /// who, the device, the session and both clocks in the evidence trail and
    /// sets [InboxNotification.acknowledgedAt] on every device.
    public func acknowledge(_ notificationIds: [String]) async throws {
        if notificationIds.isEmpty { return }
        let read = Self.now(.opened, notificationIds)
        let acks = Self.now(.action, notificationIds).map { r -> Reaction in
            var r = r
            r.action = Self.actionAcknowledged
            return r
        }
        try await react(read + acks)
    }

    private static func now(_ kind: ReactionKind, _ ids: [String]) -> [Reaction] {
        let at = Timestamps.iso8601()
        let tz = TimeZone.current.identifier
        return ids.map { Reaction(kind: kind, notificationId: $0, at: at, tz: tz) }
    }

    // MARK: - Content

    /// Metadata and a short-lived signed URL of stored content (`content:<id>`).
    public func content(id: String) async throws -> ContentInfo {
        try await call("GET", "/v0/content/\(id.pathEncoded)", as: ContentInfo.self)
    }

    /// Downloads stored text content (the HTML of `content.rich`), up to
    /// [maxBytes]. The signed URL is fetched without the session token.
    public func contentText(id: String, maxBytes: Int = 2 << 20) async throws -> String {
        let info = try await content(id: id)
        if info.sizeBytes > Int64(maxBytes) {
            throw NotificMeError(code: ErrorCodes.contentTooLarge, message: "Content has \(info.sizeBytes) bytes")
        }
        guard let url = urlOf(info.url) else {
            throw NotificMeError(code: ErrorCodes.contentUnavailable, message: "Content has no URL")
        }
        var request = URLRequest(url: url, timeoutInterval: config.requestTimeout)
        request.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut {
                throw NotificMeError(code: ErrorCodes.timeout, message: "Content download timed out")
            }
            throw NotificMeError(code: ErrorCodes.networkError, message: error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let h = response as? HTTPURLResponse
            throw NotificMeError.api(
                status: status, body: data,
                retryAfter: h?.value(forHTTPHeaderField: "Retry-After"),
                requestIdHeader: h?.value(forHTTPHeaderField: "X-Request-Id")
            )
        }
        if data.count > maxBytes {
            throw NotificMeError(code: ErrorCodes.contentTooLarge, message: "Content has \(data.count) bytes")
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Account

    /// Authenticator app (TOTP) state, and how long this session stays verified.
    public func twoFactor() async throws -> TwoFactor {
        try await call("GET", "/v0/me/2fa", as: TwoFactor.self)
    }

    /// Stops notifications from [source] in a workspace the person manages
    /// (owner or admin; see [Workspace.canManage]): a `suppress` rule for
    /// everyone in it. [ruleName] nil is `Mute <source>`.
    public func muteSource(workspaceHandle: String, source: String, ruleName: String? = nil) async throws {
        let body: JSONValue = .object([
            "name": .string(ruleName ?? "Mute \(source)"),
            "action": .string("suppress"),
            "match": .object(["source": .array([.string(source)])]),
        ])
        _ = try await call("POST", "/v0/workspaces/\(workspaceHandle.pathEncoded)/rules", as: JSONValue.self, body: body)
    }
}

/// `POST /v0/replies`.
private struct ReplyRequest: Encodable {
    var questionSetId: String
    var version: Int
    var answers: [Answer]
    var idempotencyKey: String
    var authMethod: AuthMethod
    var totpCode: String?
    var contentHash: String?
    var answeredAt: String?
    var eSignature: SignatureRef?
    var face: FaceRef?
    var deviceProof: ReplyDeviceProof?

    enum CodingKeys: String, CodingKey {
        case version, answers, face
        case questionSetId = "question_set_id"
        case idempotencyKey = "idempotency_key"
        case authMethod = "auth_method"
        case totpCode = "totp_code"
        case contentHash = "content_hash"
        case answeredAt = "answered_at"
        case eSignature = "e_signature"
        case deviceProof = "device_proof"
    }

    /// The signature a reply applies: the hash of the one shown to the person.
    struct SignatureRef: Encodable {
        var signatureSha256: String
        enum CodingKeys: String, CodingKey { case signatureSha256 = "signature_sha256" }
    }

    /// The `face` field: a passed verification, or the fallback to the code.
    struct FaceRef: Encodable {
        var verificationId: String?
        var fallback: Bool?
        enum CodingKeys: String, CodingKey {
            case fallback
            case verificationId = "verification_id"
        }
    }
}

/// Authenticator app (TOTP) of the person (`GET /v0/me/2fa`).
public struct TwoFactor: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var enabledAt: String?
    /// Minutes a code keeps level 2 answers unlocked for this session.
    public var windowMinutes: Int
    public var sessionVerifiedUntil: String?

    enum CodingKeys: String, CodingKey {
        case enabled
        case enabledAt = "enabled_at"
        case windowMinutes = "window_minutes"
        case sessionVerifiedUntil = "session_verified_until"
    }

    public init(enabled: Bool = false, enabledAt: String? = nil, windowMinutes: Int = 0, sessionVerifiedUntil: String? = nil) {
        self.enabled = enabled
        self.enabledAt = enabledAt
        self.windowMinutes = windowMinutes
        self.sessionVerifiedUntil = sessionVerifiedUntil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, or: false)
        enabledAt = try c.decodeIfPresent(String.self, forKey: .enabledAt)
        windowMinutes = c.wholeNumber(.windowMinutes, or: 0)
        sessionVerifiedUntil = try c.decodeIfPresent(String.self, forKey: .sessionVerifiedUntil)
    }
}

/// A stored file (`GET /v0/content/{id}`): [url] is signed and short-lived.
public struct ContentInfo: Codable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var contentType: String
    public var sizeBytes: Int64
    public var sha256: String?
    public var url: String
    public var urlExpiresAt: String

    enum CodingKeys: String, CodingKey {
        case id, kind, sha256, url
        case contentType = "content_type"
        case sizeBytes = "size_bytes"
        case urlExpiresAt = "url_expires_at"
    }

    public init(
        id: String, kind: String = "", contentType: String = "", sizeBytes: Int64 = 0, sha256: String? = nil,
        url: String, urlExpiresAt: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.contentType = contentType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.url = url
        self.urlExpiresAt = urlExpiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.value(.kind, or: "")
        contentType = try c.value(.contentType, or: "")
        sizeBytes = c.wholeNumber(.sizeBytes, or: 0)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        url = try c.decode(String.self, forKey: .url)
        urlExpiresAt = try c.value(.urlExpiresAt, or: "")
    }
}

extension ErrorCodes {
    /// Client side: stored content is larger than the `maxBytes` asked for.
    public static let contentTooLarge = "content_too_large"
    /// Client side: stored content without a URL to download it.
    public static let contentUnavailable = "content_unavailable"
}
