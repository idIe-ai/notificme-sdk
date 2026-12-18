import XCTest
@testable import NotificMe

private let result = #"{"applied":180,"unchanged":2,"waiting":3,"waiting_by_reason":{"decision":2,"ack":1},"kept_pinned":1,"not_found":["x"],"complete":true}"#

/// A notification of the feed, created at 10:0[id].
private func notif(_ id: String, source: String = "loja", type: String = "pedido", extra: String = "") -> String {
    #"{"seq":0,"entity":"notification","id":"\#(id)","op":"upsert","workspace_id":"w1","data":{"id":"\#(id)","workspace_id":"w1","created_at":"2026-11-11T10:0\#(id):00Z","source":"\#(source)","type":"\#(type)","status":"active","deliveries":[{"read_at":null}]\#(extra)}}"#
}

private func mark(_ id: String, _ fields: String) -> String {
    #"{"seq":0,"entity":"inbox_mark","id":"\#(id)","op":"upsert","workspace_id":"w1","data":{"notification_id":"\#(id)","workspace_id":"w1",\#(fields),"auto_archived":false}}"#
}

/// The organized inbox (docs/27): marks and rules on the server, never evidence.
final class InboxMarksTests: XCTestCase {
    func testMarkInboxSendsIdsAndOnlyTheChangedMarks() async throws {
        Stub.reset { _ in ok(result) }
        let r = try await signedIn().markInbox(["n1", "n2", "n1"], InboxMarkChange(archived: true))
        XCTAssertEqual(r.applied, 180)
        XCTAssertEqual(r.waitingFor(.decision), 2)
        XCTAssertEqual(r.waitingFor(.ack), 1)
        XCTAssertEqual(r.waitingFor(.alert), 0)
        XCTAssertEqual(r.notFound, ["x"])
        XCTAssertEqual(Stub.requests.count, 1)
        let req = try XCTUnwrap(Stub.requests.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.url.absoluteString, "https://api.test/v0/me/inbox/marks")
        let body = try XCTUnwrap(req.body)
        XCTAssertEqual(body["ids"], .array([.string("n1"), .string("n2")]))
        XCTAssertEqual(body["archived"], .bool(true))
        XCTAssertNil(body["seen"])
        XCTAssertNil(body["pinned"])
        // Never a reaction: tidying the inbox is not reading it.
        XCTAssertTrue(requests(to: "/v0/reactions").isEmpty)
    }

    func testMarkInboxAllSendsTheCursorAsText() async throws {
        Stub.reset { _ in ok(result) }
        try await signedIn().markInboxAll(untilCursor: 9_007_199_254_740_993, InboxMarkChange(seen: true), workspaceId: "w1", source: "loja")
        let body = try XCTUnwrap(Stub.requests.first?.body)
        let all = try XCTUnwrap(body["all"])
        XCTAssertEqual(all["until_cursor"], .string("9007199254740993"))
        XCTAssertEqual(all["workspace_id"], .string("w1"))
        XCTAssertEqual(all["source"], .string("loja"))
        XCTAssertNil(all["type"])
        XCTAssertEqual(body["seen"], .bool(true))
    }

    func testAChangeNeedsSomething() {
        XCTAssertThrowsError(try InboxMarkChange().check())
        XCTAssertTrue(InboxMarkChange().isEmpty)
        XCTAssertNoThrow(try InboxMarkChange(pinned: false).check())
    }

    func testRulesRoundTrip() async throws {
        let rule = #"{"id":"r1","workspace_id":"w1","source":"loja","type":null,"group":true,"mute":true,"auto_archive_after":null,"created_at":"2026-11-11T12:00:00Z","updated_at":"2026-11-11T12:00:00Z"}"#
        Stub.reset { r in
            switch r.method {
            case "GET": return ok(#"{"rules":[\#(rule)]}"#)
            case "DELETE": return ok("", status: 204)
            default: return ok(rule)
            }
        }
        let c = signedIn()
        let list = try await c.inboxRules(workspaceId: "w1")
        XCTAssertEqual(Stub.requests.last?.query("workspace_id"), "w1")
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(list[0].mute)
        XCTAssertNil(list[0].type)
        XCTAssertNil(list[0].autoArchiveAfter)

        try await c.saveInboxRule(workspaceId: "w1", source: "loja", mute: true, autoArchiveAfter: 24)
        var body = try XCTUnwrap(Stub.requests.last?.body)
        XCTAssertEqual(body["source"], .string("loja"))
        XCTAssertEqual(body["auto_archive_after"], .number(24))
        XCTAssertNil(body["group"])
        XCTAssertNil(body["type"])

        try await c.updateInboxRule(id: "r1", clearAutoArchive: true)
        XCTAssertEqual(Stub.requests.last?.method, "PATCH")
        XCTAssertEqual(Stub.requests.last?.path, "/v0/me/inbox/rules/r1")
        body = try XCTUnwrap(Stub.requests.last?.body)
        XCTAssertEqual(body["auto_archive_after"], .null)

        try await c.deleteInboxRule(id: "r1")
        XCTAssertEqual(Stub.requests.last?.method, "DELETE")
    }

    @MainActor
    func testInboxKeepsMarksRulesAndWaiting() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                if r.query("cursor") == "0" {
                    return ok(page([
                        notif("1"),
                        notif("2", extra: #","waiting":"ack""#),
                        notif("3", extra: #","waiting":"something-new""#),
                        notif("4", source: "erp", type: "deploy"),
                        mark("1", #""seen_at":"2026-11-11T11:00:00Z","archived_at":null,"pinned_at":null"#),
                        mark("4", #""seen_at":null,"archived_at":"2026-11-11T11:00:00Z","pinned_at":"2026-11-11T11:00:00Z""#),
                        #"{"seq":0,"entity":"inbox_rule","id":"r1","op":"upsert","workspace_id":"w1","data":{"id":"r1","workspace_id":"w1","source":"loja","type":null,"group":false,"mute":true,"auto_archive_after":12}}"#,
                        #"{"seq":0,"entity":"inbox_rule","id":"r2","op":"upsert","workspace_id":"w1","data":{"id":"r2","workspace_id":"w1","source":"loja","type":"pedido","group":true,"mute":false,"auto_archive_after":null}}"#,
                        #"{"seq":0,"entity":"some_future_entity","id":"z","op":"upsert","workspace_id":"w1","data":{}}"#,
                    ], next: 10))
                }
                return ok(page([
                    #"{"seq":11,"entity":"inbox_mark","id":"4","op":"delete","workspace_id":"w1"}"#,
                    #"{"seq":12,"entity":"inbox_rule","id":"r2","op":"delete","workspace_id":"w1","data":{"id":"r2","workspace_id":"w1"}}"#,
                ], next: 12))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            case "/v0/me/inbox/marks": return ok(result)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        var s = inbox.state
        XCTAssertNil(s.error)
        let byId = Dictionary(uniqueKeysWithValues: s.notifications.map { ($0.id, $0) })
        let n1 = try XCTUnwrap(byId["1"]), n2 = try XCTUnwrap(byId["2"]), n3 = try XCTUnwrap(byId["3"]), n4 = try XCTUnwrap(byId["4"])
        XCTAssertEqual(n2.waiting, .ack)
        XCTAssertNil(n3.waiting) // unknown reason from a newer server: not waiting
        XCTAssertTrue(s.isWaiting(n2))
        XCTAssertEqual(s.waitingItems.map(\.id), ["2"])
        // Seen is not unread; archived is out of the count.
        XCTAssertFalse(s.isUnread(n1))
        XCTAssertTrue(s.isArchived(n4))
        XCTAssertTrue(s.isPinned(n4))
        XCTAssertEqual(s.unreadCount, 2)
        // The type rule wins over the service rule.
        XCTAssertEqual(s.ruleFor(n1)?.id, "r2")
        XCTAssertNil(s.ruleFor(n4))

        await inbox.refresh()
        s = inbox.state
        XCTAssertFalse(s.isArchived(try XCTUnwrap(s.notifications.first { $0.id == "4" })))
        XCTAssertEqual(s.rules.map(\.id), ["r1"])
        XCTAssertEqual(s.ruleFor(try XCTUnwrap(s.notifications.first { $0.id == "1" }))?.id, "r1")

        // "Mark all as seen" goes up to the cursor this inbox has, never as reactions.
        try await inbox.markAll(InboxMarkChange(seen: true))
        let all = try XCTUnwrap(requests(to: "/v0/me/inbox/marks").last?.body?["all"])
        XCTAssertEqual(all["until_cursor"], .string("12"))
        XCTAssertTrue(requests(to: "/v0/reactions").isEmpty)
    }

    func testAnOlderCacheResyncsForTheNewFields() throws {
        XCTAssertGreaterThanOrEqual(InboxSnapshot.currentSchema, 4)
        let snap = try decode(InboxSnapshot.self, #"{"cursor":5,"schema":3}"#)
        XCTAssertTrue(snap.marks.isEmpty && snap.rules.isEmpty)
        XCTAssertEqual(snap.cursor, 5)
        XCTAssertEqual(snap.schema, 3)
    }

    func testTheGatewayAnnouncesInboxChanges() {
        XCTAssertEqual(Realtime.parse(#"{"type":"inbox_changed"}"#), .inboxChanged)
    }

    @MainActor
    func testMarksMadeOfflineShowAtOnceWaitAndGoInOrder() async throws {
        var online = true
        var sent: [JSONValue] = []
        Stub.reset { r in
            if !online { return noNetwork }
            switch r.path {
            case "/v0/sync":
                if r.query("cursor") == "0" {
                    return ok(page([notif("1"), notif("2", extra: #","waiting":"decision""#), notif("3")], next: 5))
                }
                // After "archive all", the feed brings the server's real marks.
                if sent.count == 2 {
                    return ok(page([#"{"seq":6,"entity":"inbox_mark","id":"1","op":"upsert","workspace_id":"w1","data":{"notification_id":"1","workspace_id":"w1","archived_at":"2026-11-11T12:00:00Z"}}"#], next: 6))
                }
                return ok(page([], next: 5))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            case "/v0/me/inbox/marks":
                if let b = r.body { sent.append(b) }
                return ok(#"{"applied":2,"unchanged":0,"waiting":1,"waiting_by_reason":{"decision":1},"kept_pinned":0,"complete":true}"#)
            default: return notFound
            }
        }
        let c = signedIn()
        let cache = MemoryCache()
        let inbox = Inbox(client: c, cache: cache)
        await inbox.refresh()

        online = false
        let pin = try await inbox.mark(["3"], InboxMarkChange(pinned: true))
        XCTAssertTrue(pin.queued)
        let r = try await inbox.markAll(InboxMarkChange(archived: true))
        XCTAssertTrue(r.queued)
        // The waiting decision stays, the pinned one stays ("archive all"), the other goes.
        XCTAssertEqual(r.applied, 1)
        XCTAssertEqual(r.waitingFor(.decision), 1)
        XCTAssertEqual(r.keptPinned, 1)
        var s = inbox.state
        XCTAssertEqual(s.queuedMarks, 2)
        let byId = Dictionary(uniqueKeysWithValues: s.notifications.map { ($0.id, $0) })
        XCTAssertTrue(s.isArchived(try XCTUnwrap(byId["1"])))
        XCTAssertFalse(s.isArchived(try XCTUnwrap(byId["2"])))
        XCTAssertFalse(s.isArchived(try XCTUnwrap(byId["3"])))
        XCTAssertTrue(s.isPinned(try XCTUnwrap(byId["3"])))
        XCTAssertTrue(sent.isEmpty)

        // Kept with the cache: a new process sends them too.
        await inbox.flush()
        let stored = await cache.snap
        XCTAssertEqual(stored?.pendingMarks.count, 2)
        let again = Inbox(client: c, cache: cache)
        await again.restore()
        XCTAssertEqual(again.state.queuedMarks, 2)
        XCTAssertTrue(again.state.isArchived(try XCTUnwrap(again.state.notifications.first { $0.id == "1" })))

        online = true
        await again.refresh()
        s = again.state
        XCTAssertEqual(s.queuedMarks, 0)
        XCTAssertEqual(sent.count, 2)
        // In the order they were made: the pin first, then "archive all" up to the cursor of then.
        XCTAssertEqual(sent[0]["ids"], .array([.string("3")]))
        XCTAssertEqual(sent[1]["all"]?["until_cursor"], .string("5"))
        // What the server marked comes with the feed.
        XCTAssertTrue(s.isArchived(try XCTUnwrap(s.notifications.first { $0.id == "1" })))
        XCTAssertTrue(requests(to: "/v0/reactions").isEmpty)
    }

    @MainActor
    func testARefusedMarkIsUndone() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/sync": return ok(page([notif("1", type: "x")], next: 5))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            case "/v0/me/inbox/marks": return ok(#"{"error":{"code":"validation_failed","message":"no"}}"#, status: 422)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        do {
            try await inbox.mark(["1"], InboxMarkChange(seen: true))
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.status, 422)
        }
        let s = inbox.state
        XCTAssertEqual(s.queuedMarks, 0)
        XCTAssertTrue(s.isUnread(try XCTUnwrap(s.notifications.first)))
    }

    @MainActor
    func testMarkAllGoesOnFromNextAfterAndAddsTheRoundsUp() async throws {
        var sent: [JSONValue] = []
        Stub.reset { r in
            switch r.path {
            case "/v0/sync": return ok(page([notif("1")], next: 5))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            case "/v0/me/inbox/marks":
                if let b = r.body { sent.append(b) }
                if sent.count == 1 {
                    return ok(#"{"applied":1000,"unchanged":2,"waiting":1,"waiting_by_reason":{"decision":1},"kept_pinned":0,"complete":false,"next_after":"7000"}"#)
                }
                return ok(#"{"applied":10,"unchanged":1,"waiting":2,"waiting_by_reason":{"decision":2},"kept_pinned":0,"complete":true}"#)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        let r = try await inbox.markAll(InboxMarkChange(seen: true))
        XCTAssertEqual(sent.count, 2)
        XCTAssertNil(sent[0]["all"]?["after"])
        XCTAssertEqual(sent[1]["all"]?["after"], .string("7000"))
        // Rounds that do not overlap: everything adds up once.
        XCTAssertEqual(r.applied, 1010)
        XCTAssertEqual(r.unchanged, 3)
        XCTAssertEqual(r.waitingFor(.decision), 3)
        XCTAssertTrue(r.complete)
    }

    @MainActor
    func testMarkAllWithoutNextAfterDoesNotInflateTheWaitingCount() async throws {
        var calls = 0
        Stub.reset { r in
            switch r.path {
            case "/v0/sync": return ok(page([notif("1")], next: 5))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            case "/v0/me/inbox/marks":
                calls += 1
                return ok(#"{"applied":5,"unchanged":2,"waiting":3,"waiting_by_reason":{"decision":3},"kept_pinned":1,"complete":\#(calls >= 3)}"#)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        let r = try await inbox.markAll(InboxMarkChange(archived: true))
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(r.applied, 15)
        XCTAssertEqual(r.waiting, 3)
        XCTAssertEqual(r.waitingFor(.decision), 3)
        XCTAssertEqual(r.keptPinned, 1)
        XCTAssertEqual(r.unchanged, 2)
    }

    @MainActor
    func testTheLocalGuessOfAllIsNotKeptOverTheServersMarks() async throws {
        var marked = false
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                if r.query("cursor") == "0" { return ok(page([notif("1"), notif("2")], next: 5)) }
                // The server reached only "1" ("2" was past its horizon or cursor).
                if marked {
                    return ok(page([#"{"seq":6,"entity":"inbox_mark","id":"1","op":"upsert","workspace_id":"w1","data":{"notification_id":"1","workspace_id":"w1","seen_at":"2026-11-11T12:00:00Z"}}"#], next: 6))
                }
                return ok(page([], next: 5))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            case "/v0/me/inbox/marks":
                marked = true
                return ok(#"{"applied":1,"unchanged":0,"waiting":0,"waiting_by_reason":{},"kept_pinned":0,"complete":true}"#)
            default: return notFound
            }
        }
        let cache = MemoryCache()
        let inbox = Inbox(client: signedIn(), cache: cache)
        await inbox.refresh()
        try await inbox.markAll(InboxMarkChange(seen: true))
        let s = inbox.state
        let byId = Dictionary(uniqueKeysWithValues: s.notifications.map { ($0.id, $0) })
        XCTAssertFalse(s.isUnread(try XCTUnwrap(byId["1"])))
        // Not reached by the server: unread here too, as on the other devices.
        XCTAssertTrue(s.isUnread(try XCTUnwrap(byId["2"])))
        await inbox.flush()
        let stored = await cache.snap
        XCTAssertEqual(stored?.marks.map(\.notificationId), ["1"])
    }

    @MainActor
    func testRulesComeBackAfterAReset() async throws {
        let rule = #"{"id":"r1","workspace_id":"w1","source":"loja","type":null,"group":true,"mute":true,"auto_archive_after":null}"#
        var reset = false
        var ruleLoads = 0
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                if reset && r.query("cursor") != "0" { return ok(page([], next: 0, reset: true)) }
                return ok(page([notif("1")], next: 5))
            case "/v0/question-sets": return ok(#"{"question_sets":[]}"#)
            case "/v0/me/inbox/rules":
                ruleLoads += 1
                return ok(#"{"rules":[\#(rule)]}"#)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        try await inbox.reloadRules()
        XCTAssertEqual(inbox.state.rules.count, 1)
        reset = true
        await inbox.refresh()
        // The reset cleared them; the inbox loads them again by itself.
        XCTAssertEqual(ruleLoads, 2)
        XCTAssertEqual(inbox.state.rules.map(\.id), ["r1"])
    }

    func testPendingMarksSurviveTheCache() throws {
        let p = PendingInboxMark.of([], untilCursor: 9_007_199_254_740_993, source: "loja", type: nil, change: InboxMarkChange(archived: true))
        let back = try Wire.decoder().decode(PendingInboxMark.self, from: Wire.encoder().encode(p))
        XCTAssertEqual(back, p)
    }
}
