import XCTest
@testable import NotificMe

final class ClientTests: XCTestCase {
    func testSafeGetIsRetriedAfter503() async throws {
        var calls = 0
        Stub.reset { _ in
            calls += 1
            return calls == 1 ? .init(status: 503, headers: ["Retry-After": "0"]) : .init(json: #"{"devices":[{"id":"d1","current":true}]}"#)
        }
        let tokens = SessionTokens(storage: InMemorySessionStorage(Session(token: "t", sessionId: "s", expiresAt: "2999-01-01T00:00:00Z", user: User(id: "u"))))
        let devices = try await client(tokens: tokens).devices()
        XCTAssertEqual(devices.map(\.id), ["d1"])
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(Stub.requests.first?.headers["Authorization"], "Bearer t")
    }

    func testPostIsNotRetried() async throws {
        Stub.reset { _ in .init(status: 503) }
        do {
            _ = try await client().auth.start(email: "a@b.co")
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, "unavailable")
        }
        XCTAssertEqual(Stub.requests.count, 1)
    }

    func testRejectedSessionIsCleared() async throws {
        Stub.reset { _ in .init(status: 401, json: #"{"error":{"code":"unauthorized"}}"#) }
        let tokens = SessionTokens(storage: InMemorySessionStorage(Session(token: "t", sessionId: "s", expiresAt: "", user: User(id: "u"))))
        let changed = expectation(description: "session cleared")
        tokens.onChange = { s in if s == nil { changed.fulfill() } }
        do {
            _ = try await client(tokens: tokens).me()
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.unauthorized)
        }
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertNil(tokens.session)
        // A cleared session makes no more requests.
        Stub.reset { _ in .init() }
        do { _ = try await client(tokens: tokens).me() } catch {}
        XCTAssertTrue(Stub.requests.isEmpty)
    }

    func testNoServerAnswerIsANetworkError() async throws {
        let c = NotificClient(config: .init(baseURL: "https://127.0.0.1:1", requestTimeout: 2, maxRetries: 0))
        do {
            _ = try await c.auth.start(email: "a@b.co")
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertTrue([ErrorCodes.networkError, ErrorCodes.timeout].contains(e.code), e.code)
            XCTAssertNil(e.status)
        }
    }

    func testUrlOf() {
        let c = client("https://api.test/")
        XCTAssertEqual(c.baseURL, "https://api.test")
        XCTAssertEqual(c.urlOf("/v0/avatars/1")?.absoluteString, "https://api.test/v0/avatars/1")
        XCTAssertNil(c.urlOf(""))
    }
}

final class CellsTests: XCTestCase {
    func testSafeCellBase() {
        XCTAssertEqual(CellDirectory.safeCellBase("https://br-2.notific.me/"), "https://br-2.notific.me")
        XCTAssertEqual(CellDirectory.safeCellBase(" https://x.test:8443/api "), "https://x.test:8443/api")
        XCTAssertNil(CellDirectory.safeCellBase("http://x.test"))
        XCTAssertNil(CellDirectory.safeCellBase("https://user@x.test"))
        XCTAssertNil(CellDirectory.safeCellBase("https://x.test/?a=1"))
        XCTAssertNil(CellDirectory.safeCellBase("https://x.test/#f"))
        XCTAssertNil(CellDirectory.safeCellBase("javascript:alert(1)"))
        XCTAssertNil(CellDirectory.safeCellBase("http://localhost:8080"))
        XCTAssertEqual(CellDirectory.safeCellBase("http://localhost:8080", allowLoopbackHttp: true), "http://localhost:8080")
        XCTAssertNil(CellDirectory.safeCellBase("http://evil.test", allowLoopbackHttp: true))
    }

    func testCellIds() {
        XCTAssertTrue(CellDirectory.isValidCellId("br-1"))
        XCTAssertTrue(CellDirectory.isValidCellId("us"))
        XCTAssertFalse(CellDirectory.isValidCellId("BR-1"))
        XCTAssertFalse(CellDirectory.isValidCellId("br-1/../x"))
        XCTAssertFalse(CellDirectory.isValidCellId(nil))
    }
}

final class TimestampTests: XCTestCase {
    func testParsesServerTimestamps() throws {
        let nanos = try XCTUnwrap(Timestamps.parse("2026-12-08T10:00:00.123456789Z"))
        let plain = try XCTUnwrap(Timestamps.parse("2026-12-08T10:00:00Z"))
        XCTAssertEqual(nanos.timeIntervalSince(plain), 0.123456789, accuracy: 0.001)
        let offset = try XCTUnwrap(Timestamps.parse("2026-12-08T07:00:00-03:00"))
        XCTAssertEqual(offset, plain)
        XCTAssertNil(Timestamps.parse("ontem"))
    }

    func testExpiry() {
        let user = User(id: "u")
        XCTAssertTrue(Session(token: "t", sessionId: "s", expiresAt: "2000-01-01T00:00:00Z", user: user).isExpired())
        XCTAssertFalse(Session(token: "t", sessionId: "s", expiresAt: "2999-01-01T00:00:00Z", user: user).isExpired())
        // An unreadable date counts as valid: the server decides.
        XCTAssertFalse(Session(token: "t", sessionId: "s", expiresAt: "", user: user).isExpired())
    }
}
