import Foundation

/// One answer of a reply. Build it with the helpers, which follow the rules
/// the server checks for each question type:
///
/// ```swift
/// Answer.yesNo("backup", true)
/// Answer.choice("action", "Approve")
/// Answer.other("action", "Only after 10 pm")      // single with allow_other
/// Answer.choices("regions", ["eu", "us"])
/// Answer.text("note", "Ship it")
/// Answer.number("amount", 120.5)
/// Answer.date("when", "2026-11-30")
/// ```
public struct Answer: Codable, Equatable, Sendable {
    public var questionId: String
    public var value: JSONValue?
    public var freeText: String?
    public var audioRef: String?

    enum CodingKeys: String, CodingKey {
        case value
        case questionId = "question_id"
        case freeText = "free_text"
        case audioRef = "audio_ref"
    }

    public init(questionId: String, value: JSONValue? = nil, freeText: String? = nil, audioRef: String? = nil) {
        self.questionId = questionId
        self.value = value
        self.freeText = freeText
        self.audioRef = audioRef
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questionId = try c.decode(String.self, forKey: .questionId)
        let v = try c.decodeIfPresent(JSONValue.self, forKey: .value)
        value = v == .null ? nil : v
        freeText = try c.decodeIfPresent(String.self, forKey: .freeText)
        audioRef = try c.decodeIfPresent(String.self, forKey: .audioRef)
    }

    public static func yesNo(_ questionId: String, _ value: Bool) -> Answer {
        Answer(questionId: questionId, value: .bool(value))
    }

    /// One option of a `single` question.
    public static func choice(_ questionId: String, _ option: String) -> Answer {
        Answer(questionId: questionId, value: .string(option))
    }

    /// Free text instead of an option, for a `single` question with `allow_other`.
    public static func other(_ questionId: String, _ text: String) -> Answer {
        Answer(questionId: questionId, freeText: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Options of a `multi` question, plus free text when it has `allow_other`.
    public static func choices(_ questionId: String, _ options: [String], other: String? = nil) -> Answer {
        var seen = Set<String>()
        let distinct = options.filter { seen.insert($0).inserted }
        let free = other?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Answer(questionId: questionId, value: .array(distinct.map(JSONValue.string)), freeText: free?.isEmpty == false ? free : nil)
    }

    /// A `text` (or `voice`, typed) answer.
    public static func text(_ questionId: String, _ text: String) -> Answer {
        Answer(questionId: questionId, freeText: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func number(_ questionId: String, _ value: Double) -> Answer {
        Answer(questionId: questionId, value: .number(value))
    }

    public static func number(_ questionId: String, _ value: Int) -> Answer {
        Answer(questionId: questionId, value: .number(Double(value)))
    }

    /// ISO date, `YYYY-MM-DD`.
    public static func date(_ questionId: String, _ isoDate: String) -> Answer {
        Answer(questionId: questionId, value: .string(isoDate.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}
