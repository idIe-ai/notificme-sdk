import Foundation

public struct User: Codable, Equatable, Sendable {
    public var id: String
    public var email: String
    public var handle: String
    public var displayName: String
    public var locale: String
    /// Path on the API (`/v0/avatars/…`); nil or empty when there is no photo. Full URL: [NotificClient.urlOf].
    public var avatarUrl: String?
    public var createdAt: String
    /// `choose_new` when the @handle also exists on another server and the older account keeps it.
    public var handleAction: String?

    enum CodingKeys: String, CodingKey {
        case id, email, handle, locale
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case createdAt = "created_at"
        case handleAction = "handle_action"
    }

    public init(
        id: String, email: String = "", handle: String = "", displayName: String = "", locale: String = "en",
        avatarUrl: String? = nil, createdAt: String = "", handleAction: String? = nil
    ) {
        self.id = id
        self.email = email
        self.handle = handle
        self.displayName = displayName
        self.locale = locale
        self.avatarUrl = avatarUrl
        self.createdAt = createdAt
        self.handleAction = handleAction
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        email = try c.value(.email, or: "")
        handle = try c.value(.handle, or: "")
        displayName = try c.value(.displayName, or: "")
        locale = try c.value(.locale, or: "en")
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        createdAt = try c.value(.createdAt, or: "")
        handleAction = try c.decodeIfPresent(String.self, forKey: .handleAction)
    }
}

/// A signed-in session of the person (`nm_ses_…`).
public struct Session: Codable, Equatable, Sendable, CustomStringConvertible {
    public var token: String
    public var sessionId: String
    public var expiresAt: String
    public var user: User
    /// This device as the server registered it (sent when signing in with a [DeviceInfo]).
    public var device: Device?

    enum CodingKeys: String, CodingKey {
        case token, user, device
        case sessionId = "session_id"
        case expiresAt = "expires_at"
    }

    public init(token: String, sessionId: String, expiresAt: String, user: User, device: Device? = nil) {
        self.token = token
        self.sessionId = sessionId
        self.expiresAt = expiresAt
        self.user = user
        self.device = device
    }

    /// True when [expiresAt] is in the past (an unreadable date counts as valid).
    public func isExpired(now: Date = Date()) -> Bool {
        guard let at = Timestamps.parse(expiresAt) else { return false }
        return at <= now
    }

    // The token is a secret: never in logs or crash reports.
    public var description: String { "Session(sessionId: \(sessionId), user: \(user.id), expiresAt: \(expiresAt), token: ***)" }
}

/// The device being signed in, so the person can see and revoke it.
public struct DeviceInfo: Codable, Equatable, Sendable {
    public var name: String?
    /// `android`, `ios`, `web`, `wearos` or `other`.
    public var platform: String
    /// `fcm` or `apns`.
    public var pushProvider: String?
    public var pushToken: String?
    public var appVersion: String?
    public var osVersion: String?

    enum CodingKeys: String, CodingKey {
        case name, platform
        case pushProvider = "push_provider"
        case pushToken = "push_token"
        case appVersion = "app_version"
        case osVersion = "os_version"
    }

    public init(
        name: String? = nil, platform: String = "ios", pushProvider: String? = nil, pushToken: String? = nil,
        appVersion: String? = nil, osVersion: String? = nil
    ) {
        self.name = name
        self.platform = platform
        self.pushProvider = pushProvider
        self.pushToken = pushToken
        self.appVersion = appVersion
        self.osVersion = osVersion
    }
}

/// `POST /v0/auth/start`: a code went to the e-mail.
public struct LoginCodeSent: Decodable, Equatable, Sendable {
    /// Seconds until the code expires.
    public var expiresIn: Int
    public var codeLength: Int

    enum CodingKeys: String, CodingKey {
        case expiresIn = "expires_in"
        case codeLength = "code_length"
    }

    public init(expiresIn: Int = 0, codeLength: Int = 8) {
        self.expiresIn = expiresIn
        self.codeLength = codeLength
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        expiresIn = try c.value(.expiresIn, or: 0)
        codeLength = try c.value(.codeLength, or: 8)
    }
}

/// Result of proving an e-mail (code or magic link).
public enum SignInResult: Equatable, Sendable {
    case signedIn(Session)
    /// The e-mail has no account yet; finish with [Auth.signUp].
    case signupRequired(SignupRequired)
    /// The e-mail lives on another server of notific.me: finish with [Auth.completeHandoff].
    case handoff(Handoff)
}

public struct SignupRequired: Decodable, Equatable, Sendable {
    public var signupToken: String
    public var email: String
    public var expiresAt: String
    public var suggestedHandle: String

    enum CodingKeys: String, CodingKey {
        case email
        case signupToken = "signup_token"
        case expiresAt = "expires_at"
        case suggestedHandle = "suggested_handle"
    }

    public init(signupToken: String, email: String, expiresAt: String = "", suggestedHandle: String = "") {
        self.signupToken = signupToken
        self.email = email
        self.expiresAt = expiresAt
        self.suggestedHandle = suggestedHandle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signupToken = try c.decode(String.self, forKey: .signupToken)
        email = try c.value(.email, or: "")
        expiresAt = try c.value(.expiresAt, or: "")
        suggestedHandle = try c.value(.suggestedHandle, or: "")
    }
}

/// The e-mail lives on another server of notific.me (its home cell [cellId]):
/// the server you asked answered with a one-time pass (60 s, single use)
/// instead of a session. Servers only send it with the global identity on.
public struct Handoff: Decodable, Equatable, Sendable, CustomStringConvertible {
    public var cellId: String
    public var token: String
    public var expiresAt: String

    enum CodingKeys: String, CodingKey {
        case token
        case cellId = "cell_id"
        case expiresAt = "expires_at"
    }

    public init(cellId: String, token: String, expiresAt: String = "") {
        self.cellId = cellId
        self.token = token
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cellId = try c.decode(String.self, forKey: .cellId)
        token = try c.decode(String.self, forKey: .token)
        expiresAt = try c.value(.expiresAt, or: "")
    }

    // The pass is a secret: never in logs or crash reports.
    public var description: String { "Handoff(cellId: \(cellId), token: ***, expiresAt: \(expiresAt))" }
}

public struct Workspace: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var name: String
    /// `personal` or `org`.
    public var kind: String
    /// `owner`, `admin`, `member` or `guest`.
    public var role: String
    public var plan: String
    public var logoUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, handle, name, kind, role, plan
        case logoUrl = "logo_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.value(.handle, or: "")
        name = try c.value(.name, or: "")
        kind = try c.value(.kind, or: "")
        role = try c.value(.role, or: "")
        plan = try c.value(.plan, or: "")
        logoUrl = try c.decodeIfPresent(String.self, forKey: .logoUrl)
    }

    /// Owners and admins may change the workspace's rules.
    public var canManage: Bool { role == "owner" || role == "admin" }
}

/// `GET /v0/me`.
public struct Me: Codable, Equatable, Sendable {
    public var user: User
    public var workspaces: [Workspace]
    public var syncCursor: Int64
    /// The device of this session, if it was registered.
    public var device: Device?
    public var pendingInvites: Int

    enum CodingKeys: String, CodingKey {
        case user, workspaces, device
        case syncCursor = "sync_cursor"
        case pendingInvites = "pending_invites"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try c.decode(User.self, forKey: .user)
        workspaces = try c.value(.workspaces, or: [])
        syncCursor = try c.value(.syncCursor, or: 0)
        device = try c.decodeIfPresent(Device.self, forKey: .device)
        pendingInvites = try c.value(.pendingInvites, or: 0)
    }
}

/// A device of the person (`GET /v0/devices`). The push token is never returned.
public struct Device: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var platform: String
    public var pushProvider: String?
    public var hasPushToken: Bool
    public var appVersion: String?
    public var osVersion: String?
    public var createdAt: String
    public var lastSeenAt: String?
    public var revokedAt: String?
    /// The device of the session making the request.
    public var current: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, platform, current
        case pushProvider = "push_provider"
        case hasPushToken = "has_push_token"
        case appVersion = "app_version"
        case osVersion = "os_version"
        case createdAt = "created_at"
        case lastSeenAt = "last_seen_at"
        case revokedAt = "revoked_at"
    }

    public init(
        id: String, name: String = "", platform: String = "", pushProvider: String? = nil, hasPushToken: Bool = false,
        appVersion: String? = nil, osVersion: String? = nil, createdAt: String = "", lastSeenAt: String? = nil,
        revokedAt: String? = nil, current: Bool = false
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.pushProvider = pushProvider
        self.hasPushToken = hasPushToken
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
        self.revokedAt = revokedAt
        self.current = current
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.value(.name, or: "")
        platform = try c.value(.platform, or: "")
        pushProvider = try c.decodeIfPresent(String.self, forKey: .pushProvider)
        hasPushToken = try c.value(.hasPushToken, or: false)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion)
        osVersion = try c.decodeIfPresent(String.self, forKey: .osVersion)
        createdAt = try c.value(.createdAt, or: "")
        lastSeenAt = try c.decodeIfPresent(String.self, forKey: .lastSeenAt)
        revokedAt = try c.decodeIfPresent(String.self, forKey: .revokedAt)
        current = try c.value(.current, or: false)
    }
}

/// Fields to change on a device (`PATCH /v0/devices/{id}`); nil keeps, `""` clears the push token.
public struct DeviceUpdate: Encodable, Equatable, Sendable {
    public var name: String?
    public var pushProvider: String?
    public var pushToken: String?
    public var appVersion: String?
    public var osVersion: String?

    enum CodingKeys: String, CodingKey {
        case name
        case pushProvider = "push_provider"
        case pushToken = "push_token"
        case appVersion = "app_version"
        case osVersion = "os_version"
    }

    public init(name: String? = nil, pushProvider: String? = nil, pushToken: String? = nil, appVersion: String? = nil, osVersion: String? = nil) {
        self.name = name
        self.pushProvider = pushProvider
        self.pushToken = pushToken
        self.appVersion = appVersion
        self.osVersion = osVersion
    }
}

/// `POST /v0/push/test`: how many devices got it.
public struct PushTestResult: Decodable, Equatable, Sendable {
    public var devices: Int
    public var sent: Int
    public var invalid: Int
    public var retryable: Int
    public var failed: Int

    enum CodingKeys: String, CodingKey { case devices, sent, invalid, retryable, failed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        devices = try c.value(.devices, or: 0)
        sent = try c.value(.sent, or: 0)
        invalid = try c.value(.invalid, or: 0)
        retryable = try c.value(.retryable, or: 0)
        failed = try c.value(.failed, or: 0)
    }
}

/// Timestamps of the API (RFC 3339, with up to nanoseconds).
public enum Timestamps {
    /// The date of [text], or nil when it is not RFC 3339. Fractions beyond
    /// milliseconds (the server sends nanoseconds) are kept to the millisecond.
    public static func parse(_ text: String) -> Date? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let tIndex = t.firstIndex(where: { $0 == "T" || $0 == "t" }) else { return nil }
        var base = t
        var fraction = 0.0
        if let dot = t[tIndex...].firstIndex(of: ".") {
            let digits = t[t.index(after: dot)...].prefix(while: \.isNumber)
            guard !digits.isEmpty else { return nil }
            fraction = Double("0." + digits) ?? 0
            base = String(t[..<dot]) + String(t[t.index(after: dot)...].dropFirst(digits.count))
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        guard let date = f.date(from: base) else { return nil }
        return date.addingTimeInterval(fraction)
    }
}
