import Foundation
@testable import NotificMe

/// A client signed in as `nm_ses_test` against the [Stub], without retries.
func signedInStubClient(retries: Int = 0) -> NotificClient {
    let session = Session(token: "nm_ses_test", sessionId: "s1", expiresAt: "2999-01-01T00:00:00Z", user: User(id: "u1"))
    return client(tokens: SessionTokens(storage: InMemorySessionStorage(session)), retries: retries)
}

extension Stub.Seen {
    /// The value of [name] in the query string.
    func queryValue(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    /// The keys of the JSON body object.
    var jsonKeys: Set<String> {
        if case .object(let o) = body { return Set(o.keys) }
        return []
    }
}

/// base64url without padding, both ways.
enum TestBase64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}

/// [path] from the monorepo root, found by walking up from this file; nil outside the monorepo.
func monorepoFile(_ path: String, from file: String = #filePath) -> URL? {
    var dir = URL(fileURLWithPath: file).deletingLastPathComponent()
    while dir.path != "/" {
        let candidate = dir.appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        dir.deleteLastPathComponent()
    }
    return nil
}
