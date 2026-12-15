// `SaveslotClient`: the SDK's internal type that calls the service over HTTP. The public
// `ConnectorClient` holds one and is the only way in.
//
// The credential is sent in `Authorization` and nowhere else, and is in no error message. A call
// with no answer, or answered with 429 / 503, is tried again after a wait; a write carries an
// idempotency key, so trying it again is safe.
//
// Answers are read for what the SDK needs and nothing else: a field the SDK does not know is
// ignored, a value of a field it reads that it does not know (a new `status`) is passed on, not
// refused, and a field it can do without that is missing or of another shape gets a default. Only
// an answer without what the SDK cannot work without (a slot's name and version, a table's fields,
// a draft's ID and its outcome, `applied` or `pending`; the counts of a write by source key) is
// `bad_reply`. So a service that adds, renames or drops a field the SDK does not depend on does not
// break a connector built against an earlier one.
//
// Header values go out as UTF-8 bytes: a task like "整理账单" is encoded, not refused, and a value
// HTTP cannot carry is an `invalid_argument` before anything is sent, not a request tried again as
// if the service had not answered. URLSession sends a header value's characters as Latin-1 bytes,
// and silently sends an empty value for one it cannot; so each value is given to it as one
// character per byte of its UTF-8 encoding, as connector-ts gives them to `fetch`.

import Foundation

/// One slot as the catalog lists it.
struct SlotSummary: Sendable {
    let slot: String
    let slotId: String
    let sv: JSONValue
    let timezone: String
    /// Every table of the slot, over all pages of the catalog.
    let tables: [(table: String, kind: String)]
}

/// One table as the catalog describes it.
struct TableInfo: Sendable, Hashable {
    let slot: String
    let table: String
    /// The slot's schema version, sent back with writes.
    let sv: JSONValue
    /// `base` or `derived`; empty when the answer has none.
    let kind: String
    let fields: [String]
    /// The table's source key (`external_key`): its field names; nil when it has none.
    var externalKey: [String]? = nil
}

struct WriteOptions: Sendable {
    /// Makes sending the same write again safe: it is applied once within 24 hours.
    var idempotencyKey: String?
    /// What the write is part of, shown in the slot's history (`X-Task-Id`).
    var task: String?
}

/// The parts of a write receipt the SDK reads.
struct WriteReceipt: Sendable {
    /// `saved`: in effect. `pending`: some of it waits for the user. `write` refuses any other
    /// value, or none, as connector-ts does.
    let status: String
    /// The items the write opened for the user; absent or not a list is none.
    let pending: Int
    /// The service had already applied a write with this idempotency key.
    let replayed: Bool
    /// Writes by source key: how many of its ops ended each way (`external_key_summary`), and, for
    /// revokes by source key, how many took a record away (`revoked`, optional). The first receipt
    /// of a write with ops by source key always has it, with the five counts; nil otherwise.
    let summary: [String: JSONValue]?
}

/// The parts of a schema-draft receipt the SDK reads.
struct DraftReceipt: Sendable {
    let draft: String
    /// `applied`, or `pending` when the user is to confirm.
    let outcome: String
}

/// Headers the SDK sets itself; extra headers may not name them.
let reservedHeaders: Set<String> = [
    "authorization", "content-type", "accept", "user-agent", "x-task-id", "idempotency-key",
    "prefer",
]

/// The catalog reads at most this many tables at once.
let tablesPerRead = 10

final class SaveslotClient: Sendable {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    private let baseURL: URL
    private let credential: String
    private let session: URLSession
    private let timeout: Duration
    private let retries: Int
    private let sleep: Sleep
    private let userAgent: String?
    private let headers: [String: String]

    init(
        baseURL: String,
        credential: String,
        session: URLSession = .shared,
        timeout: Duration = .seconds(30),
        retries: Int = 4,
        sleep: Sleep? = nil,
        userAgent: String? = nil,
        headers: [String: String] = [:]
    ) throws {
        guard let base = URL(string: baseURL.hasSuffix("/") ? baseURL : baseURL + "/"),
            base.scheme != nil
        else { throw SaveslotError("invalid_config", "the base URL is not a URL") }
        if credential.isEmpty { throw SaveslotError("invalid_config", "the credential is empty") }
        self.baseURL = base
        self.credential = credential
        self.session = session
        self.timeout = timeout
        self.retries = retries
        self.sleep = sleep ?? { try await Task.sleep(for: $0) }
        self.userAgent = userAgent
        self.headers = headers
    }

    /// One slot (`GET /v1/slots/{slot}`), its tables over every page; nil when the credential
    /// cannot see it.
    func getSlot(_ slot: String) async throws -> SlotSummary? {
        let path = "v1/slots/\(uriComponent(slot))"
        var found: SlotSummary?
        var tables: [(table: String, kind: String)] = []
        var cursor: String?
        repeat {
            let reply: JSONValue
            do {
                reply = try await call(
                    "GET", cursor.map { "\(path)?\(formEncoded(["cursor": $0]))" } ?? path)
            } catch let e as SaveslotError where e.status == 404 {
                return nil
            }
            guard let slots = reply["slots"]?.arrayValue, reply.objectValue != nil else {
                throw SaveslotError("bad_reply", "the catalog answer has no slots")
            }
            guard let first = slots.first else {
                return found.map { SlotSummary(slot: $0.slot, slotId: $0.slotId, sv: $0.sv, timezone: $0.timezone, tables: tables) }
            }
            let page = try readSlot(first)
            if found == nil { found = page }
            tables += page.tables
            cursor = reply["next_cursor"]?.stringValue
        } while cursor != nil
        return found.map {
            SlotSummary(slot: $0.slot, slotId: $0.slotId, sv: $0.sv, timezone: $0.timezone, tables: tables)
        }
    }

    /// The named tables of a slot (`GET /v1/slots/{slot}/tables`).
    func getTables(_ slot: String, _ names: [String]) async throws -> [TableInfo] {
        var out: [TableInfo] = []
        for from in stride(from: 0, to: names.count, by: tablesPerRead) {
            let part = names[from..<min(from + tablesPerRead, names.count)]
            let query = formEncoded(["tables": part.joined(separator: ",")])
            let reply = try await call("GET", "v1/slots/\(uriComponent(slot))/tables?\(query)")
            guard let tables = reply["tables"]?.arrayValue, reply.objectValue != nil else {
                throw SaveslotError("bad_reply", "the catalog answer has no tables")
            }
            for t in tables { out.append(try readTable(t)) }
        }
        return out
    }

    /// One write (`POST /v1/writes`).
    func write(_ request: JSONValue, _ options: WriteOptions = WriteOptions()) async throws
        -> WriteReceipt
    {
        let reply = try await call("POST", "v1/writes", request, try writeHeaders(options))
        guard reply.objectValue != nil else {
            throw SaveslotError("bad_reply", "the write answer is not an object")
        }
        guard let status = reply["status"]?.stringValue, status == "saved" || status == "pending"
        else {
            throw SaveslotError("bad_reply", "the write answer has no status")
        }
        let replayed = reply["replayed"] == .bool(true)
        // A first receipt of a write with ops by source key counts how they ended (04-contract §5.4).
        let keyed = (request["ops"]?.arrayValue ?? []).contains { $0["external_key"] != nil }
        if !replayed, keyed, !isSummary(reply["external_key_summary"]) {
            throw SaveslotError("bad_reply", "the write answer has no external_key_summary")
        }
        return WriteReceipt(
            status: status,
            pending: reply["pending"]?.arrayValue?.count ?? 0,
            replayed: replayed,
            summary: reply["external_key_summary"]?.objectValue
        )
    }

    /// A schema draft (`POST /v1/drafts`).
    func submitDraft(_ document: JSONValue, _ options: WriteOptions = WriteOptions()) async throws
        -> DraftReceipt
    {
        let reply = try await call(
            "POST", "v1/drafts", ["document": document], try writeHeaders(options))
        guard let draft = reply["draft"]?.stringValue,
            let outcome = reply["outcome"]?.stringValue, outcome == "applied" || outcome == "pending"
        else {
            throw SaveslotError("bad_reply", "the draft answer has no draft or outcome")
        }
        return DraftReceipt(draft: draft, outcome: outcome)
    }

    /// A slot's schema document (`GET /v1/slots/{slot}/schema`), to change and hand back as a
    /// draft: the slot's schema version (`base_version`), and the whole document as the service
    /// gives it.
    func getSchema(_ slot: String) async throws -> (sv: JSONValue, document: [String: JSONValue]) {
        let reply = try await call("GET", "v1/slots/\(uriComponent(slot))/schema")
        guard let sv = reply["sv"], sv.isNumber, let document = reply["document"]?.objectValue,
            document["tables"]?.arrayValue != nil
        else {
            throw SaveslotError("bad_reply", "the schema answer has no document")
        }
        return (sv, document)
    }

    private func call(
        _ method: String, _ path: String, _ body: JSONValue? = nil, _ extra: [String: String] = [:]
    ) async throws -> JSONValue {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            throw SaveslotError("invalid_argument", "\(path) is not a path")
        }
        let shownPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? path
        var values = headers
        if let userAgent { values["user-agent"] = userAgent }
        values["accept"] = "application/json"
        if body != nil { values["content-type"] = "application/json" }
        for (k, v) in extra { values[k] = v }
        let sent = try sendable(values)
        // Apart from the others, and with no cause: the credential is quoted in no error.
        guard let bearer = headerValue("Bearer \(credential)", utf8: false) else {
            throw SaveslotError(
                "invalid_argument", "the credential cannot be sent in a header",
                details: ["header": "Authorization"])
        }
        let data: Data?
        do {
            data = try body?.jsonData()
        } catch {
            throw SaveslotError(
                "invalid_argument", "the request body cannot be serialized as JSON", cause: error)
        }
        var request = URLRequest(url: url, timeoutInterval: timeout.seconds)
        request.httpMethod = method
        for (k, v) in sent { request.setValue(v, forHTTPHeaderField: k) }
        request.setValue(bearer, forHTTPHeaderField: "authorization")
        request.httpBody = data

        var attempt = 0
        while true {
            let answer: (Data, HTTPURLResponse)
            do {
                answer = try await send(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if attempt < retries {
                    try await sleep(backoff(attempt))
                    attempt += 1
                    continue
                }
                throw SaveslotError("unreachable", "\(method) \(shownPath): no answer", cause: error)
            }
            let (bytes, response) = answer
            let status = response.statusCode
            if (status == 429 || status == 503) && attempt < retries {
                let wait = retryAfter(response.value(forHTTPHeaderField: "retry-after"))
                    ?? backoff(attempt).seconds
                try await sleep(.seconds(Swift.min(wait, maxWait.seconds)))
                attempt += 1
                continue
            }
            let parsed: JSONValue
            do {
                parsed = try JSONValue.parse(bytes)
            } catch {
                throw SaveslotError(
                    "bad_reply", "\(method) \(shownPath): the answer is not JSON", status: status,
                    cause: error)
            }
            if (200..<300).contains(status) { return parsed }
            guard let error = parsed["error"]?.objectValue, let code = error["code"]?.stringValue
            else {
                throw SaveslotError("bad_reply", "\(method) \(shownPath): status \(status)", status: status)
            }
            throw SaveslotError(
                code, error["message"]?.stringValue ?? code, status: status, details: error)
        }
    }

    /// The request with the time limit: no answer within it is no answer.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = self.session
        let timeout = self.timeout
        return try await withThrowingTaskGroup(of: (Data, HTTPURLResponse).self) { group in
            group.addTask {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                return (data, http)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

/// The most tries `retries` may ask for after the first.
let maxRetries = 10

/// The longest wait between tries, whatever `Retry-After` says.
let maxWait: Duration = .seconds(60)

/// `X-Task-Id` and `Idempotency-Key`: not empty, at most 256 characters, no control characters, no
/// leading or trailing white space (HTTP would strip it on the way).
func checkHeaderText(_ name: String, _ value: String) throws {
    let scalars = value.unicodeScalars
    let control = { (c: Unicode.Scalar) in c.value <= 0x1F || (0x7F...0x9F).contains(c.value) }
    if value.isEmpty || scalars.count > 256
        || isJavaScriptWhiteSpace(scalars.first!) || isJavaScriptWhiteSpace(scalars.last!)
        || scalars.contains(where: control)
    {
        throw SaveslotError(
            "invalid_argument",
            "\(name) must be 1–256 characters, with no control characters and no surrounding white space",
            details: ["header": .string(name)])
    }
}

/// White space as JavaScript's `trim()` removes it.
func isJavaScriptWhiteSpace(_ c: Unicode.Scalar) -> Bool {
    switch c.value {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
        0xFEFF:
        true
    default: false
    }
}

/// A header value as HTTP clients send it: one character per byte of the value's UTF-8 encoding,
/// so the bytes on the wire are UTF-8. ASCII is unchanged.
func utf8Header(_ value: String) -> String {
    String(String.UnicodeScalarView(value.utf8.map { Unicode.Scalar($0) }))
}

/// A header value as `fetch` takes it: leading and trailing spaces, tabs and line breaks dropped;
/// nil when one is left inside, or a NUL, or (not `utf8`) a character beyond one byte.
private func headerValue(_ value: String, utf8: Bool) -> String? {
    let strip: Set<UInt32> = [0x09, 0x0A, 0x0D, 0x20]
    var scalars = Substring(value).unicodeScalars[...]
    while let c = scalars.first, strip.contains(c.value) { scalars.removeFirst() }
    while let c = scalars.last, strip.contains(c.value) { scalars.removeLast() }
    let trimmed = String(String.UnicodeScalarView(scalars))
    if trimmed.unicodeScalars.contains(where: { [0x00, 0x0A, 0x0D].contains($0.value) }) { return nil }
    if utf8 { return utf8Header(trimmed) }
    return trimmed.unicodeScalars.allSatisfy({ $0.value <= 0xFF }) ? trimmed : nil
}

/// Every header value as UTF-8 bytes, checked before the first try: a value HTTP cannot carry (a
/// line break in an extra header, say) is the caller's mistake, refused at once.
private func sendable(_ headers: [String: String]) throws -> [String: String] {
    let token = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    var out: [String: String] = [:]
    for (name, value) in headers {
        guard !name.isEmpty, name.allSatisfy(token.contains), let v = headerValue(value, utf8: true)
        else { throw SaveslotError("invalid_argument", "a header value cannot be sent") }
        out[name.lowercased()] = v
    }
    return out
}

/// `Idempotency-Key` (given, or a new one) and `X-Task-Id` (when given) of a write or a draft.
private func writeHeaders(_ o: WriteOptions) throws -> [String: String] {
    let key = o.idempotencyKey ?? UUID().uuidString.lowercased()
    try checkHeaderText("Idempotency-Key", key)
    var out = ["idempotency-key": key]
    if let task = o.task {
        try checkHeaderText("X-Task-Id", task)
        out["x-task-id"] = task
    }
    return out
}

private func readSlot(_ s: JSONValue) throws -> SlotSummary {
    guard let slot = s["slot"]?.stringValue, let sv = s["sv"], sv.isNumber,
        let tables = s["tables"]?.arrayValue
    else { throw SaveslotError("bad_reply", "a slot in the catalog answer is not readable") }
    return SlotSummary(
        slot: slot, slotId: s["slot_id"]?.stringValue ?? "", sv: sv,
        timezone: s["timezone"]?.stringValue ?? "",
        tables: tables.map { t in
            t.objectValue == nil
                ? (table: "", kind: "")
                : (table: t["table"]?.javaScriptString ?? "undefined", kind: t["kind"]?.stringValue ?? "")
        })
}

private func readTable(_ t: JSONValue) throws -> TableInfo {
    guard let table = t["table"]?.stringValue, let slot = t["slot"]?.stringValue,
        let sv = t["sv"], sv.isNumber, let fields = t["fields"]?.arrayValue
    else { throw SaveslotError("bad_reply", "a table in the catalog answer is not readable") }
    return TableInfo(
        slot: slot, table: table, sv: sv, kind: t["kind"]?.stringValue ?? "",
        fields: fields.map { f in
            f.objectValue == nil ? "" : (f["name"]?.javaScriptString ?? "undefined")
        },
        externalKey: t["external_key"]?.arrayValue.map { $0.map(\.javaScriptString) })
}

/// Seconds, or an HTTP date; a value that is neither is ignored. In seconds.
func retryAfter(_ header: String?) -> Double? {
    guard let header else { return nil }
    let trimmed = String(String.UnicodeScalarView(
        header.unicodeScalars.drop(while: isJavaScriptWhiteSpace).reversed()
            .drop(while: isJavaScriptWhiteSpace).reversed()))
    // As JavaScript's Number(): empty is 0.
    if trimmed.isEmpty { return 0 }
    if let seconds = Double(trimmed), seconds.isFinite, seconds >= 0 { return seconds }
    guard let at = httpDate(header) else { return nil }
    return max(0, at.timeIntervalSinceNow)
}

/// An HTTP date in any of its three forms (RFC 9110 §5.6.7).
private func httpDate(_ text: String) -> Date? {
    for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = format
        if let date = f.date(from: text.trimmingCharacters(in: .whitespaces)) { return date }
    }
    return nil
}

/// 1 s, 2 s, 4 s … at most 30 s.
func backoff(_ attempt: Int) -> Duration {
    .seconds(Swift.min(30, 1 << Swift.min(attempt, 5)))
}

/// As JavaScript's `encodeURIComponent`.
func uriComponent(_ s: String) -> String {
    let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}

/// As `URLSearchParams`: application/x-www-form-urlencoded, a space as `+`.
func formEncoded(_ params: KeyValuePairs<String, String>) -> String {
    let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._ ")
    let encode = { (s: String) in
        (s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s).replacingOccurrences(of: " ", with: "+")
    }
    return params.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&")
}

extension Duration {
    var seconds: Double {
        let (s, atto) = components
        return Double(s) + Double(atto) / 1e18
    }
}

/// The five outcome counts of `external_key_summary`.
let summaryCounts = ["created", "updated", "unchanged", "pending", "skipped"]

/// Five outcome counts, each a non-negative integer.
private func isSummary(_ s: JSONValue?) -> Bool {
    guard let o = s?.objectValue else { return false }
    return summaryCounts.allSatisfy { countOf(o[$0]) != nil }
}

/// JavaScript's `Number.MAX_SAFE_INTEGER`: 2^53 - 1.
private let maxSafeInteger = 9_007_199_254_740_991

/// A count: a JSON number that is a non-negative integer JavaScript holds exactly
/// (`Number.isSafeInteger`); nil for anything else.
func countOf(_ v: JSONValue?) -> Int? {
    switch v {
    case let .int(n)?: return n >= 0 && n <= maxSafeInteger ? n : nil
    case let .double(d)?:
        return d >= 0 && d <= Double(maxSafeInteger) && d == d.rounded() ? Int(d) : nil
    default: return nil
    }
}
