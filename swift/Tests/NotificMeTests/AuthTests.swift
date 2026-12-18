import XCTest
@testable import NotificMe

final class AuthTests: XCTestCase {
    func testStartSendsEmailWithoutToken() async throws {
        Stub.reset { _ in .init(json: #"{"expires_in":600,"code_length":8}"#) }
        let sent = try await client().auth.start(email: "ana@acme.com", locale: "pt-BR")
        XCTAssertEqual(sent, LoginCodeSent(expiresIn: 600, codeLength: 8))
        let r = try XCTUnwrap(Stub.requests.first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://api.test/v0/auth/start")
        XCTAssertNil(r.headers["Authorization"])
        XCTAssertEqual(r.body, .object(["email": .string("ana@acme.com"), "locale": .string("pt-BR")]))
    }

    func testVerifySignsInAndSendsTheDevice() async throws {
        Stub.reset { _ in .init(json: sessionJSON) }
        let device = DeviceInfo(name: "iPhone 15 Pro", platform: "ios", appVersion: "1.0", osVersion: "iOS 17.5")
        let r = try await client().auth.verify(email: "ana@acme.com", code: "12345678", device: device)
        guard case .signedIn(let s) = r else { return XCTFail("expected a session, got \(r)") }
        XCTAssertEqual(s.token, "nm_ses_abc")
        XCTAssertEqual(s.user.displayName, "Ana")
        XCTAssertEqual(s.device?.id, "d1")
        XCTAssertFalse(s.isExpired())
        let body = try XCTUnwrap(Stub.requests.first?.body)
        // Nil fields are left out, never sent as null.
        XCTAssertEqual(body["device"], .object([
            "name": .string("iPhone 15 Pro"), "platform": .string("ios"),
            "app_version": .string("1.0"), "os_version": .string("iOS 17.5"),
        ]))
        XCTAssertNil(body["locale"])
    }

    func testVerifyNeedsSignup() async throws {
        Stub.reset { _ in .init(json: #"{"status":"signup_required","signup_token":"nm_su_1","email":"bia@acme.com","suggested_handle":"bia"}"#) }
        let r = try await client().auth.verify(email: "bia@acme.com", code: "1")
        XCTAssertEqual(r, .signupRequired(SignupRequired(signupToken: "nm_su_1", email: "bia@acme.com", suggestedHandle: "bia")))
    }

    func testSignUpDropsTheAt() async throws {
        Stub.reset { _ in .init(json: sessionJSON) }
        _ = try await client().auth.signUp(signupToken: "nm_su_1", handle: "@ana", displayName: "Ana")
        let body = try XCTUnwrap(Stub.requests.first?.body)
        XCTAssertEqual(body["handle"], .string("ana"))
        XCTAssertEqual(body["signup_token"], .string("nm_su_1"))
        XCTAssertEqual(body["display_name"], .string("Ana"))
    }

    func testWrongCodeIsAnAPIError() async throws {
        Stub.reset { _ in
            .init(status: 400, json: #"{"error":{"code":"invalid_code","message":"bad code"},"request_id":"req_1"}"#)
        }
        do {
            _ = try await client().auth.verify(email: "ana@acme.com", code: "0")
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.invalidCode)
            XCTAssertEqual(e.status, 400)
            XCTAssertEqual(e.serverMessage, "bad code")
            XCTAssertEqual(e.requestId, "req_1")
        }
    }

    func testTurnstileErrorCarriesSignupURL() async throws {
        Stub.reset { _ in
            .init(status: 403, json: #"{"error":{"code":"turnstile_required","details":{"signup_url":"https://app.notific.me/login"}}}"#)
        }
        do {
            _ = try await client().auth.signUp(signupToken: "t", handle: "ana", displayName: "Ana")
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.turnstileRequired)
            XCTAssertEqual(e.detail("signup_url"), "https://app.notific.me/login")
        }
    }

    func testHandoffFinishesAtTheListedCell() async throws {
        Stub.reset { r in
            switch (r.url.host, r.url.path) {
            case ("api.test", "/v0/auth/verify"):
                return .init(json: #"{"status":"handoff","handoff":{"cell_id":"br-2","token":"nm_ho_1"}}"#)
            case ("api.test", "/v0/auth/cells"):
                return .init(json: #"{"self":"br-1","cells":[{"cell_id":"br-2","url":"https://br-2.test/"}]}"#)
            case ("br-2.test", "/v0/auth/handoff"):
                return .init(json: sessionJSON)
            default:
                return .init(status: 500)
            }
        }
        let r = try await client().auth.verifyAnywhere(email: "ana@acme.com", code: "1")
        XCTAssertEqual(r.baseURL, "https://br-2.test")
        guard case .signedIn = r.result else { return XCTFail("expected a session") }
        XCTAssertEqual(Stub.requests.last?.body?["token"], .string("nm_ho_1"))
    }

    func testHandoffToAnUnlistedCellCallsNothingThere() async throws {
        Stub.reset { r in
            switch r.url.path {
            case "/v0/auth/verify": return .init(json: #"{"status":"handoff","handoff":{"cell_id":"br-9","token":"nm_ho_1"}}"#)
            case "/v0/auth/cells": return .init(json: #"{"self":"br-1","cells":[{"cell_id":"br-2","url":"https://br-2.test"}]}"#)
            default: return .init(status: 500)
            }
        }
        do {
            _ = try await client().auth.verifyAnywhere(email: "ana@acme.com", code: "1")
            XCTFail("expected unknown_cell")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.unknownCell)
        }
        XCTAssertFalse(Stub.requests.contains { $0.url.path == "/v0/auth/handoff" })
    }

    func testSecretsStayOutOfDescriptions() {
        XCTAssertFalse(String(describing: Handoff(cellId: "br-2", token: "nm_ho_secret")).contains("secret"))
        let s = Session(token: "nm_ses_secret", sessionId: "s", expiresAt: "", user: User(id: "u"))
        XCTAssertFalse(String(describing: s).contains("secret"))
    }
}
