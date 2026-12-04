// `ConnectorClient`: the SDK's one public entry. It is made only through its builder, which takes
// the connector's manifest, its credential, the service's address and the developer's
// `ConnectorProvider`. `build()` makes the one instance of the process; any file reaches it with
// `ConnectorClient.with()`. It holds the internal `SaveslotClient` and does every saveslot
// operation through it: at `initialize()` it creates the slot the provider declares when it does
// not exist and checks it when it does, `write` turns the developer's `SlotRecord`s into writes:
// inserts, or writes by source key for a table that declares one, and `revoke` tells that the
// source deleted records, by source key.

import Foundation

public actor ConnectorClient {
    /// This SDK's version, sent in `User-Agent`.
    public static let sdkVersion = "0.0.1"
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
    private var initializing: Task<Void, any Error>?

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
    /// 4. checks that every declared table is there with the declared fields and the declared source
    ///    key (none when none is declared), and throws `schema_mismatch` when not, changing nothing.
    ///    It compares names only, not field types or whether a field is required: a field of another
    ///    type in an existing slot shows at `write`, as the service's refusal.
    ///
    /// This version cannot change a slot that exists. A creation that waits for the user's
    /// confirmation throws `schema_pending`. Every other operation throws `not_initialized` until
    /// this has succeeded. Calling it again after it succeeded does nothing; after it failed, it
    /// starts again. Called again while it runs, the calls share one initialization.
    public func initialize() async throws {
        if initialized { return }
        if let running = initializing { return try await running.value }
        let running = Task { try await self.prepare() }
        initializing = running
        defer { initializing = nil }
        try await running.value
    }

    /// Writes records grouped by table, at most `recordsPerWrite` to a write. Before sending
    /// anything, throws `unknown_table` for a table `defineSchema` did not declare, or
    /// `invalid_argument` for a key, task or record that cannot be sent (a record of a table with a
    /// source key that lacks a key field or has it null; two records of one table with the same
    /// source key). Once sending has started, an error carries `written`: what this call had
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
        // Per keyed table: each source key seen in this call, and the record that had it first.
        var seenKeys: [String: [String: Int]] = [:]
        for (index, record) in records.enumerated() {
            let name = record.table()
            let lower = asciiLowercased(name)
            guard let info = tables[lower] else {
                throw SaveslotError("unknown_table", "the connector did not declare a table \(name)")
            }
            let fields = record.fields()
            if let key = keys[lower] {
                let id = try keyOf(fields, key, table: name, index: index)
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
        }
        let task = task ?? manifest.id
        try checkHeaderText("X-Task-Id", task)
        // Every part and its key first, every key checked, so nothing is sent when one is unusable.
        var parts: [(info: TableInfo, ops: [JSONValue], key: String?)] = []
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
                parts.append((info, Array(ops[from..<min(from + Self.recordsPerWrite, ops.count)]), partKey))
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
                throw partError(error, written: result, n: n, total: parts.count)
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
        for (index, record) in records.enumerated() {
            let name = record.table()
            let lower = asciiLowercased(name)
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
            byTable[lower]!.ops.append([
                "intent": "revoke", "table": .string("\(info.slot).\(info.table)"),
                "external_key": .object(externalKey),
            ])
        }
        let task = task ?? manifest.id
        try checkHeaderText("X-Task-Id", task)
        // Every part and its key first, every key checked, so nothing is sent when one is unusable.
        var parts: [(info: TableInfo, ops: [JSONValue], key: String?)] = []
        for lower in order {
            let (info, ops) = byTable[lower]!
            for from in stride(from: 0, to: ops.count, by: Self.recordsPerWrite) {
                let partKey = key.map { "\($0).revoke.\(info.table).\(from / Self.recordsPerWrite)" }
                if let partKey { try checkHeaderText("Idempotency-Key", partKey) }
                parts.append((info, Array(ops[from..<min(from + Self.recordsPerWrite, ops.count)]), partKey))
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
                throw partError(error, written: WriteResult(records: records.count), n: n, total: parts.count)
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

    private func prepare() async throws {
        let schema = try declare()
        try await createIfMissing(schema)
        try await loadTables(schema)
        initialized = true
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
        let receipt = try await client.submitDraft(
            newSlotDocument(schema), WriteOptions(task: manifest.id))
        if receipt.outcome != "applied" {
            var details: [String: JSONValue] = ["draft": .string(receipt.draft)]
            if let outcome = receipt.outcome { details["outcome"] = .string(outcome) }
            throw SaveslotError(
                "schema_pending", "creating the slot \(schema.slot) waits for the user's confirmation",
                details: details)
        }
    }

    private func loadTables(_ schema: DeclaredSchema) async throws {
        guard let slot = try await client.getSlot(schema.slot) else {
            throw SaveslotError(
                "schema_mismatch", "the slot \(schema.slot) cannot be read",
                details: ["slot": .string(schema.slot)])
        }
        let have = Set(slot.tables.map { asciiLowercased($0.table) })
        let present = schema.tables.filter { have.contains(asciiLowercased($0.name)) }
        let infos = try await client.getTables(schema.slot, present.map(\.name))
        var problems: [JSONValue] = []
        for declared in schema.tables {
            guard let info = infos.first(where: { asciiLowercased($0.table) == asciiLowercased(declared.name) })
            else {
                problems.append(["table": .string(declared.name), "missing": true])
                continue
            }
            let fields = Set(info.fields.map(asciiLowercased))
            let missing = declared.fields.map(\.name).filter { !fields.contains(asciiLowercased($0)) }
            if !missing.isEmpty {
                problems.append(["table": .string(declared.name), "missingFields": .array(missing.map(JSONValue.string))])
            }
            if !sameFields(declared.externalKey, info.externalKey) {
                let list = { (l: [String]?) in l.map { JSONValue.array($0.map(JSONValue.string)) } ?? nil }
                problems.append([
                    "table": .string(declared.name),
                    "externalKey": ["declared": list(declared.externalKey), "slot": list(info.externalKey)],
                ])
            }
        }
        if !problems.isEmpty {
            throw SaveslotError(
                "schema_mismatch",
                "the slot \(schema.slot) lacks tables or fields defineSchema declares, or has another "
                    + "source key; this version cannot change an existing slot: declare what the slot has, "
                    + "or write to a new slot",
                details: ["tables": .array(problems)])
        }
        tables = [:]
        for info in infos { tables[asciiLowercased(info.table)] = info }
        keys = [:]
        for declared in schema.tables {
            if let key = declared.externalKey { keys[asciiLowercased(declared.name)] = key }
        }
    }

    private func ready() throws {
        if !initialized { throw SaveslotError("not_initialized", "call initialize() first") }
    }
}

/// The outcomes of writes by source key this SDK counts.
private let outcomeNames = ["created", "updated", "unchanged", "pending", "skipped"]

/// How a write's ops by source key ended: from `external_key_summary`, or, without it, from each
/// op's `outcome`. A count that is not a whole number is 0, an outcome this SDK does not know is
/// counted in none: a later service that adds an outcome does not make `write` fail.
private func keyedOutcomes(_ receipt: WriteReceipt) -> [String: Int] {
    var counts = Dictionary(uniqueKeysWithValues: outcomeNames.map { ($0, 0) })
    if let summary = receipt.summary {
        for o in outcomeNames {
            if case let .int(n)? = summary[o], n > 0 { counts[o] = n }
        }
        return counts
    }
    for case let .string(o)? in receipt.outcomes where counts[o] != nil { counts[o]! += 1 }
    return counts
}

/// How many of a write's revokes by source key took a record away: `external_key_summary.revoked`.
/// Absent, or not a whole number, is 0, as in `keyedOutcomes`.
private func revokedCount(_ receipt: WriteReceipt) -> Int {
    if case let .int(n)? = receipt.summary?["revoked"], n > 0 { return n }
    return 0
}

/// Whether two lists name the same fields, regardless of order and ASCII case; nil is none.
private func sameFields(_ a: [String]?, _ b: [String]?) -> Bool {
    let norm = { (l: [String]?) in (l ?? []).map(asciiLowercased).sorted() }
    return norm(a) == norm(b)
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

/// An error from part `n` of a write, with what the call had applied before it. A part the
/// service refused because its key was used with other records is `key_reused`.
private func partError(_ e: any Error, written: WriteResult, n: Int, total: Int) -> any Error {
    guard let e = e as? SaveslotError else { return e }
    if e.code == "invalid_argument" && e.details?["reason"] == "idempotency_key_reuse" {
        return SaveslotError(
            "key_reused",
            "this key was used before with other records: write \(n + 1) of \(total) was refused, "
                + "the \(n) before it are applied; retry with the records first sent under this key, in "
                + "the same order, or write the rest under a new key",
            status: e.status, details: e.details, written: written, cause: e)
    }
    return SaveslotError(
        e.code, e.message, status: e.status, details: e.details, written: written, cause: e.cause ?? e)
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
