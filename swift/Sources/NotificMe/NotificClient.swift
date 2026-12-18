import Foundation

/// Client for the consumption side of notific.me: the person's account,
/// devices and (in later versions) inbox, question sets and replies.
///
/// It uses a **person token**, never a service token. Build one per
/// signed-in person.
///
/// ```swift
/// let tokens = SessionTokens()
/// let client = NotificClient(tokens: tokens)
/// let sent = try await client.auth.start(email: "ana@acme.com")
/// ```
public final class NotificClient: @unchecked Sendable {
    public struct Config: Sendable {
        /// API origin, without a trailing slash.
        public var baseURL: String
        /// Sent as `User-Agent`, e.g. `my-intranet-ios/2.3`.
        public var userAgent: String
        public var requestTimeout: TimeInterval
        /// Retries of safe requests on network errors, 429 and 5xx.
        public var maxRetries: Int
        /// Platform sent with reactions (`ios`, `android`, `web`).
        public var platform: String?
        /// Your own session (tests, proxies). Default: an ephemeral one, so
        /// nothing with the token is cached on disk.
        public var session: URLSession?
        /// Accept a cell from `GET /v0/auth/cells` at `http://` on a loopback
        /// host, to test sign-in between cells against lab cells. Only for
        /// debug builds; every store build accepts only `https://` cells.
        public var allowLoopbackHttpCells: Bool

        public init(
            baseURL: String = NotificClient.defaultBaseURL,
            userAgent: String = "notificme-swift/\(NotificClient.version)",
            requestTimeout: TimeInterval = 30,
            maxRetries: Int = 2,
            platform: String? = nil,
            session: URLSession? = nil,
            allowLoopbackHttpCells: Bool = false
        ) {
            self.baseURL = baseURL
            self.userAgent = userAgent
            self.requestTimeout = requestTimeout
            self.maxRetries = maxRetries
            self.platform = platform
            self.session = session
            self.allowLoopbackHttpCells = allowLoopbackHttpCells
        }
    }

    public static let defaultBaseURL = "https://api.notific.me"
    public static let version = "0.1.0"

    public let config: Config
    /// [Config.baseURL] without trailing slashes.
    public let baseURL: String
    let tokens: TokenProvider?
    let http: URLSession

    /// [tokens] may be nil only for [auth] calls.
    public init(tokens: TokenProvider? = nil, config: Config = Config()) {
        self.tokens = tokens
        self.config = config
        var base = config.baseURL
        while base.hasSuffix("/") { base.removeLast() }
        self.baseURL = base
        self.http = config.session ?? URLSession(configuration: .ephemeral)
    }

    /// Sign in by e-mail (code or magic link). Works without a token.
    public var auth: Auth { Auth(client: self) }

    /// The signed-in person, their workspaces and the current sync cursor.
    public func me() async throws -> Me {
        try await call("GET", "/v0/me", as: Me.self)
    }

    /// Full URL of a path the API returns (avatars, logos); nil when there is none.
    public func urlOf(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: path.hasPrefix("/") ? baseURL + path : path)
    }

    // MARK: - Devices

    /// The person's devices; revoked ones only with [includeRevoked].
    public func devices(includeRevoked: Bool = false) async throws -> [Device] {
        struct List: Decodable { var devices: [Device]? }
        let query = includeRevoked ? ["include_revoked": "true"] : [:]
        return try await call("GET", "/v0/devices", as: List.self, query: query).devices ?? []
    }

    /// Registers the device of this session, or updates it when the session
    /// already has one. Send every field: a missing push token is cleared.
    public func registerDevice(_ device: DeviceInfo) async throws -> Device {
        try await call("POST", "/v0/devices", as: Device.self, body: device)
    }

    /// Changes only the given fields; `pushToken: ""` stops push to it.
    public func updateDevice(id: String, _ update: DeviceUpdate) async throws -> Device {
        try await call("PATCH", "/v0/devices/\(id.pathEncoded)", as: Device.self, body: update)
    }

    /// Revokes a device and ends its sessions (signing out, when it is this device).
    public func revokeDevice(id: String) async throws {
        _ = try await call("DELETE", "/v0/devices/\(id.pathEncoded)", as: JSONValue.self)
    }

    /// Sends a test push to the person's devices that have a push token.
    public func pushTest() async throws -> PushTestResult {
        try await call("POST", "/v0/push/test", as: PushTestResult.self)
    }

    // MARK: - HTTP

    struct Empty: Encodable {}

    func call<T: Decodable>(
        _ method: String,
        _ path: String,
        as type: T.Type,
        query: [String: String] = [:],
        body: (any Encodable)? = nil,
        auth: Bool = true,
        retry: Bool? = nil
    ) async throws -> T {
        let data = try await raw(method, path, query: query, body: body, auth: auth, retry: retry)
        return try decode(T.self, data)
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let source = data.isEmpty || data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) ? Data("null".utf8) : data
        do {
            return try Wire.decoder().decode(T.self, from: source)
        } catch {
            throw NotificMeError(code: ErrorCodes.invalidResponse, message: "Unexpected response: \(error)")
        }
    }

    /// The body of a 2xx answer. Retries safe requests on network errors,
    /// 429 and 5xx; after a 401 asks [tokens] for a new token once.
    func raw(
        _ method: String,
        _ path: String,
        query: [String: String] = [:],
        body: (any Encodable)? = nil,
        auth: Bool = true,
        retry: Bool? = nil
    ) async throws -> Data {
        let retrySafe = retry ?? (method == "GET")
        let bodyData: Data? = try body.map { b in
            do { return try Wire.encoder().encode(b) } catch {
                throw NotificMeError(code: "invalid_request", message: "Could not encode the request: \(error)")
            }
        }
        var attempt = 0
        var refreshed = false
        while true {
            var token: String?
            if auth {
                guard let t = await tokens?.token(refresh: false) else {
                    throw NotificMeError(code: ErrorCodes.unauthorized, message: "No signed-in person")
                }
                token = t
            }
            var request = URLRequest(url: try url(path, query: query), timeoutInterval: config.requestTimeout)
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            if let bodyData {
                request.httpBody = bodyData
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }

            let data: Data
            let response: HTTPURLResponse
            do {
                let (d, r) = try await http.data(for: request)
                guard let h = r as? HTTPURLResponse else {
                    throw NotificMeError(code: ErrorCodes.invalidResponse, message: "Not an HTTP response")
                }
                data = d
                response = h
            } catch let e as NotificMeError {
                throw e
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                    throw CancellationError()
                }
                if retrySafe && attempt < config.maxRetries {
                    try await Task.sleep(nanoseconds: backoff(attempt, retryAfter: nil))
                    attempt += 1
                    continue
                }
                if (error as? URLError)?.code == .timedOut {
                    throw NotificMeError(code: ErrorCodes.timeout, message: "Request timed out after \(Int(config.requestTimeout)) s")
                }
                throw NotificMeError(code: ErrorCodes.networkError, message: error.localizedDescription)
            }

            let status = response.statusCode
            if (200...299).contains(status) { return data }
            let error = NotificMeError.api(
                status: status, body: data,
                retryAfter: response.value(forHTTPHeaderField: "Retry-After"),
                requestIdHeader: response.value(forHTTPHeaderField: "X-Request-Id")
            )
            if status == 401, token != nil, !refreshed {
                refreshed = true
                if await tokens?.token(refresh: true) != nil { continue }
            }
            if retrySafe, status == 429 || status >= 500, attempt < config.maxRetries {
                try await Task.sleep(nanoseconds: backoff(attempt, retryAfter: error.retryAfterSeconds))
                attempt += 1
                continue
            }
            throw error
        }
    }

    private func url(_ path: String, query: [String: String]) throws -> URL {
        guard var c = URLComponents(string: baseURL + path) else {
            throw NotificMeError(code: "invalid_request", message: "Invalid URL: \(baseURL + path)")
        }
        if !query.isEmpty {
            c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = c.url else { throw NotificMeError(code: "invalid_request", message: "Invalid URL: \(baseURL + path)") }
        return url
    }

    private func backoff(_ attempt: Int, retryAfter: Int?) -> UInt64 {
        if let retryAfter { return UInt64(min(retryAfter, 60)) * 1_000_000_000 }
        let exp = min(500 << attempt, 8_000)
        let ms = exp / 2 + Int.random(in: 0...(exp / 2))
        return UInt64(ms) * 1_000_000
    }
}

extension String {
    /// One path segment, percent-encoded (`/` included).
    var pathEncoded: String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
