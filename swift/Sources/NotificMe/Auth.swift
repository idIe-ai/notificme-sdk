import Foundation

/// Sign-in by e-mail: [start] sends a code, [verify] exchanges it for a [Session].
public struct Auth: Sendable {
    let client: NotificClient

    /// Sends a sign-in code to [email]. The answer is the same whether or not the e-mail has an account.
    public func start(email: String, locale: String? = nil) async throws -> LoginCodeSent {
        struct Body: Encodable { var email: String; var locale: String? }
        return try await client.call("POST", "/v0/auth/start", as: LoginCodeSent.self, body: Body(email: email, locale: locale), auth: false)
    }

    /// Exchanges the code for a session. Besides [SignInResult.signedIn] and
    /// [SignInResult.signupRequired], a server with the global identity on
    /// may answer [SignInResult.handoff]: finish it with [completeHandoff].
    public func verify(email: String, code: String, device: DeviceInfo? = nil, locale: String? = nil) async throws -> SignInResult {
        struct Body: Encodable { var email: String; var code: String; var locale: String?; var device: DeviceInfo? }
        return try await signIn("/v0/auth/verify", Body(email: email, code: code, locale: locale, device: device))
    }

    /// Exchanges the token of a magic link (`nm_ml_…`) or invite link (`nm_inv_…`).
    public func magicLink(token: String, device: DeviceInfo? = nil, locale: String? = nil) async throws -> SignInResult {
        struct Body: Encodable { var token: String; var locale: String?; var device: DeviceInfo? }
        return try await signIn("/v0/auth/magic", Body(token: token, locale: locale, device: device))
    }

    /// Creates the account after [SignInResult.signupRequired]. A server that
    /// requires the Cloudflare challenge for new accounts answers
    /// [ErrorCodes.turnstileRequired] (`detail("signup_url")` is the web
    /// app's sign-in page): the account is created on the web.
    public func signUp(signupToken: String, handle: String, displayName: String, device: DeviceInfo? = nil, locale: String? = nil) async throws -> Session {
        struct Body: Encodable {
            var signupToken: String
            var handle: String
            var displayName: String
            var locale: String?
            var device: DeviceInfo?
            enum CodingKeys: String, CodingKey {
                case handle, locale, device
                case signupToken = "signup_token"
                case displayName = "display_name"
            }
        }
        let clean = handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
        let result = try await signIn("/v0/auth/signup", Body(signupToken: signupToken, handle: clean, displayName: displayName, locale: locale, device: device))
        guard case .signedIn(let session) = result else {
            throw NotificMeError(code: ErrorCodes.invalidResponse, message: "Sign-up did not return a session")
        }
        return session
    }

    /// Ends the session on the server. Clear it locally too.
    public func logout() async throws {
        _ = try await client.call("POST", "/v0/auth/logout", as: JSONValue.self)
    }

    // MARK: - Login between cells

    /// `GET /v0/auth/cells`: the cells this server routes sign-ins to. nil
    /// when it answers 404, which means a single cell (global identity off).
    public func cells() async throws -> CellDirectory? {
        do {
            return try await client.call("GET", "/v0/auth/cells", as: CellDirectory.self, auth: false)
        } catch let e as NotificMeError where e.status == 404 {
            return nil
        }
    }

    /// `POST /v0/auth/handoff`: exchanges the one-time pass of a
    /// [SignInResult.handoff] for a session. Call it on a client of the HOME
    /// cell ([completeHandoff] does the whole thing).
    public func handoff(token: String, device: DeviceInfo? = nil, locale: String? = nil) async throws -> SignInResult {
        struct Body: Encodable { var token: String; var locale: String?; var device: DeviceInfo? }
        let r = try await signIn("/v0/auth/handoff", Body(token: token, locale: locale, device: device))
        if case .handoff = r {
            throw NotificMeError(code: ErrorCodes.invalidResponse, message: "A handoff cannot lead to another handoff")
        }
        return r
    }

    /// Finishes a [SignInResult.handoff]: resolves the home cell by [cells]
    /// of THIS server (only a listed `https://` URL), then exchanges the pass
    /// there. Keep the account on [CellSignIn.baseURL]. `unknown_cell` when
    /// the cell is not in the list (nothing is called).
    public func completeHandoff(_ handoff: Handoff, device: DeviceInfo? = nil, locale: String? = nil) async throws -> CellSignIn {
        let base = try await cellURL(handoff.cellId, singleCellIsHere: false)
        let result = try await at(base).handoff(token: handoff.token, device: device, locale: locale)
        return CellSignIn(baseURL: base, result: result)
    }

    /// `verify`, finishing a handoff at the home cell when the server sends one.
    public func verifyAnywhere(email: String, code: String, device: DeviceInfo? = nil, locale: String? = nil) async throws -> CellSignIn {
        let r = try await verify(email: email, code: code, device: device, locale: locale)
        if case .handoff(let h) = r { return try await completeHandoff(h, device: device, locale: locale) }
        return CellSignIn(baseURL: client.baseURL, result: r)
    }

    /// A magic or invite link that carries `c=<cell_id>`: signs in at the cell
    /// that issued it, resolved by [cells] of THIS server. No [cellId], this
    /// server's own id, or a single-cell server: the same as [magicLink] here.
    public func magicLink(at cellId: String?, token: String, device: DeviceInfo? = nil, locale: String? = nil) async throws -> CellSignIn {
        let base: String
        if let cellId, !cellId.isEmpty {
            base = try await cellURL(cellId, singleCellIsHere: true)
        } else {
            base = client.baseURL
        }
        let result = try await at(base).magicLink(token: token, device: device, locale: locale)
        return CellSignIn(baseURL: base, result: result)
    }

    private func cellURL(_ cellId: String, singleCellIsHere: Bool) async throws -> String {
        guard CellDirectory.isValidCellId(cellId) else { throw unknownCell() }
        guard let dir = try await cells() else {
            if singleCellIsHere { return client.baseURL }
            throw unknownCell()
        }
        if cellId == dir.selfId { return client.baseURL }
        guard let url = dir.url(of: cellId, allowLoopbackHttp: client.config.allowLoopbackHttpCells) else { throw unknownCell() }
        return url
    }

    private func unknownCell() -> NotificMeError {
        NotificMeError(code: ErrorCodes.unknownCell, message: "The link or sign-in points to a server this one does not list")
    }

    /// [Auth] of [base] (this client itself when it is the same server).
    private func at(_ base: String) -> Auth {
        if base == client.baseURL { return self }
        var config = client.config
        config.baseURL = base
        config.session = client.http
        return NotificClient(tokens: nil, config: config).auth
    }

    private func signIn(_ path: String, _ body: some Encodable) async throws -> SignInResult {
        let data = try await client.raw("POST", path, body: body, auth: false)
        do {
            let probe = try Wire.decoder().decode(SignInProbe.self, from: data)
            switch probe.status {
            case "signup_required":
                return .signupRequired(try Wire.decoder().decode(SignupRequired.self, from: data))
            case "handoff":
                guard let h = probe.handoff else { throw NotificMeError(code: ErrorCodes.invalidResponse, message: "Handoff without a pass") }
                return .handoff(h)
            default:
                return .signedIn(try Wire.decoder().decode(Session.self, from: data))
            }
        } catch let e as NotificMeError {
            throw e
        } catch {
            throw NotificMeError(code: ErrorCodes.invalidResponse, message: "Unexpected sign-in response: \(error)")
        }
    }
}

/// The `status` of a sign-in answer: a session has none.
private struct SignInProbe: Decodable {
    var status: String?
    var handoff: Handoff?
}
