import Foundation

// Login between cells (servers) of notific.me.
//
// With the global identity turned on, a person may type their e-mail on the
// server they know (api.notific.me) and live on another one (their home
// cell). `POST /v0/auth/verify` then answers with a one-time pass
// ([Handoff]) that the client exchanges at the home cell, and a magic link
// may carry `c=<cell_id>`.
//
// In both cases the cell's URL comes ONLY from `GET /v0/auth/cells` of the
// server the person signed in on (the entry), and only when it is
// `https://`. A URL inside a link or a response is never used. Debug builds
// may also accept `http://` on a loopback host
// ([NotificClient.Config.allowLoopbackHttpCells]).

/// `GET /v0/auth/cells` of the entry server: the cells it knows (no keys).
public struct CellDirectory: Decodable, Equatable, Sendable {
    /// The id of the server that answered (the entry).
    public var selfId: String
    public var cells: [CellInfo]

    enum CodingKeys: String, CodingKey {
        case cells
        case selfId = "self"
    }

    public init(selfId: String = "", cells: [CellInfo] = []) {
        self.selfId = selfId
        self.cells = cells
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selfId = try c.value(.selfId, or: "")
        cells = try c.value(.cells, or: [])
    }

    /// Base URL of [cellId] (no trailing slash), or nil when it is not
    /// listed or its URL is not a plain `https://` origin.
    public func url(of cellId: String, allowLoopbackHttp: Bool = false) -> String? {
        guard Self.isValidCellId(cellId), let cell = cells.first(where: { $0.cellId == cellId }) else { return nil }
        return Self.safeCellBase(cell.url, allowLoopbackHttp: allowLoopbackHttp)
    }

    /// Hosts where a lab cell may answer over plain `http://` in debug builds.
    public static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "10.0.2.2"]

    /// Same shape as the server's cell ids (`br-1`, `us-12`).
    public static func isValidCellId(_ id: String?) -> Bool {
        guard let id else { return false }
        return id.range(of: #"^[a-z]{2,12}(-[0-9]{1,3})?$"#, options: .regularExpression) != nil
    }

    /// [url] as a base URL when it is `https://host[:port][/path]`, without
    /// user info, query or fragment; with [allowLoopbackHttp], also `http://`
    /// on one of [loopbackHosts]. Nil otherwise.
    public static func safeCellBase(_ url: String, allowLoopbackHttp: Bool = false) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: trimmed), let scheme = c.scheme?.lowercased() else { return nil }
        let host = c.host?.lowercased() ?? ""
        let https = scheme == "https"
        let loopbackHttp = allowLoopbackHttp && scheme == "http" && loopbackHosts.contains(host)
        guard https || loopbackHttp else { return nil }
        guard !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else { return nil }
        var out = trimmed
        while out.hasSuffix("/") { out.removeLast() }
        return out
    }
}

public struct CellInfo: Decodable, Equatable, Sendable {
    public var cellId: String
    public var url: String
    public var region: String

    enum CodingKeys: String, CodingKey {
        case url, region
        case cellId = "cell_id"
    }

    public init(cellId: String, url: String, region: String = "") {
        self.cellId = cellId
        self.url = url
        self.region = region
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cellId = try c.decode(String.self, forKey: .cellId)
        url = try c.decode(String.self, forKey: .url)
        region = try c.value(.region, or: "")
    }
}

/// Where a sign-in ended up.
public struct CellSignIn: Equatable, Sendable {
    /// Base URL of the home cell: keep the account (and every later call) on it.
    public var baseURL: String
    /// [SignInResult.signedIn] or [SignInResult.signupRequired] (finish the sign-up on [baseURL]).
    public var result: SignInResult

    public init(baseURL: String, result: SignInResult) {
        self.baseURL = baseURL
        self.result = result
    }
}
