// `ConnectorClient`: the SDK's one public entry. It is made only through its builder, which takes
// the connector's manifest, its credential, the service's address and the developer's
// `ConnectorProvider`. `build()` makes the one instance of the process; any file reaches it with
// `ConnectorClient.with()`. It holds the internal `SaveslotClient` and does every saveslot
// operation through it: at `initialize()` it creates the slot the provider declares when it does
// not exist and checks it when it does, `write` turns the developer's `SlotRecord`s into writes:
// inserts, or writes by source key for a table that declares one, and `revoke` tells that the
// source deleted records, by source key.

import Foundation

/// A draft adding to the slot that waits for the user's confirmation, and the tables it adds to.
public struct PendingDraft: Sendable, Hashable {
    /// The draft's ID.
    public var draft: String
    /// The declared tables the draft adds, or adds fields to: not written to until it applies.
    public var tables: [String]

    public init(draft: String, tables: [String]) {
        self.draft = draft
        self.tables = tables
    }
}

/// What `initialize()` found.
public struct InitResult: Sendable, Hashable {
    /// A draft `initialize()` sent to add tables or optional fields, still waiting for the user's
    /// confirmation; nil when none waits. Its tables are not written to until it applies: call
    /// `initialize()` again to find out.
    public var pending: PendingDraft?

    public init(pending: PendingDraft?) {
        self.pending = pending
    }
}

/// How a slot differs from what `defineSchema` declares.
struct Difference {
    /// The declared tables the slot has, as it has them.
    let infos: [TableInfo]
    /// Declared tables the slot lacks.
    let missingTables: [TableDefinition]
    /// Declared optional fields the slot's tables lack.
    let missingFields: [(declared: TableDefinition, info: TableInfo, fields: [FieldDefinition])]
    /// What cannot be added: required fields the slot lacks, another source key.
    let problems: [JSONValue]
}

/// Drafts sent again when another one changed the slot first (`draft_outdated`), before giving up.
let draftAttempts = 3

public actor ConnectorClient {
    /// This SDK's version, sent in `User-Agent`.
    public static let sdkVersion = "0.1.1"
    /// Ops in one write: more records go in several writes.
    public static let recordsPerWrite = 100
    /// The most tries `setRetries` may ask for after the first.
    public static let maxRetries = SaveslotConnector.maxRetries
    /// The longest wait between tries, whatever `Retry-After` says.
    public static let maxWait = SaveslotConnector.maxWait

    /// The connector's manifest, as set on the builder.
    public nonisolated let manifest: ConnectorManifest
    private let provider: any ConnectorProvider
    private let client: SaveslotClient
    /// The declared tables as the service has them, by lower-case name.
    private var tables: [String: TableInfo] = [:]
    /// The source key of each declared table that has one, as declared, by lower-case name.
    private var keys: [String: [String]] = [:]
    /// Whether `initialize()` has succeeded.
    public private(set) var initialized = false
    private var initializing: Task<InitResult, any Error>?
    /// A draft adding to the slot, sent by this instance, that waits for the user's confirmation;
    /// nil when none waits.
    public private(set) var pending: PendingDraft?

    private static let lock = NSLock()
    nonisolated(unsafe) private static var instance: ConnectorClient?

    /// Starts setting up the SDK.
    public static func builder() -> ConnectorClientBuilder { ConnectorClientBuilder() }

    /// The instance `build()` made, from any file: `try ConnectorClient.with().write(records)`.
    /// Throws `not_built` before `build()`.
    public static func with() throws -> ConnectorClient {
        lock.lock()
        defer { lock.unlock() }
        guard let instance else {
            throw SaveslotError("not_built", "build the SDK first: ConnectorClient.builder()…build()")
        }
        return instance
    }

    /// Forgets the instance, so the SDK can be built again (with other settings, or in tests).
    public static func reset() {
        lock.lock()
        defer { lock.unlock() }
        instance = nil
    }

    /// Called by the builder only.
    static func create(
        manifest: ConnectorManifest, provider: any ConnectorProvider, client: SaveslotClient
    ) throws -> ConnectorClient {
        lock.lock()
        defer { lock.unlock() }
        if instance != nil {
            throw SaveslotError(
                "already_built",
                "the SDK is built once per process: use ConnectorClient.with(), or ConnectorClient.reset() first"
            )
        }
        let made = ConnectorClient(manifest: manifest, provider: provider, client: client)
        instance = made
        return made
    }

    private init(manifest: ConnectorManifest, provider: any ConnectorProvider, client: SaveslotClient) {
        self.manifest = manifest
        self.provider = provider
        self.client = client
    }

    /// Gets the connector ready:
    /// 1. asks the provider for its slot and tables (`defineSchema`);
    /// 2. reads the slot, which also checks that the service answers and accepts the credential;
    /// 3. when the slot does not exist, creates it with all its tables in one schema draft (the
    ///    credential needs `saveslot.schema` and must not be limited to other slots);
    /// 4. when the slot exists and lacks declared tables, or declared optional fields of its tables,
    ///    adds them in one schema draft on the slot's current schema (`base_version`), listing only
    ///    the tables it adds or adds fields to, each as the slot has it with the new fields after its
    ///    own (the credential needs `saveslot.schema`). When another draft changed the slot first, it
    ///    reads the slot again and drafts again on that;
    /// 5. checks that every declared table is there with the declared fields and the declared source
    ///    key (none when none is declared), and throws `schema_mismatch` when not, changing nothing.
    ///    It compares names only, not field types or whether a field is required: a field of another
    ///    type in an existing slot shows at `write`, as the service's refusal.
    ///
    /// Only new tables and new optional fields are added. A declared field the slot lacks that is
    /// required, a source key other than the slot's, and every other difference are
    /// `schema_mismatch`, found before anything is sent: declare what the slot has, or write to a
    /// new slot.
    ///
    /// A creation that waits for the user's confirmation throws `schema_pending`. A draft adding to
    /// the slot that waits for it (the service asks for it when a field is added to a table that
    /// has rows) does not: `initialize()` returns it in `pending`, the tables it adds to are not
    /// written to (`write` and `revoke` throw `schema_pending`), and the other tables are written as
    /// usual. Calling `initialize()` again reads the slot again, without sending the draft again,
    /// and clears `pending` once it applied.
    ///
    /// Every other operation throws `not_initialized` until this has succeeded. Calling it again
    /// after it succeeded, with nothing pending, does nothing; after it failed, it starts again.
    /// Called again while it runs, the calls share one initialization.
    @discardableResult
    public func initialize() async throws -> InitResult {
        if initialized && pending == nil { return InitResult(pending: nil) }
        if let running = initializing { return try await running.value }
        let running = Task { try await self.prepare() }
        initializing = running
        defer { initializing = nil }
        return try await running.value
    }

    /// Writes records grouped by table, at most `recordsPerWrite` to a write. Before sending
    /// anything, throws `unknown_table` for a table `defineSchema` did not declare, or
    /// `invalid_argument` for a key, task or record that cannot be sent (a record with a number JSON
    /// cannot carry, NaN or an infinity; a record of a table with a source key that lacks a key
    /// field or has it null, or that has only its key fields; two records of one table with the
    /// same source key). Once sending has started, an error carries `written`: what this call had
    /// applied before it (`key_reused` when the service refused a part because its key was used
    /// with other records).
    ///
    /// `key` names this write: the same records written again under the same key within 24 hours
    /// are applied once, and come back counted in `replayed`. Each part sends
    /// `<key>.<table>.<n>` as its idempotency key, at most 256 characters. A retry must send the
    /// same records in the same order under the same key. `task` is `X-Task-Id`; it defaults to
    /// the manifest's `id`.
    ///
    /// A record of a table without a source key is a new row: writing it again adds it again, unless
    /// the call is repeated with the same `key` within 24 hours. A record of a table with a source
    /// key is written by that key: the first time it adds a row, later it updates that row with
    /// what changed since it was last delivered, and writing it again unchanged records nothing. A
    /// change the user made in saveslot is not overwritten: the source's change waits for the user
    /// (`awaiting`). A row the user revoked is not written back (`skipped`).
    public func write(_ records: [any SlotRecord], key: String? = nil, task: String? = nil)
        async throws -> WriteResult
    {
        try ready()
        var order: [String] = []
        var byTable: [String: (info: TableInfo, fields: [[String: JSONValue]])] = [:]
        // Per table: the index in `records` of the record each op is made from.
        var indexes: [String: [Int]] = [:]
        // Per keyed table: each source key seen in this call, and the record that had it first.
        var seenKeys: [String: [String: Int]] = [:]
        for (index, record) in records.enumerated() {
            let name = record.table()
            let lower = asciiLowercased(name)
            try checkNotWaiting(name)
            guard let info = tables[lower] else {
                throw SaveslotError("unknown_table", "the connector did not declare a table \(name)")
            }
            let fields = record.fields()
            try checkFinite(fields, table: name, index: index)
            if let key = keys[lower] {
                let id = try keyOf(fields, key, table: name, index: index)
                try checkHasValueBesidesKey(fields, key, table: name, index: index)
                if let first = seenKeys[lower]?[id] {
                    throw SaveslotError(
                        "invalid_argument",
                        "records \(first) and \(index) (table \(name)) have the same source key: send each "
                            + "record once in a write",
                        details: ["table": .string(name), "records": [.int(first), .int(index)]])
                }
                seenKeys[lower, default: [:]][id] = index
            }
            if byTable[lower] == nil {
                order.append(lower)
                byTable[lower] = (info, [])
            }
            byTable[lower]!.fields.append(fields)
            indexes[lower, default: []].append(index)
        }
        let task = task ?? manifest.id
        try checkHeaderText("X-Task-Id", task)
        // Every part and its key first, every key checked, so nothing is sent when one is unusable.
        var parts: [(info: TableInfo, ops: [JSONValue], indexes: [Int], key: String?)] = []
        for lower in order {
            let (info, fields) = byTable[lower]!
            let table = JSONValue.string("\(info.slot).\(info.table)")
            let ops: [JSONValue] = fields.map { record in
                guard let key = keys[lower] else {
                    return ["intent": "insert", "table": table, "set": .object(record)]
                }
                // The key fields in `external_key`, the rest in `set`, as `update`: no row, no ver.
                var externalKey: [String: JSONValue] = [:]
                var set: [String: JSONValue] = [:]
                for (field, value) in record {
                    if key.contains(field) { externalKey[field] = value } else { set[field] = value }
                }
                return ["intent": "update", "table": table, "external_key": .object(externalKey), "set": .object(set)]
            }
            for from in stride(from: 0, to: ops.count, by: Self.recordsPerWrite) {
                let partKey = key.map { "\($0).\(info.table).\(from / Self.recordsPerWrite)" }
                if let partKey { try checkHeaderText("Idempotency-Key", partKey) }
                let to = min(from + Self.recordsPerWrite, ops.count)
                parts.append((info, Array(ops[from..<to]), Array(indexes[lower]![from..<to]), partKey))
            }
        }
        var result = WriteResult(records: records.count)
        for (n, part) in parts.enumerated() {
            let receipt: WriteReceipt
            do {
                receipt = try await client.write(
                    ["sv": part.info.sv, "ops": .array(part.ops)],
                    WriteOptions(idempotencyKey: part.key, task: task))
            } catch {
                throw partError(error, written: result, n: n, total: parts.count, indexes: part.indexes)
            }
            if receipt.replayed {
                result.replayed += part.ops.count
            } else if keys[asciiLowercased(part.info.table)] != nil {
                let c = keyedOutcomes(receipt)
                result.created += c["created"]!
                result.updated += c["updated"]!
                result.unchanged += c["unchanged"]!
                result.awaiting += c["pending"]!
                result.skipped += c["skipped"]!
            } else {
                result.created += part.ops.count
            }
            result.pending += receipt.pending
        }
        return result
    }

    /// Tells that the source deleted these records: one revoke by source key for each, grouped by
    /// table, at most `recordsPerWrite` to a write. Each record names its table and the values of
    /// the table's source key (other fields are ignored). Only tables that declare a source key can
    /// be revoked from. connector-core takes revokes by source key; the service does not yet and
    /// refuses them.
    ///
    /// Before sending anything, throws `unknown_table` for a table `defineSchema` did not declare,
    /// or `invalid_argument` for a record of a table without a source key, a record that lacks a key
    /// field or has it null, or a key or task that cannot be sent. Once sending has started, an
    /// error carries `written`, as for `write`; it counts only `records`.
    ///
    /// `key` makes a retry safe, as for `write`. Each part sends `<key>.revoke.<table>.<n>` as its
    /// idempotency key. A record that was not there, or already revoked, is counted in `absent`.
    /// `task` is `X-Task-Id`: what the revoke is part of; it defaults to the manifest's `id`.
    public func revoke(_ records: [any SlotRecord], key: String? = nil, task: String? = nil)
        async throws -> RevokeResult
    {
        try ready()
        var order: [String] = []
        var byTable: [String: (info: TableInfo, ops: [JSONValue])] = [:]
        // Per table: the index in `records` of the record each op is made from.
        var indexes: [String: [Int]] = [:]
        for (index, record) in records.enumerated() {
            let name = record.table()
            let lower = asciiLowercased(name)
            try checkNotWaiting(name)
            guard let info = tables[lower] else {
                throw SaveslotError("unknown_table", "the connector did not declare a table \(name)")
            }
            guard let tableKey = keys[lower] else {
                throw SaveslotError(
                    "invalid_argument",
                    "record \(index) (table \(name)): only a table with a source key can be revoked from",
                    details: ["table": .string(name), "record": .int(index)])
            }
            let fields = record.fields()
            _ = try keyOf(fields, tableKey, table: name, index: index)
            var externalKey: [String: JSONValue] = [:]
            for field in tableKey { externalKey[field] = fields[field] }
            if byTable[lower] == nil {
                order.append(lower)
                byTable[lower] = (info, [])
            }
            indexes[lower, default: []].append(index)
            byTable[lower]!.ops.append([
                "intent": "revoke", "table": .string("\(info.slot).\(info.table)"),
                "external_key": .object(externalKey),
            ])
        }
        let task = task ?? manifest.id
        try checkHeaderText("X-Task-Id", task)
        // Every part and its key first, every key checked, so nothing is sent when one is unusable.
        var parts: [(info: TableInfo, ops: [JSONValue], indexes: [Int], key: String?)] = []
        for lower in order {
            let (info, ops) = byTable[lower]!
            for from in stride(from: 0, to: ops.count, by: Self.recordsPerWrite) {
                let partKey = key.map { "\($0).revoke.\(info.table).\(from / Self.recordsPerWrite)" }
                if let partKey { try checkHeaderText("Idempotency-Key", partKey) }
                let to = min(from + Self.recordsPerWrite, ops.count)
                parts.append((info, Array(ops[from..<to]), Array(indexes[lower]![from..<to]), partKey))
            }
        }
        var result = RevokeResult(records: records.count)
        for (n, part) in parts.enumerated() {
            let receipt: WriteReceipt
            do {
                receipt = try await client.write(
                    ["sv": part.info.sv, "ops": .array(part.ops)],
                    WriteOptions(idempotencyKey: part.key, task: task))
            } catch {
                throw partError(
                    error, written: WriteResult(records: records.count), n: n, total: parts.count,
                    indexes: part.indexes)
            }
            if receipt.replayed {
                result.replayed += part.ops.count
            } else {
                let revoked = revokedCount(receipt)
                result.revoked += revoked
                result.absent += part.ops.count - revoked
            }
        }
        return result
    }

    private func prepare() async throws -> InitResult {
        let schema = try declare()
        try await createIfMissing(schema)
        try await loadTables(schema, try await growIfNeeded(schema))
        initialized = true
        return InitResult(pending: pending)
    }

    private func declare() throws -> DeclaredSchema {
        let given = SchemaBuilder()
        let returned = try provider.defineSchema(given)
        guard returned === given else {
            throw SaveslotError("invalid_schema", "defineSchema must return the SchemaBuilder it got")
        }
        return try returned.declared()
    }

    private func createIfMissing(_ schema: DeclaredSchema) async throws {
        if try await client.getSlot(schema.slot) != nil { return }
        let receipt = try await submit(newSlotDocument(schema))
        if receipt.outcome != "applied" {
            throw SaveslotError(
                "schema_pending", "creating the slot \(schema.slot) waits for the user's confirmation",
                details: ["draft": .string(receipt.draft)])
        }
    }

    /// A schema draft; without labels when the service refuses them.
    private func submit(_ document: JSONValue) async throws -> DraftReceipt {
        do {
            return try await client.submitDraft(document, WriteOptions(task: manifest.id))
        } catch {
            // The service itself keeps no labels (only connector-core does) and refuses the key: the
            // draft is sent without them.
            guard refusesLabels(error) else { throw error }
            return try await client.submitDraft(withoutLabels(document), WriteOptions(task: manifest.id))
        }
    }

    /// Adds the declared tables, and the declared optional fields of its tables, that the slot
    /// lacks, in one draft on its current schema. Anything else that differs is `schema_mismatch`,
    /// before anything is sent. Not sent again while a draft this instance sent waits for the user.
    /// The slot as last read, when no draft was applied since: what `loadTables` takes.
    private func growIfNeeded(_ schema: DeclaredSchema) async throws -> Difference? {
        var attempt = 1
        while true {
            defer { attempt += 1 }
            let diff = try await compare(schema)
            if !diff.problems.isEmpty { throw mismatch(schema.slot, diff.problems) }
            if diff.missingTables.isEmpty && diff.missingFields.isEmpty {
                pending = nil
                return diff
            }
            if pending != nil { return diff }
            let (_, document) = try await client.getSchema(schema.slot)
            let tables = (document["tables"]?.arrayValue ?? []).compactMap(\.objectValue)
            var listed: [JSONValue] = []
            for (_, info, fields) in diff.missingFields {
                guard
                    var table = tables.first(where: {
                        $0["name"]?.stringValue.map(asciiLowercased) == asciiLowercased(info.table)
                    }),
                    let have = table["fields"]?.arrayValue
                else {
                    throw SaveslotError(
                        "bad_reply", "the schema of the slot \(schema.slot) has no table \(info.table)")
                }
                table["fields"] = .array(have + fields.map(\.json))
                listed.append(.object(table))
            }
            for t in diff.missingTables { listed.append(t.json) }
            var draft = document
            draft["tables"] = .array(listed)
            let receipt: DraftReceipt
            do {
                receipt = try await submit(.object(draft))
            } catch {
                // Another draft changed the slot since it was read (another installation of the
                // connector adding the same): read it again, and draft again on what it has now.
                if attempt < draftAttempts && changedMeanwhile(error) { continue }
                throw error
            }
            if receipt.outcome == "applied" { return nil }
            pending = PendingDraft(
                draft: receipt.draft,
                tables: diff.missingFields.map(\.declared.name) + diff.missingTables.map(\.name))
            return diff
        }
    }

    /// How the slot differs from what `defineSchema` declares: what can be added (declared tables
    /// it lacks, declared optional fields its tables lack) and what cannot (`problems`).
    private func compare(_ schema: DeclaredSchema) async throws -> Difference {
        guard let slot = try await client.getSlot(schema.slot) else {
            throw SaveslotError(
                "schema_mismatch", "the slot \(schema.slot) cannot be read",
                details: ["slot": .string(schema.slot)])
        }
        let have = Set(slot.tables.map { asciiLowercased($0.table) })
        let present = schema.tables.filter { have.contains(asciiLowercased($0.name)) }
        let infos = try await client.getTables(schema.slot, present.map(\.name))
        var missingTables: [TableDefinition] = []
        var missingFields: [(declared: TableDefinition, info: TableInfo, fields: [FieldDefinition])] = []
        var problems: [JSONValue] = []
        for declared in schema.tables {
            guard let info = infos.first(where: { asciiLowercased($0.table) == asciiLowercased(declared.name) })
            else {
                missingTables.append(declared)
                continue
            }
            let fields = Set(info.fields.map(asciiLowercased))
            let missing = declared.fields.filter { !fields.contains(asciiLowercased($0.name)) }
            let required = missing.filter { $0.required == true }.map(\.name)
            if !required.isEmpty {
                problems.append([
                    "table": .string(declared.name), "missingFields": .array(required.map(JSONValue.string)),
                    "required": true,
                ])
            }
            let optional = missing.filter { $0.required != true }
            if !optional.isEmpty { missingFields.append((declared, info, optional)) }
            if !sameFields(declared.externalKey, info.externalKey) {
                let list = { (l: [String]?) in l.map { JSONValue.array($0.map(JSONValue.string)) } ?? nil }
                problems.append([
                    "table": .string(declared.name),
                    "externalKey": ["declared": list(declared.externalKey), "slot": list(info.externalKey)],
                ])
            }
        }
        return Difference(
            infos: infos, missingTables: missingTables, missingFields: missingFields, problems: problems)
    }

    /// Takes the slot's tables (`read`, or read now), once nothing that cannot wait differs.
    private func loadTables(_ schema: DeclaredSchema, _ read: Difference?) async throws {
        let diff: Difference
        if let read { diff = read } else { diff = try await compare(schema) }
        let waiting = Set((pending?.tables ?? []).map(asciiLowercased))
        var problems = diff.problems
        for t in diff.missingTables where !waiting.contains(asciiLowercased(t.name)) {
            problems.append(["table": .string(t.name), "missing": true])
        }
        for (declared, _, fields) in diff.missingFields where !waiting.contains(asciiLowercased(declared.name)) {
            problems.append([
                "table": .string(declared.name),
                "missingFields": .array(fields.map { .string($0.name) }),
            ])
        }
        if !problems.isEmpty { throw mismatch(schema.slot, problems) }
        tables = [:]
        for info in diff.infos { tables[asciiLowercased(info.table)] = info }
        keys = [:]
        for declared in schema.tables {
            if let key = declared.externalKey { keys[asciiLowercased(declared.name)] = key }
        }
    }

    /// `schema_pending` for a table a draft waiting for the user adds, or adds fields to.
    private func checkNotWaiting(_ table: String) throws {
        guard let pending else { return }
        if !pending.tables.contains(where: { asciiLowercased($0) == asciiLowercased(table) }) { return }
        throw SaveslotError(
            "schema_pending",
            "the table \(table) is not written to until the draft adding to it is confirmed: call initialize() again to find out",
            details: ["draft": .string(pending.draft), "table": .string(table)])
    }

    private func ready() throws {
        if !initialized { throw SaveslotError("not_initialized", "call initialize() first") }
    }
}

/// `schema_mismatch`: what the slot lacks or has otherwise, that `initialize()` does not add.
private func mismatch(_ slot: String, _ problems: [JSONValue]) -> SaveslotError {
    SaveslotError(
        "schema_mismatch",
        "the slot \(slot) lacks tables or fields defineSchema declares that cannot be added (a required "
            + "field), or has another source key: only new tables and new optional fields are added to an "
            + "existing slot; declare what the slot has, or write to a new slot",
        details: ["tables": .array(problems)])
}

/// A draft refused because the slot changed since it was read, or already has what it adds.
private func changedMeanwhile(_ error: any Error) -> Bool {
    guard let e = error as? SaveslotError else { return false }
    if e.code == "draft_outdated" { return true }
    return e.code == "invalid_argument" && e.details?["reason"] == "no_change"
}

/// A refusal of a draft for its `labels`: a service that does not take the key.
private func refusesLabels(_ error: any Error) -> Bool {
    guard let e = error as? SaveslotError, e.code == "invalid_argument" else { return false }
    // An unknown key, not a label refused for its value: a service that keeps labels and refuses
    // one is told as it is, rather than all of them dropped.
    guard e.details?["reason"] == "malformed", let param = e.details?["param"]?.stringValue else {
        return false
    }
    return param == "labels" || param.hasSuffix("/labels")
}

/// How a write's ops by source key ended: `external_key_summary`, which `SaveslotClient.write`
/// checked has the five counts.
private func keyedOutcomes(_ receipt: WriteReceipt) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: summaryCounts.map { ($0, countOf(receipt.summary?[$0]) ?? 0) })
}

/// How many of a write's revokes by source key took a record away: `external_key_summary.revoked`.
/// Absent, or not a count, is 0.
private func revokedCount(_ receipt: WriteReceipt) -> Int {
    countOf(receipt.summary?["revoked"]) ?? 0
}

/// Whether two lists name the same fields, regardless of order and ASCII case; nil is none.
private func sameFields(_ a: [String]?, _ b: [String]?) -> Bool {
    let norm = { (l: [String]?) in (l ?? []).map(asciiLowercased).sorted() }
    return norm(a) == norm(b)
}

/// `invalid_argument` naming the record (its table and index) when a value in its fields, at any
/// depth, is a number JSON cannot carry: NaN or an infinity. A `JSONValue` holds nothing else JSON
/// cannot carry.
private func checkFinite(_ fields: [String: JSONValue], table: String, index: Int) throws {
    func finite(_ value: JSONValue) -> Bool {
        switch value {
        case let .double(d): d.isFinite
        case let .array(a): a.allSatisfy(finite)
        case let .object(o): o.values.allSatisfy(finite)
        default: true
        }
    }
    guard fields.values.allSatisfy(finite) else {
        throw SaveslotError(
            "invalid_argument",
            "record \(index) (table \(table)) has a value JSON cannot carry (NaN or an infinity)",
            details: ["table": .string(table), "record": .int(index)])
    }
}

/// A record's source key, as one text to compare by: its key fields' values in the key's order,
/// text in NFC (the service compares keys as it compares values: text after NFC, code point by
/// code point). `invalid_argument` naming the record when a key field is missing or null.
private func keyOf(_ fields: [String: JSONValue], _ key: [String], table: String, index: Int) throws
    -> String
{
    let values: [JSONValue] = try key.map { field in
        guard let value = fields[field], value != .null else {
            throw SaveslotError(
                "invalid_argument",
                "record \(index) (table \(table)) has no value for \(field), a field of the table's "
                    + "source key: every key field needs one",
                details: ["table": .string(table), "record": .int(index), "field": .string(field)])
        }
        if case let .string(text) = value { return .string(text.precomposedStringWithCanonicalMapping) }
        return value
    }
    return String(decoding: try JSONValue.array(values).jsonData(), as: UTF8.self)
}

/// A record of a table with a source key must have a field to write besides its key fields: its op
/// would have an empty `set`, which the service refuses (`invalid_argument`, `malformed`) after the
/// parts before it have taken effect. A field whose value is null is a value to write.
private func checkHasValueBesidesKey(
    _ fields: [String: JSONValue], _ key: [String], table: String, index: Int
) throws {
    if fields.keys.contains(where: { !key.contains($0) }) { return }
    throw SaveslotError(
        "invalid_argument",
        "record \(index) (table \(table)) has only its source key fields: give at least one other "
            + "field to write",
        details: ["table": .string(table), "record": .int(index)])
}

/// The ops a refusal from the service names, by their index in the write (`ops/<i>` in `param`
/// or in a detail's `path`, a detail's `op`, the `ops` of `duplicate_external_key`).
private func namedOps(_ error: [String: JSONValue]?) -> [Int] {
    guard let error else { return [] }
    var found: [Int] = []
    func fromPath(_ p: JSONValue?) {
        guard let p = p?.stringValue, let m = try? /^ops\/(\d+)(?:\/|$)/.firstMatch(in: p),
            let i = Int(m.1)
        else { return }
        found.append(i)
    }
    func fromIndex(_ i: JSONValue?) {
        // As `Number.isSafeInteger`: a whole number, 2.0 included.
        switch i {
        case let .int(n)? where n >= 0: found.append(n)
        case let .double(d)? where d >= 0 && d == d.rounded() && d <= 9_007_199_254_740_991:
            found.append(Int(d))
        default: break
        }
    }
    fromPath(error["param"])
    for i in error["ops"]?.arrayValue ?? [] { fromIndex(i) }
    for d in error["details"]?.arrayValue ?? [] {
        guard d.objectValue != nil else { continue }
        fromIndex(d["op"])
        fromPath(d["path"])
    }
    return found
}

/// An error from part `n` of a write, with what the call had applied before it, and the records
/// (by their index in the call, from `indexes`) whose ops the refusal names. A part the service
/// refused because its key was used with other records is `key_reused`.
private func partError(_ e: any Error, written: WriteResult, n: Int, total: Int, indexes: [Int])
    -> any Error
{
    guard let e = e as? SaveslotError else { return e }
    let records = Array(Set(namedOps(e.details).filter { $0 < indexes.count }.map { indexes[$0] })).sorted()
    let named = records.isEmpty ? nil : records
    if e.code == "invalid_argument" && e.details?["reason"] == "idempotency_key_reuse" {
        return SaveslotError(
            "key_reused",
            "this key was used before with other records: write \(n + 1) of \(total) was refused, "
                + "the \(n) before it are applied; retry with the records first sent under this key, in "
                + "the same order, or write the rest under a new key",
            status: e.status, details: e.details, written: written, cause: e, records: named)
    }
    let which =
        records.isEmpty
        ? ""
        : " (write \(n + 1) of \(total); record\(records.count == 1 ? "" : "s") \(records.map(String.init).joined(separator: ", ")))"
    return SaveslotError(
        e.code, e.message + which, status: e.status, details: e.details, written: written,
        cause: e.cause ?? e, records: named)
}

/// Sets up a `ConnectorClient`. Each setter returns the builder, so calls can be chained.
public final class ConnectorClientBuilder {
    private var manifest: ConnectorManifest?
    private var credential: String?
    private var baseURL: String?
    private var provider: (any ConnectorProvider)?
    private var headers: [String: String] = [:]
    private var session: URLSession?
    private var timeout: Duration?
    private var retries: Int?
    private var sleep: SaveslotClient.Sleep?

    init() {}

    /// The connector's description of itself. Required.
    @discardableResult
    public func setManifest(_ manifest: ConnectorManifest) -> Self {
        self.manifest = manifest
        return self
    }

    /// The connection credential for this connector. Required.
    @discardableResult
    public func setCredential(_ credential: String) -> Self {
        self.credential = credential
        return self
    }

    /// The service's base URL. Required.
    @discardableResult
    public func setBaseUrl(_ baseURL: String) -> Self {
        self.baseURL = baseURL
        return self
    }

    /// The developer's implementation: the slot and tables the connector writes to. Required.
    @discardableResult
    public func setProvider(_ provider: any ConnectorProvider) -> Self {
        self.provider = provider
        return self
    }

    /// Extra headers on every request, e.g. a tracing header a gateway needs. They cannot name the
    /// SDK's own: `Authorization`, `Content-Type`, `Accept`, `User-Agent`, `X-Task-Id`,
    /// `Idempotency-Key`, `Prefer`.
    @discardableResult
    public func setHeaders(_ headers: [String: String]) -> Self {
        self.headers = headers
        return self
    }

    /// The `URLSession` to call the service with; defaults to `URLSession.shared`.
    @discardableResult
    public func setSession(_ session: URLSession) -> Self {
        self.session = session
        return self
    }

    /// The time limit of one request: above zero (default 30 seconds).
    @discardableResult
    public func setTimeout(_ timeout: Duration) -> Self {
        self.timeout = timeout
        return self
    }

    /// Tries after no answer, 429 or 503: from 0 to `ConnectorClient.maxRetries` (default 4).
    @discardableResult
    public func setRetries(_ retries: Int) -> Self {
        self.retries = retries
        return self
    }

    /// How to wait between tries; tests wait for nothing.
    @discardableResult
    func setSleep(_ sleep: @escaping SaveslotClient.Sleep) -> Self {
        self.sleep = sleep
        return self
    }

    /// Checks the settings and makes the SDK. Throws `invalid_config`, naming what is wrong.
    public func build() throws -> ConnectorClient {
        guard let manifest else { throw invalidConfig("manifest", "the manifest is not set") }
        let checked = try manifest.checked()
        guard let credential, !credential.isEmpty else {
            throw invalidConfig("credential", "the credential is not set")
        }
        if !isToken(credential) {
            // The message does not quote it: the credential is in no error.
            throw invalidConfig(
                "credential",
                "the credential has characters a token cannot have (white space, a line break, …)")
        }
        guard let baseURL, !baseURL.isEmpty else { throw invalidConfig("baseUrl", "the base URL is not set") }
        guard let provider else { throw invalidConfig("provider", "the provider is not set") }
        if let timeout, timeout <= .zero {
            throw invalidConfig("timeout", "the timeout must be above zero")
        }
        if let retries, !(0...SaveslotConnector.maxRetries).contains(retries) {
            throw invalidConfig("retries", "retries must be a whole number from 0 to \(SaveslotConnector.maxRetries)")
        }
        var lowered: [String: String] = [:]
        for name in headers.keys.sorted() {
            if reservedHeaders.contains(name.lowercased()) {
                throw invalidConfig("headers.\(name)", "the SDK sets \(name) itself")
            }
            lowered[name.lowercased()] = headers[name]
        }
        let client = try SaveslotClient(
            baseURL: baseURL,
            credential: credential,
            session: session ?? .shared,
            timeout: timeout ?? .seconds(30),
            retries: retries ?? 4,
            sleep: sleep,
            userAgent: "saveslot-connector-ios/\(ConnectorClient.sdkVersion) (\(checked.id)/\(checked.version))",
            headers: lowered)
        return try ConnectorClient.create(manifest: checked, provider: provider, client: client)
    }
}

/// The characters of a bearer token (RFC 6750 §2.1, `b64token`): `^[A-Za-z0-9\-._~+/]+=*$`.
private func isToken(_ s: String) -> Bool {
    let body = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~+/")
    let core = s.reversed().drop(while: { $0 == "=" })
    return !core.isEmpty && core.allSatisfy(body.contains)
}
