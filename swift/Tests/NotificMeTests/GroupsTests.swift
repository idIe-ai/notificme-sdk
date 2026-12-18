import XCTest
@testable import NotificMe

/// Groups, the authority ladder and the "To" preview, against the stub.
final class GroupsTests: XCTestCase {
    private let finance = #"{"id":"g1","handle":"finance","name":"Finance","description":"Pays the bills","member_count":2,"created_at":"2026-11-09T10:00:00Z","updated_at":"2026-11-09T10:00:00Z"}"#
    private let financeDetail = """
        {"id":"g1","handle":"finance","name":"Finance","description":"","member_count":2,"members":[
        {"user_id":"u1","handle":"ana","display_name":"Ana","avatar_url":"/v0/avatars/a.webp","email":"ana@acme.com","role":"admin","guest":false,"authority_level":{"id":"l3","key":"manager","name":"Manager","rank":2,"members":1},"added_at":"2026-11-09T10:00:00Z"},
        {"user_id":"u2","handle":null,"display_name":"","avatar_url":"","email":"zed@partner.com","role":"guest","guest":true,"authority_level":null,"added_at":"2026-11-09T10:00:00Z"}]}
        """

    func testListsGroupsWithWhatThePlanAllows() async throws {
        let finance = self.finance
        Stub.reset { _ in .init(json: #"{"items":[\#(finance)],"groups_enabled":true,"can_manage":true,"plan":"team","plans":["team","business","enterprise"],"send_limit":500}"#) }
        let list = try await signedInStubClient().groups.list(workspace: "acme")
        XCTAssertEqual(Stub.requests.map(\.url.path), ["/v0/workspaces/acme/groups"])
        XCTAssertEqual(list.items.first?.tag, "#finance")
        XCTAssertEqual(list.items.first?.memberCount, 2)
        XCTAssertTrue(list.groupsEnabled && list.canManage)
        XCTAssertEqual(list.sendLimit, 500)
        XCTAssertEqual(list.plans, ["team", "business", "enterprise"])
    }

    func testGroupDetailHasPeopleWithTheirLevel() async throws {
        let detail = financeDetail
        Stub.reset { _ in .init(json: detail) }
        let g = try await signedInStubClient().groups.get(workspace: "acme", group: "#finance")
        XCTAssertEqual(Stub.requests.map(\.url.path), ["/v0/workspaces/acme/groups/finance"])
        XCTAssertEqual(g.members.count, 2)
        let ana = g.members[0], zed = g.members[1]
        XCTAssertEqual(ana.authorityLevel?.key, "manager")
        XCTAssertEqual(ana.authorityLevel?.rank, 2)
        XCTAssertEqual(ana.person, Person(id: "u1", handle: "ana", displayName: "Ana", avatarUrl: "/v0/avatars/a.webp"))
        XCTAssertTrue(zed.guest)
        XCTAssertNil(zed.authorityLevel)
        XCTAssertNil(zed.handle)
        XCTAssertEqual(zed.name, "zed@partner.com")
        XCTAssertEqual(g.group.name, "Finance")
    }

    func testCreateUpdateAndDelete() async throws {
        let detail = financeDetail
        Stub.reset { seen in
            switch seen.method {
            case "DELETE": return .init(status: 204, json: "")
            case "POST": return .init(status: 201, json: detail)
            default: return .init(json: detail)
            }
        }
        let c = signedInStubClient()
        _ = try await c.groups.create(workspace: "acme", handle: "#finance", name: " Finance ", description: "Pays the bills")
        let created = try XCTUnwrap(Stub.requests.last?.body)
        XCTAssertEqual(created["handle"]?.stringValue, "finance")
        XCTAssertEqual(created["name"]?.stringValue, "Finance")
        XCTAssertEqual(created["description"]?.stringValue, "Pays the bills")

        _ = try await c.groups.update(workspace: "acme", group: "g1", name: "Finance team")
        XCTAssertEqual(Stub.requests.last?.method, "PATCH")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/workspaces/acme/groups/g1")
        // Only what changes goes.
        XCTAssertEqual(Stub.requests.last?.jsonKeys, ["name"])

        try await c.groups.delete(workspace: "acme", group: "finance")
        XCTAssertEqual(Stub.requests.last?.method, "DELETE")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/workspaces/acme/groups/finance")
    }

    func testMembersAreAddedLeveledAndRemoved() async throws {
        let detail = financeDetail
        Stub.reset { seen in
            switch seen.method {
            case "DELETE": return .init(status: 204, json: "")
            case "PATCH": return .init(json: #"{"user_id":"u2","display_name":"Zed","role":"guest","guest":true,"authority_level":null}"#)
            default: return .init(json: detail)
            }
        }
        let c = signedInStubClient()
        _ = try await c.groups.addMembers(workspace: "acme", group: "finance", userIds: ["u1", "u2", "u1"], authorityLevel: "operator")
        let add = try XCTUnwrap(Stub.requests.last?.body)
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/workspaces/acme/groups/finance/members")
        XCTAssertEqual(add["user_ids"]?.arrayValue?.compactMap(\.stringValue), ["u1", "u2"])
        XCTAssertEqual(add["authority_level"]?.stringValue, "operator")

        _ = try await c.groups.addMembers(workspace: "acme", group: "finance", userIds: ["u3"])
        XCTAssertNil(Stub.requests.last?.body?["authority_level"])

        let m = try await c.groups.setMemberLevel(workspace: "acme", group: "finance", userId: "u2", authorityLevel: nil)
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/workspaces/acme/groups/finance/members/u2")
        // "No level" is an explicit null, not a missing field.
        XCTAssertEqual(Stub.requests.last?.body?["authority_level"], .null)
        XCTAssertNil(m.authorityLevel)

        _ = try await c.groups.setMemberLevel(workspace: "acme", group: "finance", userId: "u2", authorityLevel: "manager")
        XCTAssertEqual(Stub.requests.last?.body?["authority_level"]?.stringValue, "manager")

        try await c.groups.removeMember(workspace: "acme", group: "finance", userId: "u2")
        XCTAssertEqual(Stub.requests.last?.method, "DELETE")
    }

    func testAuthorityLadderLowestFirst() async throws {
        let ladder = """
            {"items":[
            {"id":null,"key":"operator","name":"Operator","rank":0,"members":0},
            {"id":null,"key":"supervisor","name":"Supervisor","rank":1,"members":0},
            {"id":null,"key":"manager","name":"Manager","rank":2,"members":0},
            {"id":null,"key":"director","name":"Director","rank":3,"members":0}],
            "stored":false,"groups_enabled":true,"can_manage":true,"plan":"team","plans":["team"]}
            """
        Stub.reset { _ in .init(json: ladder) }
        let c = signedInStubClient()
        let levels = try await c.groups.authorityLevels(workspace: "acme")
        XCTAssertFalse(levels.stored)
        XCTAssertEqual(levels.items.map(\.key), ["operator", "supervisor", "manager", "director"])
        XCTAssertNil(levels.items.first?.id)

        let edited = [AuthorityLevelInput(id: "l1", key: "Analyst ", name: "Analyst"), AuthorityLevelInput(id: nil, key: "head", name: "Head")]
        _ = try await c.groups.setAuthorityLevels(workspace: "acme", levels: edited)
        let req = try XCTUnwrap(Stub.requests.last)
        XCTAssertEqual(req.method, "PUT")
        XCTAssertEqual(req.url.path, "/v0/workspaces/acme/authority-levels")
        let items = try XCTUnwrap(req.body?["items"]?.arrayValue)
        XCTAssertEqual(items[0]["id"]?.stringValue, "l1")
        XCTAssertEqual(items[0]["key"]?.stringValue, "analyst")
        // A new level goes without an id.
        XCTAssertNil(items[1]["id"])
        XCTAssertEqual(items[1]["name"]?.stringValue, "Head")
    }

    func testLevelStillInUseSaysWhoHasIt() async throws {
        Stub.reset { _ in
            .init(status: 409, json: #"{"error":{"code":"authority_level_in_use","message":"x","details":{"key":"manager","name":"Manager","members":3}}}"#)
        }
        do {
            _ = try await signedInStubClient().groups.setAuthorityLevels(workspace: "acme", levels: [])
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.authorityLevelInUse)
            XCTAssertEqual(e.detail("name"), "Manager")
            XCTAssertEqual(e.detailInt("members"), 3)
            XCTAssertNil(e.detail("nope"))
        }
    }

    func testPlanWithoutGroups() async throws {
        Stub.reset { _ in
            .init(status: 403, json: #"{"error":{"code":"plan_required","details":{"plan":"pro","plans":["team","business"],"feature":"groups"}}}"#)
        }
        do {
            _ = try await signedInStubClient().groups.create(workspace: "acme", handle: "finance", name: "Finance")
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.planRequired)
            XCTAssertEqual(e.detail("plan"), "pro")
        }
    }

    func testWorkspaceMembersToPick() async throws {
        Stub.reset { _ in
            .init(json: #"{"items":[{"user_id":"u1","email":"ana@acme.com","email_id":"e1","handle":"ana","display_name":"Ana","avatar_url":"","role":"owner","joined_at":"2026-11-01T00:00:00Z"},{"user_id":"u9","email":"g@x.com","handle":null,"display_name":"","role":"guest"}]}"#)
        }
        let members = try await signedInStubClient().groups.members(workspace: "@acme")
        XCTAssertEqual(Stub.requests.map(\.url.path), ["/v0/workspaces/acme/members"])
        XCTAssertEqual(members[0].name, "Ana")
        XCTAssertTrue(members[1].guest)
        XCTAssertEqual(members[1].name, "g@x.com")
    }

    func testPreviewSaysHowManyPeople() async throws {
        Stub.reset { seen in
            let to = seen.body?["to"]?.arrayValue?.compactMap(\.stringValue) ?? []
            if to.contains("#all") { return .init(json: #"{"count":620,"limit":500,"over_limit":true,"people":[]}"#) }
            return .init(json: #"{"count":3,"limit":500,"over_limit":false,"people":[{"id":"u1","handle":"ana","display_name":"Ana"}]}"#)
        }
        let c = signedInStubClient()
        let p = try await c.people.preview(to: ["#finance>=manager", "@bruno"], from: "acme")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/compose/preview")
        XCTAssertEqual(Stub.requests.last?.body?["from"]?.stringValue, "acme")
        XCTAssertEqual(p.count, 3)
        XCTAssertFalse(p.overLimit)
        XCTAssertEqual(p.people.first?.handle, "ana")

        let over = try await c.people.preview(to: ["#all"])
        XCTAssertNil(Stub.requests.last?.body?["from"])
        XCTAssertTrue(over.overLimit)
        XCTAssertEqual(over.limit, 500)
    }

    func testTooManyRecipientsAndBadTags() async throws {
        Stub.reset { seen in
            if (seen.body?["to"]?.arrayValue?.count ?? 0) > 1 {
                return .init(status: 422, json: #"{"error":{"code":"validation_failed","details":{"errors":[{"path":"/to/1","message":"unknown group"}]}}}"#)
            }
            return .init(status: 422, json: #"{"error":{"code":"too_many_recipients","details":{"count":620,"limit":500,"plan":"team"}}}"#)
        }
        let c = signedInStubClient()
        do {
            _ = try await c.people.send(Compose(kind: Compose.message, to: ["#all"], title: "Hi", text: "x", from: "acme"))
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.tooManyRecipients)
            XCTAssertEqual(e.detailInt("count"), 620)
            XCTAssertEqual(e.detailInt("limit"), 500)
        }
        do {
            _ = try await c.people.send(Compose(kind: Compose.message, to: ["@ana", "#nope"], title: "Hi", text: "x"))
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.fieldErrors, [FieldError(path: "/to/1", message: "unknown group")])
        }
    }

    func testGroupTags() {
        XCTAssertEqual(GroupTag.parse(" #Finance >= Manager "), GroupTag(group: "finance", minLevel: "manager"))
        XCTAssertEqual(GroupTag.parse("#finance")?.description, "#finance")
        XCTAssertEqual(GroupTag.parse("#finance>=manager")?.description, "#finance>=manager")
        XCTAssertEqual(GroupTag.parse("#all"), GroupTag(group: "all"))
        XCTAssertTrue(GroupTag.parse("#admins")?.builtin == true)
        // Built-in groups take no level filter.
        XCTAssertNil(GroupTag.parse("#all>=manager"))
        XCTAssertNil(GroupTag.parse("finance"))
        XCTAssertNil(GroupTag.parse("#f"))
        XCTAssertNil(GroupTag.parse("#finance>=-x"))
        XCTAssertNil(GroupTag.parse("#fin ance"))
        XCTAssertTrue(GroupTag.isGroupTag("  #x"))
        XCTAssertFalse(GroupTag.isGroupTag("@x"))
        XCTAssertTrue(GroupTag.isValidHandle("finance_br"))
        XCTAssertFalse(GroupTag.isValidHandle("everyone"))
        XCTAssertFalse(GroupTag.isValidHandle("finance\n"))
        XCTAssertTrue(GroupTag.isValidLevelKey("m"))
        XCTAssertFalse(GroupTag.isValidLevelKey("Manager"))
    }
}
