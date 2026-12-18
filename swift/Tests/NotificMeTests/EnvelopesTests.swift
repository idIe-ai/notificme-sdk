import CryptoKit
import XCTest
@testable import NotificMe

/// Envelopes on the signer's side: the wire, the canonical JSON and the calls, against the stub.
final class EnvelopesTests: XCTestCase {
    private let sha = "sha256:" + String(repeating: "9f2c", count: 16)
    private let layout = "sha256:" + String(repeating: "77d0", count: 16)

    private var view: String {
        """
        {
          "envelope":{"id":"env1","title":"Contrato","message":"Veja https://x.test/a.pdf","status":"in_progress","level":3,"locale":"pt-BR",
            "timezone":"America/Sao_Paulo","expires_at":"2026-12-13T00:00:00Z",
            "sender":{"name":"Ana","handle":"ana","workspace_name":"Acme","workspace_logo_url":"/v0/logos/a.webp"},
            "document":{"filename":"contrato.pdf","sha256":"\(sha)","bytes":1234,"pages":[{"number":1,"width":595.28,"height":841.89,"rotate":0},{"number":2,"width":841.89,"height":595.28,"rotate":90}],
              "url":"/v0/envelope-files/f1?e=1&p=s1&s=x","url_expires_at":"2026-11-13T17:15:00Z"},
            "layout_sha256":"\(layout)"},
          "signer":{"id":"s1","position":1,"routing_order":1,"person":{"id":"u1","handle":"bruno","display_name":"Bruno"},"email":null,"name":"Bruno","status":"opened","is_me":true,"method":null,"level_used":null},
          "signers":[{"id":"s1","name":"Bruno","status":"opened"},{"id":"s2","name":"Carla","status":"signed"}],
          "fields":[
            {"id":"f3","signer_id":"s1","type":"text","page":1,"x":0.1,"y":0.2,"width":0.4,"height":0.04,"required":false,"label":"Empresa","auto":false,"value":null},
            {"id":"f1","signer_id":"s1","type":"signature","page":2,"x":0.1,"y":0.7,"width":0.3,"height":0.06,"required":true,"label":"","auto":false,"value":null},
            {"id":"f2","signer_id":"s1","type":"text","page":1,"x":0.1,"y":0.5,"width":0.4,"height":0.04,"required":true,"label":"CPF","auto":false,"value":null},
            {"id":"f9","signer_id":"s2","type":"checkbox","page":1,"x":0.5,"y":0.5,"width":0.1,"height":0.04,"required":true,"label":"","auto":true,"value":"x"}],
          "methods":["device_key","passkey"],"blocked":null,"signature":null,"account":true,
          "challenge":{"value":"q8Zr","expires_at":"2026-11-13T17:08:00Z"},"email_hint":null,"consent_version":"envelope-2026-11-13"}
        """
    }

    private let signature = ESignature(name: "Bruno Lima", initials: "BL", signatureSha256: "sha256:5be1", initialsSha256: "sha256:41ab")

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try Wire.decoder().decode(T.self, from: Data(json.utf8))
    }

    private func signingView() throws -> EnvelopeSigningView { try decode(EnvelopeSigningView.self, view) }

    // MARK: - Wire

    func testSigningViewDecodesAndKeepsUnknownsHarmless() throws {
        let v = try signingView()
        XCTAssertEqual(v.envelope.status, .inProgress)
        XCTAssertEqual(v.signMethods, [.deviceKey])
        XCTAssertEqual(v.fields.last?.type, .unknown)
        XCTAssertEqual(v.myFields.map(\.id), ["f3", "f2", "f1"])
        XCTAssertEqual(v.envelope.document.pages.count, 2)
        XCTAssertGreaterThan(v.envelope.document.pages[1].aspect, 1)
        XCTAssertTrue(v.canSign)
        XCTAssertEqual(v.signers[1].status, .signed)
        // Every text field of the signer goes, an empty one as "".
        XCTAssertEqual(v.textValues(["f2": "123", "f1": "no"]), ["f3": "", "f2": "123"])
    }

    func testClosedOrBlockedViewsCannotSign() throws {
        let v = try signingView()
        var blocked = v
        blocked.blocked = "device_key_not_registered"
        blocked.methodsWire = []
        XCTAssertFalse(blocked.canSign)
        var signed = v
        signed.signer.status = .signed
        XCTAssertFalse(signed.canSign)
        var completed = v
        completed.envelope.status = .completed
        XCTAssertFalse(completed.canSign)
        XCTAssertTrue(EnvelopeStatus.expired.closed)
        XCTAssertFalse(EnvelopeStatus.completing.closed)
    }

    func testEnvelopeAndListDecode() throws {
        let e = try decode(Envelope.self, """
            {"id":"e1","status":"completed","sender":{"id":"u1","handle":"ana","display_name":""},"signers":[{"id":"s1","name":"Bruno","status":"signed","method":"device_key","level_used":3,"is_me":true}],
             "verify_url":"https://app.test/verify/7K3M","roles":["signer"],"send_error":null,"brand_new":1}
            """)
        XCTAssertEqual(e.me?.method, .deviceKey)
        XCTAssertEqual(e.senderName, "@ana")
        let page = try decode(EnvelopeListPage.self, """
            {"items":[{"id":"e1","title":"Contrato","status":"in_progress","my_status":"pending","pages":3},{"id":"e2","status":"archived_v2","my_status":"signed"}],"next_cursor":"c2"}
            """)
        XCTAssertTrue(page.items[0].waitsForMe)
        XCTAssertEqual(page.items[1].status, .unknown)
        XCTAssertFalse(page.items[1].waitsForMe)
        XCTAssertEqual(page.nextCursor, "c2")
    }

    // MARK: - Canonical JSON

    /// The server's vectors (`server/internal/modules/envelopes/testdata/canon-vectors.json`,
    /// generated by its `canon_test.go`), read from the monorepo: the device
    /// payload and the layout are among them, so the bytes this SDK signs are
    /// the bytes the server re-serializes. The Kotlin SDK keeps a copy that
    /// must be the same bytes. Skipped outside the monorepo.
    func testCanonicalJsonMatchesTheSharedVectors() throws {
        let server = monorepoFile("server/internal/modules/envelopes/testdata/canon-vectors.json")
        let kotlin = monorepoFile("sdk/kotlin/client/src/test/resources/envelope-canon-vectors.json")
        guard let file = server ?? kotlin else { throw XCTSkip("canon vectors not found (not in the monorepo)") }
        let data = try Data(contentsOf: file)
        if let server, let kotlin {
            XCTAssertEqual(try Data(contentsOf: kotlin), try Data(contentsOf: server), "the Kotlin copy of the vectors differs from the server's")
        }
        let json = try Wire.decoder().decode(JSONValue.self, from: data)
        let vectors = try XCTUnwrap(json["vectors"]?.arrayValue)
        let names = vectors.compactMap { $0["name"]?.stringValue }
        XCTAssertTrue(Set(names).isSuperset(of: ["device_payload", "layout", "control_chars", "text_not_normalized_nfd"]), "\(names)")
        for v in vectors {
            let name = v["name"]?.stringValue ?? "?"
            let input = try XCTUnwrap(v["input"], name)
            let bytes = try EnvelopeCanon.bytes(input)
            // Bytes, not String ==: Swift compares strings by canonical equivalence (NFC = NFD).
            XCTAssertEqual(Array(bytes), Array((v["canonical"]?.stringValue ?? "").utf8), name)
            XCTAssertEqual(try EnvelopeCanon.sha256(input), v["sha256"]?.stringValue, name)
            if let b64 = v["canonical_base64url"]?.stringValue { XCTAssertEqual(TestBase64URL.encode(bytes), b64, name) }
        }
        for v in json["invalid"]?.arrayValue ?? [] {
            XCTAssertThrowsError(try EnvelopeCanon.encode(v["input"] ?? .null), v["name"]?.stringValue ?? "?")
        }
    }

    /// Cases the server's vectors do not carry (yet): supplementary-plane key order, refusals.
    func testCanonicalJsonExtraVectors() throws {
        // Keys by UTF-8 bytes; U+FF21 before U+1F600 (UTF-16 order would flip those two).
        let keys = try decode(JSONValue.self, #"{"b":1,"a":2,"B":3,"é":4,"z":5,"😀":6,"Ａ":7}"#)
        XCTAssertEqual(try EnvelopeCanon.encode(keys), #"{"B":3,"a":2,"b":1,"z":5,"é":4,"Ａ":7,"😀":6}"#)
        XCTAssertEqual(try EnvelopeCanon.sha256(keys), "sha256:1433b91a5dae928322e46f0c24f6446cc49a22f6a2f3f8e312a1d053461fd6ed")
        // Numbers: integers only.
        XCTAssertThrowsError(try EnvelopeCanon.encode(try decode(JSONValue.self, #"{"a":1.5}"#)))
        XCTAssertThrowsError(try EnvelopeCanon.encode(try decode(JSONValue.self, #"{"a":1e21}"#)))
        // (A lone surrogate cannot exist in a Swift String: nothing to refuse.)
    }

    func testCanonicalJsonRules() throws {
        XCTAssertEqual(try EnvelopeCanon.encode(.object(["😀": .number(2), "Ａ": .number(1)])), #"{"Ａ":1,"😀":2}"#)
        XCTAssertEqual(try EnvelopeCanon.encode(.string("<>&/ ")), "\"<>&/ \"")
        XCTAssertEqual(try EnvelopeCanon.encode(.string("\u{1f}\u{0}\n")), "\"\\u001f\\u0000\\n\"")
        XCTAssertEqual(try EnvelopeCanon.encode(try decode(JSONValue.self, "[1,-2,true,null]")), "[1,-2,true,null]")
        XCTAssertEqual(try EnvelopeCanon.encode(.number(9_007_199_254_740_991)), "9007199254740991")
        XCTAssertThrowsError(try EnvelopeCanon.encode(.number(0.5)))
        XCTAssertThrowsError(try EnvelopeCanon.encode(.number(9_007_199_254_740_992)))
        // Text is never normalized: NFD stays NFD.
        XCTAssertEqual(Array(try EnvelopeCanon.bytes(.string("Jose\u{301}"))), Array("\"Jose\u{301}\"".utf8))
        XCTAssertLessThan(EnvelopeCanon.compareUtf8("Ａ", "😀"), 0)
        XCTAssertEqual(EnvelopeCanon.compareUtf8("a", "a"), 0)
        XCTAssertGreaterThan(EnvelopeCanon.compareUtf8("ab", "a"), 0)
    }

    func testDevicePayloadIsTheContractObject() throws {
        let v = try signingView()
        let values = v.textValues(["f2": "123.456.789-00", "f3": "Acme <&> \"Ltda\""])
        let at = try XCTUnwrap(Timestamps.parse("2026-11-13T17:03:11.123456Z"))
        let p = try XCTUnwrap(v.devicePayload(deviceId: "dev1", keyId: "kid1", signature: signature, values: values, signedAt: at))
        let text = String(decoding: p.canonicalBytes(), as: UTF8.self)
        XCTAssertEqual(
            text,
            #"{"alg":"ES256","auth_method":"device_key","challenge":"q8Zr","consent_version":"envelope-2026-11-13","device_id":"dev1","#
                + #""document_sha256":"\#(sha)","envelope_id":"env1","fields":[{"id":"f2","value":"123.456.789-00"},{"id":"f3","value":"Acme <&> \"Ltda\""}],"#
                + #""initials_sha256":"sha256:41ab","key_id":"kid1","layout_sha256":"\#(layout)","signature_sha256":"sha256:5be1","#
                + #""signed_at":"2026-11-13T17:03:11.123Z","signer_id":"s1","type":"notificme.envelope_signature","v":1}"#
        )
        XCTAssertEqual(EnvelopeDevicePayload.timestamp(try XCTUnwrap(Timestamps.parse("2026-11-13T17:03:00Z"))), "2026-11-13T17:03:00.000Z")
        // A fraction a Double cannot hold exactly still reads as written.
        XCTAssertEqual(EnvelopeDevicePayload.timestamp(try XCTUnwrap(Timestamps.parse("2026-11-13T17:03:11.123Z"))), "2026-11-13T17:03:11.123Z")
        XCTAssertEqual(EnvelopeDevicePayload.timestamp(try XCTUnwrap(Timestamps.parse("2026-11-13T17:03:11.999999Z"))), "2026-11-13T17:03:11.999Z")
        var noChallenge = v
        noChallenge.challenge = nil
        XCTAssertNil(noChallenge.devicePayload(deviceId: "dev1", keyId: "kid1", signature: signature, values: values))
    }

    func testDeviceProofVerifiesWithTheKey() throws {
        // What the server does: ECDSA P-256 over SHA-256 of the exact payload bytes, DER signature.
        let key = P256.Signing.PrivateKey()
        let spki = key.publicKey.derRepresentation
        let v = try signingView()
        let payload = try XCTUnwrap(v.devicePayload(deviceId: "dev1", keyId: DeviceSigningKey.keyIdOf(spki), signature: signature, values: v.textValues([:])))
        let bytes = payload.canonicalBytes()
        let der = try key.signature(for: bytes).derRepresentation
        let proof = EnvelopeDeviceProof.of(payload: bytes, signature: der)
        XCTAssertFalse(proof.payload.contains("=") || proof.payload.contains("+") || proof.payload.contains("/"))
        let back = try XCTUnwrap(TestBase64URL.decode(proof.payload))
        XCTAssertEqual(back, bytes)
        let sig = try P256.Signing.ECDSASignature(derRepresentation: try XCTUnwrap(TestBase64URL.decode(proof.signature)))
        XCTAssertTrue(key.publicKey.isValidSignature(sig, for: back))
        XCTAssertEqual(DeviceSigningKey.keyIdOf(spki).count, 43)
    }

    // MARK: - Document links

    func testDocumentLinksFollowTheSharedLists() {
        let text = "Contrato: https://drive.google.com/file/d/1/view, e o PDF https://acme.com/Docs/Contrato.PDF?dl=1. "
            + "Agenda https://cal.com/ana; painel https://acme.com/painel. Repetido https://drive.google.com/file/d/1/view! "
            + "Assine https://app.docusign.com/x e https://na3.docusign.net/y e https://tenant.sharepoint.com/z#doc "
            + "www https://www.dropbox.com/s/abc ftp://files.test/a.pdf"
        XCTAssertEqual(DocumentLinks.find(text), [
            "https://drive.google.com/file/d/1/view", "https://acme.com/Docs/Contrato.PDF?dl=1", "https://cal.com/ana",
            "https://acme.com/painel", "https://app.docusign.com/x", "https://na3.docusign.net/y", "https://tenant.sharepoint.com/z#doc",
            "https://www.dropbox.com/s/abc",
        ])
        XCTAssertEqual(DocumentLinks.findDocuments(text), [
            "https://drive.google.com/file/d/1/view", "https://acme.com/Docs/Contrato.PDF?dl=1", "https://app.docusign.com/x",
            "https://na3.docusign.net/y", "https://tenant.sharepoint.com/z#doc", "https://www.dropbox.com/s/abc",
        ])
        XCTAssertTrue(DocumentLinks.isDocument("https://user:pw@files.example.com:8443/a/b.docx#p=2"))
        XCTAssertFalse(DocumentLinks.isDocument("https://notdocusign.com/x"))
        XCTAssertFalse(DocumentLinks.isDocument("https://acme.com/pdf"))
        XCTAssertFalse(DocumentLinks.isDocument("https://acme.com/a.pdf.html"))
        XCTAssertTrue(DocumentLinks.findDocuments("Veja (https://acme.com/a.pdf) agora").first?.hasSuffix("a.pdf") == true)
        XCTAssertEqual(DocumentLinks.findDocuments("Veja (https://acme.com/a.pdf) agora").count, 1)
        XCTAssertTrue(DocumentLinks.find("sem links aqui").isEmpty)
        // `\s` is any Unicode space; the scheme ignores case.
        XCTAssertEqual(DocumentLinks.find("HTTPS://acme.com/a\u{00A0}b"), ["HTTPS://acme.com/a"])
    }

    // MARK: - Calls

    func testToSignListsWhatWaitsForThePerson() async throws {
        Stub.reset { _ in .init(json: #"{"items":[{"id":"e1","title":"Contrato","status":"in_progress","my_status":"opened"}],"next_cursor":null}"#) }
        let page = try await signedInStubClient().envelopes.toSign(limit: 50)
        let req = try XCTUnwrap(Stub.requests.first)
        XCTAssertEqual(Stub.requests.count, 1)
        XCTAssertEqual(req.url.path, "/v0/me/envelopes")
        XCTAssertEqual(req.queryValue("role"), "signer")
        XCTAssertEqual(req.queryValue("status"), "action")
        XCTAssertEqual(req.queryValue("limit"), "50")
        XCTAssertNil(req.queryValue("cursor"))
        XCTAssertEqual(req.headers["Authorization"], "Bearer nm_ses_test")
        XCTAssertTrue(page.items.first?.waitsForMe == true)
    }

    func testOpenSignAndDecline() async throws {
        let view = self.view
        Stub.reset { seen in
            switch seen.url.path {
            case "/v0/me/envelopes/env1/open": return .init(json: view)
            case "/v0/me/envelopes/env1/sign":
                return .init(json: #"{"status":"signed","signer":{"id":"s1","status":"signed","is_me":true},"envelope_status":"completing","record_sha256":"sha256:aa"}"#)
            case "/v0/me/envelopes/env1/decline": return .init(json: #"{"envelope_status":"declined"}"#)
            default: return .init(status: 404)
            }
        }
        let c = signedInStubClient()
        let v = try await c.envelopes.open(id: "env1")
        XCTAssertEqual(Stub.requests[0].method, "POST")
        let values = v.textValues(["f2": "123"])
        let proof = EnvelopeDeviceProof(payload: "cGF5", signature: "c2ln")
        let r = try await c.envelopes.sign(view: v, values: values, method: .deviceKey, signature: signature, deviceProof: proof, idempotencyKey: "k1")
        XCTAssertEqual(r.envelopeStatus, .completing)
        let body = try XCTUnwrap(Stub.requests[1].body)
        XCTAssertEqual(body["document_sha256"]?.stringValue, sha)
        XCTAssertEqual(body["layout_sha256"]?.stringValue, layout)
        XCTAssertEqual(body["method"]?.stringValue, "device_key")
        XCTAssertEqual(body["consent"], .bool(true))
        XCTAssertEqual(body["e_signature"]?["signature_sha256"]?.stringValue, "sha256:5be1")
        XCTAssertEqual(body["device_proof"]?["payload"]?.stringValue, "cGF5")
        XCTAssertEqual(body["values"]?["f3"]?.stringValue, "")
        XCTAssertEqual(body["idempotency_key"]?.stringValue, "k1")
        XCTAssertNotNil(body["client_at"]?.stringValue.flatMap(Timestamps.parse))
        // Nothing of the other methods goes.
        XCTAssertNil(body["totp_code"])
        XCTAssertNil(body["email_code"])
        XCTAssertNil(body["adopt"])

        let declined = try await c.envelopes.decline(id: "env1", reason: "  Valor errado ")
        XCTAssertEqual(declined.envelopeStatus, .declined)
        XCTAssertEqual(Stub.requests[2].body?["reason"]?.stringValue, "Valor errado")
    }

    func testErrorsKeepTheirCodeAndDetails() async throws {
        Stub.reset { _ in
            .init(status: 409, json: #"{"error":{"code":"document_changed","message":"x","details":{"document_sha256":"sha256:bb","layout_sha256":"sha256:cc"}},"request_id":"r1"}"#)
        }
        let v = try signingView()
        do {
            _ = try await signedInStubClient(retries: 2).envelopes.sign(view: v, values: [:], method: .deviceKey, signature: signature)
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.documentChanged)
            XCTAssertEqual(e.detail("document_sha256"), "sha256:bb")
            XCTAssertEqual(e.status, 409)
            XCTAssertEqual(e.requestId, "r1")
        }
        // A conflict is final: not retried.
        XCTAssertEqual(Stub.requests.count, 1)
    }

    func testFilesAndDownload() async throws {
        let pdf = "%PDF-1.7 fake"
        Stub.reset { seen in
            switch seen.url.path {
            case "/v0/me/envelopes/env1/files/signed":
                return .init(json: #"{"kind":"signed","filename":"Contrato - assinado.pdf","content_type":"application/pdf","bytes":13,"sha256":"x","url":"/v0/envelope-files/f9?e=1&p=s1&s=sig","url_expires_at":"2026-11-13T17:15:00Z"}"#)
            case "/v0/envelope-files/f9": return .init(json: pdf, headers: ["Content-Type": "application/pdf"])
            default: return .init(status: 410, json: #"{"error":{"code":"vault_expired"}}"#)
            }
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nm-envelopes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = signedInStubClient()

        let link = try await c.envelopes.file(id: "env1", kind: .signed)
        XCTAssertEqual(link.filename, "Contrato - assinado.pdf")
        let destination = dir.appendingPathComponent("signed.pdf")
        try Data("old".utf8).write(to: destination)
        let saved = try await c.envelopes.download(url: link.url, to: destination)
        XCTAssertEqual(saved.fileURL, destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data(pdf.utf8))
        XCTAssertEqual(saved.sha256, ESignature.sha256Of(Data(pdf.utf8)))
        XCTAssertEqual(saved.bytes, Int64(pdf.utf8.count))
        let dl = Stub.requests[1]
        XCTAssertEqual(dl.url.absoluteString, "https://api.test/v0/envelope-files/f9?e=1&p=s1&s=sig")
        // A signed URL: the token never goes with it.
        XCTAssertNil(dl.headers["Authorization"])

        do {
            _ = try await c.envelopes.download(url: "/v0/envelope-files/old", to: dir.appendingPathComponent("old.pdf"))
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.vaultExpired)
            XCTAssertEqual(e.status, 410)
        }
        let big = dir.appendingPathComponent("big.pdf")
        do {
            _ = try await c.envelopes.download(url: link.url, to: big, maxBytes: 4)
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, "content_too_large")
        }
        // Nothing is left behind by a failed download.
        XCTAssertFalse(FileManager.default.fileExists(atPath: big.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["signed.pdf"])
    }

    func testRegistersTheDeviceKey() async throws {
        let spki = Data((0..<91).map { UInt8($0) })
        let kid = DeviceSigningKey.keyIdOf(spki)
        Stub.reset { _ in .init(json: #"{"device_id":"dev1","alg":"ES256","key_id":"\#(kid)"}"#) }
        let k = try await signedInStubClient().envelopes.registerSigningKey(publicKeySpki: spki)
        let req = try XCTUnwrap(Stub.requests.first)
        XCTAssertEqual(req.method, "PUT")
        XCTAssertEqual(req.url.path, "/v0/devices/current/signing-key")
        XCTAssertEqual(req.body?["alg"]?.stringValue, "ES256")
        XCTAssertEqual(req.body?["public_key"]?.stringValue, spki.base64EncodedString())
        XCTAssertEqual(k.keyId, kid)
        XCTAssertEqual(kid, TestBase64URL.encode(Data(SHA256.hash(data: spki))))
    }

    func testClaimReturnsTheEnvelope() async throws {
        Stub.reset { _ in .init(json: #"{"envelope_id":"env7"}"#) }
        let id = try await signedInStubClient().envelopes.claim(token: " nm_esg_abc ")
        XCTAssertEqual(id, "env7")
        XCTAssertEqual(Stub.requests.first?.body?["token"]?.stringValue, "nm_esg_abc")
    }

    func testListSendsOnlyWhatIsGiven() async throws {
        Stub.reset { _ in .init(json: #"{"items":[]}"#) }
        _ = try await signedInStubClient().envelopes.list(role: .sender, status: "completed,declined", from: "@acme", cursor: "c1")
        let req = try XCTUnwrap(Stub.requests.first)
        XCTAssertEqual(req.queryValue("role"), "sender")
        XCTAssertEqual(req.queryValue("status"), "completed,declined")
        XCTAssertEqual(req.queryValue("from"), "acme")
        XCTAssertEqual(req.queryValue("cursor"), "c1")
        XCTAssertNil(req.queryValue("limit"))
    }
}
