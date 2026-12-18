import Combine
import Foundation

/// Realtime connection of an [Inbox].
public enum Connection: Sendable {
    case offline, connecting, live
}

public struct InboxState: Sendable {
    /// Newest first.
    public var notifications: [InboxNotification]
    /// Open question sets, the one that times out first on top.
    public var questions: [QuestionSet]
    public var loading: Bool
    public var connection: Connection
    /// Last error; `unauthorized` means the person must sign in again.
    public var error: NotificMeError?
    /// How the decisions that are no longer open ended (question set id →
    /// answered, timeout, cancelled…), from the feed or asked once.
    public var ended: [String: QuestionSetStatus]
    /// The person's marks (seen, archived, pinned) by notification id, the same on every device.
    public var marks: [String: InboxMark]
    /// The person's inbox rules, as the feed sent them. After a full resync
    /// older rules may be missing: [Inbox] loads them again by itself.
    public var rules: [InboxRule]
    /// Changes of marks made offline, already in [marks], still to be sent
    /// (they go when the network is back).
    public var queuedMarks: Int
    /// Replies answered offline ([Inbox.replyOrQueue]), still to be sent, and
    /// the ones the server refused when they went ([PendingReply.rejected]).
    public var outbox: [PendingReply]

    public init(
        notifications: [InboxNotification] = [], questions: [QuestionSet] = [], loading: Bool = true,
        connection: Connection = .offline, error: NotificMeError? = nil, ended: [String: QuestionSetStatus] = [:],
        marks: [String: InboxMark] = [:], rules: [InboxRule] = [], queuedMarks: Int = 0, outbox: [PendingReply] = []
    ) {
        self.notifications = notifications
        self.questions = questions
        self.loading = loading
        self.connection = connection
        self.error = error
        self.ended = ended
        self.marks = marks
        self.rules = rules
        self.queuedMarks = queuedMarks
        self.outbox = outbox
    }

    /// How the decision carried by [n] ended: nil for a plain notification or
    /// an open decision; [QuestionSetStatus.unknown] while it is not known yet.
    /// A decision that ran out ends as [QuestionSetStatus.timeout].
    public func decisionEnd(_ n: InboxNotification) -> QuestionSetStatus? {
        guard let id = n.questionSetId else { return nil }
        if questions.contains(where: { $0.id == id }) { return nil }
        if let end = ended[id] { return end }
        switch n.status {
        case "expired": return .timeout
        case "cancelled": return .cancelled
        case "resolved": return .answered
        default: return .unknown
        }
    }

    /// Unread notifications in the inbox (not archived) that are not an open
    /// decision (those count once, as a question). Unread = not opened and not
    /// marked seen ([isUnread]).
    public var unreadCount: Int {
        let open = Set(questions.map(\.id))
        return notifications.filter { n in
            isUnread(n) && !isArchived(n) && (n.questionSetId.map { !open.contains($0) } ?? true)
        }.count
    }

    /// The person's marks on [n], if any.
    public func markOf(_ n: InboxNotification) -> InboxMark? { marks[n.id] }

    /// Not opened on any device and not marked seen (docs/27, D2).
    public func isUnread(_ n: InboxNotification) -> Bool { n.unread && marks[n.id]?.seen != true }

    /// Archived (by the person or a rule); a waiting item is never archived.
    public func isArchived(_ n: InboxNotification) -> Bool { marks[n.id]?.archived == true && !isWaiting(n) }

    public func isPinned(_ n: InboxNotification) -> Bool { marks[n.id]?.pinned == true }

    /// Still waiting for the person (the "Waiting for you" band): what the
    /// server said ([InboxNotification.waiting]), unless the question already
    /// ended, was answered offline, or the "got it" was given since.
    public func isWaiting(_ n: InboxNotification) -> Bool {
        switch n.waiting {
        case nil:
            return false
        case .decision?, .questionnaire?:
            if let q = n.questionSetId, let p = pendingReply(for: q), p.rejected == nil { return false }
            let end = decisionEnd(n)
            return end == nil || (end == .unknown && n.status == "active")
        case .ack?, .alert?:
            return n.acknowledgedAt == nil && n.status == "active"
        }
    }

    /// Waiting items, newest first.
    public var waitingItems: [InboxNotification] { notifications.filter(isWaiting) }

    /// The rule that applies to [n]: its type's rule, else its service's; nil = the defaults.
    public func ruleFor(_ n: InboxNotification) -> InboxRule? {
        rules.first { $0.workspaceId == n.workspaceId && $0.source == n.source && $0.type == n.type }
            ?? rules.first { $0.workspaceId == n.workspaceId && $0.source == n.source && $0.type == nil }
    }

    /// The notification that carries [questionSetId], if any.
    public func notificationFor(_ questionSetId: String) -> InboxNotification? {
        notifications.first { $0.questionSetId == questionSetId }
    }

    /// The reply to [questionSetId] answered offline, if any (sent yet or refused).
    public func pendingReply(for questionSetId: String) -> PendingReply? {
        outbox.first { $0.questionSet.id == questionSetId }
    }
}

/// What an [InboxCache] keeps between launches.
public struct InboxSnapshot: Codable, Equatable, Sendable {
    public var cursor: Int64
    public var notifications: [InboxNotification]
    public var questions: [QuestionSet]
    public var userId: String?
    /// See [InboxState.ended].
    public var ended: [String: QuestionSetStatus]
    /// See [InboxState.marks].
    public var marks: [InboxMark]
    /// See [InboxState.rules].
    public var rules: [InboxRule]
    /// Changes of marks made offline, still to be sent, in order.
    public var pendingMarks: [PendingInboxMark]
    /// See [InboxState.outbox].
    public var pendingReplies: [PendingReply]
    /// Version of what a cached notification carries. A snapshot saved by an
    /// older SDK (missing = 0) is shown at once but synced again from the
    /// start once, since the feed only sends what changed.
    public var schema: Int

    /// Bump when [InboxNotification] gains a field the feed sends: caches
    /// older than it resync once. The same numbers as the Kotlin client:
    /// 2 `source_icon_url`, 3 the service's icon, 4 `waiting` with the inbox
    /// marks and rules, 5 `content.mirror`.
    public static let currentSchema = 5

    enum CodingKeys: String, CodingKey {
        case cursor, notifications, questions, ended, marks, rules, schema
        case userId = "user_id"
        case pendingMarks = "pending_marks"
        case pendingReplies = "pending_replies"
    }

    public init(
        cursor: Int64 = 0, notifications: [InboxNotification] = [], questions: [QuestionSet] = [], userId: String? = nil,
        ended: [String: QuestionSetStatus] = [:], marks: [InboxMark] = [], rules: [InboxRule] = [],
        pendingMarks: [PendingInboxMark] = [], pendingReplies: [PendingReply] = [], schema: Int = 0
    ) {
        self.cursor = cursor
        self.notifications = notifications
        self.questions = questions
        self.userId = userId
        self.ended = ended
        self.marks = marks
        self.rules = rules
        self.pendingMarks = pendingMarks
        self.pendingReplies = pendingReplies
        self.schema = schema
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cursor = c.wholeNumber(.cursor, or: 0)
        notifications = try c.value(.notifications, or: [])
        questions = try c.value(.questions, or: [])
        userId = try c.decodeIfPresent(String.self, forKey: .userId)
        ended = try c.value(.ended, or: [:])
        marks = try c.value(.marks, or: [])
        rules = try c.value(.rules, or: [])
        pendingMarks = try c.value(.pendingMarks, or: [])
        pendingReplies = try c.value(.pendingReplies, or: [])
        schema = c.wholeNumber(.schema, or: 0)
    }
}

/// Where an [Inbox] keeps its last state, so the app opens with it at once
/// (and offline) and the next sync only asks for what changed. It holds the
/// person's notifications and answers: keep it encrypted (e.g. a file with
/// complete file protection, or a key from the Keychain). Errors are ignored
/// (a failed load starts empty).
public protocol InboxCache: Sendable {
    func load() async throws -> InboxSnapshot?
    func save(_ snapshot: InboxSnapshot) async throws
    func clear() async throws
}

/// A reply answered offline ([Inbox.replyOrQueue]): sent again with the same
/// idempotency key when the network is back, so it never answers twice.
public struct PendingReply: Codable, Equatable, Sendable, Identifiable {
    public var questionSet: QuestionSet
    public var answers: [Answer]
    public var authMethod: AuthMethod
    public var idempotencyKey: String
    /// When the person answered (ISO 8601), sent as the reply's `answered_at`.
    public var createdAt: String
    /// The server's error code when it refused it (expired, already
    /// answered…): show it, then drop it with [Inbox.dismissRejected].
    public var rejected: String?
    /// Hash of the signature shown when it was answered. Sent as is: if the
    /// signature changed meanwhile the server refuses it (`signature_changed`).
    public var eSignatureSha256: String?
    /// The device-key proof of a level 2 answer, sent as it was signed.
    public var deviceProof: ReplyDeviceProof?

    public var id: String { questionSet.id }

    enum CodingKeys: String, CodingKey {
        case answers, rejected
        case questionSet = "question_set"
        case authMethod = "auth_method"
        case idempotencyKey = "idempotency_key"
        case createdAt = "created_at"
        case eSignatureSha256 = "e_signature_sha256"
        case deviceProof = "device_proof"
    }

    public init(
        questionSet: QuestionSet, answers: [Answer], authMethod: AuthMethod, idempotencyKey: String, createdAt: String,
        rejected: String? = nil, eSignatureSha256: String? = nil, deviceProof: ReplyDeviceProof? = nil
    ) {
        self.questionSet = questionSet
        self.answers = answers
        self.authMethod = authMethod
        self.idempotencyKey = idempotencyKey
        self.createdAt = createdAt
        self.rejected = rejected
        self.eSignatureSha256 = eSignatureSha256
        self.deviceProof = deviceProof
    }

    /// May wait offline: the question allows it, below level 3, without an
    /// authenticator code (it expires) and without a face check (checked online).
    static func canWait(_ qs: QuestionSet, totpCode: String?, face: Bool) -> Bool {
        qs.offline == .allowed && qs.level < 3 && totpCode == nil && !qs.requireFace && !face
    }
}

/// What [Inbox.replyOrQueue] did with a reply.
public enum ReplyOutcome: Equatable, Sendable {
    /// The server took it.
    case sent(ReplyAccepted)
    /// No network: kept in [InboxState.outbox], it goes by itself when the network is back.
    case queued(PendingReply)
}

/// A `delivery` entity of the sync feed.
private struct DeliveryChange: Decodable {
    var id: String
    var notificationId: String
    var channel: String?
    var status: String?
    var seq: Int64
    var sentAt: String?
    var deliveredAt: String?
    var readAt: String?

    enum CodingKeys: String, CodingKey {
        case id, channel, status, seq
        case notificationId = "notification_id"
        case sentAt = "sent_at"
        case deliveredAt = "delivered_at"
        case readAt = "read_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        notificationId = try c.decode(String.self, forKey: .notificationId)
        channel = try c.decodeIfPresent(String.self, forKey: .channel)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        seq = c.wholeNumber(.seq, or: 0)
        sentAt = try c.decodeIfPresent(String.self, forKey: .sentAt)
        deliveredAt = try c.decodeIfPresent(String.self, forKey: .deliveredAt)
        readAt = try c.decodeIfPresent(String.self, forKey: .readAt)
    }
}

/// The part of a `question_set` change of the feed that says whether it is
/// still open and, with a decision rule, the votes so far.
private struct QuestionSetChange: Decodable {
    var id: String
    var status: QuestionSetStatus
    var decision: DecisionView?

    enum CodingKeys: String, CodingKey { case id, status, decision }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        status = c.coerced(.status, or: .unknown)
        decision = try c.decodeIfPresent(DecisionView.self, forKey: .decision)
    }
}

/// One holder at a time across suspension points, in arrival order.
@MainActor
final class AsyncGate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func unlock() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// The person's inbox kept up to date: a full sync, then the realtime feed
/// (with catch-up on reconnection). Observe [state] from SwiftUI; call
/// [start] when the app is in the foreground and [stop] when it is not (push
/// wakes it otherwise):
///
/// ```swift
/// @StateObject var inbox = Inbox(client: client, cache: EncryptedInboxCache())
/// …
/// .task { await inbox.restore() }
/// .onChange(of: scenePhase) { phase in phase == .active ? inbox.start() : inbox.stop() }
/// ```
///
/// [workspaceId] limits it to one workspace (a token issued by a company is
/// already limited to the company's workspace). With a [cache] it starts from
/// the last saved state and saves shortly after every change.
@MainActor
public final class Inbox: ObservableObject {
    @Published public private(set) var state = InboxState()
    public let workspaceId: String?

    /// Ids of envelopes that changed while the feed is live ([RealtimeEvent.envelopeChanged]).
    public var envelopeChanges: AnyPublisher<String, Never> { envelopeSubject.eraseToAnyPublisher() }

    private let client: NotificClient
    private let cache: InboxCache?
    private let envelopeSubject = PassthroughSubject<String, Never>()

    /// The realtime feed; tests replace it.
    var realtimeSource: (@escaping @Sendable () async -> Int64) -> AsyncThrowingStream<RealtimeEvent, Error>

    private var byId: [String: InboxNotification] = [:]
    /// Arrival order of [byId] (Kotlin's LinkedHashMap): ties of `created_at` keep it.
    private var order: [String: Int] = [:]
    private var nextOrder = 0
    private var ended: [String: QuestionSetStatus] = [:]
    private var marks: [String: InboxMark] = [:]
    private var rules: [String: InboxRule] = [:]
    private var ruleOrder: [String] = []

    /// Marks asked for and not yet taken by the server, oldest first; shown over [marks].
    private var pending: [PendingInboxMark] = []

    /// "All" marks the server took and the next pull has not confirmed yet:
    /// still shown over [marks], but never written into it (nor the cache),
    /// because this device's guess of what "all" reached is only an estimate.
    private var settled: [PendingInboxMark] = []

    /// Replies answered offline, in order.
    private var outbox: [PendingReply] = []

    /// One sender of [pending] at a time, so changes reach the server in the order they were made.
    private let sendingMarks = AsyncGate()
    private let sendingReplies = AsyncGate()
    private var cursor: Int64 = 0
    private var job: Task<Void, Never>?
    private var restoring: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    /// The cache was from an older [InboxSnapshot.currentSchema]: the first page from cursor 0 replaces it.
    private var resync = false

    /// A reset or resync cleared [rules]: the ones older than the feed's horizon only come back from the server.
    private var rulesCleared = false

    private static let maxPages = 50
    private static let saveDelayNanos: UInt64 = 400_000_000
    /// Lookups of how older decisions ended, per reload of the open list.
    private static let maxLookups = 20
    /// Notification statuses that already say how its decision ended (see [InboxState.decisionEnd]).
    private static let closedStatuses: Set<String> = ["expired", "cancelled", "resolved"]
    /// HTTP statuses that mean the question set is not there for this person any more.
    private static let gone: Set<Int> = [403, 404, 410]

    public init(client: NotificClient, workspaceId: String? = nil, cache: InboxCache? = nil) {
        self.client = client
        self.workspaceId = workspaceId
        self.cache = cache
        realtimeSource = { [client] cursor in client.realtime(cursor: cursor) }
    }

    // MARK: - Life cycle

    /// Loads the cached state, if any (once; [start] and [refresh] call it).
    /// Call it early to show the last inbox before the network answers.
    public func restore() async {
        if let restoring { return await restoring.value }
        let t = Task { await self.loadCache() }
        restoring = t
        await t.value
    }

    private func loadCache() async {
        guard let cache, let snap = try? await cache.load() else { return }
        for n in snap.notifications { put(n) }
        for (id, status) in snap.ended where ended[id] == nil { ended[id] = status }
        for m in snap.marks where marks[m.notificationId] == nil { marks[m.notificationId] = m }
        for r in snap.rules where rules[r.id] == nil { putRule(r) }
        if pending.isEmpty { pending = snap.pendingMarks }
        if outbox.isEmpty { outbox = snap.pendingReplies }
        // An older cache: shown now, but the next pull starts over (cursor 0)
        // and replaces it, as a first sync on a new install would.
        if snap.schema < InboxSnapshot.currentSchema {
            resync = true
        } else if snap.cursor > cursor {
            cursor = snap.cursor
        }
        update {
            $0.questions = snap.questions
            $0.loading = snap.notifications.isEmpty && snap.questions.isEmpty
        }
        publish()
    }

    /// Starts (or keeps) syncing and listening. Tie it to the scene phase:
    /// [start] when active, [stop] in the background.
    public func start() {
        if job != nil { return }
        job = Task { [weak self] in
            await self?.run()
            if !Task.isCancelled { self?.job = nil }
        }
    }

    /// Stops listening (the state stays; [start] again continues from the cursor).
    public func stop() {
        job?.cancel()
        job = nil
        state.connection = .offline
    }

    /// Pulls what changed since the last sync and reloads the open questions;
    /// first sends what was marked or answered offline. Ends [InboxState.loading]
    /// (e.g. for `.refreshable` before [start]).
    public func refresh() async {
        await restore()
        await sendMarks()
        await sendOutbox()
        await guarded {
            try await pull()
            try await loadQuestions()
        }
        if state.loading { state.loading = false }
    }

    /// Saves the current state now (call before the process may be suspended,
    /// e.g. when the scene goes to the background).
    public func flush() async {
        guard let cache else { return }
        saveTask?.cancel()
        await save(cache)
    }

    // MARK: - Replies

    /// Answers a question set and drops it from the open list. A vote that
    /// does not close a question with a decision rule keeps it open, with the
    /// person's vote in [QuestionSet.decision] (they may not vote again). See
    /// [NotificClient.reply].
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
        let accepted = try await client.reply(
            questionSet, answers: answers, authMethod: authMethod, totpCode: totpCode, idempotencyKey: idempotencyKey,
            eSignatureSha256: eSignatureSha256, faceVerificationId: faceVerificationId, faceFallback: faceFallback,
            deviceProof: deviceProof
        )
        answered(questionSet, accepted)
        await guarded { try await pull() }
        return accepted
    }

    /// [reply], or without network the reply waits in [InboxState.outbox]
    /// when the question allows offline answers ([QuestionSet.offline]),
    /// below level 3, without an authenticator code or a face check. It goes
    /// by itself with the same idempotency key when the network is back
    /// ([refresh], the realtime feed, [flushOutbox]), so it never answers
    /// twice; meanwhile the question leaves the open list. Any other failure
    /// throws [NotificMeError], as [reply].
    public func replyOrQueue(
        _ questionSet: QuestionSet,
        answers: [Answer],
        authMethod: AuthMethod? = nil,
        totpCode: String? = nil,
        eSignatureSha256: String? = nil,
        faceVerificationId: String? = nil,
        faceFallback: Bool = false,
        deviceProof: ReplyDeviceProof? = nil
    ) async throws -> ReplyOutcome {
        let key = NotificClient.newIdempotencyKey()
        let method = authMethod ?? questionSet.defaultAuthMethod
        let at = Timestamps.iso8601()
        let face = faceVerificationId != nil || faceFallback
        do {
            let accepted = try await client.sendReply(
                questionSet, answers: answers, authMethod: method, totpCode: totpCode, idempotencyKey: key,
                eSignatureSha256: eSignatureSha256, faceVerificationId: faceVerificationId, faceFallback: faceFallback,
                deviceProof: deviceProof, answeredAt: at
            )
            answered(questionSet, accepted)
            await guarded { try await pull() }
            return .sent(accepted)
        } catch let e as NotificMeError where Self.offline(e) && PendingReply.canWait(questionSet, totpCode: totpCode, face: face) {
            let p = PendingReply(
                questionSet: questionSet, answers: answers, authMethod: method, idempotencyKey: key,
                createdAt: at, eSignatureSha256: eSignatureSha256, deviceProof: deviceProof
            )
            outbox.removeAll { $0.questionSet.id == questionSet.id }
            outbox.append(p)
            state.questions.removeAll { $0.id == questionSet.id }
            publish()
            return .queued(p)
        }
    }

    /// Sends the replies answered offline now (also done by [refresh] and when
    /// the realtime feed is back). Refusals stay in [InboxState.outbox] with
    /// [PendingReply.rejected], to be shown once.
    public func flushOutbox() async {
        if await sendOutbox() { await guarded { try await pull() } }
    }

    /// Drops a reply of the outbox (after showing why it was refused).
    public func dismissRejected(_ questionSetId: String) {
        outbox.removeAll { $0.questionSet.id == questionSetId }
        publish()
    }

    private func answered(_ questionSet: QuestionSet, _ accepted: ReplyAccepted) {
        if let decision = accepted.decision, !accepted.isClosed {
            state.questions = state.questions.map { q in
                guard q.id == questionSet.id else { return q }
                var q = q
                q.decision = decision.afterMyVote(q.decision ?? questionSet.decision)
                q.answerable = false
                q.answerableWithTotp = false
                q.answerableWithBiometrics = false
                return q
            }
        } else {
            state.questions.removeAll { $0.id == questionSet.id }
        }
        if outbox.contains(where: { $0.questionSet.id == questionSet.id }) {
            outbox.removeAll { $0.questionSet.id == questionSet.id }
            publish()
        }
    }

    /// Sends the outbox in order; true when any reply went. Offline (or the
    /// server failing) it stops and keeps them; a refusal marks that reply.
    @discardableResult
    private func sendOutbox() async -> Bool {
        if !outbox.contains(where: { $0.rejected == nil }) { return false }
        await sendingReplies.lock()
        defer { sendingReplies.unlock() }
        var sent = false
        for p in outbox where p.rejected == nil {
            do {
                _ = try await client.sendReply(
                    p.questionSet, answers: p.answers, authMethod: p.authMethod, totpCode: nil,
                    idempotencyKey: p.idempotencyKey, eSignatureSha256: p.eSignatureSha256, faceVerificationId: nil,
                    faceFallback: false, deviceProof: p.deviceProof, answeredAt: p.createdAt
                )
                outbox.removeAll { $0.idempotencyKey == p.idempotencyKey }
                sent = true
            } catch let e as NotificMeError {
                if Self.laterAgain(e) { break }
                if let i = outbox.firstIndex(where: { $0.idempotencyKey == p.idempotencyKey }) { outbox[i].rejected = e.code }
            } catch {
                break
            }
            publish()
        }
        return sent
    }

    /// The decision ended on another device (answered on the phone or the
    /// web, told by a companion link): it leaves the open list now, before
    /// the next sync confirms it.
    public func questionEnded(_ questionSetId: String, status: QuestionSetStatus = .answered) async {
        // Restored first, so a later restore does not bring it back from the cache.
        await restore()
        ended[questionSetId] = status
        state.questions.removeAll { $0.id == questionSetId }
        publish()
    }

    // MARK: - Reading

    /// Marks notifications as read, here and on the server: only when the
    /// person opened them (it is evidence, and the sender sees "read"). To
    /// tidy the inbox use [mark] and [markAll].
    public func markOpened(_ notificationIds: [String]) async {
        if notificationIds.isEmpty { return }
        let now = Timestamps.iso8601()
        for id in notificationIds {
            guard var n = byId[id] else { continue }
            n.deliveries = n.deliveries.map { d in
                var d = d
                d.readAt = d.readAt ?? now
                return d
            }
            byId[id] = n
        }
        publish()
        await guarded { try await client.markOpened(notificationIds) }
    }

    /// "Got it" on critical alerts or messages ([InboxNotification.asksForAck]).
    /// The server records it first (it is evidence, so a failure throws
    /// [NotificMeError]); then they are read and acknowledged here too.
    public func acknowledge(_ notificationIds: [String]) async throws {
        if notificationIds.isEmpty { return }
        try await client.acknowledge(notificationIds)
        let now = Timestamps.iso8601()
        for id in notificationIds {
            guard var n = byId[id] else { continue }
            n.acknowledgedAt = n.acknowledgedAt ?? now
            n.deliveries = n.deliveries.map { d in
                var d = d
                d.readAt = d.readAt ?? now
                return d
            }
            byId[id] = n
        }
        publish()
    }

    // MARK: - Marks

    /// Sets or clears the person's marks (seen, archived, pinned) on these
    /// notifications, on the server; the change comes back through the feed,
    /// on every device. Waiting items are never archived nor marked seen
    /// ([InboxMarksResult.waiting]). No evidence, no read receipt.
    ///
    /// It shows here at once. Offline it waits in a queue (kept with the
    /// cache) and goes with the next [refresh] or connection, in order; the
    /// result is then this inbox's estimate, with [InboxMarksResult.queued].
    /// A refusal of the server throws [NotificMeError] and the change is
    /// undone here.
    @discardableResult
    public func mark(_ notificationIds: [String], _ change: InboxMarkChange) async throws -> InboxMarksResult {
        try change.check()
        var seen = Set<String>()
        let ids = notificationIds.filter { seen.insert($0).inserted }
        if ids.isEmpty { return InboxMarksResult() }
        return try await submit(.of(ids, untilCursor: nil, source: nil, type: nil, change: change))
    }

    /// Sets or clears the marks on everything this inbox already has ("mark
    /// all as seen", "archive all"), optionally only one service or type: up
    /// to the current cursor, so what arrives meanwhile stays. "Archive all"
    /// keeps pinned items; waiting items stay. Offline, as in [mark].
    @discardableResult
    public func markAll(_ change: InboxMarkChange, source: String? = nil, type: String? = nil) async throws -> InboxMarksResult {
        try change.check()
        let until = cursor
        if until <= 0 { return InboxMarksResult() }
        return try await submit(.of([], untilCursor: until, source: source, type: type, change: change))
    }

    private func submit(_ p: PendingInboxMark) async throws -> InboxMarksResult {
        var guess = state.marks
        var estimate = MarkOverlay.apply(p, to: &guess, view: overlayState(), workspaceId: workspaceId)
        pending.append(p)
        publish()
        let sent = await sendMarks()
        if let e = sent.failed[p.id] { throw e }
        guard let r = sent.done[p.id] else {
            estimate.queued = true
            return estimate
        }
        await guarded { try await pull() }
        return r
    }

    private struct Sent {
        var done: [String: InboxMarksResult] = [:]
        var failed: [String: NotificMeError] = [:]
    }

    /// Sends the queued marks in order. Offline (or the server failing) it
    /// stops and keeps them for later; a refusal (4xx) drops that change.
    @discardableResult
    private func sendMarks() async -> Sent {
        await sendingMarks.lock()
        defer { sendingMarks.unlock() }
        var sent = Sent()
        while let p = pending.first {
            let r: InboxMarksResult
            do {
                r = try await sendMark(p)
            } catch let e as NotificMeError {
                if Self.laterAgain(e) { break }
                pending.removeAll { $0.id == p.id }
                publish()
                sent.failed[p.id] = e
                continue
            } catch {
                break
            }
            pending.removeAll { $0.id == p.id }
            // Kept as the server will send it back, so nothing blinks before the next pull.
            // "All" stays only an overlay: what the server really reached comes with the pull.
            if p.ids.isEmpty && p.untilCursor != nil {
                settled.append(p)
            } else {
                MarkOverlay.apply(p, to: &marks, view: overlayState(), workspaceId: workspaceId)
            }
            publish()
            sent.done[p.id] = r
        }
        return sent
    }

    private func sendMark(_ p: PendingInboxMark) async throws -> InboxMarksResult {
        var total = InboxMarksResult()
        if p.ids.isEmpty, let until = p.untilCursor {
            var rounds = 0
            var after: String?
            while true {
                let r = try await client.markInboxAll(
                    untilCursor: until, p.change, workspaceId: workspaceId, source: p.source, type: p.type, after: after
                )
                // With next_after each round goes on from where the last one stopped and
                // the counts add up; without it (an older server) the same items come back,
                // so waiting, unchanged and kept_pinned keep the largest count.
                total = (rounds == 0 || after != nil || r.nextAfter != nil) ? total.adding(r) : total.repeating(r)
                after = r.nextAfter ?? after
                rounds += 1
                if r.complete || rounds >= Self.maxPages { break }
            }
        } else {
            let size = NotificClient.maxMarkIds
            for start in stride(from: 0, to: p.ids.count, by: size) {
                let chunk = Array(p.ids[start..<min(start + size, p.ids.count)])
                total = total.adding(try await client.markInbox(chunk, p.change))
            }
        }
        return total
    }

    /// Worth trying again later: no network, a timeout, the server failing or busy, the session to renew.
    private static func laterAgain(_ e: NotificMeError) -> Bool {
        e.code == ErrorCodes.networkError || e.code == ErrorCodes.timeout || e.code == ErrorCodes.unauthorized ||
            e.code == ErrorCodes.rateLimited || (e.status ?? 0) >= 500
    }

    /// No answer from the server at all: what may wait in the outbox.
    private static func offline(_ e: NotificMeError) -> Bool {
        e.code == ErrorCodes.networkError || e.code == ErrorCodes.timeout
    }

    /// What [MarkOverlay] needs to tell waiting items.
    private func overlayState() -> InboxState {
        InboxState(notifications: Array(byId.values), questions: state.questions, ended: ended, outbox: outbox)
    }

    // MARK: - Rules

    /// Creates or adjusts the person's rule for a service (and optionally a
    /// type), the same on every device; see [NotificClient.saveInboxRule].
    /// Online only: it throws [NotificMeError] offline.
    @discardableResult
    public func saveRule(
        workspaceId: String,
        source: String,
        type: String? = nil,
        group: Bool? = nil,
        mute: Bool? = nil,
        autoArchiveAfter: Int? = nil,
        clearAutoArchive: Bool = false
    ) async throws -> InboxRule {
        let r = try await client.saveInboxRule(
            workspaceId: workspaceId, source: source, type: type, group: group, mute: mute,
            autoArchiveAfter: autoArchiveAfter, clearAutoArchive: clearAutoArchive
        )
        putRule(r)
        publish()
        return r
    }

    /// Deletes a rule (the service goes back to the defaults). Online only.
    public func deleteRule(id: String) async throws {
        do {
            try await client.deleteInboxRule(id: id)
        } catch let e as NotificMeError where e.status == 404 {
            // Already gone.
        }
        removeRule(id)
        publish()
    }

    /// Loads every rule of the person again (after a full resync). Own session only.
    public func reloadRules() async throws {
        let list = try await client.inboxRules(workspaceId: workspaceId)
        rules.removeAll()
        ruleOrder.removeAll()
        list.forEach(putRule)
        publish()
    }

    // MARK: - Sync

    private func run() async {
        await restore()
        update {
            $0.loading = $0.notifications.isEmpty && $0.questions.isEmpty
            $0.connection = .connecting
        }
        await sendMarks()
        await sendOutbox()
        let ok = await guarded {
            try await pull()
            try await loadQuestions()
        }
        state.loading = false
        if Task.isCancelled { return }
        if !ok, state.error?.code == ErrorCodes.unauthorized { return }
        do {
            for try await event in realtimeSource({ [weak self] in await self?.cursor ?? 0 }) {
                await handle(event)
            }
        } catch let e as NotificMeError {
            update {
                $0.connection = .offline
                $0.error = e
            }
        } catch {
            // Cancelled: [stop] already set the connection.
        }
    }

    private func handle(_ event: RealtimeEvent) async {
        switch event {
        case .connected:
            state.connection = .connecting
        case .changes(let page):
            await apply(page)
        case .ready(let c):
            if c > cursor { cursor = c }
            update {
                $0.connection = .live
                $0.error = nil
            }
            // Back online: what was marked or answered offline goes now.
            var sent = false
            if !pending.isEmpty {
                let r = await sendMarks()
                if !r.done.isEmpty { sent = true }
            }
            if await sendOutbox() { sent = true }
            if sent { await guarded { try await pull() } }
            await guarded { try await loadQuestions() }
        case .inboxChanged:
            // Marks or rules changed elsewhere (another device, a rule): read what changed.
            await guarded { try await pull() }
        case .envelopeChanged(let id):
            envelopeSubject.send(id)
        case .delivered(let d):
            await guarded {
                try await pull()
                if d.questionSetId != nil { try await loadQuestions() }
            }
        case .disconnected:
            state.connection = .connecting
        case .serverError:
            break
        }
    }

    /// Reads the feed from the current cursor until it is caught up.
    private func pull() async throws {
        // The "all" marks the server had taken before this pull began are in what it reads.
        let confirmed = Set(settled.map(\.id))
        var pages = 0
        while true {
            let page = try await client.sync(cursor: cursor)
            await apply(page)
            pages += 1
            // A reset already cleared the list and moved the cursor to 0: read again from there.
            if !(page.hasMore || page.reset) || pages >= Self.maxPages { break }
        }
        if !confirmed.isEmpty {
            settled.removeAll { confirmed.contains($0.id) }
            publish()
        }
        // Rules older than the feed's horizon left with the reset: load them all
        // again, or a muted service would ring again until the next start.
        if rulesCleared {
            rulesCleared = false
            do {
                try await reloadRules()
            } catch let e as NotificMeError {
                // A delegated session has no personal rules; offline, the next pull tries again.
                if Self.laterAgain(e) { rulesCleared = true }
            }
        }
    }

    private func apply(_ page: SyncPage) async {
        var questionsChanged = false
        // Votes on open questions (decision rules): shown at once, before the list reloads.
        var votes: [String: DecisionView] = [:]
        if page.reset || resync {
            byId.removeAll()
            order.removeAll()
            marks.removeAll()
            rules.removeAll()
            ruleOrder.removeAll()
            settled.removeAll()
            resync = false
            rulesCleared = true
        }
        // The server no longer knows this cursor: start over from 0 (a cursor only
        // ever comes from next_cursor or "ready", never from a live delivery's seq).
        if page.reset { cursor = 0 }
        for c in page.changes {
            if let workspaceId, !c.workspaceId.isEmpty, c.workspaceId != workspaceId { continue }
            switch c.entity {
            case .notification:
                if c.op == .delete || c.data == nil {
                    remove(c.id)
                } else if let n = try? c.data?.decoded(as: InboxNotification.self) {
                    put(n, as: c.id)
                }
            case .delivery:
                // A delivery changed (read on another device, delivered…): update it in its notification.
                if let data = c.data { applyDelivery(data) }
            case .questionSet:
                questionsChanged = true
                let change = try? c.data?.decoded(as: QuestionSetChange.self)
                let id = change.flatMap { $0.id.isEmpty ? nil : $0.id } ?? c.id
                // Answered, ran out or cancelled: keep how it ended for its notification.
                if let change, change.status != .open, change.status != .unknown { ended[id] = change.status }
                if let change, change.status == .open, let d = change.decision { votes[id] = d }
            case .answerSet:
                questionsChanged = true
            case .inboxMark:
                if c.op == .delete || c.data == nil {
                    marks[c.id] = nil
                } else if let m = try? c.data?.decoded(as: InboxMark.self) {
                    marks[m.notificationId.isEmpty ? c.id : m.notificationId] = m
                }
            case .inboxRule:
                if c.op == .delete || c.data == nil {
                    removeRule(c.id)
                } else if let r = try? c.data?.decoded(as: InboxRule.self) {
                    putRule(r)
                }
            case .unknown:
                break
            }
        }
        if page.nextCursor > cursor { cursor = page.nextCursor }
        publish()
        if !votes.isEmpty {
            state.questions = state.questions.map { q in
                guard let d = votes[q.id] else { return q }
                var q = q
                q.decision = d.withViewerOf(q.decision)
                return q
            }
        }
        if questionsChanged { await guarded { try await loadQuestions() } }
    }

    private func applyDelivery(_ data: JSONValue) {
        guard let d = try? data.decoded(as: DeliveryChange.self), var n = byId[d.notificationId] else { return }
        let delivery = DeliveryState(
            id: d.id, channel: d.channel, readAt: d.readAt, status: d.status, seq: d.seq, sentAt: d.sentAt, deliveredAt: d.deliveredAt
        )
        if let i = n.deliveries.firstIndex(where: { $0.id == d.id }) {
            n.deliveries[i] = delivery
        } else {
            n.deliveries.append(delivery)
        }
        byId[d.notificationId] = n
    }

    private func loadQuestions() async throws {
        let open = try await client.questionSets(status: .open)
            .filter { q in workspaceId.map { q.workspaceId == $0 } ?? true }
            // Answered offline: no longer open here while the reply waits to go.
            .filter { q in !outbox.contains { $0.questionSet.id == q.id && $0.rejected == nil } }
            .sorted { a, b in
                let ta = a.timeoutAt ?? "9999"
                let tb = b.timeoutAt ?? "9999"
                return ta != tb ? ta < tb : a.createdAt > b.createdAt
            }
        state.questions = open
        scheduleSave()
        await learnEnded(open)
    }

    /// Decisions that left the open list before this inbox kept how they ended
    /// (an older cache, or a change missed): asks the server once each, newest first.
    private func learnEnded(_ open: [QuestionSet]) async {
        let openIds = Set(open.map(\.id))
        var seen = Set<String>()
        let unknown = byId.values
            .filter { n in
                guard let q = n.questionSetId else { return false }
                return !openIds.contains(q) && ended[q] == nil && !Self.closedStatuses.contains(n.status)
            }
            .sorted { $0.createdAt > $1.createdAt }
            .compactMap(\.questionSetId)
            .filter { seen.insert($0).inserted }
            .prefix(Self.maxLookups)
        for id in unknown {
            let status: QuestionSetStatus
            do {
                status = try await client.questionSet(id: id).status
            } catch let e as NotificMeError {
                // Gone or not visible any more: don't ask again. Anything else: next time.
                guard let s = e.status, Self.gone.contains(s) else { return }
                status = .unknown
            } catch {
                return
            }
            if status == .open { continue }
            ended[id] = status
            publish()
        }
    }

    // MARK: - State

    private func put(_ n: InboxNotification, as id: String? = nil) {
        let key = id ?? n.id
        if order[key] == nil {
            order[key] = nextOrder
            nextOrder += 1
        }
        byId[key] = n
    }

    private func remove(_ id: String) {
        byId[id] = nil
        order[id] = nil
    }

    private func putRule(_ r: InboxRule) {
        if rules[r.id] == nil { ruleOrder.append(r.id) }
        rules[r.id] = r
    }

    private func removeRule(_ id: String) {
        rules[id] = nil
        ruleOrder.removeAll { $0 == id }
    }

    private func update(_ change: (inout InboxState) -> Void) {
        var s = state
        change(&s)
        state = s
    }

    private func ordered() -> [InboxNotification] {
        byId.values.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    private func publish() {
        let list = byId.values.sorted { a, b in
            a.createdAt != b.createdAt ? a.createdAt > b.createdAt : (order[a.id] ?? 0) < (order[b.id] ?? 0)
        }
        // Only what still has a notification here is worth keeping.
        let referenced = Set(list.compactMap(\.questionSetId))
        ended = ended.filter { referenced.contains($0.key) }
        // Marks of notifications no longer here go too (a mark never comes before its notification).
        marks = marks.filter { byId[$0.key] != nil }
        var marksNow = marks
        // What was asked and the server did not take yet shows already (offline too).
        if !pending.isEmpty || !settled.isEmpty {
            let view = InboxState(notifications: list, questions: state.questions, ended: ended, outbox: outbox)
            for p in settled { MarkOverlay.apply(p, to: &marksNow, view: view, workspaceId: workspaceId) }
            for p in pending { MarkOverlay.apply(p, to: &marksNow, view: view, workspaceId: workspaceId) }
        }
        let rulesNow = ruleOrder.compactMap { rules[$0] }
        update {
            $0.notifications = list
            $0.ended = ended
            $0.marks = marksNow
            $0.rules = rulesNow
            $0.queuedMarks = pending.count
            $0.outbox = outbox
        }
        scheduleSave()
    }

    /// Saves shortly after the last change (a burst of changes is saved once).
    private func scheduleSave() {
        guard let cache else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Inbox.saveDelayNanos)
            guard !Task.isCancelled, let self else { return }
            await self.save(cache)
        }
    }

    private func save(_ cache: InboxCache) async {
        let snap = InboxSnapshot(
            cursor: cursor,
            notifications: ordered(),
            questions: state.questions,
            ended: ended,
            marks: Array(marks.values),
            rules: ruleOrder.compactMap { rules[$0] },
            pendingMarks: pending,
            pendingReplies: outbox,
            // Still owed a full sync (offline since the update): saved as old, so it stays owed.
            schema: resync ? 0 : InboxSnapshot.currentSchema
        )
        try? await cache.save(snap)
    }

    /// Runs [block]; a [NotificMeError] goes to [InboxState.error] instead of
    /// being thrown. True when it worked.
    @discardableResult
    private func guarded(_ block: () async throws -> Void) async -> Bool {
        do {
            try await block()
            if state.error != nil { state.error = nil }
            return true
        } catch let e as NotificMeError {
            state.error = e
            return false
        } catch {
            return false
        }
    }
}
