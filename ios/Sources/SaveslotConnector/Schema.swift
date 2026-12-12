// What a connector declares: the slot and the tables it writes to, and their schema-document form.
//
// Only what the service accepts today is here. Aliases come later. Of the changes to an existing
// slot, the SDK makes only those a slot that grows needs: new tables and new optional fields
// (`initialize()`).

/// What a table or a field is called in people's languages, by BCP 47 language tag (`en`,
/// `zh-CN`): `["en": "Weight", "zh-CN": "体重"]`. A host shows them when someone reads a source's
/// records or picks what to take from a source. They go to connector-core with the schema draft; a
/// slot's own schema has no labels, so the service itself does not keep them.
public typealias Labels = [String: String]

/// Field types.
public enum FieldType: String, Sendable, Hashable {
    case text
    case integer
    case decimal
    case boolean
    case `enum`
    case date
    case zonedDatetime = "zoned_datetime"
    case quantity
    case ref
}

/// A field's `min` or `max`: a number, or text (a date, say).
public enum FieldBound: Sendable, Hashable, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByStringLiteral
{
    case number(Double)
    case text(String)

    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .text(value) }

    var json: JSONValue {
        switch self {
        case let .number(n): n == n.rounded() && abs(n) < 1e15 ? .int(Int(n)) : .double(n)
        case let .text(t): .string(t)
        }
    }
}

/// A `ref` field: the table it points at, in the same slot.
public struct FieldReference: Sendable, Hashable {
    public enum Target: String, Sendable, Hashable {
        case row
        case entity
    }

    public var table: String
    public var target: Target

    public init(table: String, target: Target) {
        self.table = table
        self.target = target
    }
}

public struct FieldDefinition: Sendable, Hashable {
    /// Letters, digits and underscores, starting with a letter, at most 63 characters.
    public var name: String
    public var type: FieldType
    /// What the field holds. Required.
    public var description: String
    /// What the field is called in people's languages.
    public var labels: Labels?
    public var required: Bool?
    /// `quantity`: the unit, from the unit vocabulary (`km`, `min`, `CNY`, …).
    public var unit: String?
    /// `enum`: the values.
    public var values: [String]?
    public var min: FieldBound?
    public var max: FieldBound?
    /// `ref`: the table pointed at.
    public var ref: FieldReference?

    public init(
        _ name: String,
        _ type: FieldType,
        _ description: String,
        labels: Labels? = nil,
        required: Bool? = nil,
        unit: String? = nil,
        values: [String]? = nil,
        min: FieldBound? = nil,
        max: FieldBound? = nil,
        ref: FieldReference? = nil
    ) {
        self.name = name
        self.type = type
        self.description = description
        self.labels = labels
        self.required = required
        self.unit = unit
        self.values = values
        self.min = min
        self.max = max
        self.ref = ref
    }

    var json: JSONValue {
        var o: [String: JSONValue] = [
            "name": .string(name), "type": .string(type.rawValue),
            "description": .string(description),
        ]
        if let labels { o["labels"] = labelsJSON(labels) }
        if let required { o["required"] = .bool(required) }
        if let unit { o["unit"] = .string(unit) }
        if let values { o["values"] = .array(values.map(JSONValue.string)) }
        if let min { o["min"] = min.json }
        if let max { o["max"] = max.json }
        if let ref { o["ref"] = ["table": .string(ref.table), "target": .string(ref.target.rawValue)] }
        return .object(o)
    }
}

/// How a table relates to time.
public enum TableTime: Sendable, Hashable {
    public enum Granularity: String, Sendable, Hashable {
        case date
        case instant
    }

    /// Each row is one thing that happened at `field` (a required `date` or `zoned_datetime`).
    case event(field: String)
    /// Each entity has values that change over time.
    case state(granularity: Granularity)
    /// Rows with no time.
    case none

    var json: JSONValue {
        switch self {
        case let .event(field): ["type": "event", "field": .string(field)]
        case let .state(granularity): ["type": "state", "granularity": .string(granularity.rawValue)]
        case .none: ["type": "none"]
        }
    }
}

public struct TableDefinition: Sendable, Hashable {
    /// Letters, digits and underscores, starting with a letter, at most 63 characters.
    public var name: String
    /// What one row is. Required.
    public var description: String
    /// What the table is called in people's languages.
    public var labels: Labels?
    public var time: TableTime
    public var fields: [FieldDefinition]
    /// State tables: the natural key of an entity (required fields).
    public var entityKey: [String]?
    /// Event and timeless tables: sets of fields that mark a suspected duplicate.
    public var duplicateKeys: [[String]]?
    /// Fields that conflict as one unit.
    public var together: [[String]]?
    /// Event and timeless tables: the fields that identify a record in the system it comes from
    /// (1–4 `text`, `enum` or `integer` fields, none in `together`), e.g. `["origin", "external_id"]`.
    /// Records of such a table are written by this key: the first time a key is written it adds a
    /// row, after that it updates that row.
    public var externalKey: [String]?

    public init(
        name: String,
        description: String,
        labels: Labels? = nil,
        time: TableTime,
        fields: [FieldDefinition],
        entityKey: [String]? = nil,
        duplicateKeys: [[String]]? = nil,
        together: [[String]]? = nil,
        externalKey: [String]? = nil
    ) {
        self.name = name
        self.description = description
        self.labels = labels
        self.time = time
        self.fields = fields
        self.entityKey = entityKey
        self.duplicateKeys = duplicateKeys
        self.together = together
        self.externalKey = externalKey
    }

    var json: JSONValue {
        let strings = { (a: [String]) in JSONValue.array(a.map(JSONValue.string)) }
        var o: [String: JSONValue] = [
            "name": .string(name), "kind": "base", "description": .string(description),
            "time": time.json, "fields": .array(fields.map(\.json)),
        ]
        if let labels { o["labels"] = labelsJSON(labels) }
        if let entityKey { o["entity_key"] = strings(entityKey) }
        if let duplicateKeys { o["duplicate_keys"] = .array(duplicateKeys.map(strings)) }
        if let together { o["together"] = .array(together.map(strings)) }
        if let externalKey { o["external_key"] = strings(externalKey) }
        return .object(o)
    }
}

/// The schema document of a draft that creates a slot with its tables.
func newSlotDocument(_ schema: DeclaredSchema) -> JSONValue {
    [
        "slot": .string(schema.slot), "base_version": nil, "timezone": .string(schema.timezone),
        "tables": .array(schema.tables.map(\.json)),
    ]
}

func labelsJSON(_ labels: Labels) -> JSONValue {
    .object(labels.mapValues(JSONValue.string))
}

/// The same document without any `labels`: for a service that keeps none.
func withoutLabels(_ document: JSONValue) -> JSONValue {
    guard var o = document.objectValue else { return document }
    let tables = o["tables"]?.arrayValue ?? []
    o["tables"] = .array(tables.map { t in
        guard var table = t.objectValue else { return t }
        table["labels"] = nil
        let fields = table["fields"]?.arrayValue ?? []
        table["fields"] = .array(fields.map { f in
            guard var field = f.objectValue else { return f }
            field["labels"] = nil
            return .object(field)
        })
        return .object(table)
    })
    return .object(o)
}

/// Fields many sources share, ready to put in a table, each with its names in people's languages,
/// so connector authors do not translate them again. Use one as it is, or changed:
/// `var start = CommonFields.startAt; start.required = true`.
public enum CommonFields {
    /// When the record started: a sleep, a workout, a reading's moment.
    public static let startAt = FieldDefinition(
        "start_at", .zonedDatetime, "When it started",
        labels: ["en": "Start", "zh-CN": "开始时间", "zh-TW": "開始時間"])
    /// When the record ended.
    public static let endAt = FieldDefinition(
        "end_at", .zonedDatetime, "When it ended",
        labels: ["en": "End", "zh-CN": "结束时间", "zh-TW": "結束時間"])
    /// The app that wrote the record into the source, e.g. a phone's health store.
    public static let sourceApp = FieldDefinition(
        "source_app", .text, "The app that wrote it",
        labels: ["en": "App", "zh-CN": "来源应用", "zh-TW": "來源應用程式"])
    /// The device the record was measured or made on.
    public static let device = FieldDefinition(
        "device", .text, "The device it came from",
        labels: ["en": "Device", "zh-CN": "设备", "zh-TW": "裝置"])
}

/// Implemented by the connector developer and set on the SDK's builder.
public protocol ConnectorProvider: Sendable {
    /// Add the slot and its tables to `schema`, and return it. Called once, by `initialize()`.
    func defineSchema(_ schema: SchemaBuilder) throws -> SchemaBuilder
}

/// What `defineSchema` declared.
struct DeclaredSchema {
    let slot: String
    let timezone: String
    let tables: [TableDefinition]
}

/// Collects the slot and the tables a connector writes to.
public final class SchemaBuilder {
    private var slot: (name: String, timezone: String)?
    private var tables: [TableDefinition] = []

    init() {}

    /// The slot written to, and its IANA time zone (`UTC`, `Asia/Shanghai`). Exactly once.
    @discardableResult
    public func addSlot(_ slot: String, timezone: String) throws -> SchemaBuilder {
        if self.slot != nil {
            throw invalidSchema("a connector writes to one slot: addSlot was called twice")
        }
        if isBlank(slot) || isBlank(timezone) {
            throw invalidSchema("addSlot needs a slot name and a time zone")
        }
        self.slot = (slot, timezone)
        return self
    }

    /// A table in the slot. Table names are unique regardless of ASCII case.
    @discardableResult
    public func addTable(_ table: TableDefinition) throws -> SchemaBuilder {
        let name = asciiLowercased(table.name)
        if tables.contains(where: { asciiLowercased($0.name) == name }) {
            throw invalidSchema("the table \(table.name) was added twice")
        }
        try checkLabels(table.labels, of: "the table \(table.name)")
        for f in table.fields { try checkLabels(f.labels, of: "the field \(table.name).\(f.name)") }
        tables.append(table)
        return self
    }

    /// What was declared; the SDK calls it after `defineSchema`.
    func declared() throws -> DeclaredSchema {
        guard let slot else { throw invalidSchema("defineSchema did not call addSlot") }
        if tables.isEmpty { throw invalidSchema("defineSchema did not add any table") }
        return DeclaredSchema(slot: slot.name, timezone: slot.timezone, tables: tables)
    }
}

/// The most characters a label has (UTF-16 code units, as in connector-ts).
let maxLabel = 200

private func checkLabels(_ labels: Labels?, of: String) throws {
    guard let labels else { return }
    // A BCP 47 language tag, as far as the form goes: `en`, `zh-CN`, `zh-Hant-TW`.
    let languageTag = /[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*/
    for tag in labels.keys.sorted() {
        let label = labels[tag]!
        if (try? languageTag.wholeMatch(in: tag)) == nil {
            throw invalidSchema("the labels of \(of): \(tag) is not a language tag (en, zh-CN)")
        }
        if isBlank(label) || label.utf16.count > maxLabel {
            throw invalidSchema("the labels of \(of): the \(tag) label must be 1–\(maxLabel) characters")
        }
    }
}

func invalidSchema(_ message: String) -> SaveslotError {
    SaveslotError("invalid_schema", message)
}

/// Lower case for A–Z only, as table names compare.
func asciiLowercased(_ s: String) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.map { c in
        (65...90).contains(c.value) ? Unicode.Scalar(c.value + 32)! : c
    }))
}
