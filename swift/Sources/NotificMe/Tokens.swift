import Foundation

/// Gives the client the person's token.
///
/// - Inside your company app, fetch a short token from **your backend**,
///   which issues it for the person signed in through your SSO.
/// - In an app where the person signs in to notific.me itself, use
///   [SessionTokens] with [Auth].
public protocol TokenProvider: AnyObject, Sendable {
    /// The token, or nil when there is no signed-in person. [refresh] is true
    /// after the server rejected the last token: fetch a new one or return nil.
    func token(refresh: Bool) async -> String?
}

/// Where [SessionTokens] keeps the session between launches.
public protocol SessionStorage: AnyObject, Sendable {
    func load() -> Session?
    /// nil clears it.
    func save(_ session: Session?)
}

public final class InMemorySessionStorage: SessionStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var session: Session?

    public init(_ session: Session? = nil) { self.session = session }

    public func load() -> Session? { lock.locked { session } }

    public func save(_ session: Session?) { lock.locked { self.session = session } }
}

/// [TokenProvider] for a notific.me login session. A session can't be
/// refreshed: when it expires or the server rejects it, it is cleared and
/// [onChange] is called with nil (show the sign-in screen).
public final class SessionTokens: TokenProvider, @unchecked Sendable {
    private let storage: SessionStorage
    private let lock = NSLock()
    private var current: Session?

    /// Called (on any thread) when the session is set or cleared.
    public var onChange: (@Sendable (Session?) -> Void)?

    public init(storage: SessionStorage = InMemorySessionStorage()) {
        self.storage = storage
        let loaded = storage.load()
        current = (loaded?.isExpired() ?? true) ? nil : loaded
    }

    public var session: Session? { lock.locked { current } }

    public func set(_ session: Session?) {
        lock.locked {
            storage.save(session)
            current = session
        }
        onChange?(session)
    }

    public func token(refresh: Bool) async -> String? {
        guard let s = session else { return nil }
        if refresh || s.isExpired() {
            set(nil)
            return nil
        }
        return s.token
    }
}

extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
