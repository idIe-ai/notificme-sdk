import Foundation
@testable import NotificMe

/// A fake server: every request of the session goes to [handler].
final class Stub: URLProtocol {
    struct Seen {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: JSONValue?
    }

    struct Reply {
        var status: Int = 200
        var json: String = "{}"
        var headers: [String: String] = [:]
        /// No answer at all: the request fails as without network.
        var offline: Bool = false
    }

    static var handler: (Seen) -> Reply = { _ in Reply() }
    static var seen: [Seen] = []
    private static let lock = NSLock()

    static func reset(_ h: @escaping (Seen) -> Reply) {
        lock.lock()
        defer { lock.unlock() }
        handler = h
        seen = []
    }

    static var requests: [Seen] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Stub.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            stream.close()
            bodyData = data
        }
        let seen = Seen(
            method: request.httpMethod ?? "GET",
            url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:],
            body: bodyData.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        )
        Stub.lock.lock()
        Stub.seen.append(seen)
        let h = Stub.handler
        Stub.lock.unlock()
        let reply = h(seen)
        if reply.offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

func client(_ base: String = "https://api.test", tokens: TokenProvider? = nil, retries: Int = 2) -> NotificClient {
    NotificClient(tokens: tokens, config: .init(baseURL: base, maxRetries: retries, session: Stub.session()))
}

let sessionJSON = """
{"token":"nm_ses_abc","session_id":"s1","expires_at":"2999-01-01T00:00:00.123456789Z",
 "user":{"id":"u1","email":"ana@acme.com","handle":"ana","display_name":"Ana"},
 "device":{"id":"d1","name":"iPhone 15 Pro","platform":"ios","current":true}}
"""
