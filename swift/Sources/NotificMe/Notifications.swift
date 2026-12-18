import Foundation

public enum Severity: String, Codable, Sendable, CaseIterable {
    case info, low, medium, high, critical
}

/// A notification delivered to the person, as it comes from `GET /v0/sync`.
///
/// The Kotlin client calls it `Notification`; in Swift that name belongs to
/// Foundation, so here it is `InboxNotification`.
public struct InboxNotification: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var workspaceId: String
    public var createdAt: String
    public var source: String
    public var type: String
    public var severity: Severity
    public var title: String?
    public var summary: String?
    public var status: String
    /// Set when the notification carries a question set.
    public var questionSetId: String?
    public var deliveries: [DeliveryState]
    public var content: NotificationContent?
    /// Live card: the same id is updated in place and [version] goes up.
    public var cardId: String?
    public var version: Int
    /// `high` wakes the phone; `normal` does not; `low` arrives without sound,
    /// vibration or a banner (the workspace's "do not disturb"). See [silent].
    public var priority: String?
    /// Verification level of the decision it carries (0 when none).
    public var level: Int
    public var expiresAt: String?
    public var updatedAt: String?
    public var closedAt: String?
    /// When the person gave "got it" on this (critical) alert, on any of their devices.
    public var acknowledgedAt: String?
    /// Display name of who sent it (the service whose slug is [source], or a
    /// person's name); nil when there is none. Show this, not the slug.
    public var sourceName: String?
    /// Image of who sent it, a path on the API (resolve it with
    /// [NotificClient.urlOf]); nil = show the initials.
    public var sourceIconUrl: String?
    /// `person` when notific.me sent it on a person's behalf; `service`
    /// otherwise. Nil from an older server: use [fromPerson].
    public var sourceKind: String?
    /// Why it waits for this person, as the server saw it when it sent the
    /// notification; nil = not waiting. Use [InboxState.isWaiting], which also
    /// knows when the question closed.
    public var waiting: InboxWaiting?

    enum CodingKeys: String, CodingKey {
        case id, source, type, severity, title, summary, status, deliveries, content, version, priority, level, waiting
        case workspaceId = "workspace_id"
        case createdAt = "created_at"
        case questionSetId = "question_set_id"
        case cardId = "card_id"
        case expiresAt = "expires_at"
        case updatedAt = "updated_at"
        case closedAt = "closed_at"
        case acknowledgedAt = "acknowledged_at"
        case sourceName = "source_name"
        case sourceIconUrl = "source_icon_url"
        case sourceKind = "source_kind"
    }

    public init(
        id: String, workspaceId: String = "", createdAt: String = "", source: String = "", type: String = "",
        severity: Severity = .info, title: String? = nil, summary: String? = nil, status: String = "",
        questionSetId: String? = nil, deliveries: [DeliveryState] = [], content: NotificationContent? = nil,
        cardId: String? = nil, version: Int = 1, priority: String? = nil, level: Int = 0, expiresAt: String? = nil,
        updatedAt: String? = nil, closedAt: String? = nil, acknowledgedAt: String? = nil, sourceName: String? = nil,
        sourceIconUrl: String? = nil, sourceKind: String? = nil, waiting: InboxWaiting? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.createdAt = createdAt
        self.source = source
        self.type = type
        self.severity = severity
        self.title = title
        self.summary = summary
        self.status = status
        self.questionSetId = questionSetId
        self.deliveries = deliveries
        self.content = content
        self.cardId = cardId
        self.version = version
        self.priority = priority
        self.level = level
        self.expiresAt = expiresAt
        self.updatedAt = updatedAt
        self.closedAt = closedAt
        self.acknowledgedAt = acknowledgedAt
        self.sourceName = sourceName
        self.sourceIconUrl = sourceIconUrl
        self.sourceKind = sourceKind
        self.waiting = waiting
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        workspaceId = try c.value(.workspaceId, or: "")
        createdAt = try c.value(.createdAt, or: "")
        source = try c.value(.source, or: "")
        type = try c.value(.type, or: "")
        severity = c.coerced(.severity, or: .info)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        status = try c.value(.status, or: "")
        questionSetId = try c.decodeIfPresent(String.self, forKey: .questionSetId)
        deliveries = try c.value(.deliveries, or: [])
        content = try c.decodeIfPresent(NotificationContent.self, forKey: .content)
        cardId = try c.decodeIfPresent(String.self, forKey: .cardId)
        version = c.wholeNumber(.version, or: 1)
        priority = try c.decodeIfPresent(String.self, forKey: .priority)
        level = c.wholeNumber(.level, or: 0)
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
        closedAt = try c.decodeIfPresent(String.self, forKey: .closedAt)
        acknowledgedAt = try c.decodeIfPresent(String.self, forKey: .acknowledgedAt)
        sourceName = try c.decodeIfPresent(String.self, forKey: .sourceName)
        sourceIconUrl = try c.decodeIfPresent(String.self, forKey: .sourceIconUrl)
        sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind)
        waiting = c.coerced(.waiting)
    }

    /// [type] of a message one person sent to another.
    public static let typeMessage = "message"

    /// Sent by a person: show their name and photo. Trusts [sourceKind]; only
    /// an older server falls back to an `@` source.
    public var fromPerson: Bool { sourceKind.map { $0 == "person" } ?? source.hasPrefix("@") }

    /// Sent during the workspace's "do not disturb" (or by a rule asking for
    /// no sound): show it like any other, only without sound or a banner.
    public var silent: Bool { priority == "low" }

    /// No delivery of it was read yet.
    public var unread: Bool { !deliveries.isEmpty && deliveries.allSatisfy { $0.readAt == nil } }

    public var card: Card? { content?.card }

    /// Title to show. Without its own title the server uses the source
    /// (`dokploy`), so the summary says more.
    public var headline: String {
        if weakTitle {
            if let s = summary, !s.allSatisfy(\.isWhitespace) { return s }
            return title ?? type
        }
        return title ?? ""
    }

    /// Second line to show under [headline] (empty when the headline already is the summary).
    public var subtitle: String {
        if weakTitle { return "" }
        guard let s = summary, s != title else { return "" }
        return s
    }

    private var weakTitle: Bool {
        guard let t = title, !t.allSatisfy(\.isWhitespace) else { return true }
        return t == source || t == type
    }

    /// Waiting for the person's "got it" ([NotificClient.acknowledge]): an open
    /// critical alert that is not a decision, or a message from a person, not
    /// acknowledged on any of their devices yet.
    public var asksForAck: Bool {
        acknowledgedAt == nil && questionSetId == nil &&
            ((severity == .critical && closedAt == nil) || type == Self.typeMessage)
    }
}

public struct DeliveryState: Codable, Equatable, Sendable {
    public var id: String?
    public var channel: String?
    public var readAt: String?
    /// `pending`, `sent`, `delivered`, `read`, `failed`, `expired`…
    public var status: String?
    public var seq: Int64
    public var sentAt: String?
    public var deliveredAt: String?

    enum CodingKeys: String, CodingKey {
        case id, channel, status, seq
        case readAt = "read_at"
        case sentAt = "sent_at"
        case deliveredAt = "delivered_at"
    }

    public init(
        id: String? = nil, channel: String? = nil, readAt: String? = nil, status: String? = nil, seq: Int64 = 0,
        sentAt: String? = nil, deliveredAt: String? = nil
    ) {
        self.id = id
        self.channel = channel
        self.readAt = readAt
        self.status = status
        self.seq = seq
        self.sentAt = sentAt
        self.deliveredAt = deliveredAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        channel = try c.decodeIfPresent(String.self, forKey: .channel)
        readAt = try c.decodeIfPresent(String.self, forKey: .readAt)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        seq = c.wholeNumber(.seq, or: 0)
        sentAt = try c.decodeIfPresent(String.self, forKey: .sentAt)
        deliveredAt = try c.decodeIfPresent(String.self, forKey: .deliveredAt)
    }
}

public struct NotificationContent: Codable, Equatable, Sendable {
    /// Short text for push and simple channels.
    public var summary: String?
    public var card: Card?
    /// Rich HTML stored by the sender; fetch it with [NotificClient.contentText].
    public var rich: RichContent?
    /// Where a mirrored notification came from (`content.mirror`), kept as
    /// received: this client does not model mirroring (Android only).
    public var mirror: JSONValue?

    enum CodingKeys: String, CodingKey { case summary, card, rich, mirror }

    public init(summary: String? = nil, card: Card? = nil, rich: RichContent? = nil, mirror: JSONValue? = nil) {
        self.summary = summary
        self.card = card
        self.rich = rich
        self.mirror = mirror
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        card = try c.decodeIfPresent(Card.self, forKey: .card)
        rich = try c.decodeIfPresent(RichContent.self, forKey: .rich)
        let m = try c.decodeIfPresent(JSONValue.self, forKey: .mirror)
        mirror = m == .null ? nil : m
    }
}

/// HTML attached to a notification (`content.rich`).
public struct RichContent: Codable, Equatable, Sendable {
    /// `content:<id>`.
    public var htmlRef: String
    /// Height the sender suggests, in CSS pixels.
    public var height: Int?

    enum CodingKeys: String, CodingKey {
        case height
        case htmlRef = "html_ref"
    }

    public init(htmlRef: String, height: Int? = nil) {
        self.htmlRef = htmlRef
        self.height = height
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        htmlRef = try c.decode(String.self, forKey: .htmlRef)
        height = c.wholeNumber(.height)
    }

    /// The id for [NotificClient.content].
    public var contentId: String { htmlRef.hasPrefix("content:") ? String(htmlRef.dropFirst("content:".count)) : htmlRef }
}

public enum SyncEntity: String, Codable, Sendable {
    case notification
    case delivery
    case questionSet = "question_set"
    case answerSet = "answer_set"
    /// The person's marks on a notification ([InboxMark]); id = notification id.
    case inboxMark = "inbox_mark"
    /// A personal inbox rule ([InboxRule]).
    case inboxRule = "inbox_rule"
    case unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum SyncOp: String, Codable, Sendable {
    case upsert, delete
}

/// One change of the person's feed.
public struct SyncChange: Codable, Equatable, Sendable {
    public var seq: Int64
    public var entity: SyncEntity
    public var id: String
    public var op: SyncOp
    public var workspaceId: String
    public var changedAt: String
    public var data: JSONValue?

    enum CodingKeys: String, CodingKey {
        case seq, entity, id, op, data
        case workspaceId = "workspace_id"
        case changedAt = "changed_at"
    }

    public init(
        seq: Int64, entity: SyncEntity = .unknown, id: String, op: SyncOp = .upsert, workspaceId: String = "",
        changedAt: String = "", data: JSONValue? = nil
    ) {
        self.seq = seq
        self.entity = entity
        self.id = id
        self.op = op
        self.workspaceId = workspaceId
        self.changedAt = changedAt
        self.data = data
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let seq: Int64 = c.wholeNumber(.seq) else {
            throw DecodingError.keyNotFound(CodingKeys.seq, .init(codingPath: c.codingPath, debugDescription: "seq is required"))
        }
        self.seq = seq
        entity = c.coerced(.entity, or: .unknown)
        id = try c.decode(String.self, forKey: .id)
        op = c.coerced(.op, or: .upsert)
        workspaceId = try c.value(.workspaceId, or: "")
        changedAt = try c.value(.changedAt, or: "")
        let d = try c.decodeIfPresent(JSONValue.self, forKey: .data)
        data = d == .null ? nil : d
    }
}

/// `GET /v0/sync?cursor=&limit=`.
public struct SyncPage: Codable, Equatable, Sendable {
    public var changes: [SyncChange]
    public var nextCursor: Int64
    public var hasMore: Bool
    /// The cursor is too old: drop local state and apply this page from scratch.
    public var reset: Bool

    enum CodingKeys: String, CodingKey {
        case changes, reset
        case nextCursor = "next_cursor"
        case hasMore = "has_more"
    }

    public init(changes: [SyncChange] = [], nextCursor: Int64 = 0, hasMore: Bool = false, reset: Bool = false) {
        self.changes = changes
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.reset = reset
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        changes = try c.value(.changes, or: [])
        nextCursor = c.wholeNumber(.nextCursor, or: 0)
        hasMore = try c.value(.hasMore, or: false)
        reset = try c.value(.reset, or: false)
    }
}

/// A delivery pushed by the realtime gateway.
public struct Delivery: Codable, Equatable, Sendable {
    public var id: String
    public var createdAt: String
    public var workspaceId: String
    public var notificationId: String
    public var questionSetId: String?
    public var seq: Int64
    public var kind: String
    public var severity: Severity
    public var level: Int
    public var title: String?
    public var summary: String
    /// Update of a live card (same notification).
    public var update: Bool

    enum CodingKeys: String, CodingKey {
        case id, seq, kind, severity, level, title, summary, update
        case createdAt = "created_at"
        case workspaceId = "workspace_id"
        case notificationId = "notification_id"
        case questionSetId = "question_set_id"
    }

    public init(
        id: String, createdAt: String = "", workspaceId: String = "", notificationId: String = "",
        questionSetId: String? = nil, seq: Int64 = 0, kind: String = "", severity: Severity = .info, level: Int = 0,
        title: String? = nil, summary: String = "", update: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.workspaceId = workspaceId
        self.notificationId = notificationId
        self.questionSetId = questionSetId
        self.seq = seq
        self.kind = kind
        self.severity = severity
        self.level = level
        self.title = title
        self.summary = summary
        self.update = update
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        createdAt = try c.value(.createdAt, or: "")
        workspaceId = try c.value(.workspaceId, or: "")
        notificationId = try c.value(.notificationId, or: "")
        questionSetId = try c.decodeIfPresent(String.self, forKey: .questionSetId)
        seq = c.wholeNumber(.seq, or: 0)
        kind = try c.value(.kind, or: "")
        severity = c.coerced(.severity, or: .info)
        level = c.wholeNumber(.level, or: 0)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        summary = try c.value(.summary, or: "")
        update = try c.value(.update, or: false)
    }
}

/// How the person reacted to a notification (`POST /v0/reactions`).
public enum ReactionKind: String, Codable, Sendable {
    case delivered, opened, ignored, action, muted, dismissed, answered
}

public struct Reaction: Codable, Equatable, Sendable {
    public var kind: ReactionKind
    public var notificationId: String?
    public var deliveryId: String?
    /// Button action id, for [ReactionKind.action].
    public var action: String?
    /// ISO timestamp.
    public var at: String?
    /// IANA time zone of the device.
    public var tz: String?
    public var platform: String?

    enum CodingKeys: String, CodingKey {
        case kind, action, at, tz, platform
        case notificationId = "notification_id"
        case deliveryId = "delivery_id"
    }

    public init(
        kind: ReactionKind, notificationId: String? = nil, deliveryId: String? = nil, action: String? = nil,
        at: String? = nil, tz: String? = nil, platform: String? = nil
    ) {
        self.kind = kind
        self.notificationId = notificationId
        self.deliveryId = deliveryId
        self.action = action
        self.at = at
        self.tz = tz
        self.platform = platform
    }
}
