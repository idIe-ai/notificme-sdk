import Foundation

/// Question types of `question-set.schema.json`. Unknown types arrive as [unknown].
public enum QuestionType: String, Codable, Sendable, CaseIterable {
    case yesNo = "yesno"
    case single, multi, text, voice, number, date
    case unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public struct Question: Codable, Equatable, Sendable, Identifiable {
    /// Stable id, used in answers and in `options`/`input` blocks.
    public var id: String
    public var type: QuestionType
    public var text: String
    /// Choices of `single` and `multi`.
    public var options: [String]
    /// Accepts free text besides the [options].
    public var allowOther: Bool
    public var optional: Bool
    /// Minimum level of this question, when higher than the set's.
    public var level: Int?

    enum CodingKeys: String, CodingKey {
        case id, type, text, options, optional, level
        case allowOther = "allow_other"
    }

    public init(
        id: String, type: QuestionType = .unknown, text: String = "", options: [String] = [], allowOther: Bool = false,
        optional: Bool = false, level: Int? = nil
    ) {
        self.id = id
        self.type = type
        self.text = text
        self.options = options
        self.allowOther = allowOther
        self.optional = optional
        self.level = level
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = c.coerced(.type, or: .unknown)
        text = try c.value(.text, or: "")
        options = try c.value(.options, or: [])
        allowOther = try c.value(.allowOther, or: false)
        optional = try c.value(.optional, or: false)
        level = c.wholeNumber(.level)
    }
}

public enum QuestionSetStatus: String, Codable, Sendable {
    case open, answered, timeout, expired, cancelled, unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum Offline: String, Codable, Sendable {
    case allowed, denied
}

/// A question set addressed to the person (`GET /v0/question-sets`). The
/// reply is one package with every answer, sent with [NotificClient.reply].
public struct QuestionSet: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var workspaceId: String
    public var status: QuestionSetStatus
    /// Version the person saw; sent back with the reply.
    public var version: Int
    /// Verification level: 0 tap, 1 signed-in session, 2+ signature on a
    /// device key (official app) or authenticator code.
    public var level: Int
    public var offline: Offline
    public var title: String
    /// Why the person is being asked.
    public var context: String?
    public var questions: [Question]
    public var card: Card?
    public var timeoutAt: String?
    /// SHA-256 of what is shown to the person; sent back with the reply.
    public var contentHash: String?
    public var createdAt: String
    /// Open and answerable with this session (level 0 or 1).
    public var answerable: Bool
    /// Level 2 or 3, answerable with an authenticator-app code instead of a device signature.
    public var answerableWithTotp: Bool
    /// Level 2, answerable in the app with biometrics alone: reply with
    /// [AuthMethod.biometric] (or [AuthMethod.devicePin], unlocked by the
    /// passcode) and a [ReplyDeviceProof].
    public var answerableWithBiometrics: Bool
    /// The sender asks for the person's electronic signature on top of the
    /// verification [level]: reply with `eSignatureSha256`.
    public var requireSignature: Bool
    /// The answer is only accepted with the person's face verified against
    /// their enrollment in the organization.
    public var requireFace: Bool
    /// The signed reply, once answered.
    public var reply: Reply?
    /// Who answered is a deleted account: the signed reply keeps their
    /// identity untouched; show "Deleted account" in its place.
    public var answeredByDeleted: Bool
    /// Rebuilt from the signed archive (the decision left the hot database).
    public var archived: Bool
    /// Decision rule (quorum, majority, four eyes…) and its votes so far; nil
    /// for a question the first answer closes. With [DecisionView.canDecide]
    /// false the person only sees it ([answerable] is false too).
    public var decision: DecisionView?

    enum CodingKeys: String, CodingKey {
        case id, status, version, level, offline, title, context, questions, card, answerable, reply, archived, decision
        case workspaceId = "workspace_id"
        case timeoutAt = "timeout_at"
        case contentHash = "content_hash"
        case createdAt = "created_at"
        case answerableWithTotp = "answerable_with_totp"
        case answerableWithBiometrics = "answerable_with_biometrics"
        case requireSignature = "require_signature"
        case requireFace = "require_face"
        case answeredByDeleted = "answered_by_deleted"
    }

    public init(
        id: String = "", workspaceId: String = "", status: QuestionSetStatus = .open, version: Int = 1, level: Int = 1,
        offline: Offline = .allowed, title: String = "", context: String? = nil, questions: [Question] = [],
        card: Card? = nil, timeoutAt: String? = nil, contentHash: String? = nil, createdAt: String = "",
        answerable: Bool = false, answerableWithTotp: Bool = false, answerableWithBiometrics: Bool = false,
        requireSignature: Bool = false, requireFace: Bool = false, reply: Reply? = nil,
        answeredByDeleted: Bool = false, archived: Bool = false, decision: DecisionView? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.status = status
        self.version = version
        self.level = level
        self.offline = offline
        self.title = title
        self.context = context
        self.questions = questions
        self.card = card
        self.timeoutAt = timeoutAt
        self.contentHash = contentHash
        self.createdAt = createdAt
        self.answerable = answerable
        self.answerableWithTotp = answerableWithTotp
        self.answerableWithBiometrics = answerableWithBiometrics
        self.requireSignature = requireSignature
        self.requireFace = requireFace
        self.reply = reply
        self.answeredByDeleted = answeredByDeleted
        self.archived = archived
        self.decision = decision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        workspaceId = try c.value(.workspaceId, or: "")
        status = c.coerced(.status, or: .open)
        version = c.wholeNumber(.version, or: 1)
        level = c.wholeNumber(.level, or: 1)
        offline = c.coerced(.offline, or: .allowed)
        title = try c.value(.title, or: "")
        context = try c.decodeIfPresent(String.self, forKey: .context)
        questions = try c.value(.questions, or: [])
        card = try c.decodeIfPresent(Card.self, forKey: .card)
        timeoutAt = try c.decodeIfPresent(String.self, forKey: .timeoutAt)
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash)
        createdAt = try c.value(.createdAt, or: "")
        answerable = try c.value(.answerable, or: false)
        answerableWithTotp = try c.value(.answerableWithTotp, or: false)
        answerableWithBiometrics = try c.value(.answerableWithBiometrics, or: false)
        requireSignature = try c.value(.requireSignature, or: false)
        requireFace = try c.value(.requireFace, or: false)
        reply = try c.decodeIfPresent(Reply.self, forKey: .reply)
        answeredByDeleted = try c.value(.answeredByDeleted, or: false)
        archived = try c.value(.archived, or: false)
        decision = try c.decodeIfPresent(DecisionView.self, forKey: .decision)
    }

    /// The card to draw: the sender's card with every question in it.
    public func cardWithQuestions() -> Card { (card ?? Card(title: title)).withQuestions(questions) }

    public func question(_ id: String) -> Question? { questions.first { $0.id == id } }

    /// The person may answer it: there is no decision rule, or the rule lets
    /// them vote now (not only watching, not voted yet, not the requester).
    public var canDecide: Bool { decision?.canDecide != false }

    /// How a reply proves who answered when the app does not say:
    /// [AuthMethod.tap] at level 0, [AuthMethod.unlock] above.
    public var defaultAuthMethod: AuthMethod { level <= 0 ? .tap : .unlock }
}

/// How the person proved who they are. Session replies use [tap], [unlock] or [totp].
public enum AuthMethod: String, Codable, Sendable {
    case tap, unlock, biometric
    case devicePin = "device_pin"
    case appPassword = "app_password"
    case totp, delegated, unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum ReplyStatus: String, Codable, Sendable {
    case answered, timeout, rejected, unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// The signed reply (`reply.schema.json`).
public struct Reply: Codable, Equatable, Sendable {
    public var questionSetId: String
    public var version: Int
    public var status: ReplyStatus
    public var answers: [ReplyAnswer]
    /// Natural-language summary.
    public var asText: String?
    public var answeredBy: AnsweredBy?
    public var answeredAt: String?
    public var contentHash: String?
    /// The electronic signature applied, when the question set had
    /// [QuestionSet.requireSignature]; kept as received (`ESignature` in the
    /// Kotlin client).
    public var eSignature: JSONValue?
    /// How the person's face was checked, when the question set had
    /// [QuestionSet.requireFace]; kept as received (`FaceVerification` in the
    /// Kotlin client).
    public var faceVerification: JSONValue?
    /// The server's signature of the whole reply (it covers [eSignature] too).
    public var signature: ReplySignature?
    /// How the decision rule closed it (questions with a rule). [status] is
    /// [ReplyStatus.rejected] when approval became impossible.
    public var decision: ReplyDecision?
    /// Every vote, in order (questions with a rule).
    public var votes: [ReplyVote]

    enum CodingKeys: String, CodingKey {
        case version, status, answers, signature, decision, votes
        case questionSetId = "question_set_id"
        case asText = "as_text"
        case answeredBy = "answered_by"
        case answeredAt = "answered_at"
        case contentHash = "content_hash"
        case eSignature = "e_signature"
        case faceVerification = "face_verification"
    }

    public init(
        questionSetId: String, version: Int = 1, status: ReplyStatus = .unknown, answers: [ReplyAnswer] = [],
        asText: String? = nil, answeredBy: AnsweredBy? = nil, answeredAt: String? = nil, contentHash: String? = nil,
        eSignature: JSONValue? = nil, faceVerification: JSONValue? = nil, signature: ReplySignature? = nil,
        decision: ReplyDecision? = nil, votes: [ReplyVote] = []
    ) {
        self.questionSetId = questionSetId
        self.version = version
        self.status = status
        self.answers = answers
        self.asText = asText
        self.answeredBy = answeredBy
        self.answeredAt = answeredAt
        self.contentHash = contentHash
        self.eSignature = eSignature
        self.faceVerification = faceVerification
        self.signature = signature
        self.decision = decision
        self.votes = votes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questionSetId = try c.decode(String.self, forKey: .questionSetId)
        version = c.wholeNumber(.version, or: 1)
        status = c.coerced(.status, or: .unknown)
        answers = try c.value(.answers, or: [])
        asText = try c.decodeIfPresent(String.self, forKey: .asText)
        answeredBy = try c.decodeIfPresent(AnsweredBy.self, forKey: .answeredBy)
        answeredAt = try c.decodeIfPresent(String.self, forKey: .answeredAt)
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash)
        let e = try c.decodeIfPresent(JSONValue.self, forKey: .eSignature)
        eSignature = e == .null ? nil : e
        let f = try c.decodeIfPresent(JSONValue.self, forKey: .faceVerification)
        faceVerification = f == .null ? nil : f
        signature = try c.decodeIfPresent(ReplySignature.self, forKey: .signature)
        decision = try c.decodeIfPresent(ReplyDecision.self, forKey: .decision)
        votes = try c.value(.votes, or: [])
    }
}

public struct ReplyAnswer: Codable, Equatable, Sendable {
    public var questionId: String
    public var questionText: String
    /// Boolean, string, list of strings, number or ISO date.
    public var value: JSONValue?
    /// Free text from a person. Untrusted input: validate it before acting on it.
    public var freeText: String?
    public var audioRef: String?

    enum CodingKeys: String, CodingKey {
        case value
        case questionId = "question_id"
        case questionText = "question_text"
        case freeText = "free_text"
        case audioRef = "audio_ref"
    }

    public init(questionId: String, questionText: String = "", value: JSONValue? = nil, freeText: String? = nil, audioRef: String? = nil) {
        self.questionId = questionId
        self.questionText = questionText
        self.value = value
        self.freeText = freeText
        self.audioRef = audioRef
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questionId = try c.decode(String.self, forKey: .questionId)
        questionText = try c.value(.questionText, or: "")
        let v = try c.decodeIfPresent(JSONValue.self, forKey: .value)
        value = v == .null ? nil : v
        freeText = try c.decodeIfPresent(String.self, forKey: .freeText)
        audioRef = try c.decodeIfPresent(String.self, forKey: .audioRef)
    }
}

public struct AnsweredBy: Codable, Equatable, Sendable {
    public var identity: String
    public var deviceId: String?
    public var levelUsed: Int
    public var authMethod: AuthMethod?
    /// The group the person decided through (`#finance`), with a decision rule.
    public var group: String?
    /// Their authority level in that group (`manager`).
    public var authorityLevel: String?

    enum CodingKeys: String, CodingKey {
        case identity, group
        case deviceId = "device_id"
        case levelUsed = "level_used"
        case authMethod = "auth_method"
        case authorityLevel = "authority_level"
    }

    public init(
        identity: String, deviceId: String? = nil, levelUsed: Int = 0, authMethod: AuthMethod? = nil,
        group: String? = nil, authorityLevel: String? = nil
    ) {
        self.identity = identity
        self.deviceId = deviceId
        self.levelUsed = levelUsed
        self.authMethod = authMethod
        self.group = group
        self.authorityLevel = authorityLevel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identity = try c.decode(String.self, forKey: .identity)
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
        levelUsed = c.wholeNumber(.levelUsed, or: 0)
        authMethod = c.coerced(.authMethod)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        authorityLevel = try c.decodeIfPresent(String.self, forKey: .authorityLevel)
    }
}

public struct ReplySignature: Codable, Equatable, Sendable {
    /// `Ed25519` or `ES256`.
    public var alg: String
    public var keyId: String?
    /// base64url.
    public var value: String

    enum CodingKeys: String, CodingKey {
        case alg, value
        case keyId = "key_id"
    }

    public init(alg: String, keyId: String? = nil, value: String) {
        self.alg = alg
        self.keyId = keyId
        self.value = value
    }
}

/// `POST /v0/replies` answer. A question with a decision rule records a vote:
/// [closed] says whether it closed the question, and [decision] is the state
/// of the rule after it.
public struct ReplyAccepted: Codable, Equatable, Sendable {
    public var questionSetId: String
    public var answerSetId: String
    /// The signed reply; only when this answer closed the question.
    public var reply: Reply?
    /// Questions with a decision rule: false = vote recorded, the rule waits for others.
    public var closed: Bool?
    /// Questions with a decision rule: the shared state after this vote.
    public var decision: DecisionView?
    public var status: String

    enum CodingKeys: String, CodingKey {
        case reply, closed, decision, status
        case questionSetId = "question_set_id"
        case answerSetId = "answer_set_id"
    }

    public init(
        questionSetId: String, answerSetId: String, reply: Reply? = nil, closed: Bool? = nil,
        decision: DecisionView? = nil, status: String = "accepted"
    ) {
        self.questionSetId = questionSetId
        self.answerSetId = answerSetId
        self.reply = reply
        self.closed = closed
        self.decision = decision
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questionSetId = try c.decode(String.self, forKey: .questionSetId)
        answerSetId = try c.decode(String.self, forKey: .answerSetId)
        reply = try c.decodeIfPresent(Reply.self, forKey: .reply)
        closed = try c.decodeIfPresent(Bool.self, forKey: .closed)
        decision = try c.decodeIfPresent(DecisionView.self, forKey: .decision)
        status = try c.value(.status, or: "accepted")
    }

    /// The question is over (always, without a decision rule).
    public var isClosed: Bool { closed != false }
}
