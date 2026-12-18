import Foundation

/// Every error thrown by the client.
///
/// [code] is stable: the server's `error.code` for API errors
/// (`invalid_code`, `rate_limited`, …), or one of `unauthorized`, `timeout`,
/// `network_error`, `invalid_response` for failures on this side. Translate
/// [code] for people; [message] and [serverMessage] are for developers.
public struct NotificMeError: Error, CustomStringConvertible, Sendable {
    public let code: String
    public let message: String
    /// HTTP status when the API answered; nil when it never did (network, timeout).
    public let status: Int?
    /// Developer-facing message from the server.
    public let serverMessage: String?
    public let details: JSONValue?
    public let requestId: String?
    /// Seconds from the `Retry-After` header.
    public let retryAfterSeconds: Int?

    public init(
        code: String,
        message: String,
        status: Int? = nil,
        serverMessage: String? = nil,
        details: JSONValue? = nil,
        requestId: String? = nil,
        retryAfterSeconds: Int? = nil
    ) {
        self.code = code
        self.message = message
        self.status = status
        self.serverMessage = serverMessage
        self.details = details
        self.requestId = requestId
        self.retryAfterSeconds = retryAfterSeconds
    }

    /// The API answered with a non-2xx status.
    public var isAPIError: Bool { status != nil }

    /// A text field of [details] (`signup_url` of `turnstile_required`…).
    public func detail(_ name: String) -> String? { details?[name]?.stringValue }

    /// A number field of [details].
    public func detailInt(_ name: String) -> Int? { details?[name]?.intValue }

    public var description: String { message }

    /// Builds the error of a non-2xx answer from its body (`{ "error": { code, message, details }, "request_id" }`).
    static func api(status: Int, body: Data, retryAfter: String?, requestIdHeader: String?) -> NotificMeError {
        let json = try? Wire.decoder().decode(JSONValue.self, from: body)
        let err = json?["error"]
        let code = err?["code"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? statusCode(status)
        let serverMessage = err?["message"]?.stringValue
        return NotificMeError(
            code: code,
            message: "notific.me API error \(status) (\(code))" + (serverMessage.map { ": \($0)" } ?? ""),
            status: status,
            serverMessage: serverMessage,
            details: err?["details"],
            requestId: json?["request_id"]?.stringValue ?? requestIdHeader,
            retryAfterSeconds: retryAfter.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        )
    }

    private static func statusCode(_ status: Int) -> String {
        switch status {
        case 401: return ErrorCodes.unauthorized
        case 403: return ErrorCodes.forbidden
        case 404: return "not_found"
        case 409: return "conflict"
        case 429: return ErrorCodes.rateLimited
        case 503: return "unavailable"
        case 500...: return "internal_error"
        default: return "bad_request"
        }
    }
}

/// Error codes worth a specific message or flow. Compare with [NotificMeError.code].
public enum ErrorCodes {
    public static let unauthorized = "unauthorized"
    public static let forbidden = "forbidden"
    public static let networkError = "network_error"
    public static let timeout = "timeout"
    public static let invalidResponse = "invalid_response"
    public static let validationFailed = "validation_failed"
    public static let rateLimited = "rate_limited"

    // Sign-in.
    public static let invalidCode = "invalid_code"
    public static let invalidLink = "invalid_link"
    public static let accountDisabled = "account_disabled"
    public static let handleTaken = "handle_taken"
    public static let handleReserved = "handle_reserved"
    public static let invalidHandle = "invalid_handle"
    public static let signupClosed = "signup_closed"

    /// The link or the sign-in points to a cell the entry server does not list.
    public static let unknownCell = "unknown_cell"
    /// The one-time pass between cells expired or was used.
    public static let invalidHandoff = "invalid_handoff"
    /// The global @handle registry is out for a moment.
    public static let handleRegistryUnavailable = "handle_registry_unavailable"

    /// The server requires the Cloudflare challenge for new accounts: create it on the web (`details.signup_url`).
    public static let turnstileRequired = "turnstile_required"
    public static let turnstileFailed = "turnstile_failed"
}
