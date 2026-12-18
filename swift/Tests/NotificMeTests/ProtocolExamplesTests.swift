import CryptoKit
import XCTest
@testable import NotificMe

/// Every example in sdk/protocol/examples must be readable by this client.
final class ProtocolExamplesTests: XCTestCase {
    /// sdk/protocol/examples, from this file (sdk/swift/Tests/NotificMeTests).
    private let dir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("protocol/examples")

    private func examples(_ kind: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".\(kind).json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func read<T: Decodable>(_ type: T.Type, _ file: URL) throws -> T {
        do {
            return try Wire.decoder().decode(T.self, from: Data(contentsOf: file))
        } catch {
            XCTFail("\(file.lastPathComponent): \(error)")
            throw error
        }
    }

    private func content(_ file: URL) throws -> NotificationContent? {
        try read(JSONValue.self, file)["content"]?.decoded(as: NotificationContent.self)
    }

    func testExamplesExist() throws {
        XCTAssertFalse(try examples("event").isEmpty, "no event examples in \(dir.path)")
        XCTAssertFalse(try examples("question-set").isEmpty)
        XCTAssertFalse(try examples("reply").isEmpty)
    }

    func testEveryExampleIsReadable() throws {
        let all = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertFalse(all.isEmpty)
        for f in all {
            let name = f.lastPathComponent
            if name.hasSuffix(".event.json") {
                _ = try content(f)
            } else if name.hasSuffix(".question-set.json") {
                _ = try read(QuestionSet.self, f)
            } else if name.hasSuffix(".reply.json") {
                _ = try read(Reply.self, f)
            } else {
                _ = try read(JSONValue.self, f)
            }
        }
    }

    func testEventCardsHaveOnlyKnownBlocks() throws {
        for f in try examples("event") {
            guard let card = try content(f)?.card else { continue }
            let unknown = card.blocks.filter { if case .unknown = $0 { return true } else { return false } }
            XCTAssertTrue(unknown.isEmpty, "\(f.lastPathComponent): unknown blocks \(unknown)")
        }
    }

    func testWeeklyReportCoversEveryDisplayBlock() throws {
        let card = try XCTUnwrap(try content(dir.appendingPathComponent("weekly-report.event.json"))?.card)
        XCTAssertEqual(Set(card.blocks.map(\.type)), ["text", "metric", "chart", "table", "list", "image", "progress", "buttons"])

        let tables = card.blocks.compactMap { if case .table(let t) = $0 { return t } else { return nil } }
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(tables.first?.rows[0][0], .string("Acme"))
        XCTAssertEqual(tables.first?.rows[1][2], .null)
        let bar = card.blocks.compactMap { if case .chart(let c) = $0, c.kind == .bar { return c } else { return nil } }.first
        XCTAssertEqual(bar?.series.map(\.values), [[120, 95, 140]])
        let steps = card.blocks.compactMap { if case .progress(let p) = $0, !p.steps.isEmpty { return p } else { return nil } }.first
        XCTAssertEqual(steps?.current, 1)
        let metric = card.blocks.compactMap { if case .metric(let m) = $0 { return m } else { return nil } }.first
        XCTAssertEqual(metric?.value, .number(182_400))
    }

    func testQuestionSetsDecodeAndShowEveryQuestion() throws {
        for f in try examples("question-set") {
            let qs = try read(QuestionSet.self, f)
            XCTAssertFalse(qs.questions.contains { $0.type == .unknown }, "\(f.lastPathComponent): unknown question type")
            let shown = qs.cardWithQuestions().blocks.compactMap { b -> String? in
                switch b {
                case .options(let o): return o.questionId
                case .input(let i): return i.questionId
                default: return nil
                }
            }
            XCTAssertEqual(Set(qs.questions.map(\.id)), Set(shown), f.lastPathComponent)
            XCTAssertEqual(shown.count, Set(shown).count, "\(f.lastPathComponent): a question is shown twice")
        }
    }

    func testPurchaseRequestCoversEveryQuestionType() throws {
        let qs = try read(QuestionSet.self, dir.appendingPathComponent("purchase-request.question-set.json"))
        XCTAssertEqual(Set(qs.questions.map(\.type)), Set(QuestionType.allCases).subtracting([.unknown]))
        let supplier = try XCTUnwrap(qs.question("supplier"))
        XCTAssertTrue(supplier.allowOther)
        XCTAssertEqual(supplier.options, ["Dell", "Lenovo", "Apple"])
    }

    func testDecisionRuleOfAnAskDecodes() throws {
        let f = dir.appendingPathComponent("contract-board-quorum.question-set.json")
        guard FileManager.default.fileExists(atPath: f.path) else { return }
        let d = try XCTUnwrap(try read(QuestionSet.self, f).decision)
        XCTAssertEqual(d.rule, .quorum)
        XCTAssertEqual(d.required, 2)
        // One entry or a list.
        XCTAssertEqual(d.by, ["#board>=director"])
    }

    func testRepliesDecode() throws {
        for f in try examples("reply") {
            let reply = try read(Reply.self, f)
            XCTAssertEqual(reply.status, .answered, f.lastPathComponent)
            XCTAssertFalse(reply.answers.isEmpty)
            XCTAssertNotNil(reply.signature)
        }
    }

    func testSignedRepliesCarryImagesThatMatchTheirHashes() throws {
        func sha256(_ base64: JSONValue?) -> String? {
            guard let s = base64?.stringValue, let data = Data(base64Encoded: s) else { return nil }
            return "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        for f in try examples("reply") {
            guard let e = try read(JSONValue.self, f)["e_signature"] else { continue }
            let reply = try read(Reply.self, f)
            XCTAssertEqual(reply.eSignature, e, f.lastPathComponent)
            XCTAssertTrue(["typed", "drawn"].contains(e["method"]?.stringValue), "\(f.lastPathComponent): unknown signature method")
            XCTAssertEqual(sha256(e["signature_png"]), e["signature_sha256"]?.stringValue, f.lastPathComponent)
            XCTAssertEqual(sha256(e["initials_png"]), e["initials_sha256"]?.stringValue, f.lastPathComponent)
        }
        for f in try examples("question-set") {
            let expected: Bool
            if case .bool(let b)? = try read(JSONValue.self, f)["require_signature"] { expected = b } else { expected = false }
            XCTAssertEqual(try read(QuestionSet.self, f).requireSignature, expected, f.lastPathComponent)
        }
    }
}
