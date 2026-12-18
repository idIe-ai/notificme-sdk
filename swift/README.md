# notific.me for Swift (iOS)

Swift client to show a person's notific.me inbox and decisions **inside your own app**: sign-in, sessions and devices, the inbox with sync, cache and realtime, question sets and replies (with an offline queue), contacts and sending, groups, envelopes to sign, the electronic signature and the face check. iOS 16+, macOS 13+, watchOS 9+. No dependencies. It mirrors the Kotlin client ([`../kotlin`](../kotlin/)) and follows [`protocol/`](../protocol/); the official iOS app is built on it.

The client uses a **person token**, never a service token: either a short token your backend issues for the person signed in through your SSO (`POST /v0/member-tokens`), or a notific.me session from e-mail sign-in.

## Install

Swift Package Manager, from this folder of the repository (not published to a registry yet):

```swift
.package(path: "path/to/notificme-sdk/swift"),
// target dependency:
.product(name: "NotificMe", package: "swift"),
```

## Sign in by e-mail

```swift
import NotificMe

let tokens = SessionTokens()                   // in memory; pass your own SessionStorage (e.g. the Keychain)
let client = NotificClient(tokens: tokens)

let sent = try await client.auth.start(email: "ana@acme.com")
// … the person types the code (sent.codeLength digits) …
let signIn = try await client.auth.verifyAnywhere(
    email: "ana@acme.com", code: code,
    device: DeviceInfo(name: "iPhone 15 Pro", platform: "ios", appVersion: "1.0", osVersion: "iOS 17.5")
)
switch signIn.result {
case .signedIn(let session):
    tokens.set(session)                        // keep calling signIn.baseURL from now on
case .signupRequired(let s):
    let session = try await client.auth.signUp(signupToken: s.signupToken, handle: "ana", displayName: "Ana")
    tokens.set(session)
case .handoff:
    break                                      // verifyAnywhere already finished it at the home cell
}

let me = try await client.me()
let devices = try await client.devices()
```

## Inbox and decisions

```swift
@MainActor
final class Feed {
    let inbox: Inbox

    init(client: NotificClient) {
        // A cache (InboxCache) shows the last inbox at once and keeps marks and offline answers.
        inbox = Inbox(client: client, cache: nil)
    }

    func open() async {
        await inbox.restore()    // the cache, if any
        inbox.start()            // sync from the cursor, then realtime (WebSocket); stop() in the background
    }
}

// inbox.state (@Published): notifications (newest first), open question sets,
// marks (seen / archived / pinned), rules, the connection and the outbox.
let qs = feed.inbox.state.questions[0]
let outcome = try await feed.inbox.replyOrQueue(qs, answers: [.yesNo(qs.questions[0].id, true)])
// .sent(accepted) — or .queued(pending) without network when the question allows it;
// it goes by itself with the same idempotency key when the network is back.
```

Cards (`Card`, `Block`) come decoded; draw them with native views (decisions are never rendered as HTML). Light Markdown: `InlineMarkdown.blocks`/`parse`. Level 2 answers carry a device proof (`ReplyDeviceProof.sign`) made with a P-256 key the app keeps in the Secure Enclave and registers with `client.envelopes.registerSigningKey`.

The other parts hang from the client: `client.people` (contacts, sending, sent items, templates), `client.groups`, `client.envelopes` (list, open, sign, decline, download), `client.account` (the adopted electronic signature) and `client.face`.

## Errors

Every call throws `NotificMeError`. Show people a message for its `code` (`invalid_code`, `rate_limited`, `network_error`…; see `ErrorCodes`), never `serverMessage`. Safe requests (GET) are retried on network errors, 429 and 5xx; a 401 asks your `TokenProvider` for a new token once (`SessionTokens` then clears the session).

## Tests

```bash
swift test
```
