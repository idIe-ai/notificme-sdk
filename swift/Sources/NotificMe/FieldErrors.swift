import Foundation

/// A field the server refused: [path] is a JSON pointer (`/to/2`, `/handle`);
/// [message] is for developers. An e-mail refused by the recipient check
/// (`POST /v0/email-checks`) also brings [reason] (an [EmailCheck] reason:
/// `typo`, `no_domain`…) and, for a typo, the corrected [suggestion].
public struct FieldError: Equatable, Hashable, Sendable {
    public var path: String
    public var message: String
    public var reason: String?
    public var suggestion: String?

    public init(path: String, message: String, reason: String? = nil, suggestion: String? = nil) {
        self.path = path
        self.message = message
        self.reason = reason
        self.suggestion = suggestion
    }
}

extension NotificMeError {
    /// The fields `validation_failed` (and `member_not_found`) point at, from `details.errors`.
    public var fieldErrors: [FieldError] {
        (details?["errors"]?.arrayValue ?? []).compactMap { e in
            guard case .object = e else { return nil }
            return FieldError(
                path: e["path"]?.stringValue ?? "",
                message: e["message"]?.stringValue ?? "",
                reason: e["reason"]?.stringValue,
                suggestion: e["suggestion"]?.stringValue
            )
        }
    }
}

// Error codes of sending, groups and envelopes. Compare with [NotificMeError.code].
extension ErrorCodes {
    // Sending.
    /// More people than the plan allows in one send (422, details `count`, `limit`, `plan`).
    public static let tooManyRecipients = "too_many_recipients"

    // Groups and authority levels.
    /// The workspace's plan lacks the feature (403, details `plan`, `plans`, `feature`).
    public static let planRequired = "plan_required"
    /// Groups only exist in organizations (409).
    public static let personalWorkspace = "personal_workspace"
    public static let groupNotFound = "group_not_found"
    public static let groupHandleTaken = "group_handle_taken"
    public static let groupLimit = "group_limit"
    public static let memberNotFound = "member_not_found"
    public static let unknownAuthorityLevel = "unknown_authority_level"
    /// An authority level left out of the ladder still has people (409, details `key`, `name`, `members`).
    public static let authorityLevelInUse = "authority_level_in_use"

    // Envelopes (server/docs/api-envelopes.md, "Erros").
    public static let envelopeNotFound = "envelope_not_found"
    public static let envelopeNotOpen = "envelope_not_open"
    public static let envelopeExpired = "envelope_expired"
    public static let envelopeAlreadySigned = "envelope_already_signed"
    /// The document or the field layout shown is not the envelope's (409): open it again.
    public static let documentChanged = "document_changed"
    public static let strongAuthRequired = "strong_auth_required"
    /// The app's device has no signing key on this server yet (409): register it and open again.
    public static let deviceKeyNotRegistered = "device_key_not_registered"
    public static let deviceSignatureInvalid = "device_signature_invalid"
    /// The device-key challenge expired or was used (409): open the envelope again for a new one.
    public static let challengeInvalid = "challenge_invalid"
    public static let signatureNotAdopted = "signature_not_adopted"
    public static let signatureChanged = "signature_changed"
    /// The final PDF is still being generated (409).
    public static let fileNotReady = "file_not_ready"
    /// The signed PDF left the vault (410); the verification page still answers.
    public static let vaultExpired = "vault_expired"
    public static let stepUpRequired = "step_up_required"
}
