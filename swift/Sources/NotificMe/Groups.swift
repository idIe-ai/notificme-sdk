import Foundation

/// Groups (`#finance`) of an organization and its authority ladder
/// (operator < supervisor < manager < director). Each person has at most one
/// authority level per group; `#finance>=manager` in [Compose.to] (or in
/// `decision.by` of a question) reaches only the managers and above of that
/// group.
///
/// Members of the workspace read; only owners and admins write (`forbidden`
/// otherwise, see [GroupList.canManage]). Groups come with the Teams plan and
/// above: other plans get `plan_required` on writes and
/// [GroupList.groupsEnabled] false. [workspace] is the organization's handle.
public struct Groups: Sendable {
    let client: NotificClient

    /// The organization's groups (members read them: "To" suggests them).
    public func list(workspace: String) async throws -> GroupList {
        try await client.call("GET", "\(base(workspace))/groups", as: GroupList.self)
    }

    /// One group (by handle or id) and its people, the highest authority level first.
    public func get(workspace: String, group: String) async throws -> GroupDetail {
        try await client.call("GET", groupPath(workspace, group), as: GroupDetail.self)
    }

    /// Creates a group. [handle] follows the @handle rules (`all`,
    /// `everyone`, `admins`… are reserved). The first group of a workspace
    /// saves the default authority ladder. Errors: `group_handle_taken`,
    /// `group_limit`, `validation_failed` (see [NotificMeError.fieldErrors]).
    public func create(workspace: String, handle: String, name: String, description: String? = nil) async throws -> GroupDetail {
        let body = GroupBody(handle: Self.cleanHandle(handle), name: name.groupsTrimmed, description: description?.groupsTrimmed)
        return try await client.call("POST", "\(base(workspace))/groups", as: GroupDetail.self, body: body)
    }

    /// Renames a group or changes its handle or description; nil keeps a field.
    public func update(
        workspace: String,
        group: String,
        handle: String? = nil,
        name: String? = nil,
        description: String? = nil
    ) async throws -> GroupDetail {
        let body = GroupBody(handle: handle.map(Self.cleanHandle), name: name?.groupsTrimmed, description: description?.groupsTrimmed)
        return try await client.call("PATCH", groupPath(workspace, group), as: GroupDetail.self, body: body)
    }

    public func delete(workspace: String, group: String) async throws {
        _ = try await client.call("DELETE", groupPath(workspace, group), as: JSONValue.self)
    }

    /// Puts workspace members (guests too) in the group, with [authorityLevel]
    /// (a key of the ladder; nil = none). Who is already there stays as is.
    /// Errors: `member_not_found`, `unknown_authority_level`.
    public func addMembers(workspace: String, group: String, userIds: [String], authorityLevel: String? = nil) async throws -> GroupDetail {
        struct Body: Encodable {
            var userIds: [String]
            var authorityLevel: String?
            enum CodingKeys: String, CodingKey {
                case userIds = "user_ids"
                case authorityLevel = "authority_level"
            }
        }
        var seen = Set<String>()
        let distinct = userIds.filter { seen.insert($0).inserted }
        return try await client.call("POST", membersPath(workspace, group), as: GroupDetail.self, body: Body(userIds: distinct, authorityLevel: authorityLevel))
    }

    /// Changes a person's authority level in the group; nil leaves them without one.
    public func setMemberLevel(workspace: String, group: String, userId: String, authorityLevel: String?) async throws -> GroupMember {
        // "No level" is an explicit null, not a missing field.
        struct Body: Encodable {
            var authorityLevel: String?
            enum CodingKeys: String, CodingKey { case authorityLevel = "authority_level" }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(authorityLevel, forKey: .authorityLevel)
            }
        }
        return try await client.call(
            "PATCH", "\(membersPath(workspace, group))/\(userId.pathEncoded)", as: GroupMember.self, body: Body(authorityLevel: authorityLevel)
        )
    }

    public func removeMember(workspace: String, group: String, userId: String) async throws {
        _ = try await client.call("DELETE", "\(membersPath(workspace, group))/\(userId.pathEncoded)", as: JSONValue.self)
    }

    /// The authority ladder, lowest first. Until someone saves it,
    /// [AuthorityLevels.stored] is false and it is the default ladder in the
    /// reader's language.
    public func authorityLevels(workspace: String) async throws -> AuthorityLevels {
        try await client.call("GET", "\(base(workspace))/authority-levels", as: AuthorityLevels.self)
    }

    /// Replaces the whole ladder, lowest first (up to 12). A level with its
    /// [AuthorityLevelInput.id] keeps its people; one without is new; a level
    /// left out is deleted, or `authority_level_in_use` (409, details `key`,
    /// `name`, `members`) when someone still has it.
    public func setAuthorityLevels(workspace: String, levels: [AuthorityLevelInput]) async throws -> AuthorityLevels {
        struct Body: Encodable { var items: [AuthorityLevelInput] }
        let items = levels.map { AuthorityLevelInput(id: $0.id, key: $0.key.groupsTrimmed.lowercased(), name: $0.name.groupsTrimmed) }
        return try await client.call("PUT", "\(base(workspace))/authority-levels", as: AuthorityLevels.self, body: Body(items: items))
    }

    /// Everyone in the workspace (to put in a group), guests included.
    public func members(workspace: String) async throws -> [WorkspaceMember] {
        struct List: Decodable { var items: [WorkspaceMember]? }
        return try await client.call("GET", "\(base(workspace))/members", as: List.self).items ?? []
    }

    private func base(_ workspace: String) -> String {
        "/v0/workspaces/" + Self.drop("@", workspace).pathEncoded
    }

    private func groupPath(_ workspace: String, _ group: String) -> String {
        "\(base(workspace))/groups/\(Self.drop("#", group).pathEncoded)"
    }

    private func membersPath(_ workspace: String, _ group: String) -> String {
        "\(groupPath(workspace, group))/members"
    }

    private static func drop(_ prefix: String, _ text: String) -> String {
        text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    private static func cleanHandle(_ handle: String) -> String { drop("#", handle.groupsTrimmed) }

    private struct GroupBody: Encodable {
        var handle: String?
        var name: String?
        var description: String?
    }
}

extension NotificClient {
    /// Groups (`#finance`) and the authority ladder of the person's organizations.
    public var groups: Groups { Groups(client: self) }
}

private extension String {
    var groupsTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Models

/// A group of an organization (`GET …/groups`).
///
/// The Kotlin SDK calls it `Group`; in Swift that name would clash with
/// SwiftUI's `Group` in every view that imports both.
public struct OrgGroup: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var name: String
    public var description: String
    public var memberCount: Int
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, handle, name, description
        case memberCount = "member_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String, handle: String = "", name: String = "", description: String = "", memberCount: Int = 0,
        createdAt: String = "", updatedAt: String = ""
    ) {
        self.id = id
        self.handle = handle
        self.name = name
        self.description = description
        self.memberCount = memberCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.value(.handle, or: "")
        name = try c.value(.name, or: "")
        description = try c.value(.description, or: "")
        memberCount = try c.value(.memberCount, or: 0)
        createdAt = try c.value(.createdAt, or: "")
        updatedAt = try c.value(.updatedAt, or: "")
    }

    /// `#finance`, as it goes in [Compose.to].
    public var tag: String { "#\(handle)" }
}

/// A group and its people (`GET …/groups/{group}`).
public struct GroupDetail: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var name: String
    public var description: String
    public var memberCount: Int
    public var createdAt: String
    public var updatedAt: String
    /// The highest authority level first, then by name.
    public var members: [GroupMember]

    enum CodingKeys: String, CodingKey {
        case id, handle, name, description, members
        case memberCount = "member_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String, handle: String = "", name: String = "", description: String = "", memberCount: Int = 0,
        createdAt: String = "", updatedAt: String = "", members: [GroupMember] = []
    ) {
        self.id = id
        self.handle = handle
        self.name = name
        self.description = description
        self.memberCount = memberCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.members = members
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.value(.handle, or: "")
        name = try c.value(.name, or: "")
        description = try c.value(.description, or: "")
        memberCount = try c.value(.memberCount, or: 0)
        createdAt = try c.value(.createdAt, or: "")
        updatedAt = try c.value(.updatedAt, or: "")
        members = try c.value(.members, or: [])
    }

    public var group: OrgGroup {
        OrgGroup(id: id, handle: handle, name: name, description: description, memberCount: memberCount, createdAt: createdAt, updatedAt: updatedAt)
    }

    public var tag: String { "#\(handle)" }
}

/// A person in a group, with their authority level in it.
public struct GroupMember: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var userId: String
    public var handle: String?
    public var displayName: String
    public var avatarUrl: String?
    /// The membership e-mail (who manages the group sees it).
    public var email: String
    /// `owner`, `admin`, `member` or `guest`.
    public var role: String
    public var guest: Bool
    /// Nil: no authority level in this group (left out of `#group>=level`).
    public var authorityLevel: AuthorityLevel?
    public var addedAt: String

    public var id: String { userId }

    enum CodingKeys: String, CodingKey {
        case handle, email, role, guest
        case userId = "user_id"
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case authorityLevel = "authority_level"
        case addedAt = "added_at"
    }

    public init(
        userId: String, handle: String? = nil, displayName: String = "", avatarUrl: String? = nil, email: String = "", role: String = "",
        guest: Bool = false, authorityLevel: AuthorityLevel? = nil, addedAt: String = ""
    ) {
        self.userId = userId
        self.handle = handle
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.email = email
        self.role = role
        self.guest = guest
        self.authorityLevel = authorityLevel
        self.addedAt = addedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try c.decode(String.self, forKey: .userId)
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        displayName = try c.value(.displayName, or: "")
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        email = try c.value(.email, or: "")
        role = try c.value(.role, or: "")
        guest = try c.value(.guest, or: false)
        authorityLevel = try c.decodeIfPresent(AuthorityLevel.self, forKey: .authorityLevel)
        addedAt = try c.value(.addedAt, or: "")
    }

    /// [displayName], else the [handle], else the [email].
    public var name: String { displayName.groupsTrimmed.isEmpty ? (handle ?? email) : displayName }

    public var person: Person { Person(id: userId, handle: handle ?? "", displayName: displayName, avatarUrl: avatarUrl) }
}

/// A step of the workspace's authority ladder.
public struct AuthorityLevel: Codable, Equatable, Hashable, Sendable {
    /// Nil while the default ladder is not saved yet.
    public var id: String?
    /// What goes after `>=` (`manager`).
    public var key: String
    public var name: String
    /// 0 = the lowest.
    public var rank: Int
    /// People with this level in some group.
    public var members: Int

    enum CodingKeys: String, CodingKey { case id, key, name, rank, members }

    public init(id: String? = nil, key: String = "", name: String = "", rank: Int = 0, members: Int = 0) {
        self.id = id
        self.key = key
        self.name = name
        self.rank = rank
        self.members = members
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        key = try c.value(.key, or: "")
        name = try c.value(.name, or: "")
        rank = try c.value(.rank, or: 0)
        members = try c.value(.members, or: 0)
    }

    public var input: AuthorityLevelInput { AuthorityLevelInput(id: id, key: key, name: name) }
}

/// A step to save with [Groups.setAuthorityLevels]: with [id] it keeps its people.
public struct AuthorityLevelInput: Codable, Equatable, Hashable, Sendable {
    public var id: String?
    public var key: String
    public var name: String

    public init(id: String? = nil, key: String, name: String) {
        self.id = id
        self.key = key
        self.name = name
    }
}

/// `GET …/groups`.
public struct GroupList: Codable, Equatable, Hashable, Sendable {
    public var items: [OrgGroup]
    /// The workspace is an organization on a plan with groups.
    public var groupsEnabled: Bool
    /// The person may create and edit groups (owner or admin, plan with groups).
    public var canManage: Bool
    public var plan: String
    /// Plans that have groups.
    public var plans: [String]
    /// People one send reaches at most on this plan.
    public var sendLimit: Int

    enum CodingKeys: String, CodingKey {
        case items, plan, plans
        case groupsEnabled = "groups_enabled"
        case canManage = "can_manage"
        case sendLimit = "send_limit"
    }

    public init(items: [OrgGroup] = [], groupsEnabled: Bool = false, canManage: Bool = false, plan: String = "", plans: [String] = [], sendLimit: Int = 0) {
        self.items = items
        self.groupsEnabled = groupsEnabled
        self.canManage = canManage
        self.plan = plan
        self.plans = plans
        self.sendLimit = sendLimit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.value(.items, or: [])
        groupsEnabled = try c.value(.groupsEnabled, or: false)
        canManage = try c.value(.canManage, or: false)
        plan = try c.value(.plan, or: "")
        plans = try c.value(.plans, or: [])
        sendLimit = try c.value(.sendLimit, or: 0)
    }
}

/// `GET …/authority-levels`.
public struct AuthorityLevels: Codable, Equatable, Hashable, Sendable {
    /// Lowest first.
    public var items: [AuthorityLevel]
    /// False: the default ladder, not saved yet.
    public var stored: Bool
    public var groupsEnabled: Bool
    public var canManage: Bool
    public var plan: String
    public var plans: [String]

    enum CodingKeys: String, CodingKey {
        case items, stored, plan, plans
        case groupsEnabled = "groups_enabled"
        case canManage = "can_manage"
    }

    public init(items: [AuthorityLevel] = [], stored: Bool = false, groupsEnabled: Bool = false, canManage: Bool = false, plan: String = "", plans: [String] = []) {
        self.items = items
        self.stored = stored
        self.groupsEnabled = groupsEnabled
        self.canManage = canManage
        self.plan = plan
        self.plans = plans
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.value(.items, or: [])
        stored = try c.value(.stored, or: false)
        groupsEnabled = try c.value(.groupsEnabled, or: false)
        canManage = try c.value(.canManage, or: false)
        plan = try c.value(.plan, or: "")
        plans = try c.value(.plans, or: [])
    }
}

/// A member of a workspace (`GET /v0/workspaces/{handle}/members`).
public struct WorkspaceMember: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var userId: String
    public var email: String
    public var handle: String?
    public var displayName: String
    public var avatarUrl: String?
    /// `owner`, `admin`, `member` or `guest`.
    public var role: String
    public var joinedAt: String

    public var id: String { userId }

    enum CodingKeys: String, CodingKey {
        case email, handle, role
        case userId = "user_id"
        case displayName = "display_name"
        case avatarUrl = "avatar_url"
        case joinedAt = "joined_at"
    }

    public init(
        userId: String, email: String = "", handle: String? = nil, displayName: String = "", avatarUrl: String? = nil, role: String = "",
        joinedAt: String = ""
    ) {
        self.userId = userId
        self.email = email
        self.handle = handle
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.role = role
        self.joinedAt = joinedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try c.decode(String.self, forKey: .userId)
        email = try c.value(.email, or: "")
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        displayName = try c.value(.displayName, or: "")
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        role = try c.value(.role, or: "")
        joinedAt = try c.value(.joinedAt, or: "")
    }

    /// [displayName], else the [handle], else the [email].
    public var name: String { displayName.groupsTrimmed.isEmpty ? (handle ?? email) : displayName }
    public var guest: Bool { role == "guest" }
    public var person: Person { Person(id: userId, handle: handle ?? "", displayName: displayName, avatarUrl: avatarUrl) }
}

/// A `#group` or `#group>=level` entry of [Compose.to] (or `decision.by`),
/// the same rules as the server: lowercase, spaces around `>=` allowed,
/// built-in groups (`#all`, `#admins`, `#owners`) without a level filter.
public struct GroupTag: Equatable, Hashable, Sendable, CustomStringConvertible {
    /// Handle of the group, without `#`.
    public var group: String
    /// Key of the lowest authority level that counts; nil = the whole group.
    public var minLevel: String?

    public init(group: String, minLevel: String? = nil) {
        self.group = group
        self.minLevel = minLevel
    }

    public var builtin: Bool { Self.builtinGroups.contains(group) }

    /// The canonical form: `#finance` or `#finance>=manager`.
    public var description: String { minLevel.map { "#\(group)>=\($0)" } ?? "#\(group)" }

    /// Built-in groups (from roles): no level filter.
    public static let builtinGroups: Set<String> = ["all", "admins", "owners"]

    /// Handles a new group can't take.
    public static let reserved: Set<String> = ["all", "everyone", "owners", "admins", "members", "guests", "here", "me"]

    private static let handlePattern = "[a-z0-9][a-z0-9_-]{1,38}"
    private static let levelKeyPattern = "[a-z0-9][a-z0-9_-]{0,38}"

    /// Starts with `#`.
    public static func isGroupTag(_ raw: String) -> Bool { raw.groupsTrimmed.hasPrefix("#") }

    /// Reads `#group` or `#group>=level`; nil when it is not a valid tag.
    public static func parse(_ raw: String) -> GroupTag? {
        let s = raw.groupsTrimmed.lowercased()
        guard s.hasPrefix("#") else { return nil }
        let body = String(s.dropFirst())
        let group: String
        let level: String?
        if let r = body.range(of: ">=") {
            group = String(body[..<r.lowerBound]).groupsTrimmed
            level = String(body[r.upperBound...]).groupsTrimmed
        } else {
            group = body.groupsTrimmed
            level = nil
        }
        if let level, !fullMatch(level, levelKeyPattern) { return nil }
        if builtinGroups.contains(group) { return level == nil ? GroupTag(group: group) : nil }
        guard fullMatch(group, handlePattern) else { return nil }
        return GroupTag(group: group, minLevel: level)
    }

    /// A valid handle for a new group (the @handle rules, not reserved).
    public static func isValidHandle(_ handle: String) -> Bool { fullMatch(handle, handlePattern) && !reserved.contains(handle) }

    /// A valid authority level key (what goes after `>=`).
    public static func isValidLevelKey(_ key: String) -> Bool { fullMatch(key, levelKeyPattern) }

    private static func fullMatch(_ text: String, _ pattern: String) -> Bool {
        guard let r = text.range(of: "^(?:\(pattern))$", options: .regularExpression) else { return false }
        return r.lowerBound == text.startIndex && r.upperBound == text.endIndex
    }
}
