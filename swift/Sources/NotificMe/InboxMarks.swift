import Foundation

// The organized inbox (docs/27): the person's own state of each notification
// (seen, archived, pinned) and personal rules per service, kept on the server
// and the same on every device. None of it is evidence: "seen" is not "read",
// and whoever sent the notification never sees it. Reading is only opening the
// card ([NotificClient.markOpened]).

/// Why a notification waits for the person ([InboxNotification.waiting]).
/// Waiting items never leave the inbox by a batch action or a rule: they stay
/// in "Waiting for you" until answered or expired.
public enum InboxWaiting: String, Codable, Sendable {
    /// An open decision this person can still answer.
    case decision
    /// A questionnaire from a person, not answered yet.
    case questionnaire
    /// A message from a person without "got it" ([NotificClient.acknowledge]).
    case ack
    /// A critical alert without "got it".
    case alert

    /// The name on the wire (`decision`, `questionnaire`, `ack`, `alert`).
    public var wire: String { rawValue }
}

/// The person's marks on a notification (`inbox_mark` of the sync feed).
public struct InboxMark: Codable, Equatable, Sendable {
    public var notificationId: String
    public var workspaceId: String
    /// Seen in the inbox (not read: reading is opening the card).
    public var seenAt: String?
    public var archivedAt: String?
    public var pinnedAt: String?
    /// Archived by a rule ([InboxRule.autoArchiveAfter]), not by the person.
    public var autoArchived: Bool
    public var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case notificationId = "notification_id"
        case workspaceId = "workspace_id"
        case seenAt = "seen_at"
        case archivedAt = "archived_at"
        case pinnedAt = "pinned_at"
        case autoArchived = "auto_archived"
        case updatedAt = "updated_at"
    }

    public init(
        notificationId: String, workspaceId: String = "", seenAt: String? = nil, archivedAt: String? = nil,
        pinnedAt: String? = nil, autoArchived: Bool = false, updatedAt: String? = nil
    ) {
        self.notificationId = notificationId
        self.workspaceId = workspaceId
        self.seenAt = seenAt
        self.archivedAt = archivedAt
        self.pinnedAt = pinnedAt
        self.autoArchived = autoArchived
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notificationId = try c.value(.notificationId, or: "")
        workspaceId = try c.value(.workspaceId, or: "")
        seenAt = try c.decodeIfPresent(String.self, forKey: .seenAt)
        archivedAt = try c.decodeIfPresent(String.self, forKey: .archivedAt)
        pinnedAt = try c.decodeIfPresent(String.self, forKey: .pinnedAt)
        autoArchived = try c.value(.autoArchived, or: false)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    public var seen: Bool { seenAt != nil }
    public var archived: Bool { archivedAt != nil }
    public var pinned: Bool { pinnedAt != nil }
}

/// `POST /v0/me/inbox/marks`: what changed and what stayed.
public struct InboxMarksResult: Codable, Equatable, Sendable {
    /// Notifications whose state changed.
    public var applied: Int
    /// Already like that.
    public var unchanged: Int
    /// Waiting items the request did not archive nor mark seen ("3 decisions waiting for you").
    public var waiting: Int
    /// [waiting] by reason (`decision`, `questionnaire`, `ack`, `alert`).
    public var waitingByReason: [String: Int]
    /// Pinned items "archive all" kept in the inbox.
    public var keptPinned: Int
    /// Only with ids: not this person's notification (or no longer in the hot store).
    public var notFound: [String]
    /// false: "all" stopped at the server's batch limit; send it again with `after` = [nextAfter].
    public var complete: Bool
    /// Only with [complete] false: the sync position "all" read up to.
    public var nextAfter: String?
    /// Offline: not sent yet, already shown ([Inbox.mark]); the numbers are
    /// this device's estimate and the server's own count comes with the sync.
    public var queued: Bool

    enum CodingKeys: String, CodingKey {
        case applied, unchanged, waiting, complete
        case waitingByReason = "waiting_by_reason"
        case keptPinned = "kept_pinned"
        case notFound = "not_found"
        case nextAfter = "next_after"
    }

    public init(
        applied: Int = 0, unchanged: Int = 0, waiting: Int = 0, waitingByReason: [String: Int] = [:],
        keptPinned: Int = 0, notFound: [String] = [], complete: Bool = true, nextAfter: String? = nil,
        queued: Bool = false
    ) {
        self.applied = applied
        self.unchanged = unchanged
        self.waiting = waiting
        self.waitingByReason = waitingByReason
        self.keptPinned = keptPinned
        self.notFound = notFound
        self.complete = complete
        self.nextAfter = nextAfter
        self.queued = queued
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        applied = c.wholeNumber(.applied, or: 0)
        unchanged = c.wholeNumber(.unchanged, or: 0)
        waiting = c.wholeNumber(.waiting, or: 0)
        waitingByReason = try c.value(.waitingByReason, or: [:])
        keptPinned = c.wholeNumber(.keptPinned, or: 0)
        notFound = try c.value(.notFound, or: [])
        complete = try c.value(.complete, or: true)
        nextAfter = try c.decodeIfPresent(String.self, forKey: .nextAfter)
        queued = false
    }

    /// [waiting] of one reason.
    public func waitingFor(_ reason: InboxWaiting) -> Int { waitingByReason[reason.wire] ?? 0 }

    /// Rounds that do not overlap: every count adds up.
    func adding(_ o: InboxMarksResult) -> InboxMarksResult {
        InboxMarksResult(
            applied: applied + o.applied,
            unchanged: unchanged + o.unchanged,
            waiting: waiting + o.waiting,
            waitingByReason: waitingByReason.merging(o.waitingByReason, uniquingKeysWith: +),
            keptPinned: keptPinned + o.keptPinned,
            notFound: notFound + o.notFound,
            complete: o.complete,
            queued: queued || o.queued
        )
    }

    /// [o] counted the same items again: only the applied and the not found add up.
    func repeating(_ o: InboxMarksResult) -> InboxMarksResult {
        InboxMarksResult(
            applied: applied + o.applied,
            unchanged: max(unchanged, o.unchanged),
            waiting: max(waiting, o.waiting),
            waitingByReason: waitingByReason.merging(o.waitingByReason, uniquingKeysWith: max),
            keptPinned: max(keptPinned, o.keptPinned),
            notFound: notFound + o.notFound,
            complete: o.complete,
            queued: queued || o.queued
        )
    }
}

/// A personal rule for a service (and optionally one type of it), the same on
/// every device (`inbox_rule` of the sync feed). Without a rule the defaults
/// apply: grouped, with sound, never archived by itself.
public struct InboxRule: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var workspaceId: String
    /// The service: [InboxNotification.source].
    public var source: String
    /// Only this [InboxNotification.type]; nil = every type. A type rule wins over the service rule.
    public var type: String?
    /// Stack the service's notifications. Decisions and critical alerts are never grouped.
    public var group: Bool
    /// No sound nor vibration.
    public var mute: Bool
    /// Hours (1–720) to archive informational items by itself; nil = off.
    public var autoArchiveAfter: Int?
    public var createdAt: String?
    public var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, source, type, group, mute
        case workspaceId = "workspace_id"
        case autoArchiveAfter = "auto_archive_after"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String, workspaceId: String = "", source: String = "", type: String? = nil, group: Bool = true,
        mute: Bool = false, autoArchiveAfter: Int? = nil, createdAt: String? = nil, updatedAt: String? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.source = source
        self.type = type
        self.group = group
        self.mute = mute
        self.autoArchiveAfter = autoArchiveAfter
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        workspaceId = try c.value(.workspaceId, or: "")
        source = try c.value(.source, or: "")
        type = try c.decodeIfPresent(String.self, forKey: .type)
        group = try c.value(.group, or: true)
        mute = try c.value(.mute, or: false)
        autoArchiveAfter = c.wholeNumber(.autoArchiveAfter)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

/// A notification's state change: true sets, false clears, nil keeps. Change
/// at least one of them ([isEmpty] changes are refused with `invalid_request`, before the network).
public struct InboxMarkChange: Equatable, Sendable {
    public var seen: Bool?
    public var archived: Bool?
    public var pinned: Bool?

    public init(seen: Bool? = nil, archived: Bool? = nil, pinned: Bool? = nil) {
        self.seen = seen
        self.archived = archived
        self.pinned = pinned
    }

    /// Changes nothing.
    public var isEmpty: Bool { seen == nil && archived == nil && pinned == nil }

    func check() throws {
        if isEmpty { throw NotificMeError(code: "invalid_request", message: "Change at least one of seen, archived, pinned") }
    }

    fileprivate func put(into body: inout [String: JSONValue]) {
        if let seen { body["seen"] = .bool(seen) }
        if let archived { body["archived"] = .bool(archived) }
        if let pinned { body["pinned"] = .bool(pinned) }
    }
}

extension NotificClient {
    /// Ids per [markInbox] call.
    public static let maxMarkIds = 1000

    private static let marksPath = "/v0/me/inbox/marks"
    private static let rulesPath = "/v0/me/inbox/rules"

    /// Sets or clears the person's marks on these notifications (up to
    /// [maxMarkIds]). Waiting items ([InboxNotification.waiting]) are never
    /// archived nor marked seen: see [InboxMarksResult.waiting]. Creates no
    /// evidence and no read receipt.
    @discardableResult
    public func markInbox(_ notificationIds: [String], _ change: InboxMarkChange) async throws -> InboxMarksResult {
        try change.check()
        guard notificationIds.count <= Self.maxMarkIds else {
            throw NotificMeError(code: "invalid_request", message: "At most \(Self.maxMarkIds) ids per call")
        }
        if notificationIds.isEmpty { return InboxMarksResult() }
        var seen = Set<String>()
        var body: [String: JSONValue] = ["ids": .array(notificationIds.filter { seen.insert($0).inserted }.map(JSONValue.string))]
        change.put(into: &body)
        return try await call("POST", Self.marksPath, as: InboxMarksResult.self, body: JSONValue.object(body))
    }

    /// Sets or clears the marks on everything that reached the person up to
    /// [untilCursor] (the sync cursor the device had when the person tapped,
    /// e.g. "mark all as seen"), optionally only one workspace, service or
    /// type. "Archive all" keeps pinned items. Waiting items stay, as in
    /// [markInbox]. While [InboxMarksResult.complete] is false, call again with
    /// [after] = [InboxMarksResult.nextAfter] (the rounds do not overlap, so
    /// their counts add up).
    @discardableResult
    public func markInboxAll(
        untilCursor: Int64,
        _ change: InboxMarkChange,
        workspaceId: String? = nil,
        source: String? = nil,
        type: String? = nil,
        after: String? = nil
    ) async throws -> InboxMarksResult {
        try change.check()
        // As text: a cursor may not fit in a JavaScript number.
        var all: [String: JSONValue] = ["until_cursor": .string(String(untilCursor))]
        if let after { all["after"] = .string(after) }
        if let workspaceId { all["workspace_id"] = .string(workspaceId) }
        if let source { all["source"] = .string(source) }
        if let type { all["type"] = .string(type) }
        var body: [String: JSONValue] = ["all": .object(all)]
        change.put(into: &body)
        return try await call("POST", Self.marksPath, as: InboxMarksResult.self, body: JSONValue.object(body))
    }

    /// The person's inbox rules (of one workspace, or all).
    public func inboxRules(workspaceId: String? = nil) async throws -> [InboxRule] {
        struct List: Decodable { var rules: [InboxRule]? }
        let query = workspaceId.map { ["workspace_id": $0] } ?? [:]
        return try await call("GET", Self.rulesPath, as: List.self, query: query).rules ?? []
    }

    /// Creates or adjusts the rule of [workspaceId] + [source] + [type] (nil =
    /// every type). Nil fields keep what the rule has (new rules: the
    /// defaults); [clearAutoArchive] turns the auto-archive off. Errors:
    /// `workspace_not_found`, `rule_limit`, `validation_failed`.
    @discardableResult
    public func saveInboxRule(
        workspaceId: String,
        source: String,
        type: String? = nil,
        group: Bool? = nil,
        mute: Bool? = nil,
        autoArchiveAfter: Int? = nil,
        clearAutoArchive: Bool = false
    ) async throws -> InboxRule {
        var body: [String: JSONValue] = ["workspace_id": .string(workspaceId), "source": .string(source)]
        if let type { body["type"] = .string(type) }
        Self.putSettings(&body, group, mute, autoArchiveAfter, clearAutoArchive)
        return try await call("POST", Self.rulesPath, as: InboxRule.self, body: JSONValue.object(body))
    }

    /// Adjusts a rule; nil fields keep, [clearAutoArchive] turns the auto-archive off. Error: `rule_not_found`.
    @discardableResult
    public func updateInboxRule(
        id: String,
        group: Bool? = nil,
        mute: Bool? = nil,
        autoArchiveAfter: Int? = nil,
        clearAutoArchive: Bool = false
    ) async throws -> InboxRule {
        var body: [String: JSONValue] = [:]
        Self.putSettings(&body, group, mute, autoArchiveAfter, clearAutoArchive)
        return try await call("PATCH", "\(Self.rulesPath)/\(id.pathEncoded)", as: InboxRule.self, body: JSONValue.object(body))
    }

    /// Deletes a rule (back to the defaults). Error: `rule_not_found`.
    public func deleteInboxRule(id: String) async throws {
        _ = try await call("DELETE", "\(Self.rulesPath)/\(id.pathEncoded)", as: JSONValue.self)
    }

    private static func putSettings(_ body: inout [String: JSONValue], _ group: Bool?, _ mute: Bool?, _ autoArchiveAfter: Int?, _ clear: Bool) {
        if let group { body["group"] = .bool(group) }
        if let mute { body["mute"] = .bool(mute) }
        if clear {
            body["auto_archive_after"] = .null
        } else if let autoArchiveAfter {
            body["auto_archive_after"] = .number(Double(autoArchiveAfter))
        }
    }
}

/// A change of marks the server did not take yet (offline): shown at once by
/// [Inbox], kept with its cache and sent in order when the network is back.
/// [ids] empty = "all up to [untilCursor]", optionally one [source] or [type].
public struct PendingInboxMark: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var ids: [String]
    public var untilCursor: Int64?
    public var source: String?
    public var type: String?
    public var seen: Bool?
    public var archived: Bool?
    public var pinned: Bool?
    /// When the person asked (ISO 8601): the time of the marks here; "all"
    /// reaches what was created until then.
    public var at: String

    enum CodingKeys: String, CodingKey {
        case id, ids, source, type, seen, archived, pinned, at
        case untilCursor = "until_cursor"
    }

    public init(
        id: String, ids: [String] = [], untilCursor: Int64? = nil, source: String? = nil, type: String? = nil,
        seen: Bool? = nil, archived: Bool? = nil, pinned: Bool? = nil, at: String
    ) {
        self.id = id
        self.ids = ids
        self.untilCursor = untilCursor
        self.source = source
        self.type = type
        self.seen = seen
        self.archived = archived
        self.pinned = pinned
        self.at = at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        ids = try c.value(.ids, or: [])
        untilCursor = c.wholeNumber(.untilCursor)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        seen = try c.decodeIfPresent(Bool.self, forKey: .seen)
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned)
        at = try c.decode(String.self, forKey: .at)
    }

    public var change: InboxMarkChange { InboxMarkChange(seen: seen, archived: archived, pinned: pinned) }

    static func of(_ ids: [String], untilCursor: Int64?, source: String?, type: String?, change: InboxMarkChange) -> PendingInboxMark {
        PendingInboxMark(
            id: UUID().uuidString.lowercased(), ids: ids, untilCursor: untilCursor, source: source, type: type,
            seen: change.seen, archived: change.archived, pinned: change.pinned, at: Timestamps.iso8601()
        )
    }
}

/// The server's rules for marks, here: what a [PendingInboxMark] does to the
/// marks before the server answers (and the count it will likely give). A
/// waiting item is never archived nor marked seen; "archive all" keeps the
/// pinned ones.
enum MarkOverlay {
    @discardableResult
    static func apply(_ p: PendingInboxMark, to marks: inout [String: InboxMark], view: InboxState, workspaceId: String?) -> InboxMarksResult {
        let all = p.ids.isEmpty
        let wanted = Set(p.ids)
        let until = Timestamps.parse(p.at)
        var applied = 0
        var unchanged = 0
        var waiting = 0
        var keptPinned = 0
        var reasons: [String: Int] = [:]
        var found = Set<String>()
        for n in view.notifications {
            if all {
                if let workspaceId, n.workspaceId != workspaceId { continue }
                if let s = p.source, n.source != s { continue }
                if let t = p.type, n.type != t { continue }
                if let until, let created = Timestamps.parse(n.createdAt), created > until { continue }
            } else if !wanted.contains(n.id) {
                continue
            }
            found.insert(n.id)
            let cur = marks[n.id] ?? InboxMark(notificationId: n.id, workspaceId: n.workspaceId)
            var next = cur
            let isWaiting = view.isWaiting(n)
            var held = false
            if let on = p.seen {
                if on && isWaiting { held = true } else { next.seenAt = on ? (cur.seenAt ?? p.at) : nil }
            }
            if let on = p.archived {
                if on && isWaiting {
                    held = true
                } else if on && all && cur.pinned {
                    keptPinned += 1
                } else if on {
                    next.archivedAt = cur.archivedAt ?? p.at
                } else {
                    next.archivedAt = nil
                    next.autoArchived = false
                }
            }
            if let on = p.pinned { next.pinnedAt = on ? (cur.pinnedAt ?? p.at) : nil }
            if held {
                waiting += 1
                if let w = n.waiting { reasons[w.wire, default: 0] += 1 }
            }
            if next != cur {
                applied += 1
                next.updatedAt = p.at
                marks[n.id] = next
            } else if !held {
                unchanged += 1
            }
        }
        return InboxMarksResult(
            applied: applied, unchanged: unchanged, waiting: waiting, waitingByReason: reasons, keptPinned: keptPinned,
            notFound: all ? [] : p.ids.filter { !found.contains($0) }, complete: true
        )
    }
}
