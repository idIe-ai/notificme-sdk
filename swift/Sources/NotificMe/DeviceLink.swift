import Foundation

/// A one-time code that links another device of the person (a watch) to their
/// account: valid for 2 minutes, once. The signed-in device asks for it with
/// [NotificClient.createDeviceLinkCode] and hands it to the new device, which
/// exchanges it with [Auth.linkDevice] for a session of its own.
public struct DeviceLinkCode: Codable, Equatable, Sendable, CustomStringConvertible {
    public var code: String
    public var expiresAt: String

    enum CodingKeys: String, CodingKey {
        case code
        case expiresAt = "expires_at"
    }

    public init(code: String, expiresAt: String) {
        self.code = code
        self.expiresAt = expiresAt
    }

    // The code is a secret: never in logs or crash reports.
    public var description: String { "DeviceLinkCode(code: ***, expiresAt: \(expiresAt))" }
}

/// Plan B, like signing in on a TV: the new device shows [userCode], the
/// person approves it on a signed-in device ([NotificClient.approveDeviceLink]),
/// and the new device polls with [pollToken] every [interval] seconds.
public struct DeviceLinkStart: Codable, Equatable, Sendable, CustomStringConvertible {
    public var userCode: String
    public var pollToken: String
    public var expiresAt: String
    public var interval: Int

    enum CodingKeys: String, CodingKey {
        case interval
        case userCode = "user_code"
        case pollToken = "poll_token"
        case expiresAt = "expires_at"
    }

    public init(userCode: String, pollToken: String, expiresAt: String, interval: Int = 5) {
        self.userCode = userCode
        self.pollToken = pollToken
        self.expiresAt = expiresAt
        self.interval = interval
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userCode = try c.decode(String.self, forKey: .userCode)
        pollToken = try c.decode(String.self, forKey: .pollToken)
        expiresAt = try c.decode(String.self, forKey: .expiresAt)
        interval = c.wholeNumber(.interval, or: 5)
    }

    // The poll token is a secret: never in logs or crash reports.
    public var description: String { "DeviceLinkStart(userCode: \(userCode), pollToken: ***, expiresAt: \(expiresAt), interval: \(interval))" }
}

/// What [Auth.pollDeviceLink] found.
public enum DeviceLinkPoll: Equatable, Sendable {
    /// Not approved yet: ask again after [interval] seconds.
    case pending(expiresAt: String, interval: Int)
    /// Approved: the session of the new device.
    case linked(Session)
}

/// The device the person approved ([NotificClient.approveDeviceLink]).
public struct LinkedDevice: Codable, Equatable, Sendable {
    public var name: String
    public var platform: String

    enum CodingKeys: String, CodingKey { case name, platform }

    public init(name: String = "", platform: String = "") {
        self.name = name
        self.platform = platform
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.value(.name, or: "")
        platform = try c.value(.platform, or: "")
    }
}

extension NotificClient {
    /// A one-time code (2 minutes, once) that links another device of the
    /// person, such as their watch: hand it over (WatchConnectivity) and the
    /// other device calls [Auth.linkDevice]. Not for a company's delegated
    /// session (403).
    public func createDeviceLinkCode() async throws -> DeviceLinkCode {
        try await call("POST", "/v0/devices/link-codes", as: DeviceLinkCode.self)
    }

    /// Approves the code a new device shows ([Auth.startDeviceLink]);
    /// `invalid_code` (404) when wrong or expired.
    public func approveDeviceLink(userCode: String) async throws -> LinkedDevice {
        struct Body: Encodable {
            var userCode: String
            enum CodingKeys: String, CodingKey { case userCode = "user_code" }
        }
        struct Response: Decodable { var device: LinkedDevice? }
        let body = Body(userCode: userCode.trimmingCharacters(in: .whitespacesAndNewlines))
        return try await call("POST", "/v0/devices/link-codes/approve", as: Response.self, body: body).device ?? LinkedDevice()
    }
}

extension Auth {
    /// Exchanges a code from the person's signed-in device
    /// ([NotificClient.createDeviceLinkCode]) for a session of this device,
    /// registered as [device] (a watch: platform `ios` or `other`).
    /// `invalid_link` (401) when it expired or was used.
    public func linkDevice(code: String, device: DeviceInfo, locale: String? = nil) async throws -> Session {
        struct Body: Encodable { var code: String; var locale: String?; var device: DeviceInfo }
        let body = Body(code: code.trimmingCharacters(in: .whitespacesAndNewlines), locale: locale, device: device)
        let data = try await client.raw("POST", "/v0/auth/device-link", body: body, auth: false)
        return try Self.session(data, "Device link did not return a session")
    }

    /// Plan B: a code for this device to show; the person approves it
    /// elsewhere ([NotificClient.approveDeviceLink]) while this device polls
    /// ([pollDeviceLink]).
    public func startDeviceLink(device: DeviceInfo, locale: String? = nil) async throws -> DeviceLinkStart {
        struct Body: Encodable { var locale: String?; var device: DeviceInfo }
        return try await client.call("POST", "/v0/auth/device-link/start", as: DeviceLinkStart.self, body: Body(locale: locale, device: device), auth: false)
    }

    /// Whether the code of [startDeviceLink] was approved; `invalid_link` (401) once it expired.
    public func pollDeviceLink(pollToken: String) async throws -> DeviceLinkPoll {
        struct Body: Encodable {
            var pollToken: String
            enum CodingKeys: String, CodingKey { case pollToken = "poll_token" }
        }
        struct Pending: Decodable {
            var status: String?
            var expiresAt: String?
            var interval: Int?
            enum CodingKeys: String, CodingKey {
                case status, interval
                case expiresAt = "expires_at"
            }
        }
        let data = try await client.raw("POST", "/v0/auth/device-link/poll", body: Body(pollToken: pollToken), auth: false, retry: true)
        let pending = try client.decode(Pending.self, data)
        if pending.status == "pending" {
            return .pending(expiresAt: pending.expiresAt ?? "", interval: pending.interval ?? 5)
        }
        return .linked(try Self.session(data, "Device link did not return a session"))
    }

    /// The session of a sign-in answer; any other answer (sign-up, handoff) is unexpected here.
    private static func session(_ data: Data, _ message: String) throws -> Session {
        struct Probe: Decodable { var status: String? }
        let probe = try? Wire.decoder().decode(Probe.self, from: data)
        if probe?.status == "signup_required" || probe?.status == "handoff" {
            throw NotificMeError(code: ErrorCodes.invalidResponse, message: message)
        }
        do {
            return try Wire.decoder().decode(Session.self, from: data)
        } catch {
            throw NotificMeError(code: ErrorCodes.invalidResponse, message: "\(message): \(error)")
        }
    }
}
