import XCTest
@testable import NotificMe

/// Contacts, sending and sent items, against the stub.
final class PeopleTests: XCTestCase {
    func testTypedEmailIsThePersonOrNobody() async throws {
        Stub.reset { seen in
            switch seen.queryValue("email") {
            case "ana@acme.com": return .init(json: #"{"person":{"id":"u1","handle":"ana","display_name":"Ana","avatar_url":"/v0/avatars/a.webp"}}"#)
            case "zed@x.com": return .init(status: 422, json: #"{"error":{"code":"recipient_not_found"}}"#)
            default: return .init(status: 422, json: #"{"error":{"code":"validation_failed"}}"#)
            }
        }
        let c = signedInStubClient()
        let ana = try await c.people.recipientByEmail("ana@acme.com", from: "acme")
        XCTAssertEqual(ana, Person(id: "u1", handle: "ana", displayName: "Ana", avatarUrl: "/v0/avatars/a.webp"))
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/compose/recipient")
        XCTAssertEqual(Stub.requests.last?.queryValue("from"), "acme")
        // Not a contact (or no account at all): nobody, and personal sends no "from".
        let zed = try await c.people.recipientByEmail("zed@x.com")
        XCTAssertNil(zed)
        XCTAssertNil(Stub.requests.last?.queryValue("from"))
        // Any other error still reaches the caller.
        do {
            _ = try await c.people.recipientByEmail("nope")
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, "validation_failed")
        }
        XCTAssertEqual(Stub.requests.count, 3)
    }

    func testTypedEmailOutsideSaysHowItGoes() async throws {
        Stub.reset { seen in
            switch seen.queryValue("email") {
            case "pro@x.com": return .init(status: 422, json: #"{"error":{"code":"recipient_not_found","details":{"delivery":"email"}}}"#)
            case "free@x.com": return .init(status: 422, json: #"{"error":{"code":"recipient_not_found","details":{"delivery":"email","plan_required":"pro"}}}"#)
            case "guest@x.com": return .init(status: 422, json: #"{"error":{"code":"recipient_not_found","details":{"delivery":"invite"}}}"#)
            default: return .init(status: 422, json: #"{"error":{"code":"recipient_not_found","details":{}}}"#)
            }
        }
        let c = signedInStubClient()
        let pro = try await c.people.recipientCheck(email: "pro@x.com")
        XCTAssertEqual(pro, RecipientCheck(delivery: "email"))
        XCTAssertTrue(pro.goesByEmail)
        let free = try await c.people.recipientCheck(email: "free@x.com")
        XCTAssertEqual(free.planRequired, "pro")
        XCTAssertFalse(free.goesByEmail)
        let guest = try await c.people.recipientCheck(email: "guest@x.com", from: "acme")
        XCTAssertTrue(guest.goesByEmail)
        let member = try await c.people.recipientCheck(email: "no@x.com", from: "acme")
        XCTAssertNil(member.delivery)
        XCTAssertFalse(member.goesByEmail)
    }

    func testCheckEmailsAndRefusedRecipients() async throws {
        Stub.reset { seen in
            if seen.url.path == "/v0/email-checks" {
                return .init(json: """
                    {"results":[{"email":"ana@gmial.com","verdict":"invalid","reason":"typo","suggestion":"ana@gmail.com"},
                       {"email":"bia@x.com","verdict":"unknown","reason":"unverified"}]}
                    """)
            }
            return .init(status: 422, json: """
                {"error":{"code":"validation_failed","message":"campos inválidos","details":{"errors":[
                   {"path":"/to/1","message":"x","reason":"typo","suggestion":"ana@gmail.com"},{"path":"/title","message":"y"}]}}}
                """)
        }
        let c = signedInStubClient()
        let res = try await c.people.checkEmails(["ana@gmial.com", "bia@x.com"])
        XCTAssertEqual(Stub.requests.last?.body?["emails"]?.arrayValue?.compactMap(\.stringValue), ["ana@gmial.com", "bia@x.com"])
        XCTAssertTrue(res[0].invalid)
        XCTAssertEqual(res[0].suggestion, "ana@gmail.com")
        XCTAssertFalse(res[1].invalid)
        do {
            _ = try await c.people.send(Compose(kind: Compose.message, to: ["@ana", "ana@gmial.com"], title: "Oi", text: "x"))
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.fieldErrors, [FieldError(path: "/to/1", message: "x", reason: "typo", suggestion: "ana@gmail.com"), FieldError(path: "/title", message: "y")])
        }
    }

    func testSentShowsRecipientsByEmail() throws {
        let item = try Wire.decoder().decode(SentDetail.self, from: Data("""
            {"id":"s1","kind":"form","recipients":[
               {"person":{"id":"u1","handle":"ana","display_name":"Ana","avatar_url":""},"delivered_at":"2026-11-09T10:00:00Z"},
               {"person":null,"email":"nova@x.com","delivered_at":"2026-11-09T10:00:00Z","read_at":"2026-11-09T10:05:00Z",
                "acknowledged_at":null,"answered_at":"2026-11-09T10:06:00Z"}],
             "questions":[{"id":"q1","type":"single","text":"Dia?","options":["Terça","Quarta"],"level":2}],
             "answers":[{"person":null,"email":"nova@x.com","answered_at":"2026-11-09T10:06:00Z",
                         "answers":[{"question_id":"q1","question_text":"Dia?","value":"Terça","free_text":null}]}]}
            """.utf8))
        XCTAssertEqual(item.recipients[0].person?.handle, "ana")
        XCTAssertNil(item.recipients[1].person)
        XCTAssertEqual(item.recipients[1].email, "nova@x.com")
        XCTAssertEqual(item.answers.first?.email, "nova@x.com")
        XCTAssertEqual(item.answers.first?.answers.first?.value, .string("Terça"))
        XCTAssertEqual(item.questions.first?.type, "single")
        XCTAssertEqual(item.questions.first?.options, ["Terça", "Quarta"])
        let res = try Wire.decoder().decode(ComposeResult.self, from: Data(#"{"kind":"message","recipients":[],"emails":["nova@x.com"]}"#.utf8))
        XCTAssertEqual(res.emails, ["nova@x.com"])
    }

    func testComposeAndSentCarryTheSignature() throws {
        let wire = try Wire.decoder().decode(
            JSONValue.self,
            from: Wire.encoder().encode(Compose(kind: Compose.form, to: ["@ana"], title: "T", requireSignature: true))
        )
        XCTAssertEqual(wire["require_signature"], .bool(true))
        // Defaults go (encodeDefaults), nil does not (explicitNulls off).
        XCTAssertEqual(wire["require_face"], .bool(false))
        XCTAssertEqual(wire["questions"], .array([]))
        XCTAssertNil(wire["from"])
        XCTAssertNil(wire["level"])
        let d = try Wire.decoder().decode(SentDetail.self, from: Data("""
            {"id":"s1","kind":"form","require_signature":true,"answers":[{"person":{"id":"u1","handle":"ana"},"answered_at":"2026-11-09T15:00:00Z","answers":[],"e_signature":{"name":"Ana","initials":"A","method":"drawn","signature_png":"AA==","signature_sha256":"sha256:1","initials_png":"AA==","initials_sha256":"sha256:2","adopted_at":"2026-11-09T14:00:00Z"}},{"person":{"id":"u2"},"answers":[]}]}
            """.utf8))
        XCTAssertTrue(d.requireSignature)
        XCTAssertEqual(d.answers[0].eSignature?.method, .drawn)
        XCTAssertNil(d.answers[1].eSignature)
        XCTAssertTrue(try Wire.decoder().decode(SentItem.self, from: Data(#"{"id":"s1","require_signature":true}"#.utf8)).requireSignature)
        let face = try Wire.encoder().encode(Compose(kind: Compose.form, to: ["@ana"], title: "T", requireFace: true))
        XCTAssertTrue(String(decoding: face, as: UTF8.self).contains(#""require_face":true"#))
    }

    func testContactsOverviewAndRequests() async throws {
        Stub.reset { seen in
            switch (seen.method, seen.url.path) {
            case ("GET", "/v0/me/contacts"):
                return .init(json: """
                    {"contacts":[{"id":"u2","handle":"bia","display_name":"Bia","since":"2026-11-01T00:00:00Z","via":"pin"}],
                     "received":[{"id":"r1","person":{"id":"u3","handle":"caio"},"note":"Oi","created_at":"2026-11-02T00:00:00Z"}],
                     "sent":[{"id":"r2","email":"x@y.com"}],"blocked":[{"id":"u9","display_name":"Deleted account","account_deleted":true}],
                     "orgs":[{"id":"w1","handle":"acme","name":"Acme","role":"admin","can_compose":true,"members":[{"id":"u1","handle":"ana","role":"owner"}]}],
                     "has_pin":true,"invite_policy":"pin","new_field":1}
                    """)
            case ("GET", "/v0/me/contacts/lookup"):
                return .init(json: #"{"id":"u4","handle":"duda","relation":"none","pin_required":true}"#)
            case ("POST", "/v0/me/contacts"):
                return .init(json: #"{"status":"pending","request":{"id":"r3","person":{"id":"u4","handle":"duda"}}}"#)
            case ("POST", "/v0/me/contacts/requests/r1/accept"):
                return .init(json: #"{"contact":{"id":"u3","handle":"caio","via":"request"}}"#)
            default:
                return .init(status: 204, json: "")
            }
        }
        let c = signedInStubClient()
        let o = try await c.people.overview()
        XCTAssertEqual(o.contacts.first?.person.name, "Bia")
        XCTAssertEqual(o.received.first?.person?.name, "caio")
        XCTAssertEqual(o.sent.first?.email, "x@y.com")
        XCTAssertTrue(o.blocked.first?.accountDeleted == true)
        XCTAssertTrue(o.orgs.first?.canCompose == true)
        XCTAssertEqual(o.orgs.first?.members.first?.person.handle, "ana")
        XCTAssertTrue(o.hasPin)
        XCTAssertEqual(o.invitePolicy, "pin")

        let found = try await c.people.lookup(handle: "duda")
        XCTAssertEqual(Stub.requests.last?.queryValue("handle"), "duda")
        XCTAssertTrue(found.pinRequired)
        XCTAssertEqual(found.relation, "none")

        let added = try await c.people.add(handle: "duda", pin: " ", note: "Oi")
        // A blank PIN does not go.
        XCTAssertEqual(Stub.requests.last?.jsonKeys, ["handle", "note"])
        XCTAssertEqual(added.status, "pending")
        XCTAssertEqual(added.request?.id, "r3")
        _ = try await c.people.invite(email: "x@y.com")
        XCTAssertEqual(Stub.requests.last?.jsonKeys, ["email"])

        let contact = try await c.people.accept(requestId: "r1")
        XCTAssertEqual(contact.via, "request")
        try await c.people.decline(requestId: "r1")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/contacts/requests/r1/decline")
        try await c.people.cancel(requestId: "r2")
        XCTAssertEqual(Stub.requests.last?.method, "DELETE")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/contacts/requests/r2")
        try await c.people.block(userId: "u9")
        XCTAssertEqual(Stub.requests.last?.body?["user_id"]?.stringValue, "u9")
        try await c.people.unblock(userId: "u9")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/contacts/blocks/u9")
        try await c.people.remove(userId: "u2")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/contacts/u2")
    }

    func testPrivacySentAndTemplates() async throws {
        Stub.reset { seen in
            switch (seen.method, seen.url.path) {
            case (_, "/v0/me/privacy"): return .init(json: #"{"invite_policy":"nobody","has_pin":false,"blocked":[{"workspace_id":"w9","handle":"spam","name":"Spam"}]}"#)
            case ("GET", "/v0/me/sent"): return .init(json: #"{"items":[{"id":"s1","kind":"message","title":"Oi","status":"sent","counts":{"recipients":2,"read":1}}],"next_cursor":"c2"}"#)
            case ("GET", "/v0/me/sent/s1"): return .init(json: #"{"id":"s1","kind":"message","require_face":true}"#)
            case ("GET", "/v0/me/templates"): return .init(json: #"{"items":[{"id":"t1","name":"Férias","questions":[{"id":"q1","type":"yesno","text":"Vai?"}]}]}"#)
            case ("DELETE", _): return .init(status: 204, json: "")
            default: return .init(json: #"{"id":"t2","name":"Novo","level":1}"#)
            }
        }
        let c = signedInStubClient()
        let privacy = try await c.people.setPrivacy(policy: "nobody")
        XCTAssertEqual(Stub.requests.last?.method, "PATCH")
        XCTAssertEqual(Stub.requests.last?.jsonKeys, ["invite_policy"])
        XCTAssertEqual(privacy.blocked.first?.handle, "spam")
        _ = try await c.people.setPrivacy(pin: "")
        XCTAssertEqual(Stub.requests.last?.body?["pin"]?.stringValue, "")
        let current = try await c.people.privacy()
        XCTAssertEqual(current.invitePolicy, "nobody")

        let page = try await c.people.sent(cursor: "c1", limit: 20)
        XCTAssertEqual(Stub.requests.last?.queryValue("cursor"), "c1")
        XCTAssertEqual(Stub.requests.last?.queryValue("limit"), "20")
        XCTAssertEqual(page.items.first?.counts.read, 1)
        XCTAssertEqual(page.nextCursor, "c2")
        _ = try await c.people.sent()
        XCTAssertNil(Stub.requests.last?.queryValue("cursor"))
        XCTAssertEqual(Stub.requests.last?.queryValue("limit"), "50")
        let detail = try await c.people.sentItem(id: "s1")
        XCTAssertTrue(detail.requireFace)

        let templates = try await c.people.templates()
        XCTAssertEqual(templates.first?.questions.first?.type, "yesno")
        let q = ComposeQuestion(type: "yesno", text: "Vai?")
        _ = try await c.people.saveTemplate(FormTemplate(name: "Novo", questions: [q], level: 1))
        XCTAssertEqual(Stub.requests.last?.method, "POST")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/templates")
        XCTAssertEqual(Stub.requests.last?.body?["questions"]?.arrayValue?.first?["type"]?.stringValue, "yesno")
        _ = try await c.people.saveTemplate(FormTemplate(id: "t1", name: "Férias"))
        XCTAssertEqual(Stub.requests.last?.method, "PUT")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/templates/t1")
        try await c.people.deleteTemplate(id: "t1")
        XCTAssertEqual(Stub.requests.last?.method, "DELETE")
    }

    func testSendGoesAsComposed() async throws {
        Stub.reset { _ in .init(json: #"{"kind":"form","workspace":"acme","question_set_ids":["q1","q2"],"sent_id":"s9","recipients":[{"id":"u1","handle":"ana"}],"failed":["@zed"]}"#) }
        let compose = Compose(
            kind: Compose.form, to: ["@ana", "#finance>=manager"], title: "Férias", text: "Escolha",
            questions: [ComposeQuestion(id: "q", type: "single", text: "Quando?", options: ["Jan", "Fev"], allowOther: true)],
            from: "acme", level: 1
        )
        let res = try await signedInStubClient().people.send(compose)
        let body = try XCTUnwrap(Stub.requests.last?.body)
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/compose")
        XCTAssertEqual(body["kind"]?.stringValue, "form")
        XCTAssertEqual(body["from"]?.stringValue, "acme")
        XCTAssertEqual(body["level"]?.intValue, 1)
        XCTAssertEqual(body["questions"]?.arrayValue?.first?["allow_other"], .bool(true))
        XCTAssertEqual(res.questionSetIds, ["q1", "q2"])
        XCTAssertEqual(res.sentId, "s9")
        XCTAssertEqual(res.failed, ["@zed"])
    }
}
