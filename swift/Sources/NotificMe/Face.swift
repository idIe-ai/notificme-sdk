import Foundation

/// One step of a face challenge. Unknown steps from newer servers arrive as [unknown].
public enum FaceStep: String, Codable, Sendable, CaseIterable {
    /// Looking straight at the camera.
    case center
    /// The person turns their head to their own left.
    case left
    /// The person turns their head to their own right.
    case right
    /// The person brings the device closer.
    case near
    case unknown

    public var wire: String { rawValue }

    public init(from decoder: Decoder) throws {
        self = FaceStep(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// What a face challenge is for. An unknown value arrives as [verify].
public enum FacePurpose: String, Codable, Sendable, CaseIterable {
    case enroll
    case verify

    public init(from decoder: Decoder) throws {
        self = FacePurpose(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .verify
    }
}

/// What the organization does with a person whose face cannot be verified.
/// An unknown value arrives as [block].
public enum FaceFallbackPolicy: String, Codable, Sendable, CaseIterable {
    /// No answer without a verified face.
    case block
    /// The authenticator-app code is accepted instead.
    case fallback

    public init(from decoder: Decoder) throws {
        self = FaceFallbackPolicy(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .block
    }
}

/// How the organization checks that a live person is in front of the camera.
/// An unknown value arrives as [active].
public enum FaceLiveness: String, Codable, Sendable, CaseIterable {
    /// The person follows a drawn sequence of movements (turn, come closer). Stops a still picture.
    case active
    /// The person only looks at the camera: faster, and a picture of them may be accepted.
    case passive

    public init(from decoder: Decoder) throws {
        self = FaceLiveness(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .active
    }
}

/// Where the organization's country stands in the face verification table.
public enum FaceCountryStatus: String, Codable, Sendable, CaseIterable {
    case allowed
    /// Allowed once the organization accepts every item of [FaceCountry.conditions].
    case conditional
    case blocked
    case unknown

    public init(from decoder: Decoder) throws {
        self = FaceCountryStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public struct FaceCountry: Codable, Equatable, Hashable, Sendable {
    /// ISO 3166-1 alpha-2.
    public var code: String
    public var status: FaceCountryStatus
    public var conditions: [String]

    enum CodingKeys: String, CodingKey { case code, status, conditions }

    public init(code: String = "", status: FaceCountryStatus = .unknown, conditions: [String] = []) {
        self.code = code
        self.status = status
        self.conditions = conditions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.value(.code, or: "")
        status = try c.value(.status, or: .unknown)
        conditions = try c.value(.conditions, or: [])
    }
}

/// The organization's face verification policy.
public struct FaceSettings: Codable, Equatable, Hashable, Sendable {
    public var enabled: Bool
    /// Cosine similarity a face must reach.
    public var threshold: Double
    /// For a person who enrolled and ran out of attempts.
    public var onFail: FaceFallbackPolicy
    /// For a person who did not enroll their face.
    public var unenrolled: FaceFallbackPolicy
    /// What a verification asks of the person (enrolling always asks for the movements).
    public var liveness: FaceLiveness
    public var acceptedConditions: [String]
    public var termsVersion: String?
    public var enabledAt: String?

    enum CodingKeys: String, CodingKey {
        case enabled, threshold, unenrolled, liveness
        case onFail = "on_fail"
        case acceptedConditions = "accepted_conditions"
        case termsVersion = "terms_version"
        case enabledAt = "enabled_at"
    }

    public init(
        enabled: Bool = false, threshold: Double = 0.363, onFail: FaceFallbackPolicy = .block, unenrolled: FaceFallbackPolicy = .block,
        liveness: FaceLiveness = .active, acceptedConditions: [String] = [], termsVersion: String? = nil, enabledAt: String? = nil
    ) {
        self.enabled = enabled
        self.threshold = threshold
        self.onFail = onFail
        self.unenrolled = unenrolled
        self.liveness = liveness
        self.acceptedConditions = acceptedConditions
        self.termsVersion = termsVersion
        self.enabledAt = enabledAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, or: false)
        threshold = try c.value(.threshold, or: 0.363)
        onFail = try c.value(.onFail, or: .block)
        unenrolled = try c.value(.unenrolled, or: .block)
        liveness = try c.value(.liveness, or: .active)
        acceptedConditions = try c.value(.acceptedConditions, or: [])
        termsVersion = try c.decodeIfPresent(String.self, forKey: .termsVersion)
        enabledAt = try c.decodeIfPresent(String.self, forKey: .enabledAt)
    }
}

/// The signed-in person's own face enrollment in that organization.
public struct FaceEnrollment: Codable, Equatable, Hashable, Sendable {
    public var enrolled: Bool
    public var enrolledAt: String?
    public var model: String?

    enum CodingKeys: String, CodingKey {
        case enrolled, model
        case enrolledAt = "enrolled_at"
    }

    public init(enrolled: Bool = false, enrolledAt: String? = nil, model: String? = nil) {
        self.enrolled = enrolled
        self.enrolledAt = enrolledAt
        self.model = model
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enrolled = try c.value(.enrolled, or: false)
        enrolledAt = try c.decodeIfPresent(String.self, forKey: .enrolledAt)
        model = try c.decodeIfPresent(String.self, forKey: .model)
    }
}

/// `GET /v0/workspaces/{handle}/face`.
public struct FaceStatus: Codable, Equatable, Hashable, Sendable {
    /// The server has a face worker configured.
    public var available: Bool
    /// The organization's plan includes face verification.
    public var allowed: Bool
    public var requiredPlan: String
    /// Nil until the organization tells its country.
    public var country: FaceCountry?
    public var settings: FaceSettings
    public var me: FaceEnrollment
    /// Version of the consent text the person accepts to enroll.
    public var consentVersion: String
    /// Version of the terms the organization accepts to turn it on.
    public var termsVersion: String

    enum CodingKeys: String, CodingKey {
        case available, allowed, country, settings, me
        case requiredPlan = "required_plan"
        case consentVersion = "consent_version"
        case termsVersion = "terms_version"
    }

    public init(
        available: Bool = false, allowed: Bool = false, requiredPlan: String = "", country: FaceCountry? = nil,
        settings: FaceSettings = FaceSettings(), me: FaceEnrollment = FaceEnrollment(), consentVersion: String = "", termsVersion: String = ""
    ) {
        self.available = available
        self.allowed = allowed
        self.requiredPlan = requiredPlan
        self.country = country
        self.settings = settings
        self.me = me
        self.consentVersion = consentVersion
        self.termsVersion = termsVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = try c.value(.available, or: false)
        allowed = try c.value(.allowed, or: false)
        requiredPlan = try c.value(.requiredPlan, or: "")
        country = try c.decodeIfPresent(FaceCountry.self, forKey: .country)
        settings = try c.value(.settings, or: FaceSettings())
        me = try c.value(.me, or: FaceEnrollment())
        consentVersion = try c.value(.consentVersion, or: "")
        termsVersion = try c.value(.termsVersion, or: "")
    }

    /// The person can enroll and verify here now.
    public var usable: Bool { available && allowed && settings.enabled }
}

/// A single-use challenge: one frame per step, in this order, before [expiresAt].
public struct FaceChallenge: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var purpose: FacePurpose
    public var steps: [FaceStep]
    public var expiresAt: String

    enum CodingKeys: String, CodingKey {
        case id, purpose, steps
        case expiresAt = "expires_at"
    }

    public init(id: String = "", purpose: FacePurpose = .verify, steps: [FaceStep] = [], expiresAt: String = "") {
        self.id = id
        self.purpose = purpose
        self.steps = steps
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        purpose = try c.value(.purpose, or: .verify)
        steps = try c.value(.steps, or: [])
        expiresAt = try c.value(.expiresAt, or: "")
    }
}

/// `POST /v0/workspaces/{handle}/face/verifications`. The similarity score never leaves the server.
public struct FaceCheck: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var passed: Bool
    /// When not passed: `challenge_failed` (the frames did not follow the steps) or `no_match`.
    public var reason: String?
    public var questionSetId: String?
    public var attemptsLeft: Int
    /// When there are no attempts left: when the person may try again.
    public var retryAt: String?
    /// What the organization chose for a person without attempts.
    public var onFail: FaceFallbackPolicy
    /// A passed verification backs one reply until then.
    public var expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case id, passed, reason
        case questionSetId = "question_set_id"
        case attemptsLeft = "attempts_left"
        case retryAt = "retry_at"
        case onFail = "on_fail"
        case expiresAt = "expires_at"
    }

    public init(
        id: String = "", passed: Bool = false, reason: String? = nil, questionSetId: String? = nil, attemptsLeft: Int = 0,
        retryAt: String? = nil, onFail: FaceFallbackPolicy = .block, expiresAt: String? = nil
    ) {
        self.id = id
        self.passed = passed
        self.reason = reason
        self.questionSetId = questionSetId
        self.attemptsLeft = attemptsLeft
        self.retryAt = retryAt
        self.onFail = onFail
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        passed = try c.value(.passed, or: false)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        questionSetId = try c.decodeIfPresent(String.self, forKey: .questionSetId)
        attemptsLeft = try c.value(.attemptsLeft, or: 0)
        retryAt = try c.decodeIfPresent(String.self, forKey: .retryAt)
        onFail = try c.value(.onFail, or: .block)
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
    }
}

/// How the face of the person who answered was checked (`face_verification` of a reply).
public struct FaceVerification: Codable, Equatable, Hashable, Sendable {
    public enum Result: String, Codable, Sendable, CaseIterable {
        /// The face matched the one the person enrolled in the organization.
        case verified
        /// The face was NOT verified; the organization accepted the authenticator code instead.
        case fallback
        case unknown

        public init(from decoder: Decoder) throws {
            self = Result(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public enum Reason: String, Codable, Sendable, CaseIterable {
        case attemptsExhausted = "attempts_exhausted"
        case notEnrolled = "not_enrolled"
        case unknown

        public init(from decoder: Decoder) throws {
            self = Reason(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var result: Result
    /// Only with [Result.fallback].
    public var reason: Reason?
    public var verificationId: String?
    /// Version of the face model that compared the faces.
    public var model: String?
    public var verifiedAt: String

    enum CodingKeys: String, CodingKey {
        case result, reason, model
        case verificationId = "verification_id"
        case verifiedAt = "verified_at"
    }

    public init(result: Result = .unknown, reason: Reason? = nil, verificationId: String? = nil, model: String? = nil, verifiedAt: String = "") {
        self.result = result
        self.reason = reason
        self.verificationId = verificationId
        self.model = model
        self.verifiedAt = verifiedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        result = try c.value(.result, or: .unknown)
        reason = try c.decodeIfPresent(Reason.self, forKey: .reason)
        verificationId = try c.decodeIfPresent(String.self, forKey: .verificationId)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        verifiedAt = try c.value(.verifiedAt, or: "")
    }
}

/// What a reply presents when the question set requires the face (`require_face`).
public enum FaceProof: Equatable, Hashable, Sendable {
    /// A passed [FaceCheck] made for that question set ([FaceCheck.id]).
    case verified(verificationId: String)
    /// No face: the organization accepts the authenticator code from this
    /// person (they did not enroll, or ran out of attempts). The reply must
    /// go with the `totp` auth method and a fresh code.
    case fallback
}

/// Face verification of the signed-in person in one organization
/// (`/v0/workspaces/{handle}/face`): the 1:1 check that proves the person
/// answering is the member who enrolled.
///
/// The flow, for both enrolling and verifying: ask for a [challenge], capture
/// one frame per step **in order** (JPEG or PNG, upright and not mirrored, the
/// face at least a third of the width), and send them. The server compares;
/// the device never does. Frames are never stored.
///
/// These calls need the person's own sign-in: a delegated session gets
/// `user_session_required`. Common errors: `plan_required`, `face_disabled`
/// (the organization did not turn it on), `face_unavailable`,
/// `face_challenge_invalid` (used or expired: ask for another),
/// `face_frame_rejected` (`details.reason` and `details.frame`; it does not
/// count as an attempt), `face_locked` (`details.retry_at`).
public struct Face: Sendable {
    let client: NotificClient

    public func status(workspace: String) async throws -> FaceStatus {
        try await client.call("GET", path(workspace, ""), as: FaceStatus.self)
    }

    /// Changes the organization's policy (owner or admin); nil fields stay as
    /// they are. Turning it on needs the country, the current
    /// [FaceStatus.termsVersion] in [termsVersion] and, for a
    /// [FaceCountryStatus.conditional] country, every condition in
    /// [acceptConditions]. **Turning it off deletes every member's
    /// enrollment.** Errors: `face_country_required`, `face_country_blocked`,
    /// `face_conditions_required` (`details.missing`), `face_terms_required`.
    public func updateSettings(
        workspace: String,
        enabled: Bool? = nil,
        threshold: Double? = nil,
        onFail: FaceFallbackPolicy? = nil,
        unenrolled: FaceFallbackPolicy? = nil,
        liveness: FaceLiveness? = nil,
        country: String? = nil,
        acceptConditions: [String]? = nil,
        termsVersion: String? = nil
    ) async throws -> FaceStatus {
        let body = SettingsBody(
            enabled: enabled, threshold: threshold, onFail: onFail, unenrolled: unenrolled, liveness: liveness,
            country: country, acceptConditions: acceptConditions, termsVersion: termsVersion
        )
        return try await client.call("PUT", path(workspace, "/settings"), as: FaceStatus.self, body: body)
    }

    /// Draws a single-use challenge. To answer a question set that requires
    /// the face, pass its id: the verification is then bound to that
    /// question. Errors: `face_not_enrolled` (verify without an enrollment),
    /// `face_locked`, `not_found` (the question is not the person's to answer).
    public func challenge(workspace: String, purpose: FacePurpose, questionSetId: String? = nil) async throws -> FaceChallenge {
        try await client.call("POST", path(workspace, "/challenges"), as: FaceChallenge.self, body: ChallengeBody(purpose: purpose, questionSetId: questionSetId))
    }

    /// Enrolls (or replaces) the person's face with one frame per step of the
    /// challenge (JPEG or PNG bytes, in order). Call it only after the person
    /// read and accepted the consent text of [consentVersion]
    /// ([FaceStatus.consentVersion]): it sends `accepted: true`. Errors:
    /// `face_consent_required`, `face_challenge_failed` (`details.step`: the
    /// frames did not follow the steps).
    public func enroll(workspace: String, challengeId: String, consentVersion: String, frames: [Data]) async throws -> FaceStatus {
        let body = EnrollBody(
            challengeId: challengeId,
            consent: Consent(version: consentVersion, accepted: true),
            frames: frames.map { $0.base64EncodedString() }
        )
        return try await client.call("POST", path(workspace, "/enrollment"), as: FaceStatus.self, body: body)
    }

    /// Deletes the person's own enrollment in that organization.
    public func deleteEnrollment(workspace: String) async throws -> FaceStatus {
        try await client.call("DELETE", path(workspace, "/enrollment"), as: FaceStatus.self)
    }

    /// Verifies the person's face against their enrollment with one frame per
    /// step of the challenge (JPEG or PNG bytes, in order). A failed check is
    /// an ordinary result ([FaceCheck.passed] false), not an error. Errors:
    /// `face_not_enrolled`, `face_reenroll_required` (the enrollment is from
    /// an older model), `face_locked`.
    public func verify(workspace: String, challengeId: String, frames: [Data]) async throws -> FaceCheck {
        let body = VerifyBody(challengeId: challengeId, frames: frames.map { $0.base64EncodedString() })
        return try await client.call("POST", path(workspace, "/verifications"), as: FaceCheck.self, body: body)
    }

    private func path(_ workspace: String, _ rest: String) -> String {
        let handle = workspace.hasPrefix("@") ? String(workspace.dropFirst()) : workspace
        return "/v0/workspaces/" + handle.pathEncoded + "/face" + rest
    }

    private struct SettingsBody: Encodable {
        var enabled: Bool?
        var threshold: Double?
        var onFail: FaceFallbackPolicy?
        var unenrolled: FaceFallbackPolicy?
        var liveness: FaceLiveness?
        var country: String?
        var acceptConditions: [String]?
        var termsVersion: String?

        enum CodingKeys: String, CodingKey {
            case enabled, threshold, unenrolled, liveness, country
            case onFail = "on_fail"
            case acceptConditions = "accept_conditions"
            case termsVersion = "terms_version"
        }
    }

    private struct ChallengeBody: Encodable {
        var purpose: FacePurpose
        var questionSetId: String?

        enum CodingKeys: String, CodingKey {
            case purpose
            case questionSetId = "question_set_id"
        }
    }

    private struct Consent: Encodable {
        var version: String
        var accepted: Bool
    }

    private struct EnrollBody: Encodable {
        var challengeId: String
        var consent: Consent
        var frames: [String]

        enum CodingKeys: String, CodingKey {
            case consent, frames
            case challengeId = "challenge_id"
        }
    }

    private struct VerifyBody: Encodable {
        var challengeId: String
        var frames: [String]

        enum CodingKeys: String, CodingKey {
            case frames
            case challengeId = "challenge_id"
        }
    }
}

extension NotificClient {
    /// Face verification: enrolling the person's face in an organization and proving it is them.
    public var face: Face { Face(client: self) }
}

/// The `face` field of a reply.
struct FaceRef: Codable, Equatable, Sendable {
    var verificationId: String?
    var fallback: Bool?

    enum CodingKeys: String, CodingKey {
        case fallback
        case verificationId = "verification_id"
    }

    static func of(_ proof: FaceProof) -> FaceRef {
        switch proof {
        case .verified(let id): return FaceRef(verificationId: id, fallback: nil)
        case .fallback: return FaceRef(verificationId: nil, fallback: true)
        }
    }
}
