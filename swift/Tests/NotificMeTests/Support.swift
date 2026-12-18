import Foundation
@testable import NotificMe

/// A signed-in person whose token never changes.
final class FixedToken: TokenProvider {
    let value: String
    init(_ value: String = "nm_ses_test") { self.value = value }
    func token(refresh: Bool) async -> String? { value }
}

/// A client with a session and no retries, so a request "without network" fails at once.
func signedIn(retries: Int = 0) -> NotificClient {
    client(tokens: FixedToken(), retries: retries)
}

func ok(_ json: String, status: Int = 200) -> Stub.Reply { Stub.Reply(status: status, json: json) }
let notFound = Stub.Reply(status: 404, json: "{}")
/// The request never reaches the server.
let noNetwork = Stub.Reply(offline: true)

extension Stub.Seen {
    var path: String { url.path }

    func query(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// The requests made to [path], in order.
func requests(to path: String) -> [Stub.Seen] { Stub.requests.filter { $0.path == path } }

func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try Wire.decoder().decode(T.self, from: Data(json.utf8))
}

/// [value] written as JSON and read back, to compare without caring for key order.
func tree<T: Encodable>(_ value: T) throws -> JSONValue {
    try Wire.decoder().decode(JSONValue.self, from: Wire.encoder().encode(value))
}

/// A sync page of [changes] (JSON objects).
func page(_ changes: [String], next: Int64, hasMore: Bool = false, reset: Bool = false) -> String {
    #"{"changes":[\#(changes.joined(separator: ","))],"next_cursor":\#(next),"has_more":\#(hasMore),"reset":\#(reset)}"#
}

/// An [InboxCache] in memory that remembers every save.
actor MemoryCache: InboxCache {
    var snap: InboxSnapshot?
    private(set) var saved: [InboxSnapshot] = []

    init(_ snap: InboxSnapshot? = nil) { self.snap = snap }

    func load() async throws -> InboxSnapshot? { snap }

    func save(_ snapshot: InboxSnapshot) async throws {
        snap = snapshot
        saved.append(snapshot)
    }

    func clear() async throws { snap = nil }
}

/// A value shared with code that runs elsewhere (a `@Sendable` callback).
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    init(_ value: T) { stored = value }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            stored = newValue
        }
    }
}
