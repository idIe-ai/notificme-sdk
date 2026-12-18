import Foundation

/// What the realtime feed reports.
public enum RealtimeEvent: Equatable, Sendable {
    /// The gateway accepted the connection.
    case connected(userId: String, sessionId: String, deviceId: String?)
    /// Changes missed while offline (same format as [NotificClient.sync]).
    case changes(SyncPage)
    /// Caught up: from here on only live events.
    case ready(cursor: Int64)
    /// A new delivery (or an update of a live card). Already acknowledged as delivered.
    case delivered(Delivery)
    /// The person's inbox marks or rules changed on another device (or by a
    /// rule): sync from the cursor you have (docs/27).
    case inboxChanged
    /// An envelope the person sends or signs changed (its state, document or
    /// a signer): read it again if it is on screen, and refresh the "To sign" list.
    case envelopeChanged(envelopeId: String)
    /// The gateway rejected a message.
    case serverError(code: String, message: String)
    /// Connection lost; it reconnects by itself after [retryInMillis].
    case disconnected(reason: String, retryInMillis: Int64)
}

/// WebSocket close codes of the gateway.
enum CloseCodes {
    static let unauthorized = 4001
    static let slowConsumer = 4008
    static let tooMany = 4029
}

extension NotificClient {
    /// Realtime feed over WebSocket (`URLSessionWebSocketTask`), reconnecting
    /// with backoff while it is iterated; stop iterating (or cancel the task
    /// that iterates it) to close it. [cursor] is read on every (re)connection
    /// so the gateway resends what was missed. Ends by throwing
    /// [NotificMeError] (`unauthorized`) when the token is gone.
    ///
    /// [Inbox.start] runs it for you; use it directly only without an [Inbox].
    public func realtime(cursor: @escaping @Sendable () async -> Int64) -> AsyncThrowingStream<RealtimeEvent, Error> {
        Realtime(client: self).connect(cursor: cursor)
    }
}

struct Realtime: Sendable {
    let client: NotificClient

    /// Seconds between WebSocket pings, so a dead connection is noticed and NATs keep it open.
    static let pingInterval: UInt64 = 20

    func connect(cursor: @escaping @Sendable () async -> Int64) -> AsyncThrowingStream<RealtimeEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(cursor: cursor) { continuation.yield($0) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(cursor: @Sendable () async -> Int64, emit: (RealtimeEvent) -> Void) async throws {
        var attempt = 0
        var refreshedToken = false
        while true {
            try Task.checkCancellation()
            guard let token = await client.tokens?.token(refresh: false) else {
                throw NotificMeError(code: ErrorCodes.unauthorized, message: "No signed-in person")
            }
            var request = URLRequest(url: try wsURL(await cursor()))
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(client.config.userAgent, forHTTPHeaderField: "User-Agent")
            let ws = client.http.webSocketTask(with: request)
            // A catch-up page may be large.
            ws.maximumMessageSize = 16 << 20
            ws.resume()
            let pinger = Task { await Self.ping(ws) }

            var connected = false
            var failure: Error?
            do {
                while true {
                    let message = try await withTaskCancellationHandler {
                        try await ws.receive()
                    } onCancel: {
                        ws.cancel(with: .goingAway, reason: nil)
                    }
                    guard case .string(let text) = message, let event = Self.parse(text) else { continue }
                    if case .connected = event {
                        connected = true
                        attempt = 0
                        refreshedToken = false
                    }
                    if case .delivered(let d) = event { try? await ws.send(.string(Self.ack(d))) }
                    emit(event)
                }
            } catch {
                failure = error
            }
            pinger.cancel()
            let closeCode = ws.closeCode.rawValue
            let closeReason = ws.closeReason.flatMap { String(data: $0, encoding: .utf8) }
            let handshake = (ws.response as? HTTPURLResponse)?.statusCode
            ws.cancel(with: .normalClosure, reason: nil)
            try Task.checkCancellation()

            var unauthorized = closeCode == CloseCodes.unauthorized || handshake == 401
            if !unauthorized, !connected, failure != nil { unauthorized = await isUnauthorized() }
            if unauthorized {
                // Token revoked or expired: one fresh token, then give up.
                var gone = refreshedToken
                if !gone { gone = await client.tokens?.token(refresh: true) == nil }
                if gone { throw NotificMeError(code: ErrorCodes.unauthorized, message: "The session ended") }
                refreshedToken = true
                continue
            }
            let wait = Self.backoff(attempt, tooMany: closeCode == CloseCodes.tooMany)
            attempt += 1
            let reason = closeReason.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } ?? failure?.localizedDescription ?? "closed"
            emit(.disconnected(reason: reason, retryInMillis: wait))
            try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000)
        }
    }

    /// After a failed handshake: is the token still accepted?
    private func isUnauthorized() async -> Bool {
        do {
            _ = try await client.call("GET", "/v0/me", as: JSONValue.self)
            return false
        } catch let e as NotificMeError {
            return e.status == 401 || (e.status == nil && e.code == ErrorCodes.unauthorized)
        } catch {
            return false
        }
    }

    private static func ping(_ ws: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: pingInterval * 1_000_000_000)
            if Task.isCancelled { return }
            ws.sendPing { error in
                if error != nil { ws.cancel(with: .goingAway, reason: nil) }
            }
        }
    }

    func wsURL(_ cursor: Int64) throws -> URL {
        let base = client.baseURL
        let ws: String
        if base.hasPrefix("https://") {
            ws = "wss://" + base.dropFirst("https://".count)
        } else if base.hasPrefix("http://") {
            ws = "ws://" + base.dropFirst("http://".count)
        } else {
            ws = base
        }
        guard let url = URL(string: "\(ws)/v0/ws?cursor=\(cursor)") else {
            throw NotificMeError(code: "invalid_request", message: "Invalid URL: \(ws)")
        }
        return url
    }

    static func backoff(_ attempt: Int, tooMany: Bool) -> Int64 {
        let base: Int64 = tooMany ? 30_000 : 1_000
        let exp = min(base << Int64(min(attempt, 6)), 60_000)
        return exp / 2 + Int64.random(in: 0...(exp / 2))
    }

    static func ack(_ d: Delivery) -> String {
        let msg: JSONValue = .object([
            "type": .string("ack"),
            "id": .string(d.id),
            "created_at": .string(d.createdAt),
            "state": .string("delivered"),
        ])
        return (try? Wire.encoder().encode(msg)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private struct Cursor: Decodable {
        var cursor: Int64
        enum CodingKeys: String, CodingKey { case cursor }
        init(from decoder: Decoder) throws {
            cursor = try decoder.container(keyedBy: CodingKeys.self).wholeNumber(.cursor, or: 0)
        }
    }

    private struct DeliveryMessage: Decodable { var delivery: Delivery }

    /// The event of one gateway message; nil for messages this version does not use.
    static func parse(_ text: String) -> RealtimeEvent? {
        let data = Data(text.utf8)
        guard case .object(let o)? = try? Wire.decoder().decode(JSONValue.self, from: data) else { return nil }
        func str(_ key: String) -> String? { o[key]?.stringValue }
        switch str("type") {
        case "hello":
            return .connected(userId: str("user_id") ?? "", sessionId: str("session_id") ?? "", deviceId: str("device_id"))
        case "sync":
            return (try? Wire.decoder().decode(SyncPage.self, from: data)).map { .changes($0) }
        case "ready":
            return .ready(cursor: (try? Wire.decoder().decode(Cursor.self, from: data))?.cursor ?? 0)
        case "delivery":
            guard case .object? = o["delivery"] else { return nil }
            return (try? Wire.decoder().decode(DeliveryMessage.self, from: data)).map { .delivered($0.delivery) }
        case "inbox_changed":
            return .inboxChanged
        case "envelope_changed":
            guard let id = str("envelope_id"), !id.allSatisfy(\.isWhitespace) else { return nil }
            return .envelopeChanged(envelopeId: id)
        case "error":
            return .serverError(code: str("code") ?? "", message: str("message") ?? "")
        default:
            return nil
        }
    }
}
