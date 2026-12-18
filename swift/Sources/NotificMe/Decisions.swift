import Foundation

/// Which rule closes a question that several people may decide. Rules added
/// by newer servers arrive as [unknown].
public enum DecisionRule: String, Codable, Sendable {
    /// The first answer closes it.
    case any
    /// [DecisionView.required] approvals.
    case quorum
    /// More than half of the eligible people.
    case majority
    /// Every eligible person.
    case unanimous
    /// One approval from each group in [DecisionView.by] ("four eyes").
    case eachGroup = "each_group"
    case unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum DecisionOutcome: String, Codable, Sendable {
    case approved
    /// Approval could no longer be reached, or someone vetoed.
    case rejected
}

/// One person's vote on a question with a decision rule.
public struct Vote: Codable, Equatable, Sendable {
    public var userId: String
    public var handle: String?
    public var displayName: String
    /// Path on the API; full URL with [NotificClient.urlOf].
    public var avatarUrl: String?
    public var approve: Bool
    /// ISO timestamp.
    public var at: String
    /// The group the person decided through (`#finance`).
    public var group: String?
    /// Key of their authority level in that group (`manager`).
    public var authorityLevel: String?
    /// Name of that authority level (`Manager`).
    public var authorityLevelName: String?
    /// The voter's account was deleted: [displayName] comes as "Deleted
    /// account", always in English, with no [handle] and no photo. Show the
    /// label in the app's language. The vote and the signed reply do not change.
    public var accountDeleted: Bool

    enum CodingKeys: String, CodingKey {
        case handle, approve, at, group
        case userId = "user_id"
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case authorityLevel = "authority_level"
        case authorityLevelName = "authority_level_name"
        case accountDeleted = "account_deleted"
    }

    public init(
        userId: String = "", handle: String? = nil, displayName: String = "", avatarUrl: String? = nil,
        approve: Bool = false, at: String = "", group: String? = nil, authorityLevel: String? = nil,
        authorityLevelName: String? = nil, accountDeleted: Bool = false
    ) {
        self.userId = userId
        self.handle = handle
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.approve = approve
        self.at = at
        self.group = group
        self.authorityLevel = authorityLevel
        self.authorityLevelName = authorityLevelName
        self.accountDeleted = accountDeleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try c.value(.userId, or: "")
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        displayName = try c.value(.displayName, or: "")
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        approve = try c.value(.approve, or: false)
        at = try c.value(.at, or: "")
        group = try c.decodeIfPresent(String.self, forKey: .group)
        authorityLevel = try c.decodeIfPresent(String.self, forKey: .authorityLevel)
        authorityLevelName = try c.decodeIfPresent(String.self, forKey: .authorityLevelName)
        accountDeleted = try c.value(.accountDeleted, or: false)
    }

    /// Name to show: the display name, else the @handle.
    public var name: String {
        if !displayName.allSatisfy(\.isWhitespace) { return displayName }
        return handle.map { "@\($0)" } ?? ""
    }

    /// `@ana` when there is a handle, else the name.
    public var mention: String {
        if let h = handle, !h.allSatisfy(\.isWhitespace) { return "@\(h)" }
        return displayName
    }
}

/// State of the decision rule of a question set, partial or final, the same
/// for every recipient ("1 of 2 approvals, approved by @ana at 14:32"). The
/// fields from [canDecide] on only come in the signed-in person's own view
/// (`GET /v0/question-sets`); the sync feed and [ReplyAccepted] carry the
/// shared summary.
public struct DecisionView: Codable, Equatable, Sendable {
    public var rule: DecisionRule
    /// Approvals the rule needs.
    public var required: Int
    /// People who may decide.
    public var eligible: Int
    public var approvals: Int
    public var rejections: Int
    /// Eligible people who have not voted yet (0 once closed).
    public var pending: Int
    /// A single rejection closes it as rejected.
    public var veto: Bool
    /// Set once the rule closed the question.
    public var outcome: DecisionOutcome?
    /// Who may decide, as asked (`#board`, `#finance>=manager`, `@ana`).
    public var by: [String]
    /// Every vote, in order.
    public var votes: [Vote]
    /// The vote that closed the question ("decided by").
    public var decidedBy: Vote?
    /// How many escalation steps went out.
    public var escalationStep: Int
    /// Steps in the escalation chain.
    public var escalationSteps: Int
    /// When the next step goes out, while open.
    public var nextEscalationAt: String?
    /// The signed-in person may vote now.
    public var canDecide: Bool?
    /// The signed-in person's vote.
    public var myVote: Vote?
    /// Why the person may not vote: one of the `reason…` constants.
    public var reason: String?
    /// The group the person decides through (`#board`).
    public var myGroup: String?
    /// Name of the person's authority level in that group (`Director`).
    public var myAuthorityLevel: String?

    enum CodingKeys: String, CodingKey {
        case rule, required, eligible, approvals, rejections, pending, veto, outcome, by, votes, reason
        case decidedBy = "decided_by"
        case escalationStep = "escalation_step"
        case escalationSteps = "escalation_steps"
        case nextEscalationAt = "next_escalation_at"
        case canDecide = "can_decide"
        case myVote = "my_vote"
        case myGroup = "my_group"
        case myAuthorityLevel = "my_authority_level"
    }

    /// The person is not among who may decide (they only see it).
    public static let reasonNotEligible = "not_eligible"
    public static let reasonAlreadyVoted = "already_voted"
    /// The person made the request: they never approve it themselves.
    public static let reasonRequester = "requester_cannot_approve"
    public static let reasonClosed = "closed"

    public init(
        rule: DecisionRule = .unknown, required: Int = 1, eligible: Int = 0, approvals: Int = 0, rejections: Int = 0,
        pending: Int = 0, veto: Bool = false, outcome: DecisionOutcome? = nil, by: [String] = [], votes: [Vote] = [],
        decidedBy: Vote? = nil, escalationStep: Int = 0, escalationSteps: Int = 0, nextEscalationAt: String? = nil,
        canDecide: Bool? = nil, myVote: Vote? = nil, reason: String? = nil, myGroup: String? = nil,
        myAuthorityLevel: String? = nil
    ) {
        self.rule = rule
        self.required = required
        self.eligible = eligible
        self.approvals = approvals
        self.rejections = rejections
        self.pending = pending
        self.veto = veto
        self.outcome = outcome
        self.by = by
        self.votes = votes
        self.decidedBy = decidedBy
        self.escalationStep = escalationStep
        self.escalationSteps = escalationSteps
        self.nextEscalationAt = nextEscalationAt
        self.canDecide = canDecide
        self.myVote = myVote
        self.reason = reason
        self.myGroup = myGroup
        self.myAuthorityLevel = myAuthorityLevel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rule = c.coerced(.rule, or: .unknown)
        required = c.wholeNumber(.required, or: 1)
        eligible = c.wholeNumber(.eligible, or: 0)
        approvals = c.wholeNumber(.approvals, or: 0)
        rejections = c.wholeNumber(.rejections, or: 0)
        pending = c.wholeNumber(.pending, or: 0)
        veto = try c.value(.veto, or: false)
        outcome = c.coerced(.outcome)
        by = try c.oneOrMany(.by)
        votes = try c.value(.votes, or: [])
        decidedBy = try c.decodeIfPresent(Vote.self, forKey: .decidedBy)
        escalationStep = c.wholeNumber(.escalationStep, or: 0)
        escalationSteps = c.wholeNumber(.escalationSteps, or: 0)
        nextEscalationAt = try c.decodeIfPresent(String.self, forKey: .nextEscalationAt)
        canDecide = try c.decodeIfPresent(Bool.self, forKey: .canDecide)
        myVote = try c.decodeIfPresent(Vote.self, forKey: .myVote)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        myGroup = try c.decodeIfPresent(String.self, forKey: .myGroup)
        myAuthorityLevel = try c.decodeIfPresent(String.self, forKey: .myAuthorityLevel)
    }

    /// A vote closed the question: there is an outcome or the vote that
    /// closed it (a question that ran out says so in [QuestionSet.status]).
    public var closed: Bool { outcome != nil || decidedBy != nil }

    /// Approvals still needed (0 once enough).
    public var missing: Int { max(required - approvals, 0) }

    /// The most recent approval, if any.
    public var lastApproval: Vote? { votes.last { $0.approve } }

    /// This shared summary (from the feed or a reply) with the signed-in
    /// person's own fields kept from [previous], their last full view.
    public func withViewerOf(_ previous: DecisionView?) -> DecisionView {
        guard let previous, canDecide == nil else { return self }
        let mine = previous.myVote.map { v in votes.first { $0.userId == v.userId } ?? v }
        var out = self
        out.canDecide = closed ? false : previous.canDecide
        out.myVote = mine
        out.reason = closed ? Self.reasonClosed : previous.reason
        out.myGroup = previous.myGroup
        out.myAuthorityLevel = previous.myAuthorityLevel
        return out
    }

    /// This summary, returned by [NotificClient.reply] after the person voted,
    /// as their own view: the vote that is new since [previous] is theirs, and
    /// they may not vote again.
    public func afterMyVote(_ previous: DecisionView?) -> DecisionView {
        let before = Set((previous?.votes ?? []).map(\.userId))
        let mine = votes.last { !before.contains($0.userId) } ?? previous?.myVote ?? votes.max { $0.at < $1.at }
        var out = self
        out.canDecide = false
        out.myVote = mine
        out.reason = closed ? Self.reasonClosed : Self.reasonAlreadyVoted
        out.myGroup = previous?.myGroup
        out.myAuthorityLevel = previous?.myAuthorityLevel
        return out
    }
}

/// How the decision rule closed a question, inside the signed [Reply].
public struct ReplyDecision: Codable, Equatable, Sendable {
    public var rule: DecisionRule
    public var required: Int
    public var eligible: Int
    public var approvals: Int
    public var rejections: Int
    public var outcome: DecisionOutcome?
    public var by: [String]
    public var escalationStep: Int

    enum CodingKeys: String, CodingKey {
        case rule, required, eligible, approvals, rejections, outcome, by
        case escalationStep = "escalation_step"
    }

    public init(
        rule: DecisionRule = .unknown, required: Int = 1, eligible: Int = 0, approvals: Int = 0, rejections: Int = 0,
        outcome: DecisionOutcome? = nil, by: [String] = [], escalationStep: Int = 0
    ) {
        self.rule = rule
        self.required = required
        self.eligible = eligible
        self.approvals = approvals
        self.rejections = rejections
        self.outcome = outcome
        self.by = by
        self.escalationStep = escalationStep
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rule = c.coerced(.rule, or: .unknown)
        required = c.wholeNumber(.required, or: 1)
        eligible = c.wholeNumber(.eligible, or: 0)
        approvals = c.wholeNumber(.approvals, or: 0)
        rejections = c.wholeNumber(.rejections, or: 0)
        outcome = c.coerced(.outcome)
        by = try c.oneOrMany(.by)
        escalationStep = c.wholeNumber(.escalationStep, or: 0)
    }
}

/// A vote inside the signed [Reply].
public struct ReplyVote: Codable, Equatable, Sendable {
    public var identity: String
    public var handle: String?
    public var approve: Bool
    public var answeredAt: String
    public var levelUsed: Int?
    public var authMethod: AuthMethod?
    public var group: String?
    public var authorityLevel: String?

    enum CodingKeys: String, CodingKey {
        case identity, handle, approve, group
        case answeredAt = "answered_at"
        case levelUsed = "level_used"
        case authMethod = "auth_method"
        case authorityLevel = "authority_level"
    }

    public init(
        identity: String = "", handle: String? = nil, approve: Bool = false, answeredAt: String = "",
        levelUsed: Int? = nil, authMethod: AuthMethod? = nil, group: String? = nil, authorityLevel: String? = nil
    ) {
        self.identity = identity
        self.handle = handle
        self.approve = approve
        self.answeredAt = answeredAt
        self.levelUsed = levelUsed
        self.authMethod = authMethod
        self.group = group
        self.authorityLevel = authorityLevel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identity = try c.value(.identity, or: "")
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        approve = try c.value(.approve, or: false)
        answeredAt = try c.value(.answeredAt, or: "")
        levelUsed = c.wholeNumber(.levelUsed)
        authMethod = c.coerced(.authMethod)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        authorityLevel = try c.decodeIfPresent(String.self, forKey: .authorityLevel)
    }
}

extension KeyedDecodingContainer {
    /// `"#board"` or `["#board", "#legal"]`: the protocol accepts one entry or a list.
    fileprivate func oneOrMany(_ key: Key) throws -> [String] {
        if let one = try? decodeIfPresent(String.self, forKey: key) { return [one] }
        return try value(key, or: [])
    }
}

extension ErrorCodes {
    // Answers and decision rules.
    public static let alreadyAnswered = "already_answered"
    /// The person only sees the question: someone else decides it (403).
    public static let notEligible = "not_eligible"
    /// The person already voted on this question (409).
    public static let alreadyVoted = "already_voted"
    /// Whoever made the request never approves it (403).
    public static let requesterCannotApprove = "requester_cannot_approve"
}
