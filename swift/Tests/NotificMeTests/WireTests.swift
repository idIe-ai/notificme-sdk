import XCTest
@testable import NotificMe

final class WireTests: XCTestCase {
    func testUnknownBlockIsKeptAsIs() throws {
        let json = #"{"blocks":[{"type":"map","lat":-23.5,"lng":-46.6},{"type":"text","text":"hi"}]}"#
        let card = try decode(Card.self, json)
        guard case .unknown(let type, _) = card.blocks[0] else { return XCTFail("expected an unknown block") }
        XCTAssertEqual(type, "map")
        XCTAssertEqual(card.blocks[1], .text(.init(text: "hi")))
        // Round trip keeps the unknown block untouched.
        XCTAssertEqual(try tree(card)["blocks"], try decode(JSONValue.self, json)["blocks"])
    }

    func testKnownBlockWithBadFieldsDoesNotBreakTheCard() throws {
        let card = try decode(Card.self, #"{"blocks":[{"type":"metric","label":"x"}]}"#)
        XCTAssertEqual(card.blocks.count, 1)
        guard case .unknown(let type, _) = card.blocks[0] else { return XCTFail("expected an unknown block") }
        XCTAssertEqual(type, "metric")
    }

    func testBlocksAreWrittenWithTheirType() throws {
        let blocks: [Block] = [.options(.init(questionId: "ok")), .progress(.init(value: 0.5))]
        XCTAssertEqual(
            try tree(blocks),
            try decode(JSONValue.self, #"[{"type":"options","question_id":"ok"},{"type":"progress","value":0.5,"steps":[]}]"#)
        )
        XCTAssertEqual(blocks.map(\.type), ["options", "progress"])
    }

    func testInputBlockDecodes() throws {
        let card = try decode(Card.self, #"{"blocks":[{"type":"input","question_id":"note"}]}"#)
        XCTAssertEqual(card.blocks, [.input(.init(questionId: "note"))])
    }

    func testUnknownEnumValuesFallBack() throws {
        XCTAssertEqual(try decode(Question.self, #"{"id":"a","type":"signature","text":"Sign"}"#).type, .unknown)
        XCTAssertEqual(try decode(InboxNotification.self, #"{"id":"1","severity":"apocalyptic"}"#).severity, .info)
        XCTAssertNil(try decode(AnsweredBy.self, #"{"identity":"a@b.c","auth_method":"passkey"}"#).authMethod)
        XCTAssertEqual(try decode(AnsweredBy.self, #"{"identity":"a@b.c","auth_method":"delegated"}"#).authMethod, .delegated)
        // As in the Kotlin client, an unknown status of a question set falls back to its default.
        XCTAssertEqual(try decode(QuestionSet.self, #"{"id":"q","status":"archived_forever"}"#).status, .open)
        XCTAssertEqual(try decode(QuestionSetStatus.self, #""archived_forever""#), .unknown)
        let change = try decode(SyncChange.self, #"{"seq":1,"entity":"some_future_entity","id":"z","op":"upsert","workspace_id":"w"}"#)
        XCTAssertEqual(change.entity, .unknown)
    }

    func testAnswersFollowTheServerRules() throws {
        func enc(_ a: Answer) throws -> JSONValue { try tree(a) }
        func json(_ s: String) throws -> JSONValue { try decode(JSONValue.self, s) }
        XCTAssertEqual(try enc(.yesNo("ok", true)), try json(#"{"question_id":"ok","value":true}"#))
        XCTAssertEqual(try enc(.choice("s", "Dell")), try json(#"{"question_id":"s","value":"Dell"}"#))
        XCTAssertEqual(try enc(.other("s", " HP ")), try json(#"{"question_id":"s","free_text":"HP"}"#))
        XCTAssertEqual(try enc(.choices("m", ["a", "b", "a"], other: "c")), try json(#"{"question_id":"m","value":["a","b"],"free_text":"c"}"#))
        XCTAssertEqual(try enc(.choices("m", ["a"], other: "  ")), try json(#"{"question_id":"m","value":["a"]}"#))
        XCTAssertEqual(try enc(.text("t", "ship it ")), try json(#"{"question_id":"t","free_text":"ship it"}"#))
        XCTAssertEqual(try enc(.number("n", 12)), try json(#"{"question_id":"n","value":12}"#))
        XCTAssertEqual(try enc(.date("d", "2026-11-30")), try json(#"{"question_id":"d","value":"2026-11-30"}"#))
        // Written compactly too: no nulls for what is missing.
        let text = String(decoding: try Wire.encoder().encode(Answer.yesNo("ok", true)), as: UTF8.self)
        XCTAssertEqual(text, #"{"question_id":"ok","value":true}"#)
    }

    func testNotificationHeadline() {
        let weak = InboxNotification(id: "1", source: "dokploy", title: "dokploy", summary: "api-v2 died")
        XCTAssertEqual(weak.headline, "api-v2 died")
        XCTAssertEqual(weak.subtitle, "")
        let strong = InboxNotification(id: "2", source: "dokploy", title: "Container died", summary: "api-v2 died")
        XCTAssertEqual(strong.headline, "Container died")
        XCTAssertEqual(strong.subtitle, "api-v2 died")
        XCTAssertTrue(InboxNotification(id: "3", deliveries: [DeliveryState(readAt: nil)]).unread)
    }

    func testWhatAsksForAck() {
        var critical = InboxNotification(id: "c", severity: .critical)
        XCTAssertTrue(critical.asksForAck)
        critical.acknowledgedAt = "2026-11-09T19:00:00Z"
        XCTAssertFalse(critical.asksForAck)
        XCTAssertFalse(InboxNotification(id: "c", severity: .critical, closedAt: "2026-11-09T19:00:00Z").asksForAck)
        XCTAssertFalse(InboxNotification(id: "c", severity: .critical, questionSetId: "q").asksForAck)
        XCTAssertFalse(InboxNotification(id: "h", severity: .high).asksForAck)
        XCTAssertTrue(InboxNotification(id: "m", type: InboxNotification.typeMessage).asksForAck)
    }

    func testNotificationCarriesTheServiceAndMirror() throws {
        let n = try decode(
            InboxNotification.self,
            #"{"id":"n1","source":"erp","source_name":"ERP","source_icon_url":"/v0/icons/erp.png","version":"2","content":{"summary":"s","mirror":{"kind":"chat"}}}"#
        )
        XCTAssertEqual(n.sourceName, "ERP")
        XCTAssertEqual(n.sourceIconUrl, "/v0/icons/erp.png")
        XCTAssertEqual(n.version, 2)
        XCTAssertEqual(n.content?.mirror?["kind"], .string("chat"))
        XCTAssertNil(try decode(InboxNotification.self, #"{"id":"n1","content":{"mirror":null}}"#).content?.mirror)
    }

    func testRealtimeMessages() throws {
        guard case .connected(let user, let session, let device)? = Realtime.parse(#"{"type":"hello","user_id":"u","session_id":"s","heartbeat_ms":25000}"#) else {
            return XCTFail("expected hello")
        }
        XCTAssertEqual([user, session], ["u", "s"])
        XCTAssertNil(device)
        guard case .changes(let page)? = Realtime.parse(#"{"type":"sync","changes":[{"seq":3,"entity":"notification","id":"n1","op":"upsert","workspace_id":"w"}],"next_cursor":3,"has_more":false,"reset":false}"#) else {
            return XCTFail("expected a sync page")
        }
        XCTAssertEqual(page.nextCursor, 3)
        XCTAssertEqual(Realtime.parse(#"{"type":"ready","cursor":7}"#), .ready(cursor: 7))
        guard case .delivered(let d)? = Realtime.parse(#"{"type":"delivery","seq":8,"delivery":{"id":"d1","created_at":"2026-11-06T10:00:00Z","notification_id":"n1","question_set_id":"q1","seq":8,"severity":"high","summary":"x"}}"#) else {
            return XCTFail("expected a delivery")
        }
        XCTAssertEqual(d.questionSetId, "q1")
        XCTAssertEqual(d.severity, .high)
        XCTAssertEqual(Realtime.parse(#"{"type":"error","code":"bad","message":"nope"}"#), .serverError(code: "bad", message: "nope"))
        XCTAssertEqual(Realtime.parse(#"{"type":"envelope_changed","envelope_id":"e1"}"#), .envelopeChanged(envelopeId: "e1"))
        XCTAssertNil(Realtime.parse(#"{"type":"envelope_changed","envelope_id":" "}"#))
        XCTAssertNil(Realtime.parse(#"{"type":"pong"}"#))
        XCTAssertNil(Realtime.parse("not json"))
    }

    func testRealtimeAcksDeliveriesAndBacksOff() throws {
        let ack = try decode(JSONValue.self, Realtime.ack(Delivery(id: "d1", createdAt: "2026-11-06T10:00:00Z")))
        XCTAssertEqual(ack, .object(["type": .string("ack"), "id": .string("d1"), "created_at": .string("2026-11-06T10:00:00Z"), "state": .string("delivered")]))

        XCTAssertEqual(try Realtime(client: client("https://api.test/")).wsURL(42).absoluteString, "wss://api.test/v0/ws?cursor=42")
        XCTAssertEqual(try Realtime(client: client("http://localhost:8080")).wsURL(0).absoluteString, "ws://localhost:8080/v0/ws?cursor=0")

        for attempt in 0..<10 {
            let wait = Realtime.backoff(attempt, tooMany: false)
            let cap = min(Int64(1_000) << Int64(min(attempt, 6)), 60_000)
            XCTAssertTrue((cap / 2...cap).contains(wait), "attempt \(attempt): \(wait)")
        }
        // Told to slow down: never sooner than 15 s.
        XCTAssertGreaterThanOrEqual(Realtime.backoff(0, tooMany: true), 15_000)
        XCTAssertLessThanOrEqual(Realtime.backoff(9, tooMany: true), 60_000)
    }

    func testQuestionSetsSayWhenTheyAskForASignatureOrAFace() throws {
        XCTAssertTrue(try decode(QuestionSet.self, #"{"id":"q","require_signature":true}"#).requireSignature)
        XCTAssertFalse(try decode(QuestionSet.self, #"{"id":"q"}"#).requireSignature)
        XCTAssertTrue(try decode(QuestionSet.self, #"{"id":"q","require_face":true}"#).requireFace)
        XCTAssertFalse(try decode(QuestionSet.self, #"{"id":"q"}"#).requireFace)
    }

    func testDeletedAccountsAreMarked() throws {
        // Votes (always "Deleted account" in English, the same view goes to the sync).
        let view = try decode(
            DecisionView.self,
            #"""
            {"rule":"quorum","required":2,"votes":[{"user_id":"u9","handle":null,"display_name":"Deleted account","approve":true,"at":"2026-11-11T12:00:00Z","account_deleted":true}],
             "decided_by":{"user_id":"u1","handle":"ana","display_name":"Ana","approve":true}}
            """#
        )
        XCTAssertTrue(view.votes.first?.accountDeleted == true)
        XCTAssertEqual(view.votes.first?.mention, "Deleted account")
        XCTAssertEqual(view.decidedBy?.accountDeleted, false)

        // The question set says who answered is gone, but the signed reply keeps the identity untouched.
        let raw = #"{"question_set_id":"q","status":"answered","answers":[],"answered_by":{"identity":"rafa@acme.com","level_used":1,"auth_method":"unlock"},"signature":{"alg":"Ed25519","value":"x"}}"#
        let qs = try decode(QuestionSet.self, #"{"id":"q","status":"answered","answered_by_deleted":true,"reply":\#(raw)}"#)
        XCTAssertTrue(qs.answeredByDeleted)
        XCTAssertEqual(qs.reply?.answeredBy?.identity, "rafa@acme.com")
        XCTAssertEqual(qs.reply, try decode(Reply.self, raw))
        XCTAssertFalse(try decode(QuestionSet.self, #"{"id":"q"}"#).answeredByDeleted)
    }

    func testSignedReplyCarriesTheSignatureAndTheFaceCheckAsSent() throws {
        let reply = try decode(
            Reply.self,
            #"""
            {"question_set_id":"q","status":"answered","e_signature":{"name":"Ana Souza","initials":"AS","method":"typed","style":"great-vibes","consent_version":"esign-2026-11-09"},
             "face_verification":{"result":"fallback","reason":"not_enrolled","verified_at":"2026-11-10T14:03:11Z"}}
            """#
        )
        XCTAssertEqual(reply.eSignature?["name"], .string("Ana Souza"))
        XCTAssertEqual(reply.eSignature?["consent_version"], .string("esign-2026-11-09"))
        XCTAssertEqual(reply.faceVerification?["result"], .string("fallback"))
        let bare = try decode(Reply.self, #"{"question_set_id":"q"}"#)
        XCTAssertNil(bare.eSignature)
        XCTAssertNil(bare.faceVerification)
    }

    func testTheDeviceProofSignsAFixedPayload() async throws {
        let qs = QuestionSet(id: "q1", version: 3, contentHash: "sha256:abc")
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let answers: [Answer] = [.yesNo("ok", true), .other("s", "HP \"x\""), .choices("m", ["a", "b"])]
        let payload = ReplyDeviceProof.payloadOf(questionSet: qs, answers: answers, deviceId: "d1", keyId: "k1", signedAt: at)
        XCTAssertEqual(
            String(decoding: payload, as: UTF8.self),
            #"{"type":"notificme.reply_signature","v":1,"alg":"ES256","question_set_id":"q1","version":3,"content_hash":"sha256:abc","answers":[{"question_id":"ok","value":true},{"question_id":"s","free_text":"HP \"x\""},{"question_id":"m","value":["a","b"]}],"device_id":"d1","key_id":"k1","signed_at":"2027-01-15T08:00:00.000Z"}"#
        )
        // Without a hash the field is null, never left out.
        let bare = ReplyDeviceProof.payloadOf(questionSet: QuestionSet(id: "q2"), answers: [], deviceId: "d", keyId: "k", signedAt: at)
        XCTAssertTrue(String(decoding: bare, as: UTF8.self).contains(#""content_hash":null,"answers":[]"#))

        var signed: Data?
        let proof = try await ReplyDeviceProof.sign(questionSet: qs, answers: answers, deviceId: "d1", keyId: "k1", signedAt: at) { bytes in
            signed = bytes
            return Data([0xFB, 0xFF, 0x00])
        }
        XCTAssertEqual(signed, payload)
        // base64url without padding.
        XCTAssertEqual(proof.signature, "-_8A")
        XCTAssertFalse(proof.payload.contains("=") || proof.payload.contains("+") || proof.payload.contains("/"))
        var b64 = proof.payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        XCTAssertEqual(Data(base64Encoded: b64), payload)
    }

    func testSnapshotRoundTrip() throws {
        let snap = InboxSnapshot(
            cursor: 9,
            notifications: [InboxNotification(id: "n1", createdAt: "2026-11-05T10:00:00Z", questionSetId: "q1", waiting: .decision)],
            questions: [QuestionSet(id: "q1", title: "Deploy?")],
            userId: "u1",
            ended: ["q0": .timeout],
            marks: [InboxMark(notificationId: "n1", seenAt: "2026-11-05T11:00:00Z")],
            rules: [try decode(InboxRule.self, #"{"id":"r1","workspace_id":"w1","source":"loja","mute":true}"#)],
            pendingReplies: [PendingReply(questionSet: QuestionSet(id: "q1"), answers: [.yesNo("ok", true)], authMethod: .unlock, idempotencyKey: "k", createdAt: "2026-11-05T12:00:00.000Z")],
            schema: InboxSnapshot.currentSchema
        )
        let back = try Wire.decoder().decode(InboxSnapshot.self, from: Wire.encoder().encode(snap))
        XCTAssertEqual(back, snap)
        // An empty file from an older SDK reads as an empty, old snapshot.
        XCTAssertEqual(try decode(InboxSnapshot.self, "{}"), InboxSnapshot())
    }
}
