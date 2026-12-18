import XCTest
@testable import NotificMe

/// Face verification and the account's electronic signature, against the stub.
final class FaceAndSignatureTests: XCTestCase {
    // MARK: - Face

    func testFaceEnrollAndVerify() async throws {
        let status = """
            {"available":true,"allowed":true,"required_plan":"business","country":{"code":"BR","status":"allowed","conditions":[]},"settings":{"enabled":true,"threshold":0.363,"on_fail":"fallback","unenrolled":"block","accepted_conditions":[],"terms_version":"2026-11-09","enabled_at":"2026-11-10T12:00:00Z"},"me":{"enrolled":true,"enrolled_at":"2026-11-10T12:01:00Z","model":"m1"},"consent_version":"2026-11-09","terms_version":"2026-11-09"}
            """
        Stub.reset { seen in
            switch seen.url.path {
            case "/v0/workspaces/acme/face/challenges":
                return .init(status: 201, json: #"{"id":"c1","purpose":"verify","steps":["center","left","sideways"],"expires_at":"2026-11-10T12:02:00Z"}"#)
            case "/v0/workspaces/acme/face/verifications":
                return .init(json: #"{"id":"v1","passed":false,"reason":"no_match","question_set_id":"q1","attempts_left":2,"retry_at":null,"on_fail":"fallback","expires_at":null}"#)
            default:
                return .init(json: status)
            }
        }
        let c = signedInStubClient()
        let s = try await c.face.status(workspace: "@acme")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/workspaces/acme/face")
        XCTAssertTrue(s.usable && s.me.enrolled)
        XCTAssertEqual(s.settings.onFail, .fallback)
        XCTAssertEqual(s.country?.status, .allowed)

        let ch = try await c.face.challenge(workspace: "acme", purpose: .verify, questionSetId: "q1")
        XCTAssertEqual(ch.steps, [.center, .left, .unknown])
        let sent = try XCTUnwrap(Stub.requests.last?.body)
        XCTAssertEqual(sent["purpose"]?.stringValue, "verify")
        XCTAssertEqual(sent["question_set_id"]?.stringValue, "q1")

        let check = try await c.face.verify(workspace: "acme", challengeId: ch.id, frames: [Data([1, 2, 3])])
        XCTAssertFalse(check.passed)
        XCTAssertEqual(check.attemptsLeft, 2)
        XCTAssertEqual(Stub.requests.last?.body?["frames"]?.arrayValue?.compactMap(\.stringValue), ["AQID"])
        XCTAssertEqual(Stub.requests.last?.body?["challenge_id"]?.stringValue, "c1")

        _ = try await c.face.enroll(workspace: "acme", challengeId: "c2", consentVersion: s.consentVersion, frames: [Data([1])])
        let enroll = try XCTUnwrap(Stub.requests.last)
        XCTAssertEqual(enroll.url.path, "/v0/workspaces/acme/face/enrollment")
        XCTAssertEqual(enroll.body?["consent"]?["accepted"], .bool(true))
        XCTAssertEqual(enroll.body?["consent"]?["version"]?.stringValue, "2026-11-09")

        _ = try await c.face.updateSettings(workspace: "acme", unenrolled: .fallback)
        let put = try XCTUnwrap(Stub.requests.last)
        XCTAssertEqual(put.method, "PUT")
        XCTAssertEqual(put.url.path, "/v0/workspaces/acme/face/settings")
        XCTAssertEqual(put.body?["unenrolled"]?.stringValue, "fallback")
        XCTAssertEqual(put.jsonKeys, ["unenrolled"])

        _ = try await c.face.deleteEnrollment(workspace: "acme")
        XCTAssertEqual(Stub.requests.last?.method, "DELETE")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/workspaces/acme/face/enrollment")
    }

    func testFaceValuesFromNewerServersFallBack() throws {
        let s = try Wire.decoder().decode(FaceStatus.self, from: Data(#"{"settings":{"on_fail":"pray","liveness":"telepathic"},"country":{"code":"XX","status":"maybe"}}"#.utf8))
        XCTAssertEqual(s.settings.onFail, .block)
        XCTAssertEqual(s.settings.liveness, .active)
        XCTAssertEqual(s.settings.threshold, 0.363)
        XCTAssertEqual(s.country?.status, .unknown)
        XCTAssertFalse(s.usable)
    }

    func testFaceVerificationOnTheWire() throws {
        let v = try Wire.decoder().decode(FaceVerification.self, from: Data(#"{"result":"fallback","reason":"not_enrolled","verified_at":"2026-11-10T14:03:11Z"}"#.utf8))
        XCTAssertEqual(v.result, .fallback)
        XCTAssertEqual(v.reason, .notEnrolled)
        XCTAssertNil(v.verificationId)
        let response = try Wire.decoder().decode(SentResponse.self, from: Data(#"{"answers":[],"face_verification":{"result":"verified","verification_id":"v1","model":"m1"}}"#.utf8))
        XCTAssertEqual(response.faceVerification?.result, .verified)
        XCTAssertNil(try Wire.decoder().decode(SentResponse.self, from: Data(#"{"answers":[]}"#.utf8)).faceVerification)
    }

    func testFaceProofGoesAsTheReplyField() throws {
        let verified = try Wire.decoder().decode(JSONValue.self, from: Wire.encoder().encode(FaceRef.of(.verified(verificationId: "v1"))))
        XCTAssertEqual(verified, .object(["verification_id": .string("v1")]))
        let fallback = try Wire.decoder().decode(JSONValue.self, from: Wire.encoder().encode(FaceRef.of(.fallback)))
        XCTAssertEqual(fallback, .object(["fallback": .bool(true)]))
        let ref = try Wire.decoder().decode(JSONValue.self, from: Wire.encoder().encode(ESignatureRef(signatureSha256: "sha256:9f2c")))
        XCTAssertEqual(ref, .object(["signature_sha256": .string("sha256:9f2c")]))
    }

    // MARK: - Signature

    func testSignatureOfTheAccount() async throws {
        let sig = #"{"name":"Ana Souza","initials":"AS","method":"typed","style":"great-vibes","signature_png":"AAEC","signature_sha256":"sha256:aa","initials_png":"AwQ=","initials_sha256":"sha256:bb","consent_version":"esign-2026-11-09","adopted_at":"2026-11-09T14:03:11Z"}"#
        var adopted = false
        Stub.reset { seen in
            switch seen.method {
            case "GET": return .init(json: adopted ? #"{"signature":\#(sig)}"# : #"{"signature":null}"#)
            case "PUT":
                adopted = true
                return .init(json: #"{"signature":\#(sig)}"#)
            case "DELETE": return .init(status: 204, json: "")
            default: return .init(status: 405)
            }
        }
        let c = signedInStubClient()
        let none = try await c.account.signature()
        XCTAssertNil(none)
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/signature")

        let e = try await c.account.adoptSignature(
            name: " Ana Souza ", initials: "AS", method: .typed,
            signaturePng: Data([0, 1, 2]), initialsPng: Data([3, 4]), style: .greatVibes
        )
        let put = try XCTUnwrap(Stub.requests.last)
        XCTAssertEqual(put.method, "PUT")
        XCTAssertEqual(put.headers["Authorization"], "Bearer nm_ses_test")
        let body = try XCTUnwrap(put.body)
        XCTAssertEqual(body["name"]?.stringValue, "Ana Souza")
        XCTAssertEqual(body["initials"]?.stringValue, "AS")
        XCTAssertEqual(body["method"]?.stringValue, "typed")
        XCTAssertEqual(body["style"]?.stringValue, "great-vibes")
        // Standard base64, no data: prefix.
        XCTAssertEqual(body["signature_png"]?.stringValue, "AAEC")
        XCTAssertEqual(body["initials_png"]?.stringValue, "AwQ=")
        XCTAssertEqual(body["consent"], .bool(true))
        XCTAssertEqual(e.style, .greatVibes)
        XCTAssertEqual(e.method, .typed)
        XCTAssertEqual(e.signatureSha256, "sha256:aa")
        XCTAssertEqual(e.signatureBytes(), Data([0, 1, 2]))
        let current = try await c.account.signature()
        XCTAssertEqual(current?.name, "Ana Souza")

        try await c.account.deleteSignature()
        XCTAssertEqual(Stub.requests.last?.method, "DELETE")
        XCTAssertEqual(Stub.requests.last?.url.path, "/v0/me/signature")
    }

    func testDrawnSignatureHasNoStyle() async throws {
        Stub.reset { _ in
            .init(json: #"{"signature":{"name":"Ana","initials":"A","method":"drawn","signature_png":"AA==","initials_png":"AA==","adopted_at":"2026-11-09T14:03:11Z"}}"#)
        }
        let e = try await signedInStubClient().account.adoptSignature(
            name: "Ana", initials: "A", method: .drawn, signaturePng: Data([0]), initialsPng: Data([0]), style: .sacramento
        )
        XCTAssertNil(Stub.requests.last?.body?["style"])
        XCTAssertEqual(e.method, .drawn)
        XCTAssertNil(e.style)
    }

    func testSignatureErrorsKeepTheirCode() async throws {
        Stub.reset { seen in
            switch seen.url.path {
            case "/v0/me/signature": return .init(status: 422, json: #"{"error":{"code":"consent_required"}}"#)
            case "/v0/me/compose":
                return .init(status: 403, json: #"{"error":{"code":"plan_required","details":{"feature":"e_signature","plan":"free","required_plan":"pro"}}}"#)
            default: return .init(status: 404)
            }
        }
        let c = signedInStubClient()
        do {
            _ = try await c.account.adoptSignature(name: "Ana", initials: "A", method: .drawn, signaturePng: Data([0]), initialsPng: Data([0]))
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, "consent_required")
        }
        do {
            _ = try await c.people.send(Compose(kind: Compose.form, to: ["@ana"], title: "Sign", requireSignature: true))
            XCTFail("expected an error")
        } catch let e as NotificMeError {
            XCTAssertEqual(e.code, ErrorCodes.planRequired)
            XCTAssertEqual(e.detail("feature"), "e_signature")
        }
        XCTAssertEqual(Stub.requests.last?.body?["require_signature"], .bool(true))
    }

    func testUnknownSignatureValuesFallBack() throws {
        let e = try Wire.decoder().decode(ESignature.self, from: Data(#"{"name":"A","method":"stylus","style":"comic-sans"}"#.utf8))
        XCTAssertEqual(e.method, .unknown)
        XCTAssertNil(e.style)
        XCTAssertEqual(SignatureStyle.of("mr-dafoe"), .mrDafoe)
        XCTAssertNil(SignatureStyle.of("nope"))
        XCTAssertEqual(SignatureStyle.allCases.map(\.wire), ["great-vibes", "dancing-script", "sacramento", "mr-dafoe"])
        let full = try Wire.decoder().decode(ESignature.self, from: Data("""
            {"name":"Ana Souza","initials":"AS","method":"typed","style":"great-vibes","signature_png":"AAEC","signature_sha256":"sha256:x","initials_png":"AwQ=","initials_sha256":"sha256:y","consent_version":"esign-2026-11-09","adopted_at":"2026-11-09T14:03:11Z"}
            """.utf8))
        XCTAssertEqual(full.name, "Ana Souza")
        XCTAssertEqual(full.style, .greatVibes)
        XCTAssertEqual(full.consentVersion, "esign-2026-11-09")
    }

    func testSignatureHashesAreSha256OfThePng() {
        // SHA-256 of "abc", the classic test vector.
        XCTAssertEqual(ESignature.sha256Of(Data("abc".utf8)), "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let b64 = png.base64EncodedString()
        let ok = ESignature(signaturePng: b64, signatureSha256: ESignature.sha256Of(png), initialsPng: b64, initialsSha256: ESignature.sha256Of(png))
        XCTAssertTrue(ok.hashesMatch())
        var tampered = ok
        tampered.initialsSha256 = "sha256:00"
        XCTAssertFalse(tampered.hashesMatch())
        XCTAssertFalse(ESignature().hashesMatch())
        XCTAssertEqual(ESignature(signaturePng: "not base64!").signatureBytes().count, 0)
    }

    /// The protocol examples (`sdk/protocol/examples/*.reply.json`) carry
    /// signatures whose images match their hashes. Skipped outside the monorepo.
    func testSignedReplyExamplesCarryImagesThatMatchTheirHashes() throws {
        guard let dir = monorepoFile("sdk/protocol/examples") else { throw XCTSkip("protocol examples not found") }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".reply.json") }.sorted()
        var checked = 0
        for name in files {
            let raw = try Wire.decoder().decode(JSONValue.self, from: Data(contentsOf: dir.appendingPathComponent(name)))
            guard let value = raw["e_signature"] else { continue }
            let e = try Wire.decoder().decode(ESignature.self, from: Wire.encoder().encode(value))
            XCTAssertNotEqual(e.method, .unknown, "\(name): unknown signature method")
            XCTAssertTrue(e.hashesMatch(), "\(name): e_signature hashes do not match the images")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0)
    }
}
