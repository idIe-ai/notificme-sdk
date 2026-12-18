import Combine
import XCTest
@testable import NotificMe

private let accepted = #"{"status":"accepted","question_set_id":"q1","answer_set_id":"a1","reply":{"question_set_id":"q1","version":2,"status":"answered","answers":[],"answered_by":{"identity":"ana@acme.com","device_id":"d","level_used":1,"auth_method":"unlock"},"signature":{"alg":"Ed25519","value":"x"}}}"#

/// Waits until [condition] holds (the inbox works on its own tasks).
@MainActor
private func eventually(_ what: String, timeout: TimeInterval = 3, _ condition: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > end { return XCTFail("timed out waiting for \(what)") }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

/// The calls of the client the inbox uses.
final class InboxClientTests: XCTestCase {
    func testReplySendsEverythingTheServerChecks() async throws {
        Stub.reset { _ in ok(accepted) }
        let qs = QuestionSet(id: "q1", version: 2, level: 1, contentHash: "sha256:abc")
        let res = try await signedIn().reply(qs, answers: [.yesNo("ok", true)])
        XCTAssertEqual(res.answerSetId, "a1")
        XCTAssertEqual(Stub.requests.count, 1)
        let req = try XCTUnwrap(Stub.requests.first)
        XCTAssertEqual(req.url.absoluteString, "https://api.test/v0/replies")
        XCTAssertEqual(req.headers["Authorization"], "Bearer nm_ses_test")
        let body = try XCTUnwrap(req.body)
        XCTAssertEqual(body["question_set_id"], .string("q1"))
        XCTAssertEqual(body["version"], .number(2))
        XCTAssertEqual(body["auth_method"], .string("unlock"))
        XCTAssertEqual(body["content_hash"], .string("sha256:abc"))
        XCTAssertFalse(body["idempotency_key"]?.stringValue?.isEmpty ?? true)
        XCTAssertNotNil(body["answered_at"]?.stringValue.flatMap(Timestamps.parse))
        XCTAssertEqual(body["answers"]?.arrayValue?.first?["question_id"], .string("ok"))
        XCTAssertNil(body["totp_code"])
        XCTAssertNil(body["e_signature"])
        XCTAssertNil(body["face"])
        XCTAssertNil(body["device_proof"])
    }

    func testLevelZeroIsATap() async throws {
        Stub.reset { _ in ok(accepted) }
        try await signedIn().reply(QuestionSet(id: "q1", level: 0), answers: [.yesNo("ok", false)])
        XCTAssertEqual(Stub.requests.first?.body?["auth_method"], .string("tap"))
    }

    func testReplyCarriesTheSignatureTheFaceAndTheDeviceProof() async throws {
        Stub.reset { _ in ok(accepted) }
        let c = signedIn()
        try await c.reply(QuestionSet(id: "q1", requireSignature: true), answers: [.yesNo("ok", true)], eSignatureSha256: "sha256:9f2c")
        XCTAssertEqual(Stub.requests.last?.body?["e_signature"], .object(["signature_sha256": .string("sha256:9f2c")]))

        try await c.reply(QuestionSet(id: "q1", requireFace: true), answers: [.yesNo("ok", true)], faceVerificationId: "v1")
        XCTAssertEqual(Stub.requests.last?.body?["face"], .object(["verification_id": .string("v1")]))

        try await c.reply(
            QuestionSet(id: "q1", requireFace: true), answers: [.yesNo("ok", true)], authMethod: .totp, totpCode: "123456", faceFallback: true
        )
        let body = try XCTUnwrap(Stub.requests.last?.body)
        XCTAssertEqual(body["face"], .object(["fallback": .bool(true)]))
        XCTAssertEqual(body["auth_method"], .string("totp"))
        XCTAssertEqual(body["totp_code"], .string("123456"))

        let proof = ReplyDeviceProof(payload: "cGF5", signature: "c2ln")
        try await c.reply(QuestionSet(id: "q1", level: 2), answers: [.yesNo("ok", true)], authMethod: .biometric, deviceProof: proof)
        XCTAssertEqual(Stub.requests.last?.body?["device_proof"], .object(["payload": .string("cGF5"), "signature": .string("c2ln")]))
        XCTAssertEqual(Stub.requests.last?.body?["auth_method"], .string("biometric"))
    }

    func testReactionsCarryThePlatform() async throws {
        Stub.reset { _ in ok(#"{"reactions":[]}"#) }
        let c = NotificClient(tokens: FixedToken(), config: .init(baseURL: "https://api.test", maxRetries: 0, platform: "ios", session: Stub.session()))
        try await c.markOpened(["n1", "n2"])
        let reactions = try XCTUnwrap(Stub.requests.first?.body?["reactions"]?.arrayValue)
        XCTAssertEqual(reactions.count, 2)
        XCTAssertEqual(reactions[0]["kind"], .string("opened"))
        XCTAssertEqual(reactions[0]["notification_id"], .string("n1"))
        XCTAssertEqual(reactions[0]["platform"], .string("ios"))
        XCTAssertNotNil(reactions[0]["tz"])
        XCTAssertEqual(Stub.requests.first?.path, "/v0/reactions")
    }

    func testAcknowledgeIsAnActionReactionThatAlsoReads() async throws {
        Stub.reset { _ in ok(#"{"reactions":[]}"#) }
        let c = NotificClient(tokens: FixedToken(), config: .init(baseURL: "https://api.test", maxRetries: 0, platform: "ios", session: Stub.session()))
        try await c.acknowledge(["n1"])
        let reactions = try XCTUnwrap(Stub.requests.first?.body?["reactions"]?.arrayValue)
        XCTAssertEqual(reactions.map { $0["kind"] }, [.string("opened"), .string("action")])
        XCTAssertEqual(reactions[1]["action"], .string(NotificClient.actionAcknowledged))
        XCTAssertEqual(reactions[1]["notification_id"], .string("n1"))
        XCTAssertEqual(reactions[1]["platform"], .string("ios"))
        // Nothing to send, nothing sent.
        try await c.acknowledge([])
        XCTAssertEqual(Stub.requests.count, 1)
    }

    func testLinkingAWatch() async throws {
        let session = #"{"status":"authenticated","token":"nm_ses_w","token_type":"Bearer","session_id":"s2","expires_at":"2026-12-09T12:00:00Z","user":{"id":"u1","handle":"jimmy"},"device":{"id":"d2","name":"Apple Watch","platform":"ios"}}"#
        var polls = 0
        Stub.reset { r in
            switch r.path {
            case "/v0/devices/link-codes": return ok(#"{"code":"nm_dl_abc","expires_at":"2026-11-09T20:02:00Z"}"#, status: 201)
            case "/v0/devices/link-codes/approve": return ok(#"{"device":{"name":"Apple Watch","platform":"ios"}}"#)
            case "/v0/auth/device-link": return ok(session)
            case "/v0/auth/device-link/start":
                return ok(#"{"user_code":"ABCD-EFGH","poll_token":"nm_dlp_x","expires_at":"2026-11-09T20:02:00Z","interval":5}"#, status: 201)
            case "/v0/auth/device-link/poll":
                polls += 1
                return polls == 1 ? ok(#"{"status":"pending","expires_at":"2026-11-09T20:02:00Z","interval":5}"#, status: 202) : ok(session)
            default: return notFound
            }
        }
        let c = signedIn()
        // The phone asks for a code; the watch exchanges it (without a token) for its own session.
        let code = try await c.createDeviceLinkCode()
        XCTAssertEqual(code.code, "nm_dl_abc")
        XCTAssertFalse(code.description.contains("nm_dl_abc"))
        let watch = DeviceInfo(name: "Apple Watch", platform: "ios")
        let s = try await c.auth.linkDevice(code: " nm_dl_abc ", device: watch)
        XCTAssertEqual(s.token, "nm_ses_w")
        XCTAssertEqual(s.device?.id, "d2")
        let link = Stub.requests[1]
        XCTAssertNil(link.headers["Authorization"])
        XCTAssertEqual(link.body?["code"], .string("nm_dl_abc"))
        XCTAssertEqual(link.body?["device"]?["platform"], .string("ios"))

        // Plan B: the watch shows a code, the phone approves, the watch polls.
        let start = try await c.auth.startDeviceLink(device: watch)
        XCTAssertEqual(start.userCode, "ABCD-EFGH")
        XCTAssertFalse(start.description.contains("nm_dlp_x"))
        let pending = try await c.auth.pollDeviceLink(pollToken: start.pollToken)
        XCTAssertEqual(pending, .pending(expiresAt: "2026-11-09T20:02:00Z", interval: 5))
        let approved = try await c.approveDeviceLink(userCode: " ABCD-EFGH ")
        XCTAssertEqual(approved.name, "Apple Watch")
        XCTAssertEqual(Stub.requests.last?.body?["user_code"], .string("ABCD-EFGH"))
        guard case .linked(let linked) = try await c.auth.pollDeviceLink(pollToken: start.pollToken) else {
            return XCTFail("expected a session")
        }
        XCTAssertEqual(linked.token, "nm_ses_w")
        XCTAssertNil(Stub.requests.last?.headers["Authorization"])
    }

    func testContentIsFetchedFromItsSignedUrl() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/content/c1": return ok(#"{"id":"c1","kind":"html","content_type":"text/html","size_bytes":12,"url":"/v0/content/c1/raw?s=x"}"#)
            case "/v0/content/c1/raw": return Stub.Reply(json: "<p>Hello</p>", headers: ["Content-Type": "text/html"])
            case "/v0/content/big": return ok(#"{"id":"big","size_bytes":99999999,"url":"/v0/content/big/raw"}"#)
            default: return notFound
            }
        }
        let c = signedIn()
        let text = try await c.contentText(id: "c1")
        XCTAssertEqual(text, "<p>Hello</p>")
        // The signed URL is fetched without the session token.
        XCTAssertEqual(Stub.requests.first?.headers["Authorization"], "Bearer nm_ses_test")
        XCTAssertNil(Stub.requests.last?.headers["Authorization"])
        XCTAssertEqual(Stub.requests.last?.query("s"), "x")
        XCTAssertEqual(RichContent(htmlRef: "content:c1").contentId, "c1")
        do {
            _ = try await c.contentText(id: "big")
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.contentTooLarge)
        }
    }

    func testAccountCalls() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/me/2fa": return ok(#"{"enabled":true,"enabled_at":"2026-11-01T10:00:00Z","window_minutes":15}"#)
            default: return ok(#"{"id":"rule1"}"#, status: 201)
            }
        }
        let c = signedIn()
        let tf = try await c.twoFactor()
        XCTAssertTrue(tf.enabled)
        XCTAssertEqual(tf.windowMinutes, 15)
        try await c.muteSource(workspaceHandle: "acme", source: "erp")
        let req = try XCTUnwrap(Stub.requests.last)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.path, "/v0/workspaces/acme/rules")
        XCTAssertEqual(req.body?["name"], .string("Mute erp"))
        XCTAssertEqual(req.body?["action"], .string("suppress"))
        XCTAssertEqual(req.body?["match"], .object(["source": .array([.string("erp")])]))
    }
}

/// The inbox store: sync, cache, decisions, offline replies and the realtime feed.
final class InboxTests: XCTestCase {
    private func n(
        _ id: String, ws: String = "w1", at: String, severity: String = "high", read: Bool = false, qs: String? = nil, extra: String = ""
    ) -> String {
        let q = qs.map { #","question_set_id":"\#($0)""# } ?? ""
        let readAt = read ? #""2026-11-06T10:00:00Z""# : "null"
        return #"{"seq":0,"entity":"notification","id":"\#(id)","op":"upsert","workspace_id":"\#(ws)","data":{"id":"\#(id)","workspace_id":"\#(ws)","created_at":"\#(at)","source":"bot","type":"x","severity":"\#(severity)","status":"active","title":"T \#(id)","summary":"S \#(id)"\#(q),"deliveries":[{"read_at":\#(readAt)}]\#(extra)}}"#
    }

    @MainActor
    func testInboxSyncsPagesFiltersAndAppliesDeletes() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                switch r.query("cursor") {
                case "0":
                    return ok(page([
                        self.n("n1", at: "2026-11-06T10:00:00Z"), self.n("n2", ws: "w2", at: "2026-11-06T11:00:00Z"),
                        self.n("n3", at: "2026-11-06T09:00:00Z", qs: "q1"),
                    ], next: 3, hasMore: true))
                case "3":
                    return ok(page([
                        #"{"seq":4,"entity":"notification","id":"n1","op":"delete","workspace_id":"w1"}"#,
                        self.n("n4", at: "2026-11-06T12:00:00Z", read: true),
                    ], next: 5))
                default:
                    return ok(page([], next: 5))
                }
            case "/v0/question-sets":
                return ok(#"{"question_sets":[{"id":"q2","workspace_id":"w2","title":"Other"},{"id":"q1","workspace_id":"w1","title":"Mine","timeout_at":"2026-11-07T00:00:00Z"}]}"#)
            default:
                return notFound
            }
        }
        let inbox = Inbox(client: signedIn(), workspaceId: "w1")
        await inbox.refresh()
        let s = inbox.state
        XCTAssertNil(s.error)
        XCTAssertFalse(s.loading)
        XCTAssertEqual(s.notifications.map(\.id), ["n4", "n3"])
        XCTAssertEqual(s.questions.map(\.id), ["q1"])
        XCTAssertEqual(s.notificationFor("q1")?.id, "n3")
        // n3 is an open decision (counted as a question) and n4 was read.
        XCTAssertEqual(s.unreadCount, 0)
        XCTAssertEqual(Stub.requests.first { $0.path == "/v0/question-sets" }?.query("status"), "open")

        // Next refresh continues from the cursor instead of starting over.
        await inbox.refresh()
        XCTAssertEqual(requests(to: "/v0/sync").last?.query("cursor"), "5")
    }

    @MainActor
    func testInboxStartsFromTheCacheAndSavesWhatChanged() async throws {
        let cache = MemoryCache(InboxSnapshot(
            cursor: 7,
            notifications: [InboxNotification(id: "old", createdAt: "2026-11-05T10:00:00Z", title: "Old")],
            questions: [QuestionSet(id: "q1", title: "Cached")],
            schema: InboxSnapshot.currentSchema
        ))
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                return ok(page([#"{"seq":8,"entity":"notification","id":"new","op":"upsert","workspace_id":"w1","data":{"id":"new","created_at":"2026-11-06T10:00:00Z","title":"New","deliveries":[{"read_at":null}]}}"#], next: 8))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn(), cache: cache)
        await inbox.restore()
        XCTAssertEqual(inbox.state.notifications.map(\.id), ["old"])
        XCTAssertEqual(inbox.state.questions.map(\.id), ["q1"])
        XCTAssertTrue(Stub.requests.isEmpty)

        await inbox.refresh()
        // Only what changed since the cached cursor is asked for.
        XCTAssertEqual(requests(to: "/v0/sync").map { $0.query("cursor") }, ["7"])
        XCTAssertEqual(inbox.state.notifications.map(\.id), ["new", "old"])
        XCTAssertTrue(inbox.state.questions.isEmpty)

        await inbox.flush()
        let saved = await cache.saved
        let last = try XCTUnwrap(saved.last)
        XCTAssertEqual(last.cursor, 8)
        XCTAssertEqual(Set(last.notifications.map(\.id)), ["new", "old"])
        XCTAssertTrue(last.questions.isEmpty)
        XCTAssertEqual(last.schema, InboxSnapshot.currentSchema)
    }

    @MainActor
    func testADecisionEndedElsewhereLeavesTheCachedInboxWithoutTheNetwork() async throws {
        let cache = MemoryCache(InboxSnapshot(
            cursor: 7,
            notifications: [InboxNotification(id: "n1", createdAt: "2026-11-05T10:00:00Z", title: "Deploy?", questionSetId: "q1")],
            questions: [QuestionSet(id: "q1", title: "Deploy?")],
            schema: InboxSnapshot.currentSchema
        ))
        Stub.reset { _ in notFound }
        let inbox = Inbox(client: signedIn(), cache: cache)
        // Not restored yet (a cold process woken by the phone): the cache must not bring it back later.
        await inbox.questionEnded("q1")
        await inbox.restore()
        XCTAssertTrue(inbox.state.questions.isEmpty)
        XCTAssertEqual(inbox.state.ended["q1"], .answered)
        await inbox.flush()
        let last = await cache.saved.last
        XCTAssertEqual(last?.questions.isEmpty, true)
        XCTAssertTrue(Stub.requests.isEmpty)
    }

    @MainActor
    func testACacheFromAnOlderSdkResyncsOnceFromTheStart() async throws {
        // Saved before source_name existed: no schema in the file.
        let old = try decode(
            InboxSnapshot.self,
            #"{"cursor":40,"notifications":[{"id":"n1","created_at":"2026-11-05T10:00:00Z","source":"erp","title":"PO"},{"id":"gone","created_at":"2026-11-01T10:00:00Z","source":"erp","title":"Pruned"}]}"#
        )
        XCTAssertEqual(old.schema, 0)
        let cache = MemoryCache(old)
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                if r.query("cursor") == "0" {
                    return ok(page([#"{"seq":41,"entity":"notification","id":"n1","op":"upsert","workspace_id":"w1","data":{"id":"n1","created_at":"2026-11-05T10:00:00Z","source":"erp","source_name":"ERP","title":"PO"}}"#], next: 41))
                }
                return ok(page([], next: 41))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            default: return notFound
            }
        }
        let c = signedIn()
        let inbox = Inbox(client: c, cache: cache)
        await inbox.restore()
        // Shown at once, as cached.
        XCTAssertEqual(inbox.state.notifications.map(\.id), ["n1", "gone"])
        await inbox.flush()
        // Offline before the first sync: still saved as old, so the resync stays owed.
        var last = await cache.saved.last
        XCTAssertEqual(last?.schema, 0)

        await inbox.refresh()
        // The whole feed again, from the start, replacing the cache like a new install.
        XCTAssertEqual(requests(to: "/v0/sync").map { $0.query("cursor") }, ["0"])
        XCTAssertEqual(inbox.state.notifications.map(\.id), ["n1"])
        XCTAssertEqual(inbox.state.notifications.first?.sourceName, "ERP")
        await inbox.flush()
        last = await cache.saved.last
        XCTAssertEqual(last?.schema, InboxSnapshot.currentSchema)
        XCTAssertEqual(last?.cursor, 41)

        // Once: the next launch continues from the cursor.
        Stub.seen = []
        let again = Inbox(client: c, cache: cache)
        await again.refresh()
        XCTAssertEqual(requests(to: "/v0/sync").map { $0.query("cursor") }, ["41"])
        XCTAssertEqual(again.state.notifications.first?.sourceName, "ERP")
    }

    @MainActor
    func testInboxAppliesReadsMadeOnAnotherDevice() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                if r.query("cursor") == "0" {
                    return ok(page([#"{"seq":1,"entity":"notification","id":"n1","op":"upsert","workspace_id":"w1","data":{"id":"n1","created_at":"2026-11-06T10:00:00Z","title":"Hi","deliveries":[{"id":"d1","channel":"app","read_at":null}]}}"#], next: 1))
                }
                return ok(page([#"{"seq":2,"entity":"delivery","id":"d1","op":"upsert","workspace_id":"w1","data":{"id":"d1","notification_id":"n1","channel":"app","status":"read","read_at":"2026-11-06T10:05:00Z"}}"#], next: 2))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        XCTAssertEqual(inbox.state.notifications.first?.unread, true)
        await inbox.refresh()
        let n = try XCTUnwrap(inbox.state.notifications.first)
        XCTAssertFalse(n.unread)
        XCTAssertEqual(n.deliveries.map(\.status), ["read"])
    }

    @MainActor
    func testInboxStartsOverWhenTheServerAsksForAReset() async throws {
        var cursors: [String?] = []
        var resetSent = false
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                let cur = r.query("cursor")
                cursors.append(cur)
                if cur == "0" && !resetSent {
                    return ok(page([#"{"seq":1,"entity":"notification","id":"old","op":"upsert","workspace_id":"w1","data":{"id":"old","created_at":"2026-11-06T10:00:00Z","title":"Old"}}"#], next: 10))
                }
                // The server no longer knows cursor 10 (e.g. a restored database).
                if cur == "10" {
                    resetSent = true
                    return ok(page([], next: 0, reset: true))
                }
                return ok(page([#"{"seq":12,"entity":"notification","id":"fresh","op":"upsert","workspace_id":"w1","data":{"id":"fresh","created_at":"2026-11-06T11:00:00Z","title":"Fresh"}}"#], next: 12))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        XCTAssertEqual(inbox.state.notifications.map(\.id), ["old"])
        await inbox.refresh()
        // Cleared and read again from 0 in the same refresh, not stuck re-sending cursor 10.
        XCTAssertEqual(inbox.state.notifications.map(\.id), ["fresh"])
        XCTAssertEqual(cursors, ["0", "10", "0"])
        await inbox.refresh()
        XCTAssertEqual(cursors.last, "12")
    }

    @MainActor
    func testInboxKnowsHowEachDecisionEnded() async throws {
        func n(_ id: String, _ qs: String, _ status: String = "active") -> String {
            #"{"seq":0,"entity":"notification","id":"\#(id)","op":"upsert","workspace_id":"w1","data":{"id":"\#(id)","created_at":"2026-11-06T10:0\#(id):00Z","title":"T","status":"\#(status)","question_set_id":"\#(qs)","deliveries":[{"read_at":null}]}}"#
        }
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                // 1: open; 2: ran out (the feed says so later); 3: closed as expired; 4: older, ended before this inbox kept it.
                if r.query("cursor") == "0" { return ok(page([n("1", "q1"), n("2", "q2"), n("3", "q3", "expired"), n("4", "q4")], next: 4)) }
                return ok(page([#"{"seq":5,"entity":"question_set","id":"q2","op":"upsert","workspace_id":"w1","data":{"id":"q2","status":"timeout"}}"#], next: 5))
            case "/v0/question-sets": return ok(#"{"question_sets":[{"id":"q1","workspace_id":"w1","title":"Open"}]}"#)
            case "/v0/question-sets/q2": return ok(#"{"id":"q2","status":"open"}"#)
            case "/v0/question-sets/q4": return ok(#"{"id":"q4","status":"answered"}"#)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        func end(_ id: String) -> QuestionSetStatus? {
            let s = inbox.state
            return s.notifications.first { $0.id == id }.flatMap(s.decisionEnd)
        }
        XCTAssertNil(end("1"))
        XCTAssertEqual(end("3"), .timeout)
        // Asked once, because nothing said how it ended.
        XCTAssertEqual(end("4"), .answered)
        XCTAssertEqual(requests(to: "/v0/question-sets/q4").count, 1)
        XCTAssertEqual(requests(to: "/v0/question-sets/q3").count, 0)
        // Still waiting for the person: only the open one.
        XCTAssertEqual(inbox.state.notifications.filter { inbox.state.decisionEnd($0) == nil }.map(\.id), ["1"])

        await inbox.refresh()
        XCTAssertEqual(end("2"), .timeout)
        XCTAssertEqual(requests(to: "/v0/question-sets/q4").count, 1)
    }

    @MainActor
    func testInboxReplyPassesTheSignatureOn() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/replies": return ok(accepted)
            case "/v0/sync": return ok(page([], next: 0))
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        try await inbox.reply(QuestionSet(id: "q1", requireSignature: true), answers: [.yesNo("ok", true)], eSignatureSha256: "sha256:abc")
        let body = try XCTUnwrap(requests(to: "/v0/replies").first?.body)
        XCTAssertEqual(body["e_signature"]?["signature_sha256"], .string("sha256:abc"))
    }

    @MainActor
    func testOpeningAndAcknowledgingShowHereAtOnce() async throws {
        var ackFails = false
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                return ok(page([self.n("n1", at: "2026-11-06T10:00:00Z", severity: "critical"), self.n("n2", at: "2026-11-06T09:00:00Z")], next: 2))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            case "/v0/reactions": return ackFails ? ok(#"{"error":{"code":"forbidden"}}"#, status: 403) : ok(#"{"reactions":[]}"#)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        XCTAssertEqual(inbox.state.unreadCount, 2)
        await inbox.markOpened(["n2"])
        XCTAssertEqual(inbox.state.unreadCount, 1)
        XCTAssertEqual(requests(to: "/v0/reactions").count, 1)

        ackFails = true
        do {
            try await inbox.acknowledge(["n1"])
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.status, 403)
        }
        // Evidence first: nothing changes here when the server did not record it.
        XCTAssertNil(inbox.state.notifications.first { $0.id == "n1" }?.acknowledgedAt)

        ackFails = false
        try await inbox.acknowledge(["n1"])
        let n1 = try XCTUnwrap(inbox.state.notifications.first { $0.id == "n1" })
        XCTAssertNotNil(n1.acknowledgedAt)
        XCTAssertFalse(n1.unread)
        XCTAssertEqual(inbox.state.unreadCount, 0)
    }

    // MARK: - Offline replies

    private let openQuestion = #"{"id":"q1","workspace_id":"w1","status":"open","version":2,"level":1,"offline":"allowed","title":"Deploy?","questions":[{"id":"ok","type":"yesno","text":"Deploy?"}],"answerable":true}"#

    @MainActor
    func testRepliesAnsweredOfflineWaitAndGoOnce() async throws {
        var online = true
        var replies: [JSONValue] = []
        Stub.reset { r in
            if !online { return noNetwork }
            switch r.path {
            case "/v0/sync":
                if r.query("cursor") == "0" {
                    return ok(page([self.n("n1", at: "2026-11-06T10:00:00Z", qs: "q1", extra: #","waiting":"decision""#)], next: 1))
                }
                return ok(page([], next: 1))
            case "/v0/question-sets": return ok(replies.isEmpty ? #"{"question_sets":[\#(self.openQuestion)]}"# : #"{"question_sets":[]}"#)
            case "/v0/replies":
                if let b = r.body { replies.append(b) }
                return ok(accepted)
            default: return notFound
            }
        }
        let cache = MemoryCache()
        let inbox = Inbox(client: signedIn(), cache: cache)
        await inbox.refresh()
        let qs = try XCTUnwrap(inbox.state.questions.first)
        let n1 = try XCTUnwrap(inbox.state.notificationFor("q1"))
        XCTAssertTrue(inbox.state.isWaiting(n1))

        online = false
        let outcome = try await inbox.replyOrQueue(qs, answers: [.yesNo("ok", true)])
        guard case .queued(let p) = outcome else { return XCTFail("expected it queued, got \(outcome)") }
        XCTAssertEqual(p.authMethod, .unlock)
        XCTAssertNil(p.rejected)
        var s = inbox.state
        XCTAssertEqual(s.outbox, [p])
        XCTAssertEqual(s.pendingReply(for: "q1"), p)
        // It leaves the open list and "Waiting for you" at once.
        XCTAssertTrue(s.questions.isEmpty)
        XCTAssertFalse(s.isWaiting(n1))

        // Kept with the cache; still offline, a refresh keeps it.
        await inbox.flush()
        let stored = await cache.snap
        XCTAssertEqual(stored?.pendingReplies, [p])
        await inbox.refresh()
        XCTAssertEqual(inbox.state.outbox, [p])
        XCTAssertEqual(inbox.state.error?.code, ErrorCodes.networkError)

        // Back online: it goes once, with the key and the time it was answered.
        online = true
        await inbox.refresh()
        s = inbox.state
        XCTAssertTrue(s.outbox.isEmpty)
        XCTAssertNil(s.error)
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(replies.first?["idempotency_key"], .string(p.idempotencyKey))
        XCTAssertEqual(replies.first?["answered_at"], .string(p.createdAt))
        XCTAssertEqual(replies.first?["auth_method"], .string("unlock"))
        XCTAssertTrue(s.questions.isEmpty)
        await inbox.flushOutbox()
        XCTAssertEqual(replies.count, 1)
    }

    @MainActor
    func testARefusedOfflineReplyStaysToBeShown() async throws {
        var online = true
        Stub.reset { r in
            if !online { return noNetwork }
            switch r.path {
            case "/v0/sync": return ok(page([], next: 1))
            case "/v0/question-sets": return ok(#"{"question_sets":[\#(self.openQuestion)]}"#)
            case "/v0/replies": return ok(#"{"error":{"code":"already_answered"}}"#, status: 409)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        let qs = try XCTUnwrap(inbox.state.questions.first)
        online = false
        _ = try await inbox.replyOrQueue(qs, answers: [.yesNo("ok", false)])
        online = true
        await inbox.flushOutbox()
        XCTAssertEqual(inbox.state.outbox.map(\.rejected), [ErrorCodes.alreadyAnswered])
        // Refused, so it counts as open again until the list says otherwise.
        await inbox.refresh()
        XCTAssertEqual(inbox.state.questions.map(\.id), ["q1"])
        XCTAssertEqual(requests(to: "/v0/replies").count, 2)
        inbox.dismissRejected("q1")
        XCTAssertTrue(inbox.state.outbox.isEmpty)
    }

    @MainActor
    func testWhatMayNotWaitOfflineFailsAtOnce() async throws {
        Stub.reset { _ in noNetwork }
        let inbox = Inbox(client: signedIn())
        let cases: [(QuestionSet, String?)] = [
            (QuestionSet(id: "a", level: 3), nil),
            (QuestionSet(id: "b", offline: .denied), nil),
            (QuestionSet(id: "c", level: 2), "123456"),
            (QuestionSet(id: "d", requireFace: true), nil),
        ]
        for (qs, totp) in cases {
            do {
                _ = try await inbox.replyOrQueue(qs, answers: [.yesNo("ok", true)], authMethod: totp == nil ? nil : .totp, totpCode: totp)
                XCTFail("\(qs.id): expected an error")
            } catch let e as NotificMeError {
                XCTAssertEqual(e.code, ErrorCodes.networkError, qs.id)
            }
        }
        XCTAssertTrue(inbox.state.outbox.isEmpty)
        // Any answer from the server is not "offline": it throws too.
        Stub.reset { _ in ok(#"{"error":{"code":"expired"}}"#, status: 410) }
        do {
            _ = try await inbox.replyOrQueue(QuestionSet(id: "e"), answers: [.yesNo("ok", true)])
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.status, 410)
        }
        XCTAssertTrue(inbox.state.outbox.isEmpty)
    }

    // MARK: - Realtime

    @MainActor
    func testTheRealtimeFeedKeepsItLive() async throws {
        var online = true
        var delivered = false
        var replies = 0
        Stub.reset { r in
            if !online { return noNetwork }
            switch r.path {
            case "/v0/sync":
                if r.query("cursor") == "0" { return ok(page([self.n("n1", at: "2026-11-06T10:00:00Z")], next: 3)) }
                if delivered && r.query("cursor") == "3" {
                    return ok(page([self.n("n2", at: "2026-11-06T11:00:00Z", qs: "q2")], next: 4))
                }
                return ok(page([], next: r.query("cursor").flatMap { Int64($0) } ?? 0))
            case "/v0/question-sets":
                return ok(delivered ? #"{"question_sets":[{"id":"q2","workspace_id":"w1","title":"New","offline":"allowed"}]}"# : #"{"question_sets":[]}"#)
            case "/v0/replies":
                replies += 1
                return ok(accepted)
            default:
                return notFound
            }
        }
        var continuation: AsyncThrowingStream<RealtimeEvent, Error>.Continuation?
        let stream = AsyncThrowingStream<RealtimeEvent, Error> { continuation = $0 }
        var readCursor: (@Sendable () async -> Int64)?
        let inbox = Inbox(client: signedIn())
        inbox.realtimeSource = { cursor in
            readCursor = cursor
            return stream
        }
        var envelopes: [String] = []
        let sub = inbox.envelopeChanges.sink { envelopes.append($0) }
        defer { sub.cancel() }

        inbox.start()
        await eventually("the first sync") { readCursor != nil }
        XCTAssertEqual(inbox.state.connection, .connecting)
        XCTAssertFalse(inbox.state.loading)
        XCTAssertEqual(inbox.state.notifications.map(\.id), ["n1"])
        let cursorNow = await readCursor?()
        XCTAssertEqual(cursorNow, 3)

        let cont = try XCTUnwrap(continuation)
        cont.yield(.connected(userId: "u1", sessionId: "s1", deviceId: nil))
        cont.yield(.ready(cursor: 3))
        await eventually("live") { inbox.state.connection == .live }

        // A new delivery: what changed is read, and the questions too when it asks one.
        delivered = true
        cont.yield(.delivered(Delivery(id: "d2", notificationId: "n2", questionSetId: "q2", seq: 4)))
        await eventually("the delivery") { inbox.state.questions.map(\.id) == ["q2"] }
        XCTAssertEqual(inbox.state.notifications.map(\.id), ["n2", "n1"])

        cont.yield(.envelopeChanged(envelopeId: "e1"))
        await eventually("the envelope") { envelopes == ["e1"] }

        // Answered while the connection drops: it goes when the feed is back.
        cont.yield(.disconnected(reason: "lost", retryInMillis: 1000))
        await eventually("reconnecting") { inbox.state.connection == .connecting }
        online = false
        let qs = try XCTUnwrap(inbox.state.questions.first)
        guard case .queued = try await inbox.replyOrQueue(qs, answers: [.yesNo("ok", true)]) else { return XCTFail("expected it queued") }
        online = true
        cont.yield(.ready(cursor: 4))
        await eventually("the outbox to go") { inbox.state.outbox.isEmpty && inbox.state.connection == .live }
        XCTAssertEqual(replies, 1)

        // The session ended: offline, with the error to show.
        cont.finish(throwing: NotificMeError(code: ErrorCodes.unauthorized, message: "The session ended"))
        await eventually("offline") { inbox.state.connection == .offline }
        XCTAssertEqual(inbox.state.error?.code, ErrorCodes.unauthorized)
        inbox.stop()
    }

    @MainActor
    func testStopEndsTheFeed() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/sync": return ok(page([], next: 1))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            default: return notFound
            }
        }
        let ended = Locked(false)
        var started = 0
        let inbox = Inbox(client: signedIn())
        inbox.realtimeSource = { _ in
            started += 1
            return AsyncThrowingStream { c in
                c.yield(.ready(cursor: 1))
                c.onTermination = { _ in ended.value = true }
            }
        }
        inbox.start()
        inbox.start()
        await eventually("live") { inbox.state.connection == .live }
        inbox.stop()
        XCTAssertEqual(inbox.state.connection, .offline)
        await eventually("the feed to end") { ended.value }
        XCTAssertEqual(started, 1)
        // Started again, it goes on.
        inbox.start()
        await eventually("live again") { inbox.state.connection == .live }
        XCTAssertEqual(started, 2)
        inbox.stop()
    }
}
