import Foundation

/// Declarative card (`card.schema.json`). Draw it with your own views.
/// Decisions (`options`, `input`) point to questions of the question set.
public struct Card: Codable, Equatable, Sendable {
    public var title: String?
    public var theme: CardTheme?
    public var blocks: [Block]

    enum CodingKeys: String, CodingKey { case title, theme, blocks }

    public init(title: String? = nil, theme: CardTheme? = nil, blocks: [Block] = []) {
        self.title = title
        self.theme = theme
        self.blocks = blocks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        theme = try c.decodeIfPresent(CardTheme.self, forKey: .theme)
        blocks = try c.value(.blocks, or: [])
    }

    /// This card plus an `options` or `input` block for every question that
    /// no block shows yet, so no question is left out of the screen.
    public func withQuestions(_ questions: [Question]) -> Card {
        let shown = Set(blocks.compactMap(\.questionId))
        let extra = questions.filter { !shown.contains($0.id) }.map { $0.block() }
        if extra.isEmpty { return self }
        var out = self
        out.blocks += extra
        return out
    }
}

public struct CardTheme: Codable, Equatable, Sendable {
    /// `#RRGGBB`.
    public var accent: String?
    /// Icon URL or name.
    public var icon: String?

    public init(accent: String? = nil, icon: String? = nil) {
        self.accent = accent
        self.icon = icon
    }
}

/// One block of a card. Block types this version does not know arrive as
/// [unknown], kept as received, so a newer server never breaks an older app.
/// A known type with fields this version cannot read is kept as [unknown] too.
public enum Block: Codable, Equatable, Sendable {
    case text(Text)
    case metric(Metric)
    case chart(Chart)
    case table(Table)
    /// The protocol's `list` block.
    case list(BulletList)
    case image(Image)
    case progress(Progress)
    case buttons(Buttons)
    /// Shows a `yesno`, `single` or `multi` question of the question set.
    case options(Options)
    /// Shows a `text`, `voice`, `number` or `date` question of the question set.
    case input(Input)
    /// A block type this version does not know, kept as received (with its `type`).
    case unknown(type: String, raw: [String: JSONValue])

    /// The block's `type` on the wire.
    public var type: String {
        switch self {
        case .text: return "text"
        case .metric: return "metric"
        case .chart: return "chart"
        case .table: return "table"
        case .list: return "list"
        case .image: return "image"
        case .progress: return "progress"
        case .buttons: return "buttons"
        case .options: return "options"
        case .input: return "input"
        case .unknown(let type, _): return type
        }
    }

    /// The question an `options` or `input` block shows.
    public var questionId: String? {
        switch self {
        case .options(let o): return o.questionId
        case .input(let i): return i.questionId
        default: return nil
        }
    }

    /// Text with light Markdown (`**bold**`, see [InlineMarkdown]).
    public struct Text: Codable, Equatable, Sendable {
        public var text: String
        public init(text: String) { self.text = text }
    }

    public struct Metric: Codable, Equatable, Sendable {
        public var label: String
        /// Number or text, as sent.
        public var value: JSONValue
        public var unit: String?
        /// Change, e.g. `+18%`.
        public var delta: String?
        /// Which way is good: `higher` (default) or `lower` (a default rate, a response time).
        public var better: String?

        enum CodingKeys: String, CodingKey { case label, value, unit, delta, better }

        public init(label: String, value: JSONValue, unit: String? = nil, delta: String? = nil, better: String? = nil) {
            self.label = label
            self.value = value
            self.unit = unit
            self.delta = delta
            self.better = better
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label = try c.decode(String.self, forKey: .label)
            value = try c.decode(JSONValue.self, forKey: .value)
            if case .array = value { throw Block.badField(c.codingPath, "value") }
            if case .object = value { throw Block.badField(c.codingPath, "value") }
            unit = try c.decodeIfPresent(String.self, forKey: .unit)
            delta = try c.decodeIfPresent(String.self, forKey: .delta)
            better = try c.decodeIfPresent(String.self, forKey: .better)
        }
    }

    public struct Chart: Codable, Equatable, Sendable {
        public var kind: ChartKind
        public var x: [String]
        public var series: [ChartSeries]

        enum CodingKeys: String, CodingKey { case kind, x, series }

        public init(kind: ChartKind = .line, x: [String] = [], series: [ChartSeries] = []) {
            self.kind = kind
            self.x = x
            self.series = series
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = c.coerced(.kind, or: .line)
            x = try c.value(.x, or: [])
            series = try c.value(.series, or: [])
        }
    }

    public struct Table: Codable, Equatable, Sendable {
        public var columns: [String]
        /// Cells are strings, numbers or [JSONValue.null].
        public var rows: [[JSONValue]]

        enum CodingKeys: String, CodingKey { case columns, rows }

        public init(columns: [String] = [], rows: [[JSONValue]] = []) {
            self.columns = columns
            self.rows = rows
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            columns = try c.value(.columns, or: [])
            rows = try c.value(.rows, or: [])
            for row in rows {
                for cell in row {
                    if case .array = cell { throw Block.badField(c.codingPath, "rows") }
                    if case .object = cell { throw Block.badField(c.codingPath, "rows") }
                }
            }
        }
    }

    /// The protocol's `list` block.
    public struct BulletList: Codable, Equatable, Sendable {
        public var items: [ListItem]

        enum CodingKeys: String, CodingKey { case items }

        public init(items: [ListItem] = []) { self.items = items }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            items = try c.value(.items, or: [])
        }
    }

    public struct Image: Codable, Equatable, Sendable {
        public var src: String
        public var alt: String?

        public init(src: String, alt: String? = nil) {
            self.src = src
            self.alt = alt
        }
    }

    /// A bar ([value] from 0 to 1) and/or named [steps] with the [current] one.
    public struct Progress: Codable, Equatable, Sendable {
        public var value: Double?
        public var steps: [String]
        public var current: Int?

        enum CodingKeys: String, CodingKey { case value, steps, current }

        public init(value: Double? = nil, steps: [String] = [], current: Int? = nil) {
            self.value = value
            self.steps = steps
            self.current = current
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            value = try c.decodeIfPresent(Double.self, forKey: .value)
            steps = try c.value(.steps, or: [])
            current = c.wholeNumber(.current)
        }
    }

    public struct Buttons: Codable, Equatable, Sendable {
        public var buttons: [CardButton]

        enum CodingKeys: String, CodingKey { case buttons }

        public init(buttons: [CardButton] = []) { self.buttons = buttons }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            buttons = try c.value(.buttons, or: [])
        }
    }

    /// Shows a `yesno`, `single` or `multi` question of the question set.
    public struct Options: Codable, Equatable, Sendable {
        public var questionId: String
        enum CodingKeys: String, CodingKey { case questionId = "question_id" }
        public init(questionId: String) { self.questionId = questionId }
    }

    /// Shows a `text`, `voice`, `number` or `date` question of the question set.
    public struct Input: Codable, Equatable, Sendable {
        public var questionId: String
        enum CodingKeys: String, CodingKey { case questionId = "question_id" }
        public init(questionId: String) { self.questionId = questionId }
    }

    private struct TypeKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
        static let type = TypeKey(stringValue: "type")
    }

    fileprivate static func badField(_ path: [CodingKey], _ field: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: path, debugDescription: "unexpected \(field)"))
    }

    public init(from decoder: Decoder) throws {
        guard let raw = try? decoder.singleValueContainer().decode([String: JSONValue].self) else {
            // Not even an object: kept as an unknown block, never failing the card.
            self = .unknown(type: "", raw: [:])
            return
        }
        let type = raw["type"]?.stringValue ?? ""
        func known() throws -> Block? {
            switch type {
            case "text": return .text(try Text(from: decoder))
            case "metric": return .metric(try Metric(from: decoder))
            case "chart": return .chart(try Chart(from: decoder))
            case "table": return .table(try Table(from: decoder))
            case "list": return .list(try BulletList(from: decoder))
            case "image": return .image(try Image(from: decoder))
            case "progress": return .progress(try Progress(from: decoder))
            case "buttons": return .buttons(try Buttons(from: decoder))
            case "options": return .options(try Options(from: decoder))
            case "input": return .input(try Input(from: decoder))
            default: return nil
            }
        }
        // A known type with fields this version cannot read: keep it, don't fail the card.
        self = (try? known()) ?? .unknown(type: type, raw: raw)
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .unknown(_, let raw):
            var c = encoder.singleValueContainer()
            try c.encode(raw)
            return
        case .text(let b): try b.encode(to: encoder)
        case .metric(let b): try b.encode(to: encoder)
        case .chart(let b): try b.encode(to: encoder)
        case .table(let b): try b.encode(to: encoder)
        case .list(let b): try b.encode(to: encoder)
        case .image(let b): try b.encode(to: encoder)
        case .progress(let b): try b.encode(to: encoder)
        case .buttons(let b): try b.encode(to: encoder)
        case .options(let b): try b.encode(to: encoder)
        case .input(let b): try b.encode(to: encoder)
        }
        var c = encoder.container(keyedBy: TypeKey.self)
        try c.encode(type, forKey: .type)
    }
}

public enum ChartKind: String, Codable, Sendable {
    case line, bar
}

public struct ChartSeries: Codable, Equatable, Sendable {
    public var name: String
    public var values: [Double]

    enum CodingKeys: String, CodingKey { case name, values }

    public init(name: String, values: [Double] = []) {
        self.name = name
        self.values = values
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        values = try c.value(.values, or: [])
    }
}

public struct ListItem: Codable, Equatable, Sendable {
    public var text: String
    public var icon: String?

    public init(text: String, icon: String? = nil) {
        self.text = text
        self.icon = icon
    }
}

/// A link ([url]) or an action registered by a plugin ([action]).
public struct CardButton: Codable, Equatable, Sendable {
    public var label: String
    public var url: String?
    public var action: String?

    public init(label: String, url: String? = nil, action: String? = nil) {
        self.label = label
        self.url = url
        self.action = action
    }
}

extension Question {
    /// The block that shows this question when the card has none for it.
    func block() -> Block {
        switch type {
        case .yesNo, .single, .multi: return .options(.init(questionId: id))
        default: return .input(.init(questionId: id))
        }
    }
}
