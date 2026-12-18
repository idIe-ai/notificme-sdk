import XCTest
@testable import NotificMe

private let anaVote = ##"{"user_id":"u1","handle":"ana","display_name":"Ana","approve":true,"at":"2026-11-09T14:32:00Z","group":"#finance","authority_level":"manager","authority_level_name":"Manager"}"##
private let myVote = ##"{"user_id":"u2","handle":"bruno","display_name":"Bruno","approve":true,"at":"2026-11-09T14:40:00Z","group":"#finance","authority_level":"director","authority_level_name":"Director"}"##

/// Bruno's view of an open quorum of 2 that Ana already approved.
private let openQs = ##"""
{"id":"q1","workspace_id":"w1","status":"open","version":1,"level":1,"title":"Pay invoice 42?",
 "questions":[{"id":"ok","type":"yesno","text":"Approve?"}],"answerable":true,
 "decision":{"rule":"quorum","required":2,"eligible":3,"approvals":1,"rejections":0,"pending":2,"by":["#finance>=manager"],
   "votes":[\##(anaVote)],"escalation_step":0,"escalation_steps":1,"next_escalation_at":"2026-11-09T15:00:00Z",
   "can_decide":true,"my_group":"#finance","my_authority_level":"Director"}}
"""##

/// Decision rules: the partial vote state, voting and the feed.
final class DecisionTests: XCTestCase {
    func testPartialStateDecodes() throws {
        let qs = try decode(QuestionSet.self, openQs)
        let d = try XCTUnwrap(qs.decision)
        XCTAssertEqual(d.rule, .quorum)
        XCTAssertEqual(d.missing, 1)
        XCTAssertFalse(d.closed)
        XCTAssertEqual(d.lastApproval?.mention, "@ana")
        XCTAssertEqual(d.votes.map(\.authorityLevelName), ["Manager"])
        XCTAssertEqual(d.by, ["#finance>=manager"])
        XCTAssertEqual(d.nextEscalationAt, "2026-11-09T15:00:00Z")
        XCTAssertEqual(d.myGroup, "#finance")
        XCTAssertTrue(qs.canDecide)
    }

    func testWatchersAndClosedDecisions() throws {
        let watching = try decode(
            QuestionSet.self,
            ##"{"id":"q1","status":"open","answerable":false,"decision":{"rule":"each_group","required":2,"by":["#finance","#legal"],"votes":[],"can_decide":false,"reason":"not_eligible"}}"##
        )
        XCTAssertFalse(watching.canDecide)
        XCTAssertEqual(watching.decision?.reason, DecisionView.reasonNotEligible)
        XCTAssertEqual(watching.decision?.rule, .eachGroup)

        let closed = try decode(
            DecisionView.self,
            ##"{"rule":"majority","required":2,"eligible":3,"approvals":2,"rejections":1,"pending":0,"outcome":"approved","votes":[\##(anaVote),\##(myVote)],"decided_by":\##(myVote)}"##
        )
        XCTAssertTrue(closed.closed)
        XCTAssertEqual(closed.outcome, .approved)
        XCTAssertEqual(closed.decidedBy?.name, "Bruno")

        // A rule from a newer server does not break the question.
        let future = try decode(DecisionView.self, ##"{"rule":"weighted","required":3,"outcome":"postponed"}"##)
        XCTAssertEqual(future.rule, .unknown)
        XCTAssertNil(future.outcome)
        // A question without a rule has no decision and anyone in "to" answers.
        XCTAssertTrue(try decode(QuestionSet.self, ##"{"id":"q2"}"##).canDecide)
    }

    func testSignedReplyCarriesTheRuleAndVotes() throws {
        let reply = try decode(
            Reply.self,
            ##"""
            {"question_set_id":"q1","status":"rejected","answers":[],"answered_by":{"identity":"ana@acme.com","level_used":1,"auth_method":"unlock","group":"#finance","authority_level":"manager"},
             "decision":{"rule":"quorum","required":2,"eligible":2,"approvals":0,"rejections":1,"outcome":"rejected","by":["#finance"],"escalation_step":1},
             "votes":[{"identity":"ana@acme.com","handle":"ana","approve":false,"answered_at":"2026-11-09T14:32:00Z","level_used":1,"auth_method":"unlock","group":"#finance","authority_level":"manager"}]}
            """##
        )
        XCTAssertEqual(reply.status, .rejected)
        XCTAssertEqual(reply.answeredBy?.group, "#finance")
        XCTAssertEqual(reply.decision?.outcome, .rejected)
        XCTAssertEqual(reply.decision?.escalationStep, 1)
        XCTAssertEqual(reply.votes.map(\.approve), [false])
    }

    @MainActor
    func testAVoteThatDoesNotCloseKeepsTheQuestionOpen() async throws {
        var voted = false
        Stub.reset { r in
            switch r.path {
            case "/v0/replies":
                voted = true
                return ok(##"""
                {"status":"accepted","question_set_id":"q1","answer_set_id":"a2","closed":false,
                 "decision":{"rule":"quorum","required":2,"eligible":3,"approvals":2,"rejections":0,"pending":1,"votes":[\##(anaVote),\##(myVote)],"escalation_step":0,"escalation_steps":1}}
                """##)
            case "/v0/sync": return ok(page([], next: 1))
            // Before the vote, the open list has it answerable; the reload after it is not asked here.
            case "/v0/question-sets": return ok(##"{"question_sets":[\##(openQs)]}"##)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        let qs = try XCTUnwrap(inbox.state.questions.first)
        let accepted = try await inbox.reply(qs, answers: [.yesNo("ok", true)])
        XCTAssertTrue(voted)
        XCTAssertFalse(accepted.isClosed)
        XCTAssertNil(accepted.reply)
        XCTAssertEqual(inbox.state.questions.count, 1)
        let after = try XCTUnwrap(inbox.state.questions.first)
        XCTAssertFalse(after.answerable)
        XCTAssertFalse(after.canDecide)
        let d = try XCTUnwrap(after.decision)
        XCTAssertEqual(d.approvals, 2)
        XCTAssertEqual(d.reason, DecisionView.reasonAlreadyVoted)
        // The vote that is new is the person's own.
        XCTAssertEqual(d.myVote?.userId, "u2")
        XCTAssertEqual(d.myAuthorityLevel, "Director")
    }

    @MainActor
    func testTheVoteThatClosesDropsTheQuestion() async throws {
        Stub.reset { r in
            switch r.path {
            case "/v0/replies":
                return ok(##"""
                {"status":"accepted","question_set_id":"q1","answer_set_id":"a2","closed":true,
                 "reply":{"question_set_id":"q1","status":"answered","answers":[]},
                 "decision":{"rule":"quorum","required":2,"approvals":2,"outcome":"approved","votes":[\##(anaVote),\##(myVote)],"decided_by":\##(myVote)}}
                """##)
            case "/v0/sync": return ok(page([], next: 1))
            case "/v0/question-sets": return ok(##"{"question_sets":[\##(openQs)]}"##)
            default: return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        let accepted = try await inbox.reply(try XCTUnwrap(inbox.state.questions.first), answers: [.yesNo("ok", true)])
        XCTAssertTrue(accepted.isClosed)
        XCTAssertEqual(accepted.reply?.status, .answered)
        XCTAssertTrue(inbox.state.questions.isEmpty)
    }

    func testAReplyWithoutARuleIsClosed() throws {
        let r = try decode(
            ReplyAccepted.self,
            ##"{"status":"accepted","question_set_id":"q1","answer_set_id":"a1","reply":{"question_set_id":"q1","status":"answered"}}"##
        )
        XCTAssertTrue(r.isClosed)
        XCTAssertNil(r.decision)
    }

    @MainActor
    func testVotesFromTheFeedShowAtOnceKeepingTheViewersOwnFields() async throws {
        var listed = 0
        Stub.reset { r in
            switch r.path {
            case "/v0/sync":
                if r.query("cursor") == "0" { return ok(page([], next: 1)) }
                return ok(page([##"""
                {"seq":2,"entity":"question_set","id":"q1","op":"upsert","workspace_id":"w1",
                 "data":{"id":"q1","status":"open","decision":{"rule":"quorum","required":2,"eligible":3,"approvals":1,"rejections":1,"pending":1,
                   "votes":[\##(anaVote),{"user_id":"u3","display_name":"Caio","approve":false,"at":"2026-11-09T14:35:00Z"}],"escalation_step":0,"escalation_steps":1}}}
                """##], next: 2))
            case "/v0/question-sets":
                listed += 1
                // The reload fails (offline): what the feed said stays.
                return listed == 1 ? ok(##"{"question_sets":[\##(openQs)]}"##) : ok(##"{"error":{"code":"unavailable"}}"##, status: 400)
            default:
                return notFound
            }
        }
        let inbox = Inbox(client: signedIn())
        await inbox.refresh()
        await inbox.refresh()
        let d = try XCTUnwrap(inbox.state.questions.first?.decision)
        XCTAssertEqual(d.rejections, 1)
        XCTAssertEqual(d.votes.count, 2)
        // The feed's summary has no viewer fields: Bruno still may decide, as Director.
        XCTAssertEqual(d.canDecide, true)
        XCTAssertEqual(d.myAuthorityLevel, "Director")
    }

    func testVoteErrorsHaveStableCodes() async throws {
        Stub.reset { _ in ok(##"{"error":{"code":"already_voted"}}"##, status: 409) }
        do {
            try await signedIn().reply(QuestionSet(id: "q1"), answers: [.yesNo("ok", true)])
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.alreadyVoted)
        }
    }

    func testSummaryAfterAVoteAndFromTheFeed() {
        let before = DecisionView(rule: .quorum, required: 2, approvals: 1, votes: [Vote(userId: "u1", approve: true)], canDecide: true, myGroup: "#board")
        let after = DecisionView(rule: .quorum, required: 2, approvals: 2, votes: [Vote(userId: "u1", approve: true), Vote(userId: "u2", approve: true)])
        let mine = after.afterMyVote(before)
        XCTAssertEqual(mine.myVote?.userId, "u2")
        XCTAssertEqual(mine.canDecide, false)
        XCTAssertEqual(mine.myGroup, "#board")

        var approved = after
        approved.outcome = .approved
        let closed = approved.withViewerOf(mine)
        XCTAssertEqual(closed.reason, DecisionView.reasonClosed)
        XCTAssertEqual(closed.myVote?.userId, "u2")
        // A full view (with can_decide) is never overwritten.
        var full = after
        full.canDecide = true
        XCTAssertEqual(full.withViewerOf(mine), full)
    }
}
