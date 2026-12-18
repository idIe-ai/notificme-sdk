import Foundation

/// Contacts and sending from the interface: the person's own contacts (by
/// `@handle`, with consent), the members of their organizations, and the
/// messages and questionnaires they send to them.
///
/// These calls need the person's own sign-in: a delegated session issued by a
/// company gets `forbidden`.
public struct People: Sendable {
    let client: NotificClient

    /// Contacts, requests received and sent, blocked people and organization members.
    public func overview() async throws -> ContactsOverview {
        try await client.call("GET", "/v0/me/contacts", as: ContactsOverview.self)
    }

    /// The person behind [handle] and how they relate to the signed-in person.
    public func lookup(handle: String) async throws -> PersonLookup {
        try await client.call("GET", "/v0/me/contacts/lookup", as: PersonLookup.self, query: ["handle": handle])
    }

    /// Adds [handle] to the contacts. With the right [pin] (the PIN of their
    /// `@handle`) they become a contact right away; without it a request
    /// waits for their answer. Errors: `contact_pin_required`,
    /// `contact_pin_invalid`, `contact_requests_closed`, `recipient_blocked`,
    /// `already_contact`, `handle_not_found`.
    public func add(handle: String, pin: String? = nil, note: String? = nil) async throws -> AddContactResult {
        let body = AddBody(handle: handle, email: nil, pin: Self.nonBlank(pin), note: Self.nonBlank(note))
        return try await client.call("POST", "/v0/me/contacts", as: AddContactResult.self, body: body)
    }

    /// Invites someone by e-mail; the answer never tells whether the e-mail has an account.
    public func invite(email: String, note: String? = nil) async throws -> AddContactResult {
        let body = AddBody(handle: nil, email: email, pin: nil, note: Self.nonBlank(note))
        return try await client.call("POST", "/v0/me/contacts", as: AddContactResult.self, body: body)
    }

    public func accept(requestId: String) async throws -> Contact {
        struct Accepted: Decodable { var contact: Contact }
        return try await client.call("POST", "/v0/me/contacts/requests/\(requestId.pathEncoded)/accept", as: Accepted.self).contact
    }

    /// Declines quietly: the other person is not told.
    public func decline(requestId: String) async throws {
        _ = try await client.call("POST", "/v0/me/contacts/requests/\(requestId.pathEncoded)/decline", as: JSONValue.self)
    }

    /// Cancels a request the person sent.
    public func cancel(requestId: String) async throws {
        _ = try await client.call("DELETE", "/v0/me/contacts/requests/\(requestId.pathEncoded)", as: JSONValue.self)
    }

    /// Removes the contact on both sides.
    public func remove(userId: String) async throws {
        _ = try await client.call("DELETE", "/v0/me/contacts/\(userId.pathEncoded)", as: JSONValue.self)
    }

    /// Blocks [userId] without telling them; they only find out if they try to send.
    public func block(userId: String) async throws {
        struct Body: Encodable {
            var userId: String
            enum CodingKeys: String, CodingKey { case userId = "user_id" }
        }
        _ = try await client.call("POST", "/v0/me/contacts/blocks", as: JSONValue.self, body: Body(userId: userId))
    }

    public func unblock(userId: String) async throws {
        _ = try await client.call("DELETE", "/v0/me/contacts/blocks/\(userId.pathEncoded)", as: JSONValue.self)
    }

    /// Who may add the person and whether they have a PIN (`GET /v0/me/privacy`).
    public func privacy() async throws -> Privacy {
        try await client.call("GET", "/v0/me/privacy", as: Privacy.self)
    }

    /// Changes [policy] (`anyone`, `pin` or `nobody`) and/or the [pin] (4 to 8
    /// digits; `""` removes it). Nil keeps a field.
    public func setPrivacy(policy: String? = nil, pin: String? = nil) async throws -> Privacy {
        struct Body: Encodable {
            var invitePolicy: String?
            var pin: String?
            enum CodingKeys: String, CodingKey {
                case pin
                case invitePolicy = "invite_policy"
            }
        }
        return try await client.call("PATCH", "/v0/me/privacy", as: Privacy.self, body: Body(invitePolicy: policy, pin: pin))
    }

    /// Sends a message or a questionnaire. Errors: `recipient_not_found`,
    /// `recipient_blocked`, `compose_forbidden`, `too_many_recipients` (more
    /// people than the plan allows in one send), `validation_failed` (with
    /// the paths in [NotificMeError.fieldErrors], e.g. an unknown group or
    /// authority level at `/to/2`), `plan_required` (a questionnaire with
    /// [Compose.requireSignature] below the Pro plan, or [Compose.requireFace]
    /// below Business), `face_disabled`.
    public func send(_ compose: Compose) async throws -> ComposeResult {
        try await client.call("POST", "/v0/me/compose", as: ComposeResult.self, body: compose)
    }

    /// How many people a send to [to] from [from] would reach (groups opened
    /// now, nobody twice, never the sender) and the plan's limit, to show
    /// "This goes to 230 people" before sending. Errors like [send].
    public func preview(to: [String], from: String? = nil) async throws -> ComposePreview {
        struct Body: Encodable { var from: String?; var to: [String] }
        return try await client.call("POST", "/v0/me/compose/preview", as: ComposePreview.self, body: Body(from: Self.nonBlank(from), to: to))
    }

    /// Who the e-mail typed in "To" belongs to, so the recipient can show as
    /// that person: a contact with that verified e-mail (personal, [from]
    /// nil) or the member whose membership e-mail it is (the organization
    /// [from]). Nil when it is neither (`recipient_not_found`, the same answer
    /// whether or not the e-mail has an account); other errors are thrown.
    /// [recipientCheck] also says how an e-mail of someone outside would go.
    public func recipientByEmail(_ email: String, from: String? = nil) async throws -> Person? {
        try await recipientCheck(email: email, from: from).person
    }

    /// Checks the e-mail typed in "To": the person (contact or member) or,
    /// for someone outside, how it would go ([RecipientCheck.delivery]):
    /// `email` (personal: the e-mail inbox, Pro plan; [RecipientCheck.planRequired]
    /// is `pro` on the free plan) or `invite` (organization owner/admin: a
    /// guest invite, and the message waits until it is accepted). The answer
    /// is the same whether or not the e-mail has an account.
    public func recipientCheck(email: String, from: String? = nil) async throws -> RecipientCheck {
        struct Found: Decodable { var person: Person }
        var query = ["email": email]
        if let from = Self.nonBlank(from) { query["from"] = from }
        do {
            let found = try await client.call("GET", "/v0/me/compose/recipient", as: Found.self, query: query)
            return RecipientCheck(person: found.person)
        } catch let e as NotificMeError where e.status == 422 && e.code == "recipient_not_found" {
            return RecipientCheck(person: nil, delivery: e.detail("delivery"), planRequired: e.detail("plan_required"))
        }
    }

    /// Whether each e-mail can receive (`POST /v0/email-checks`, up to 50; 120
    /// per minute per person): [EmailCheck.Verdict.invalid] (do not send:
    /// [EmailCheck.reason] and, for a typo, [EmailCheck.suggestion]),
    /// [EmailCheck.Verdict.valid] or [EmailCheck.Verdict.unknown] (could not
    /// confirm; never blocks). Results come in the order asked.
    public func checkEmails(_ emails: [String]) async throws -> [EmailCheck] {
        struct Body: Encodable { var emails: [String] }
        struct Results: Decodable { var results: [EmailCheck]? }
        return try await client.call("POST", "/v0/email-checks", as: Results.self, body: Body(emails: emails)).results ?? []
    }

    /// What the person sent, newest first.
    public func sent(cursor: String? = nil, limit: Int = 50) async throws -> SentPage {
        var query = ["limit": String(limit)]
        if let cursor { query["cursor"] = cursor }
        return try await client.call("GET", "/v0/me/sent", as: SentPage.self, query: query)
    }

    /// One sent item with who read, acknowledged and answered, and the answers.
    public func sentItem(id: String) async throws -> SentDetail {
        try await client.call("GET", "/v0/me/sent/\(id.pathEncoded)", as: SentDetail.self)
    }

    public func templates() async throws -> [FormTemplate] {
        struct List: Decodable { var items: [FormTemplate]? }
        return try await client.call("GET", "/v0/me/templates", as: List.self).items ?? []
    }

    /// Saves a questionnaire as a template ([FormTemplate.id] empty = new).
    public func saveTemplate(_ template: FormTemplate) async throws -> FormTemplate {
        if template.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await client.call("POST", "/v0/me/templates", as: FormTemplate.self, body: template)
        }
        return try await client.call("PUT", "/v0/me/templates/\(template.id.pathEncoded)", as: FormTemplate.self, body: template)
    }

    public func deleteTemplate(id: String) async throws {
        _ = try await client.call("DELETE", "/v0/me/templates/\(id.pathEncoded)", as: JSONValue.self)
    }

    /// [text], or nil when it is nil or only spaces.
    private static func nonBlank(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private struct AddBody: Encodable {
        var handle: String?
        var email: String?
        var pin: String?
        var note: String?
    }
}

extension NotificClient {
    /// Contacts, organization members and sending messages and questionnaires to them.
    public var people: People { People(client: self) }
}

// MARK: - Models

/// One result of [People.checkEmails].
public struct EmailCheck: Codable, Equatable, Hashable, Sendable {
    /// Values of [verdict].
    public enum Verdict {
        public static let valid = "valid"
        public static let invalid = "invalid"
        public static let unknown = "unknown"
    }

    public var email: String
    /// [Verdict.valid], [Verdict.invalid] or [Verdict.unknown].
    public var verdict: String
    /// Invalid: `syntax`, `no_domain`, `null_mx`, `no_mx`, `disposable`,
    /// `typo`, `no_reply`, `suppressed` or `mailbox_missing`. Otherwise
    /// `history`, `accepted`, `unverified`, `catch_all`, `dns_error`,
    /// `probe_failed` or `pending`.
    public var reason: String
    /// Typo: the corrected address.
    public var suggestion: String?

    enum CodingKeys: String, CodingKey { case email, verdict, reason, suggestion }

    public init(email: String, verdict: String, reason: String = "", suggestion: String? = nil) {
        self.email = email
        self.verdict = verdict
        self.reason = reason
        self.suggestion = suggestion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        email = try c.decode(String.self, forKey: .email)
        verdict = try c.decode(String.self, forKey: .verdict)
        reason = try c.value(.reason, or: "")
        suggestion = try c.decodeIfPresent(String.self, forKey: .suggestion)
    }

    /// Do not send to this address.
    public var invalid: Bool { verdict == Verdict.invalid }
}

/// What [People.recipientCheck] found: the [person] (contact or member) or,
/// for an e-mail outside, how it would go.
public struct RecipientCheck: Codable, Equatable, Hashable, Sendable {
    /// Values of [delivery].
    public enum Delivery {
        public static let email = "email"
        public static let invite = "invite"
    }

    public var person: Person?
    /// `email` (the e-mail inbox), `invite` (guest invite) or nil (it does not go).
    public var delivery: String?
    /// On the free plan, the plan that would allow sending by e-mail (`pro`).
    public var planRequired: String?

    enum CodingKeys: String, CodingKey {
        case person, delivery
        case planRequired = "plan_required"
    }

    public init(person: Person? = nil, delivery: String? = nil, planRequired: String? = nil) {
        self.person = person
        self.delivery = delivery
        self.planRequired = planRequired
    }

    /// Goes by e-mail (personal, Pro) or as an invite (organization).
    public var goesByEmail: Bool {
        person == nil && planRequired == nil && (delivery == Delivery.email || delivery == Delivery.invite)
    }
}

/// A person as contacts show them (never their e-mail).
public struct Person: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var displayName: String
    /// Path on the API; full URL with [NotificClient.urlOf].
    public var avatarUrl: String?
    /// A deleted account (soft delete): the server sends [displayName] as
    /// "Deleted account" (English when the request has no `Accept-Language`),
    /// with no [handle] and no photo. Show the label in the app's language
    /// in place of [name], and no @handle. What they answered and signed
    /// does not change.
    public var accountDeleted: Bool

    enum CodingKeys: String, CodingKey {
        case id, handle
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case accountDeleted = "account_deleted"
    }

    public init(id: String, handle: String = "", displayName: String = "", avatarUrl: String? = nil, accountDeleted: Bool = false) {
        self.id = id
        self.handle = handle
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.accountDeleted = accountDeleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.value(.handle, or: "")
        displayName = try c.value(.displayName, or: "")
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        accountDeleted = try c.value(.accountDeleted, or: false)
    }

    /// [displayName], or the [handle] when it is blank.
    public var name: String { displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? handle : displayName }
}

public struct Contact: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var displayName: String
    public var avatarUrl: String?
    public var since: String
    /// `request` (accepted a request) or `pin` (added with the @handle PIN).
    public var via: String
    /// A deleted account, as in [Person.accountDeleted].
    public var accountDeleted: Bool

    enum CodingKeys: String, CodingKey {
        case id, handle, since, via
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case accountDeleted = "account_deleted"
    }

    public init(
        id: String, handle: String = "", displayName: String = "", avatarUrl: String? = nil, since: String = "", via: String = "",
        accountDeleted: Bool = false
    ) {
        self.id = id
        self.handle = handle
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.since = since
        self.via = via
        self.accountDeleted = accountDeleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.value(.handle, or: "")
        displayName = try c.value(.displayName, or: "")
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        since = try c.value(.since, or: "")
        via = try c.value(.via, or: "")
        accountDeleted = try c.value(.accountDeleted, or: false)
    }

    public var person: Person { Person(id: id, handle: handle, displayName: displayName, avatarUrl: avatarUrl, accountDeleted: accountDeleted) }
}

public struct ContactRequest: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    /// Nil on a request sent by e-mail.
    public var person: Person?
    /// Set on a request sent by e-mail.
    public var email: String?
    public var note: String
    public var createdAt: String
    public var expiresAt: String

    enum CodingKeys: String, CodingKey {
        case id, person, email, note
        case createdAt = "created_at"
        case expiresAt = "expires_at"
    }

    public init(id: String, person: Person? = nil, email: String? = nil, note: String = "", createdAt: String = "", expiresAt: String = "") {
        self.id = id
        self.person = person
        self.email = email
        self.note = note
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        person = try c.decodeIfPresent(Person.self, forKey: .person)
        email = try c.decodeIfPresent(String.self, forKey: .email)
        note = try c.value(.note, or: "")
        createdAt = try c.value(.createdAt, or: "")
        expiresAt = try c.value(.expiresAt, or: "")
    }
}

public struct OrgMember: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var displayName: String
    public var avatarUrl: String?
    /// `owner`, `admin`, `member` or `guest`.
    public var role: String
    /// A deleted account, as in [Person.accountDeleted].
    public var accountDeleted: Bool

    enum CodingKeys: String, CodingKey {
        case id, handle, role
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case accountDeleted = "account_deleted"
    }

    public init(id: String, handle: String = "", displayName: String = "", avatarUrl: String? = nil, role: String = "", accountDeleted: Bool = false) {
        self.id = id
        self.handle = handle
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.role = role
        self.accountDeleted = accountDeleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.value(.handle, or: "")
        displayName = try c.value(.displayName, or: "")
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        role = try c.value(.role, or: "")
        accountDeleted = try c.value(.accountDeleted, or: false)
    }

    public var person: Person { Person(id: id, handle: handle, displayName: displayName, avatarUrl: avatarUrl, accountDeleted: accountDeleted) }
}

/// An organization of the person and its members (its contacts).
public struct OrgContacts: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var name: String
    public var logoUrl: String?
    public var role: String
    /// The person's role lets them send messages and questionnaires to members.
    public var canCompose: Bool
    public var members: [OrgMember]

    enum CodingKeys: String, CodingKey {
        case id, handle, name, role, members
        case logoUrl = "logo_url"
        case canCompose = "can_compose"
    }

    public init(
        id: String, handle: String = "", name: String = "", logoUrl: String? = nil, role: String = "", canCompose: Bool = false,
        members: [OrgMember] = []
    ) {
        self.id = id
        self.handle = handle
        self.name = name
        self.logoUrl = logoUrl
        self.role = role
        self.canCompose = canCompose
        self.members = members
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.value(.handle, or: "")
        name = try c.value(.name, or: "")
        logoUrl = try c.decodeIfPresent(String.self, forKey: .logoUrl)
        role = try c.value(.role, or: "")
        canCompose = try c.value(.canCompose, or: false)
        members = try c.value(.members, or: [])
    }
}

/// `GET /v0/me/contacts`.
public struct ContactsOverview: Codable, Equatable, Hashable, Sendable {
    public var contacts: [Contact]
    public var received: [ContactRequest]
    public var sent: [ContactRequest]
    public var blocked: [Person]
    public var orgs: [OrgContacts]
    /// The person has a PIN: whoever knows it adds them directly.
    public var hasPin: Bool
    /// `anyone`, `pin` or `nobody`: who may send them a contact request.
    public var invitePolicy: String

    enum CodingKeys: String, CodingKey {
        case contacts, received, sent, blocked, orgs
        case hasPin = "has_pin"
        case invitePolicy = "invite_policy"
    }

    public init(
        contacts: [Contact] = [], received: [ContactRequest] = [], sent: [ContactRequest] = [], blocked: [Person] = [],
        orgs: [OrgContacts] = [], hasPin: Bool = false, invitePolicy: String = "anyone"
    ) {
        self.contacts = contacts
        self.received = received
        self.sent = sent
        self.blocked = blocked
        self.orgs = orgs
        self.hasPin = hasPin
        self.invitePolicy = invitePolicy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contacts = try c.value(.contacts, or: [])
        received = try c.value(.received, or: [])
        sent = try c.value(.sent, or: [])
        blocked = try c.value(.blocked, or: [])
        orgs = try c.value(.orgs, or: [])
        hasPin = try c.value(.hasPin, or: false)
        invitePolicy = try c.value(.invitePolicy, or: "anyone")
    }
}

/// `GET /v0/me/contacts/lookup`.
public struct PersonLookup: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var displayName: String
    public var avatarUrl: String?
    /// `self`, `contact`, `sent`, `received` or `none`.
    public var relation: String
    /// Without their PIN they don't take requests.
    public var pinRequired: Bool
    /// They blocked the person asking.
    public var blocked: Bool

    enum CodingKeys: String, CodingKey {
        case id, handle, relation, blocked
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case pinRequired = "pin_required"
    }

    public init(
        id: String, handle: String = "", displayName: String = "", avatarUrl: String? = nil, relation: String = "none",
        pinRequired: Bool = false, blocked: Bool = false
    ) {
        self.id = id
        self.handle = handle
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.relation = relation
        self.pinRequired = pinRequired
        self.blocked = blocked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.value(.handle, or: "")
        displayName = try c.value(.displayName, or: "")
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        relation = try c.value(.relation, or: "none")
        pinRequired = try c.value(.pinRequired, or: false)
        blocked = try c.value(.blocked, or: false)
    }

    public var person: Person { Person(id: id, handle: handle, displayName: displayName, avatarUrl: avatarUrl) }
}

public struct AddContactResult: Codable, Equatable, Hashable, Sendable {
    /// `accepted` (a contact now) or `pending` (request sent).
    public var status: String
    public var contact: Contact?
    public var request: ContactRequest?

    enum CodingKeys: String, CodingKey { case status, contact, request }

    public init(status: String, contact: Contact? = nil, request: ContactRequest? = nil) {
        self.status = status
        self.contact = contact
        self.request = request
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(String.self, forKey: .status)
        contact = try c.decodeIfPresent(Contact.self, forKey: .contact)
        request = try c.decodeIfPresent(ContactRequest.self, forKey: .request)
    }
}

/// Organization the person blocked from inviting them.
public struct BlockedOrg: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var workspaceId: String
    public var handle: String
    public var name: String

    public var id: String { workspaceId }

    enum CodingKeys: String, CodingKey {
        case handle, name
        case workspaceId = "workspace_id"
    }

    public init(workspaceId: String, handle: String = "", name: String = "") {
        self.workspaceId = workspaceId
        self.handle = handle
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceId = try c.decode(String.self, forKey: .workspaceId)
        handle = try c.value(.handle, or: "")
        name = try c.value(.name, or: "")
    }
}

/// `GET /v0/me/privacy`.
public struct Privacy: Codable, Equatable, Hashable, Sendable {
    public var invitePolicy: String
    public var hasPin: Bool
    public var blocked: [BlockedOrg]

    enum CodingKeys: String, CodingKey {
        case blocked
        case invitePolicy = "invite_policy"
        case hasPin = "has_pin"
    }

    public init(invitePolicy: String = "anyone", hasPin: Bool = false, blocked: [BlockedOrg] = []) {
        self.invitePolicy = invitePolicy
        self.hasPin = hasPin
        self.blocked = blocked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        invitePolicy = try c.value(.invitePolicy, or: "anyone")
        hasPin = try c.value(.hasPin, or: false)
        blocked = try c.value(.blocked, or: [])
    }
}

/// A question of a questionnaire built in the app.
///
/// [type] is the wire value of the question type (`yesno`, `single`,
/// `multi`, `text`, `voice`, `number`, `date`). The Kotlin SDK types it as
/// `QuestionType`; this SDK keeps the text until that enum is shared.
public struct ComposeQuestion: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var type: String
    public var text: String
    public var options: [String]
    public var allowOther: Bool
    public var optional: Bool

    enum CodingKeys: String, CodingKey {
        case id, type, text, options, optional
        case allowOther = "allow_other"
    }

    public init(id: String = "", type: String, text: String, options: [String] = [], allowOther: Bool = false, optional: Bool = false) {
        self.id = id
        self.type = type
        self.text = text
        self.options = options
        self.allowOther = allowOther
        self.optional = optional
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        type = try c.value(.type, or: "unknown")
        text = try c.value(.text, or: "")
        options = try c.value(.options, or: [])
        allowOther = try c.value(.allowOther, or: false)
        optional = try c.value(.optional, or: false)
    }
}

/// `POST /v0/me/compose`.
public struct Compose: Codable, Equatable, Hashable, Sendable {
    /// Value of [kind]: subject + text.
    public static let message = "message"
    /// Value of [kind]: a questionnaire.
    public static let form = "form"

    /// [Compose.message] or [Compose.form].
    public var kind: String
    /// Who receives it: `@handle`s of contacts (from the personal workspace)
    /// or of members (from [from]); e-mails (a contact's verified e-mail, or
    /// a member's membership e-mail); and, from an organization, the built-in
    /// groups `#all`, `#admins` and `#owners` and the organization's own
    /// groups, whole (`#finance`) or from an authority level up
    /// (`#finance>=manager`), opened when sending (never the sender; `#all`
    /// leaves guests out). See [GroupTag].
    public var to: [String]
    public var title: String
    public var text: String
    public var questions: [ComposeQuestion]
    /// Handle of the organization it is sent from; nil = personal workspace.
    public var from: String?
    /// Verification of the answer: 0 tap, 1 biometrics, 2 authenticator code.
    public var level: Int?
    public var timeout: String?
    /// Questionnaire: each person also signs the answer with their electronic
    /// signature, on top of [level]. Pro plans and above; otherwise the send
    /// fails with `plan_required` (`details.feature = "e_signature"`).
    public var requireSignature: Bool
    /// Questionnaire: each answer is only accepted with the person's face
    /// verified ([Face]). Members only, Business plans and above with face
    /// verification turned on; otherwise `plan_required`
    /// (`details.feature = "face_verification"`) or `face_disabled`.
    public var requireFace: Bool

    enum CodingKeys: String, CodingKey {
        case kind, to, title, text, questions, from, level, timeout
        case requireSignature = "require_signature"
        case requireFace = "require_face"
    }

    public init(
        kind: String, to: [String], title: String, text: String = "", questions: [ComposeQuestion] = [], from: String? = nil,
        level: Int? = nil, timeout: String? = nil, requireSignature: Bool = false, requireFace: Bool = false
    ) {
        self.kind = kind
        self.to = to
        self.title = title
        self.text = text
        self.questions = questions
        self.from = from
        self.level = level
        self.timeout = timeout
        self.requireSignature = requireSignature
        self.requireFace = requireFace
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        to = try c.value(.to, or: [])
        title = try c.value(.title, or: "")
        text = try c.value(.text, or: "")
        questions = try c.value(.questions, or: [])
        from = try c.decodeIfPresent(String.self, forKey: .from)
        level = try c.decodeIfPresent(Int.self, forKey: .level)
        timeout = try c.decodeIfPresent(String.self, forKey: .timeout)
        requireSignature = try c.value(.requireSignature, or: false)
        requireFace = try c.value(.requireFace, or: false)
    }
}

/// `POST /v0/me/compose/preview`: who a send would reach.
public struct ComposePreview: Codable, Equatable, Hashable, Sendable {
    /// People it goes to.
    public var count: Int
    /// People one send may reach on the plan.
    public var limit: Int
    /// [count] is above [limit]: the send would fail with `too_many_recipients`.
    public var overLimit: Bool
    /// Up to 8 of them, to show faces (empty when over the limit).
    public var people: [Person]

    enum CodingKeys: String, CodingKey {
        case count, limit, people
        case overLimit = "over_limit"
    }

    public init(count: Int = 0, limit: Int = 0, overLimit: Bool = false, people: [Person] = []) {
        self.count = count
        self.limit = limit
        self.overLimit = overLimit
        self.people = people
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = try c.value(.count, or: 0)
        limit = try c.value(.limit, or: 0)
        overLimit = try c.value(.overLimit, or: false)
        people = try c.value(.people, or: [])
    }
}

public struct ComposeResult: Codable, Equatable, Hashable, Sendable {
    public var kind: String
    public var workspace: String
    public var notificationId: String?
    public var questionSetId: String?
    /// A questionnaire goes as one question set per recipient, so each answers their own.
    public var questionSetIds: [String]
    /// The item in [People.sent].
    public var sentId: String?
    public var recipients: [Person]
    /// Recipients by e-mail (the e-mail inbox, or a guest invite from an organization).
    public var emails: [String]
    /// Handles (or e-mails) the send could not go to (partial send).
    public var failed: [String]

    enum CodingKeys: String, CodingKey {
        case kind, workspace, recipients, emails, failed
        case notificationId = "notification_id"
        case questionSetId = "question_set_id"
        case questionSetIds = "question_set_ids"
        case sentId = "sent_id"
    }

    public init(
        kind: String = "", workspace: String = "", notificationId: String? = nil, questionSetId: String? = nil, questionSetIds: [String] = [],
        sentId: String? = nil, recipients: [Person] = [], emails: [String] = [], failed: [String] = []
    ) {
        self.kind = kind
        self.workspace = workspace
        self.notificationId = notificationId
        self.questionSetId = questionSetId
        self.questionSetIds = questionSetIds
        self.sentId = sentId
        self.recipients = recipients
        self.emails = emails
        self.failed = failed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: "")
        workspace = try c.value(.workspace, or: "")
        notificationId = try c.decodeIfPresent(String.self, forKey: .notificationId)
        questionSetId = try c.decodeIfPresent(String.self, forKey: .questionSetId)
        questionSetIds = try c.value(.questionSetIds, or: [])
        sentId = try c.decodeIfPresent(String.self, forKey: .sentId)
        recipients = try c.value(.recipients, or: [])
        emails = try c.value(.emails, or: [])
        failed = try c.value(.failed, or: [])
    }
}

public struct SentWorkspace: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var handle: String
    public var name: String
    public var kind: String

    enum CodingKeys: String, CodingKey { case id, handle, name, kind }

    public init(id: String = "", handle: String = "", name: String = "", kind: String = "") {
        self.id = id
        self.handle = handle
        self.name = name
        self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        handle = try c.value(.handle, or: "")
        name = try c.value(.name, or: "")
        kind = try c.value(.kind, or: "")
    }
}

public struct SentCounts: Codable, Equatable, Hashable, Sendable {
    public var recipients: Int
    public var delivered: Int
    public var read: Int
    public var acknowledged: Int
    public var answered: Int

    enum CodingKeys: String, CodingKey { case recipients, delivered, read, acknowledged, answered }

    public init(recipients: Int = 0, delivered: Int = 0, read: Int = 0, acknowledged: Int = 0, answered: Int = 0) {
        self.recipients = recipients
        self.delivered = delivered
        self.read = read
        self.acknowledged = acknowledged
        self.answered = answered
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recipients = try c.value(.recipients, or: 0)
        delivered = try c.value(.delivered, or: 0)
        read = try c.value(.read, or: 0)
        acknowledged = try c.value(.acknowledged, or: 0)
        answered = try c.value(.answered, or: 0)
    }
}

public struct SentRecipient: Codable, Equatable, Hashable, Sendable {
    /// Nil for a recipient by e-mail ([email]): the account is never revealed.
    public var person: Person?
    public var email: String?
    public var deliveredAt: String?
    public var readAt: String?
    public var acknowledgedAt: String?
    public var answeredAt: String?

    enum CodingKeys: String, CodingKey {
        case person, email
        case deliveredAt = "delivered_at"
        case readAt = "read_at"
        case acknowledgedAt = "acknowledged_at"
        case answeredAt = "answered_at"
    }

    public init(
        person: Person? = nil, email: String? = nil, deliveredAt: String? = nil, readAt: String? = nil, acknowledgedAt: String? = nil,
        answeredAt: String? = nil
    ) {
        self.person = person
        self.email = email
        self.deliveredAt = deliveredAt
        self.readAt = readAt
        self.acknowledgedAt = acknowledgedAt
        self.answeredAt = answeredAt
    }
}

/// Something the person sent from the app.
public struct SentItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var workspace: SentWorkspace
    public var title: String
    public var text: String
    public var createdAt: String
    public var notificationId: String?
    public var questionSetId: String?
    /// Message: `sent`; questionnaire: `open`, `answered`, `expired`, `cancelled`.
    public var status: String
    public var counts: SentCounts
    public var recipients: [SentRecipient]
    /// The questionnaire asked each person for their electronic signature.
    public var requireSignature: Bool

    enum CodingKeys: String, CodingKey {
        case id, kind, workspace, title, text, status, counts, recipients
        case createdAt = "created_at"
        case notificationId = "notification_id"
        case questionSetId = "question_set_id"
        case requireSignature = "require_signature"
    }

    public init(
        id: String, kind: String = "", workspace: SentWorkspace = SentWorkspace(), title: String = "", text: String = "",
        createdAt: String = "", notificationId: String? = nil, questionSetId: String? = nil, status: String = "",
        counts: SentCounts = SentCounts(), recipients: [SentRecipient] = [], requireSignature: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.workspace = workspace
        self.title = title
        self.text = text
        self.createdAt = createdAt
        self.notificationId = notificationId
        self.questionSetId = questionSetId
        self.status = status
        self.counts = counts
        self.recipients = recipients
        self.requireSignature = requireSignature
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.value(.kind, or: "")
        workspace = try c.value(.workspace, or: SentWorkspace())
        title = try c.value(.title, or: "")
        text = try c.value(.text, or: "")
        createdAt = try c.value(.createdAt, or: "")
        notificationId = try c.decodeIfPresent(String.self, forKey: .notificationId)
        questionSetId = try c.decodeIfPresent(String.self, forKey: .questionSetId)
        status = try c.value(.status, or: "")
        counts = try c.value(.counts, or: SentCounts())
        recipients = try c.value(.recipients, or: [])
        requireSignature = try c.value(.requireSignature, or: false)
    }
}

public struct SentPage: Codable, Equatable, Hashable, Sendable {
    public var items: [SentItem]
    public var nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
    }

    public init(items: [SentItem] = [], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.value(.items, or: [])
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}

public struct SentAnswer: Codable, Equatable, Sendable {
    public var questionId: String
    public var questionText: String
    /// The answer as sent: `true`/`false`, a text, a number or a list of options.
    public var value: JSONValue
    public var freeText: String?

    enum CodingKeys: String, CodingKey {
        case value
        case questionId = "question_id"
        case questionText = "question_text"
        case freeText = "free_text"
    }

    public init(questionId: String = "", questionText: String = "", value: JSONValue = .null, freeText: String? = nil) {
        self.questionId = questionId
        self.questionText = questionText
        self.value = value
        self.freeText = freeText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questionId = try c.value(.questionId, or: "")
        questionText = try c.value(.questionText, or: "")
        value = try c.value(.value, or: .null)
        freeText = try c.decodeIfPresent(String.self, forKey: .freeText)
    }
}

public struct SentResponse: Codable, Equatable, Sendable {
    /// Nil for an answer by e-mail ([email]).
    public var person: Person?
    public var email: String?
    public var answeredAt: String
    public var answers: [SentAnswer]
    /// The signature they applied, when the questionnaire asked for one (with the images).
    public var eSignature: ESignature?
    /// How their face was checked, when the questionnaire asked for it.
    public var faceVerification: FaceVerification?

    enum CodingKeys: String, CodingKey {
        case person, email, answers
        case answeredAt = "answered_at"
        case eSignature = "e_signature"
        case faceVerification = "face_verification"
    }

    public init(
        person: Person? = nil, email: String? = nil, answeredAt: String = "", answers: [SentAnswer] = [], eSignature: ESignature? = nil,
        faceVerification: FaceVerification? = nil
    ) {
        self.person = person
        self.email = email
        self.answeredAt = answeredAt
        self.answers = answers
        self.eSignature = eSignature
        self.faceVerification = faceVerification
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        person = try c.decodeIfPresent(Person.self, forKey: .person)
        email = try c.decodeIfPresent(String.self, forKey: .email)
        answeredAt = try c.value(.answeredAt, or: "")
        answers = try c.value(.answers, or: [])
        eSignature = try c.decodeIfPresent(ESignature.self, forKey: .eSignature)
        faceVerification = try c.decodeIfPresent(FaceVerification.self, forKey: .faceVerification)
    }
}

/// `GET /v0/me/sent/{id}`.
public struct SentDetail: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var workspace: SentWorkspace
    public var title: String
    public var text: String
    public var createdAt: String
    public var notificationId: String?
    public var questionSetId: String?
    public var status: String
    public var counts: SentCounts
    public var recipients: [SentRecipient]
    /// The questions of a questionnaire. The Kotlin SDK reads them as
    /// `Question`; here they reuse [ComposeQuestion] (same fields but the
    /// per-question `level`).
    public var questions: [ComposeQuestion]
    public var answers: [SentResponse]
    /// The questionnaire asked each person for their electronic signature.
    public var requireSignature: Bool
    /// The questionnaire asked for each person's face to be verified.
    public var requireFace: Bool

    enum CodingKeys: String, CodingKey {
        case id, kind, workspace, title, text, status, counts, recipients, questions, answers
        case createdAt = "created_at"
        case notificationId = "notification_id"
        case questionSetId = "question_set_id"
        case requireSignature = "require_signature"
        case requireFace = "require_face"
    }

    public init(
        id: String, kind: String = "", workspace: SentWorkspace = SentWorkspace(), title: String = "", text: String = "",
        createdAt: String = "", notificationId: String? = nil, questionSetId: String? = nil, status: String = "",
        counts: SentCounts = SentCounts(), recipients: [SentRecipient] = [], questions: [ComposeQuestion] = [],
        answers: [SentResponse] = [], requireSignature: Bool = false, requireFace: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.workspace = workspace
        self.title = title
        self.text = text
        self.createdAt = createdAt
        self.notificationId = notificationId
        self.questionSetId = questionSetId
        self.status = status
        self.counts = counts
        self.recipients = recipients
        self.questions = questions
        self.answers = answers
        self.requireSignature = requireSignature
        self.requireFace = requireFace
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.value(.kind, or: "")
        workspace = try c.value(.workspace, or: SentWorkspace())
        title = try c.value(.title, or: "")
        text = try c.value(.text, or: "")
        createdAt = try c.value(.createdAt, or: "")
        notificationId = try c.decodeIfPresent(String.self, forKey: .notificationId)
        questionSetId = try c.decodeIfPresent(String.self, forKey: .questionSetId)
        status = try c.value(.status, or: "")
        counts = try c.value(.counts, or: SentCounts())
        recipients = try c.value(.recipients, or: [])
        questions = try c.value(.questions, or: [])
        answers = try c.value(.answers, or: [])
        requireSignature = try c.value(.requireSignature, or: false)
        requireFace = try c.value(.requireFace, or: false)
    }
}

/// A questionnaire saved to reuse.
public struct FormTemplate: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var title: String
    public var text: String
    public var questions: [ComposeQuestion]
    public var level: Int
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, name, title, text, questions, level
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = "", name: String, title: String = "", text: String = "", questions: [ComposeQuestion] = [], level: Int = 0,
        createdAt: String = "", updatedAt: String = ""
    ) {
        self.id = id
        self.name = name
        self.title = title
        self.text = text
        self.questions = questions
        self.level = level
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        name = try c.decode(String.self, forKey: .name)
        title = try c.value(.title, or: "")
        text = try c.value(.text, or: "")
        questions = try c.value(.questions, or: [])
        level = try c.value(.level, or: 0)
        createdAt = try c.value(.createdAt, or: "")
        updatedAt = try c.value(.updatedAt, or: "")
    }
}
