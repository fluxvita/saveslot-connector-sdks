// `ConnectorClient` against a fake service, as connector-ts's connector-client.test.ts. The fake
// refuses what today's service refuses (a draft with `aliases`: 501 `not_in_this_version`), takes a
// draft on the slot's version that adds tables and fields (`draft_outdated` on another version),
// lists tables with `kind` `base` and their source key, replays a write
// sent again under its key (and refuses other content under it as `invalid_argument` /
// `idempotency_key_reuse`). Writes by source key end as the real service's would for a row nobody
// else touched (created the first time, unchanged when the same, updated when not), or as `byKey`
// says for a key; a revoke by source key takes away the row its key found, and counts it in
// `external_key_summary.revoked`. `changes` rewrites its answers on a path, as a later service would
// give them.
//
// connector-ts's test of a record JSON cannot carry (a BigInt, a cycle) has no counterpart: a
// record's fields are `JSONValue`s, so Swift refuses such a record when it is compiled. Only a
// number that is not finite gets through, and `write` refuses it.

import Foundation
import Testing
@testable import SaveslotConnector

private let manifest = ConnectorManifest(
    id: "com.example.mail",
    name: "Mail",
    description: "Messages from a mailbox.",
    logo: "https://example.com/mail.png",
    version: "1.2.0",
    publisher: "Example",
    platforms: [.cloud])

private let messages = TableDefinition(
    name: "messages",
    description: "One message received",
    time: .event(field: "received_at"),
    fields: [
        FieldDefinition("message_id", .text, "The Message-ID", required: true),
        FieldDefinition("received_at", .zonedDatetime, "When received", required: true),
        FieldDefinition("subject", .text, "The subject"),
    ])

private let notes = TableDefinition(
    name: "notes",
    description: "A note about the mailbox",
    time: .none,
    fields: [FieldDefinition("text", .text, "The note")])

private struct MailProvider: ConnectorProvider {
    var tables = [messages, notes]

    func defineSchema(_ schema: SchemaBuilder) throws -> SchemaBuilder {
        try schema.addSlot("mail", timezone: "Asia/Shanghai")
        for t in tables { try schema.addTable(t) }
        return schema
    }
}

private struct SchemaOf: ConnectorProvider {
    let define: @Sendable (SchemaBuilder) throws -> SchemaBuilder
    func defineSchema(_ schema: SchemaBuilder) throws -> SchemaBuilder { try define(schema) }
}

private struct MailMessage: SlotRecord {
    let id: String
    let subject: String
    func table() -> String { "messages" }
    func fields() -> [String: JSONValue] {
        [
            "message_id": .string(id),
            "received_at": "2026-11-18T09:00:00+08:00[Asia/Shanghai]",
            "subject": .string(subject),
        ]
    }
}

private struct Note: SlotRecord {
    let text: String
    var extra: [String: JSONValue] = [:]
    func table() -> String { "notes" }
    func fields() -> [String: JSONValue] { extra.merging(["text": .string(text)]) { _, new in new } }
}

private struct FakeTable {
    let table: String
    var fields: [String]
    var externalKey: [String]? = nil
}

private struct SlotState {
    var sv: Int
    var tables: [FakeTable]
}

private func mailState() -> SlotState {
    SlotState(sv: 3, tables: [
        FakeTable(table: "messages", fields: ["message_id", "received_at", "subject"]),
        FakeTable(table: "notes", fields: ["text"]),
    ])
}

/// A service holding at most the slot `mail`, as `state` says; a draft creates it, or, on its
/// version, adds tables and fields to it.
private final class FakeService: @unchecked Sendable {
    typealias Change = @Sendable (JSONValue) -> JSONValue
    private let lock = NSLock()
    private var slot: SlotState?
    private let draftOutcome: String
    /// How a draft on the slot's version ends.
    private let growOutcome: String
    /// Before the first draft on the slot's version: another installation adds the same first, so
    /// that draft is outdated.
    private var raced: Bool
    /// Refuses a draft with `labels`, as the service itself does: it keeps none.
    private let refusesLabels: Bool
    /// A field value the fake refuses as `validation_failed`, naming the op that has it.
    private let invalid: JSONValue?
    /// A revoke refused as `malformed`, naming the op at this index of its write.
    private let refuseRevokeOp: Int?
    private var statuses: [Int]
    /// How a write by this source key (its `external_key`) ends, other than by comparison.
    private let byKey: [JSONValue: String]
    /// Answers to a path as a later service gives them.
    private let changes: [String: Change]
    private var keys: [String: (raw: Data?, receipt: JSONValue)] = [:]
    /// Per table and source key: the `set` last delivered.
    private var delivered: [JSONValue: JSONValue] = [:]
    private(set) var http: FakeHTTP!

    init(
        _ state: SlotState?, draftOutcome: String = "applied", growOutcome: String = "applied",
        raced: Bool = false, refusesLabels: Bool = false, invalid: JSONValue? = nil,
        refuseRevokeOp: Int? = nil, statuses: [Int] = [],
        byKey: [JSONValue: String] = [:], changes: [String: Change] = [:]
    ) {
        slot = state
        self.draftOutcome = draftOutcome
        self.growOutcome = growOutcome
        self.raced = raced
        self.refusesLabels = refusesLabels
        self.invalid = invalid
        self.refuseRevokeOp = refuseRevokeOp
        self.statuses = statuses
        self.byKey = byKey
        self.changes = changes
        http = FakeHTTP { req in self.respond(req) }
    }

    /// The fake's answer to a request, for a fake HTTP that passes requests on to it.
    func respond(_ req: Seen) -> Answer { lock.withLock { answer(req) } }

    func posts() -> [Seen] { http.posts() }

    /// Changes the slot, as the user confirming a draft does.
    func change(_ f: (inout SlotState?) -> Void) { lock.withLock { f(&slot) } }

    /// The slot with the tables and fields `document` lists, a version later.
    private func grow(_ current: SlotState, _ document: JSONValue) -> SlotState {
        var next = current
        for t in document["tables"]!.arrayValue! {
            let name = t["name"]!.stringValue!
            let fields = t["fields"]!.arrayValue!.map { $0["name"]!.stringValue! }
            if let i = next.tables.firstIndex(where: { $0.table == name }) {
                next.tables[i].fields = fields
            } else {
                next.tables.append(FakeTable(
                    table: name, fields: fields,
                    externalKey: t["external_key"]?.arrayValue?.map { $0.stringValue! }))
            }
        }
        next.sv += 1
        return next
    }

    private func later(_ param: String) -> Answer {
        reply(501, #"{"error":{"code":"not_in_this_version","param":"\#(param)","message":"\#(param)"}}"#)
    }

    private func answer(_ req: Seen) -> Answer {
        let answer = route(req)
        let path = String(req.path.split(separator: "?", maxSplits: 1)[0])
        guard let change = changes[path], case let .reply(200, body?, headers) = answer else { return answer }
        let text = try! change(object(body)).jsonData()
        return .reply(200, String(decoding: text, as: UTF8.self), headers)
    }

    private func route(_ req: Seen) -> Answer {
        if !statuses.isEmpty, case let status = statuses.removeFirst(), status != 200 {
            return reply(status, #"{"error":{"code":"unauthenticated","message":"not valid"}}"#)
        }
        let path = String(req.path.split(separator: "?", maxSplits: 1)[0])
        if path == "/v1/slots/mail" {
            guard let current = slot else { return reply(404, #"{"error":{"code":"not_found"}}"#) }
            let tables = current.tables.map { #"{"table":"\#($0.table)","kind":"base","description":""}"# }
            return reply(200, #"{"level":"list","total":1,"slots":[{"slot":"mail","slot_id":"sl_mail","sv":\#(current.sv),"timezone":"Asia/Shanghai","tables":[\#(tables.joined(separator: ","))]}]}"#)
        }
        if path == "/v1/slots/mail/tables", let current = slot {
            let found = askedTables(req.path).map { n in current.tables.first { $0.table == n } }
            if found.contains(where: { $0 == nil }) { return reply(404, #"{"error":{"code":"unknown_table"}}"#) }
            let listed: [JSONValue] = found.map { t in
                var o: [String: JSONValue] = [
                    "table": .string(t!.table), "slot": "mail", "sv": .int(current.sv),
                    "timezone": "Asia/Shanghai", "kind": "base", "description": "",
                    "fields": .array(t!.fields.map { ["name": .string($0), "type": "text", "description": .string($0)] }),
                ]
                if let key = t!.externalKey { o["external_key"] = .array(key.map(JSONValue.string)) }
                return .object(o)
            }
            return json(["level": "table", "tables": .array(listed)])
        }
        if path == "/v1/slots/mail/schema", let current = slot {
            let tables: [JSONValue] = current.tables.map { t in
                var o: [String: JSONValue] = [
                    "name": .string(t.table), "id": .string("t_\(t.table)"), "kind": "base",
                    "fields": .array(t.fields.map { ["name": .string($0), "id": .string("f_\($0)"), "type": "text"] }),
                ]
                if let key = t.externalKey { o["external_key"] = .array(key.map(JSONValue.string)) }
                return .object(o)
            }
            return json([
                "level": "schema", "slot": "mail", "sv": .int(current.sv),
                "document": [
                    "slot": "mail", "base_version": .int(current.sv), "timezone": "Asia/Shanghai",
                    "tables": .array(tables),
                ],
            ])
        }
        if path == "/v1/drafts", refusesLabels,
            req.raw.map({ String(decoding: $0, as: UTF8.self).contains(#""labels""#) }) == true
        {
            return reply(400, #"{"error":{"code":"invalid_argument","reason":"malformed","param":"tables/0/labels","message":"unknown key"}}"#)
        }
        if path == "/v1/drafts", req.body!["document"]!["base_version"] != .null {
            let document = req.body!["document"]!
            guard var current = slot else { return reply(404, #"{"error":{"code":"not_found","message":"no slot"}}"#) }
            if raced {
                raced = false
                current = grow(current, document)
                slot = current
            }
            if document["base_version"] != .int(current.sv) {
                return reply(409, #"{"error":{"code":"draft_outdated","reason":"base_version","current_sv":\#(current.sv),"message":"outdated"}}"#)
            }
            let target = current.sv + 1
            if growOutcome == "applied" { slot = grow(current, document) }
            let sv = growOutcome == "applied" ? #","sv":\#(target)"# : ""
            return reply(200, #"{"draft":"dr_2","slot":"mail","slot_id":"sl_mail","target_sv":\#(target),"outcome":"\#(growOutcome)"\#(sv)}"#)
        }
        if path == "/v1/drafts" {
            let document = req.body!["document"]!
            let listed = document["tables"]!.arrayValue!
            for (i, t) in listed.enumerated() where t["aliases"] != nil {
                return later("tables/\(i)/aliases")
            }
            if draftOutcome == "applied" {
                slot = SlotState(sv: 1, tables: listed.map { t in
                    FakeTable(
                        table: t["name"]!.stringValue!,
                        fields: t["fields"]!.arrayValue!.map { $0["name"]!.stringValue! },
                        externalKey: t["external_key"]?.arrayValue?.map { $0.stringValue! })
                })
            }
            let sv = draftOutcome == "applied" ? #","sv":1"# : ""
            return reply(200, #"{"draft":"dr_1","slot":"mail","slot_id":"sl_mail","target_sv":1,"outcome":"\#(draftOutcome)"\#(sv)}"#)
        }
        if path == "/v1/writes" {
            let key = req.headers["idempotency-key"] ?? ""
            if let done = keys[key] {
                if done.raw != req.raw {
                    return reply(400, #"{"error":{"code":"invalid_argument","reason":"idempotency_key_reuse","message":"the idempotency key was used with another request"}}"#)
                }
                var replayed = done.receipt.objectValue!
                replayed["replayed"] = true
                return json(.object(replayed))
            }
            let sent = req.body!["ops"]!.arrayValue!
            if let i = refuseRevokeOp, i < sent.count, sent[i]["intent"] == "revoke" {
                return reply(400, #"{"error":{"code":"invalid_argument","reason":"malformed","param":"ops/\#(i)/external_key","message":"malformed"}}"#)
            }
            if let invalid {
                for (i, op) in sent.enumerated() {
                    guard let field = op["set"]?.objectValue?.first(where: { $0.value == invalid })?.key else { continue }
                    return json([
                        "error": [
                            "code": "validation_failed", "message": "a value is not valid",
                            "details": [["op": .int(i), "table": op["table"]!, "field": .string(field), "code": "type_mismatch"]],
                        ],
                    ], status: 422)
                }
            }
            let keyed = sent.filter { $0["external_key"] != nil }
            var summary = ["created": 0, "updated": 0, "unchanged": 0, "pending": 0, "skipped": 0]
            if keyed.contains(where: { $0["intent"] == "revoke" }) { summary["revoked"] = 0 }
            let outcomes: [JSONValue] = keyed.map { op in
                let at: JSONValue = [op["table"]!, op["external_key"]!]
                if op["intent"] == "revoke" {
                    // A revoke takes away the row its key found; a key with no row is absent.
                    guard delivered[at] != nil else { return ["outcome": "absent"] }
                    delivered[at] = nil
                    summary["revoked"]! += 1
                    return ["outcome": "revoked"]
                }
                let outcome = byKey[op["external_key"]!]
                    ?? (delivered[at] == nil ? "created" : delivered[at] == op["set"] ? "unchanged" : "updated")
                if outcome != "skipped" && outcome != "pending" { delivered[at] = op["set"] }
                summary[outcome]! += 1
                return ["outcome": .string(outcome)]
            }
            var receipt: [String: JSONValue] = [
                "status": summary["pending"]! > 0 ? "pending" : "saved",
                "sv": slot.map { .int($0.sv) } ?? nil,
                "ops": .array(keyed.isEmpty ? [] : outcomes),
                "pending": .array((0..<summary["pending"]!).map { ["item": .string("it_\($0)")] }),
            ]
            if !keyed.isEmpty { receipt["external_key_summary"] = .object(summary.mapValues(JSONValue.int)) }
            keys[key] = (req.raw, .object(receipt))
            return json(.object(receipt))
        }
        return reply(404, #"{"error":{"code":"not_found","message":"no such thing"}}"#)
    }

    private func json(_ value: JSONValue, status: Int = 200) -> Answer {
        reply(status, String(decoding: try! value.jsonData(), as: UTF8.self))
    }
}

private func base(_ service: FakeService? = nil, provider: any ConnectorProvider = MailProvider())
    -> ConnectorClientBuilder
{
    let b = ConnectorClient.builder()
        .setManifest(manifest)
        .setCredential("sk_conn_fictional")
        .setBaseUrl("https://\(service?.http.host ?? "saveslot.example.com")")
        .setProvider(provider)
        .setSleep { _ in }
    if let service { b.setSession(service.http.session) }
    return b
}

private func changed(_ f: (inout ConnectorManifest) -> Void) -> ConnectorManifest {
    var m = manifest
    f(&m)
    return m
}

private func notes(_ n: Int, _ prefix: String = "note") -> [any SlotRecord] {
    (0..<n).map { Note(text: "\(prefix) \($0)") }
}

/// One at a time: the SDK is built once per process.
@Suite(.serialized) struct ConnectorClientTests {
    init() { ConnectorClient.reset() }

    // builder

    @Test func buildsAndKeepsTheManifest() async throws {
        let sdk = try base().build()
        #expect(sdk.manifest == manifest)
        #expect(await sdk.initialized == false)
    }

    @Test func refusesToBuildWithoutAValidSettingNamingIt() async {
        let cases: [(String, () -> ConnectorClientBuilder)] = [
            ("manifest", { ConnectorClient.builder().setCredential("c").setBaseUrl("https://x") }),
            ("credential", { base().setCredential("") }),
            ("baseUrl", { base().setBaseUrl("") }),
            ("provider", { ConnectorClient.builder().setManifest(manifest).setCredential("c").setBaseUrl("https://x") }),
            ("manifest.name", { base().setManifest(changed { $0.name = " " }) }),
            ("manifest.platforms", { base().setManifest(changed { $0.platforms = [] }) }),
            ("manifest.platforms", { base().setManifest(changed { $0.platforms = [.ios, .ios] }) }),
            ("manifest.packages.android", {
                base().setManifest(changed {
                    $0.platforms = [.ios, .android]
                    $0.packages = [.ios: "https://apps.apple.com/app/id000"]
                })
            }),
            ("manifest.packages.flutter", { base().setManifest(changed { $0.packages = [.flutter: "com.example.mail"] }) }),
            ("headers.Authorization", { base().setHeaders(["Authorization": "Bearer other"]) }),
            ("headers.idempotency-key", { base().setHeaders(["idempotency-key": "k"]) }),
            ("retries", { base().setRetries(ConnectorClient.maxRetries + 1) }),
            ("retries", { base().setRetries(-1) }),
            ("timeout", { base().setTimeout(.zero) }),
        ]
        for (field, make) in cases {
            ConnectorClient.reset()
            let error = await caught { _ = try make().build() }
            #expect(error?.code == "invalid_config", "\(field)")
            #expect(error?.details == ["field": .string(field)], "\(field)")
        }
    }

    @Test func keepsAPackageAddressForEachMobilePlatform() throws {
        let packages: [ConnectorPlatform: String] = [
            .ios: "https://apps.apple.com/app/id000", .android: "com.example.mail",
        ]
        let sdk = try base().setManifest(changed {
            $0.platforms = [.ios, .android]
            $0.packages = packages
        }).build()
        #expect(sdk.manifest.platforms == [.ios, .android])
        #expect(sdk.manifest.packages == packages)
    }

    @Test func hasThePlatformsTheServiceKnowsInAFixedOrder() {
        #expect(ConnectorPlatform.allCases.map(\.rawValue) == ["cloud", "ios", "android", "flutter", "react_native"])
    }

    @Test func buildsOneInstanceReachedFromAnywhereWithWith() async throws {
        #expect(await caught { _ = try ConnectorClient.with() }?.code == "not_built")
        let sdk = try base().build()
        #expect(try ConnectorClient.with() === sdk)
        #expect(await caught { _ = try base().build() }?.code == "already_built")
        ConnectorClient.reset()
        #expect(try base().build() !== sdk)
    }

    @Test func refusesACredentialATokenCannotBeWithoutQuotingIt() async {
        for credential in ["slt_secret\nline2", "slt_secret ", "slt_秘密"] {
            ConnectorClient.reset()
            let error = await caught { _ = try base().setCredential(credential).build() }
            #expect(error?.code == "invalid_config")
            #expect(error?.details == ["field": "credential"])
            #expect(error?.message.contains("secret") == false)
            #expect(error?.cause == nil)
        }
    }

    @Test func sendsTheCredentialTheSDKAndConnectorInUserAgentAndTheExtraHeaders() async throws {
        let service = FakeService(mailState())
        let sdk = try base(service)
            .setManifest(changed { $0.id = "com.example.邮件" })
            .setHeaders(["X-Trace-Id": "trace-1"])
            .build()
        try await sdk.initialize()
        let headers = service.http.seen[0].headers
        #expect(headers["authorization"] == "Bearer sk_conn_fictional")
        #expect(headers["user-agent"] == "saveslot-connector-ios/\(ConnectorClient.sdkVersion) (com.example.邮件/1.2.0)")
        #expect(headers["x-trace-id"] == "trace-1")
        #expect(headers["accept"] == "application/json")
    }

    // initialize

    @Test func createsTheSlotWithEveryDeclaredTableWhenItDoesNotExist() async throws {
        let service = FakeService(nil)
        let sdk = try base(service).build()
        try await sdk.initialize()
        #expect(await sdk.initialized)
        let drafts = service.posts()
        #expect(drafts.count == 1)
        let document = drafts[0].body?["document"]
        #expect(document?["slot"] == "mail")
        #expect(document?["base_version"] == .null)
        #expect(document?["timezone"] == "Asia/Shanghai")
        #expect(document?["tables"]?.arrayValue?.map { $0["name"] } == ["messages", "notes"])
        #expect(drafts[0].headers["x-task-id"] == "com.example.mail")
    }

    @Test func writesTheSchemaDocumentAsConnectorTSDoes() async throws {
        let service = FakeService(nil)
        let sdk = try base(service).build()
        try await sdk.initialize()
        let expected = object("""
            {"slot":"mail","base_version":null,"timezone":"Asia/Shanghai","tables":[
              {"name":"messages","kind":"base","description":"One message received",
               "time":{"type":"event","field":"received_at"},
               "fields":[
                 {"name":"message_id","type":"text","description":"The Message-ID","required":true},
                 {"name":"received_at","type":"zoned_datetime","description":"When received","required":true},
                 {"name":"subject","type":"text","description":"The subject"}]},
              {"name":"notes","kind":"base","description":"A note about the mailbox","time":{"type":"none"},
               "fields":[{"name":"text","type":"text","description":"The note"}]}]}
            """)
        #expect(service.posts()[0].body?["document"] == expected)
    }

    @Test func createsNothingWhenTheSlotHasEveryTableEvenWhenInitializeIsCalledAtOnceTwice() async throws {
        let service = FakeService(mailState())
        let sdk = try base(service).build()
        async let a = sdk.initialize()
        async let b = sdk.initialize()
        _ = try await (a, b)
        try await sdk.initialize()
        #expect(service.posts().isEmpty)
        #expect(service.http.seen.filter { $0.path == "/v1/slots/mail/tables?tables=messages%2Cnotes" }.count == 1)
    }

    @Test func sendsEachTablesAndFieldsLabelsWithTheDraftTheCommonFieldsIncluded() async throws {
        let service = FakeService(nil)
        var labelled = messages
        labelled.labels = ["en": "Messages", "zh-CN": "邮件"]
        labelled.fields.append(CommonFields.sourceApp)
        let sdk = try base(service, provider: MailProvider(tables: [labelled])).build()
        try await sdk.initialize()
        let drafts = service.posts()
        #expect(drafts.count == 1)
        let table = drafts[0].body?["document"]?["tables"]?.arrayValue?.first
        #expect(table?["labels"] == ["en": "Messages", "zh-CN": "邮件"])
        #expect(table?["fields"]?.arrayValue?.last == [
            "name": "source_app",
            "type": "text",
            "description": "The app that wrote it",
            "labels": ["en": "App", "zh-CN": "来源应用", "zh-TW": "來源應用程式"],
        ])
    }

    @Test func sendsTheDraftAgainWithoutLabelsWhenTheServiceRefusesThem() async throws {
        let service = FakeService(nil, refusesLabels: true)
        var labelled = messages
        labelled.labels = ["en": "Messages", "zh-CN": "邮件"]
        labelled.fields.append(CommonFields.device)
        let sdk = try base(service, provider: MailProvider(tables: [labelled, notes])).build()
        #expect(try await sdk.initialize() == InitResult(pending: nil))
        let drafts = service.posts()
        // Refused once for the labels, then made without them.
        #expect(drafts.count == 2)
        let raw = String(decoding: drafts[1].raw ?? Data(), as: UTF8.self)
        #expect(raw.contains(#""device""#))
        #expect(!raw.contains(#""labels""#))
        _ = try await sdk.write([Note(text: "hello")])
    }

    @Test func addsAMissingTableAndMissingOptionalFieldsInOneDraftOnTheSlotsVersion() async throws {
        let service = FakeService(SlotState(sv: 3, tables: [FakeTable(table: "messages", fields: ["message_id", "received_at"])]))
        let sdk = try base(service).build()
        #expect(try await sdk.initialize() == InitResult(pending: nil))
        #expect(await sdk.initialized)
        let drafts = service.posts()
        #expect(drafts.count == 1)
        // The slot's document as the service gave it, listing only what changes: the table it has
        // with its fields and IDs as they are and the new one after them, and the new table.
        #expect(drafts[0].body?["document"] == object("""
            {"slot":"mail","base_version":3,"timezone":"Asia/Shanghai","tables":[
              {"name":"messages","id":"t_messages","kind":"base","fields":[
                {"name":"message_id","id":"f_message_id","type":"text"},
                {"name":"received_at","id":"f_received_at","type":"text"},
                {"name":"subject","type":"text","description":"The subject"}]},
              {"name":"notes","kind":"base","description":"A note about the mailbox","time":{"type":"none"},
               "fields":[{"name":"text","type":"text","description":"The note"}]}]}
            """))
        // Written to at the new version.
        _ = try await sdk.write([Note(text: "hello"), MailMessage(id: "m1", subject: "Hi")])
        #expect(service.posts().dropFirst().map { $0.body?["sv"] } == [4, 4])
    }

    @Test func reportsAMissingRequiredFieldAndChangesNothing() async throws {
        let service = FakeService(SlotState(sv: 3, tables: [FakeTable(table: "messages", fields: ["message_id", "subject"])]))
        let sdk = try base(service).build()
        let error = await caught { try await sdk.initialize() }
        #expect(error?.code == "schema_mismatch")
        #expect(error?.details == [
            "tables": [["table": "messages", "missingFields": ["received_at"], "required": true]],
        ])
        #expect(error?.message.contains("updateTable") == false)
        #expect(await sdk.initialized == false)
        #expect(service.posts().isEmpty)
    }

    @Test func draftsAgainOnTheSlotAsItIsWhenAnotherDraftChangedItFirstAndAddsNothingTwice() async throws {
        let service = FakeService(
            SlotState(sv: 3, tables: [FakeTable(table: "messages", fields: ["message_id", "received_at", "subject"])]),
            raced: true)
        let sdk = try base(service).build()
        #expect(try await sdk.initialize() == InitResult(pending: nil))
        // The first draft was outdated; read again, the slot had the table: nothing more sent.
        #expect(service.posts().count == 1)
        _ = try await sdk.write([Note(text: "hello")])
        #expect(service.posts()[1].body?["sv"] == 4)
    }

    @Test func givesUpAfterDraftsOutdatedAgainAndAgain() async throws {
        let service = FakeService(
            SlotState(sv: 3, tables: [FakeTable(table: "messages", fields: ["message_id", "received_at", "subject"])]))
        let outdated = FakeHTTP { req in
            if req.method == "POST" && req.path == "/v1/drafts" {
                return reply(409, #"{"error":{"code":"draft_outdated","reason":"base_version","message":"x"}}"#)
            }
            return service.respond(req)
        }
        let sdk = try base(service).setBaseUrl("https://\(outdated.host)").setSession(outdated.session).build()
        let error = await caught { try await sdk.initialize() }
        #expect(error?.code == "draft_outdated")
        #expect(error?.status == 409)
        #expect(outdated.posts().filter { $0.path == "/v1/drafts" }.count == 3)
        #expect(await sdk.initialized == false)
    }

    @Test func whenAddingWaitsForTheUserWritesTheOtherTablesNotThoseAndDoesNotSendItAgain() async throws {
        let service = FakeService(
            SlotState(sv: 3, tables: [
                FakeTable(table: "messages", fields: ["message_id", "received_at"]),
                FakeTable(table: "notes", fields: ["text"]),
            ]),
            growOutcome: "pending")
        let sdk = try base(service).build()
        let waiting = PendingDraft(draft: "dr_2", tables: ["messages"])
        #expect(try await sdk.initialize() == InitResult(pending: waiting))
        #expect(await sdk.initialized)
        #expect(await sdk.pending == waiting)
        let error = await caught { _ = try await sdk.write([MailMessage(id: "m1", subject: "Hi")]) }
        #expect(error?.code == "schema_pending")
        #expect(error?.details == ["draft": "dr_2", "table": "messages"])
        _ = try await sdk.write([Note(text: "hello")])
        // Asked again: still waiting, and the draft is not sent again (it would replace the one the
        // user is asked about).
        #expect(try await sdk.initialize() == InitResult(pending: waiting))
        #expect(service.posts().filter { $0.path == "/v1/drafts" }.count == 1)
        // The user confirmed it.
        service.change {
            $0!.sv = 4
            $0!.tables[0].fields.append("subject")
        }
        #expect(try await sdk.initialize() == InitResult(pending: nil))
        #expect(await sdk.pending == nil)
        _ = try await sdk.write([MailMessage(id: "m1", subject: "Hi")])
    }

    @Test func stopsWhenCreatingWaitsForTheUsersConfirmation() async throws {
        let sdk = try base(FakeService(nil, draftOutcome: "pending")).build()
        let error = await caught { try await sdk.initialize() }
        #expect(error?.code == "schema_pending")
        #expect(error?.details == ["draft": "dr_1"])
        #expect(await sdk.initialized == false)
    }

    @Test func staysUninitializedWhenTheCredentialIsRefusedAndCanTryAgain() async throws {
        let sdk = try base(FakeService(mailState(), statuses: [401])).build()
        let error = await caught { try await sdk.initialize() }
        #expect(error?.code == "unauthenticated")
        #expect(error?.status == 401)
        #expect(await sdk.initialized == false)
        try await sdk.initialize()
        #expect(await sdk.initialized)
    }

    @Test func refusesAnUnusableSchemaSendingNoDraft() async throws {
        var renamed = messages
        renamed.name = "Messages"
        let cases: [@Sendable (SchemaBuilder) throws -> SchemaBuilder] = [
            { try $0.addTable(messages) },
            { try $0.addSlot("mail", timezone: "UTC") },
            { try $0.addSlot("mail", timezone: "UTC").addSlot("other", timezone: "UTC") },
            { [renamed] in try $0.addSlot("mail", timezone: "UTC").addTable(messages).addTable(renamed) },
            { _ in SchemaBuilder() },
            { _ in
                var labelled = messages
                labelled.labels = ["en US": "Messages"]
                return try SchemaBuilder().addSlot("mail", timezone: "UTC").addTable(labelled)
            },
            { _ in
                var empty = messages
                var device = CommonFields.device
                device.labels = ["en": " "]
                empty.fields = [device]
                return try SchemaBuilder().addSlot("mail", timezone: "UTC").addTable(empty)
            },
        ]
        for define in cases {
            ConnectorClient.reset()
            let service = FakeService(nil)
            #expect(await caught { try await base(service, provider: SchemaOf(define: define)).build().initialize() }?.code
                == "invalid_schema")
            #expect(service.posts().isEmpty)
        }
    }

    // write

    @Test func refusesBeforeInitialize() async throws {
        let sdk = try base(FakeService(mailState())).build()
        #expect(await caught { _ = try await sdk.write([Note(text: "hi")]) }?.code == "not_initialized")
    }

    @Test func writesRecordsByTableAsInsertsWithTheSlotsVersionAndTheManifestIdAsTask() async throws {
        let service = FakeService(mailState())
        let sdk = try base(service).build()
        try await sdk.initialize()
        let result = try await sdk.write([
            MailMessage(id: "m1", subject: "Hello"), Note(text: "checked"),
            MailMessage(id: "m1", subject: "Hello again"),
        ])
        let posts = service.posts()
        let ops = ["Hello", "Hello again"].map {
            #"{"intent":"insert","table":"mail.messages","set":{"message_id":"m1","received_at":"2026-11-18T09:00:00+08:00[Asia/Shanghai]","subject":"\#($0)"}}"#
        }
        #expect(posts[0].body == object(#"{"sv":3,"ops":[\#(ops.joined(separator: ","))]}"#))
        #expect(posts[1].body == object(#"{"sv":3,"ops":[{"intent":"insert","table":"mail.notes","set":{"text":"checked"}}]}"#))
        #expect(posts[0].headers["x-task-id"] == "com.example.mail")
        #expect(result == WriteResult(records: 3, created: 3, replayed: 0, pending: 0))
    }

    @Test func splitsLargeWritesEachUnderItsOwnKeyDerivedFromTheGivenOne() async throws {
        let service = FakeService(mailState())
        let sdk = try base(service).build()
        try await sdk.initialize()
        _ = try await sdk.write(notes(250), key: "sync-7", task: "整理账单")
        let posts = service.posts()
        #expect(posts.map { $0.headers["idempotency-key"] } == ["sync-7.notes.0", "sync-7.notes.1", "sync-7.notes.2"])
        #expect(posts.map { $0.body?["ops"]?.arrayValue?.count } == [100, 100, 50])
        #expect(posts[0].headers["x-task-id"] == "整理账单")
    }

    @Test func countsAWriteSentAgainUnderTheSameKeyAsReplayedNotCreated() async throws {
        let sdk = try base(FakeService(mailState())).build()
        try await sdk.initialize()
        #expect(try await sdk.write(notes(150), key: "k") == WriteResult(records: 150, created: 150))
        #expect(try await sdk.write(notes(150), key: "k") == WriteResult(records: 150, replayed: 150))
    }

    @Test func refusesATableNotDeclaredABadTaskAndAKeyTooLongForALaterPartSendingNothing() async throws {
        struct Lap: SlotRecord {
            func table() -> String { "laps" }
            func fields() -> [String: JSONValue] { [:] }
        }
        let service = FakeService(mailState())
        let sdk = try base(service).build()
        try await sdk.initialize()
        #expect(await caught { _ = try await sdk.write([Lap()]) }?.code == "unknown_table")
        #expect(await caught { _ = try await sdk.write([Note(text: "x")], task: " padded ") }?.code == "invalid_argument")
        // `<key>.notes.0` is 256 characters, `<key>.notes.10` is 257.
        #expect(await caught { _ = try await sdk.write(notes(1100), key: String(repeating: "k", count: 248)) }?.code
            == "invalid_argument")
        #expect(service.posts().isEmpty)
    }

    @Test func tellsOtherRecordsUnderAKeyAlreadyUsedApartWithWhatHadBeenApplied() async throws {
        let service = FakeService(mailState())
        let sdk = try base(service).build()
        try await sdk.initialize()
        _ = try await sdk.write(notes(150), key: "P")
        let error = await caught { _ = try await sdk.write(notes(150) + notes(10, "new"), key: "P") }
        #expect(error?.code == "key_reused")
        #expect(error?.status == 400)
        #expect(error?.written == WriteResult(records: 160, created: 0, replayed: 100, pending: 0))
        #expect(error?.message.contains("write 2 of 2") == true)
        #expect(service.posts().count == 4)
    }

    @Test func givesWhatHadBeenAppliedWithAnyErrorOnceSendingHasStarted() async throws {
        let sdk = try base(FakeService(mailState(), statuses: [200, 200, 200, 200, 401])).build()
        try await sdk.initialize()
        let error = await caught { _ = try await sdk.write(notes(150)) }
        #expect(error?.code == "unauthenticated")
        #expect(error?.status == 401)
        #expect(error?.written == WriteResult(records: 150, created: 100, replayed: 0, pending: 0))
    }

    @Test func sendsNumbersBooleansNullArraysAndObjects() async throws {
        let service = FakeService(mailState())
        let sdk = try base(service).build()
        try await sdk.initialize()
        _ = try await sdk.write([Note(text: "x", extra: [
            "n": 5, "d": 1.5, "b": true, "z": nil, "l": [1, "a"], "m": ["k": "v"],
        ])])
        let set = service.posts()[0].body?["ops"]?.arrayValue?[0]["set"]
        #expect(set == object(#"{"text":"x","n":5,"d":1.5,"b":true,"z":null,"l":[1,"a"],"m":{"k":"v"}}"#))
    }

    @Test func refusesARecordHoldingNaNOrAnInfinityBeforeSendingAnythingNamingIt() async throws {
        let service = FakeService(mailState())
        let sdk = try base(service).build()
        try await sdk.initialize()
        for value in [Double.nan, .infinity, -.infinity] {
            let bad: [[String: JSONValue]] = [
                ["n": .double(value)], ["l": [1, .double(value)]], ["m": ["value": .double(value)]],
            ]
            for extra in bad {
                let error = await caught {
                    _ = try await sdk.write([Note(text: "fine"), Note(text: "bad", extra: extra)], key: "k")
                }
                #expect(error?.code == "invalid_argument")
                #expect(error?.status == nil)
                #expect(error?.details == ["table": "notes", "record": 1])
            }
        }
        #expect(service.posts().isEmpty)
    }

    // writes by source key

    @Test func declaresTheKeyInTheDraftThatCreatesTheSlot() async throws {
        let service = FakeService(nil)
        try await base(service, provider: MailProvider(tables: [rides])).build().initialize()
        let tables = service.posts()[0].body?["document"]?["tables"]?.arrayValue
        #expect(tables?[0]["external_key"] == ["origin", "ride_id"])
    }

    @Test func writesEachRecordByItsKeyAsUpdateTheKeyFieldsOutOfSet() async throws {
        let service = FakeService(ridesState())
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        _ = try await sdk.write([Ride(id: "r-1", fare: 12), Note(text: "synced")])
        let posts = service.posts()
        #expect(posts[0].body == object(#"""
            {"sv":2,"ops":[{"intent":"update","table":"mail.rides",
              "external_key":{"origin":"app","ride_id":"r-1"},"set":{"fare":12}}]}
            """#))
        // A table without a key is written as before.
        #expect(posts[1].body?["ops"]?.arrayValue?[0]["intent"] == "insert")
        #expect(posts[1].body?["ops"]?.arrayValue?[0]["table"] == "mail.notes")
    }

    @Test func countsEachRecordByHowItEnded() async throws {
        let id = { (ride: String) -> JSONValue in ["origin": "app", "ride_id": .string(ride)] }
        let service = FakeService(ridesState(), byKey: [id("r-4"): "pending", id("r-5"): "skipped"])
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        let first = try await sdk.write([Ride(id: "r-1", fare: 10), Ride(id: "r-2", fare: 20), Ride(id: "r-3", fare: 30)])
        #expect(first == WriteResult(records: 3, created: 3))
        let again = try await sdk.write([
            Ride(id: "r-1", fare: 10), Ride(id: "r-2", fare: 21), Ride(id: "r-3", fare: 30),
            Ride(id: "r-4", fare: 40), Ride(id: "r-5", fare: 50), Note(text: "not keyed"),
        ])
        #expect(again == WriteResult(
            records: 6, created: 1, updated: 1, unchanged: 2, awaiting: 1, skipped: 1, pending: 1))
    }

    @Test func refusesARecordWithoutAKeyFieldOrWithItNullSendingNothing() async throws {
        struct NoId: SlotRecord {
            func table() -> String { "rides" }
            func fields() -> [String: JSONValue] { ["origin": "app", "fare": 1] }
        }
        let service = FakeService(ridesState())
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        let missing = await caught { _ = try await sdk.write([Ride(id: "r-1", fare: 1), NoId()]) }
        #expect(missing?.code == "invalid_argument")
        #expect(missing?.details == ["table": "rides", "record": 1, "field": "ride_id"])
        let null = await caught { _ = try await sdk.write([Ride(id: "r-1", fare: 1, extra: ["origin": nil])]) }
        #expect(null?.code == "invalid_argument")
        #expect(null?.details == ["table": "rides", "record": 0, "field": "origin"])
        #expect(service.posts().isEmpty)
    }

    @Test func refusesTwoRecordsWithTheSameKeyInOneCallEvenInDifferentPartsSendingNothing() async throws {
        let service = FakeService(ridesState())
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        var many: [any SlotRecord] = (0..<150).map { Ride(id: "r-\($0)", fare: $0) }
        // The same key in another normalization form: the service compares text after NFC.
        many += [Ride(id: "caf\u{00e9}", fare: 1), Ride(id: "cafe\u{0301}", fare: 2)]
        let error = await caught { _ = try await sdk.write(many) }
        #expect(error?.code == "invalid_argument")
        #expect(error?.details == ["table": "rides", "records": [150, 151]])
        let twice = await caught { _ = try await sdk.write([Ride(id: "r-1", fare: 1), Ride(id: "r-1", fare: 2)]) }
        #expect(twice?.details?["records"] == [0, 1])
        #expect(service.posts().isEmpty)
    }

    @Test func refusesARecordWithOnlyItsKeyFieldsNamingItSendingNothing() async throws {
        struct KeyOnly: SlotRecord {
            var extra: [String: JSONValue] = [:]
            func table() -> String { "rides" }
            func fields() -> [String: JSONValue] {
                (["origin": "app", "ride_id": "r-9"] as [String: JSONValue]).merging(extra) { _, new in new }
            }
        }
        let service = FakeService(ridesState())
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        let error = await caught { _ = try await sdk.write([Ride(id: "r-1", fare: 1), Note(text: "n"), KeyOnly()]) }
        #expect(error?.code == "invalid_argument")
        #expect(error?.status == nil)
        #expect(error?.details == ["table": "rides", "record": 2])
        #expect(error?.message
            == "record 2 (table rides) has only its source key fields: give at least one other field to write")
        #expect(service.posts().isEmpty)
        // A field set to null is a value to write.
        #expect(try await sdk.write([KeyOnly(extra: ["fare": nil])]) == WriteResult(records: 1, created: 1))
    }

    @Test func namesTheCallersRecordWhenTheServiceRefusesAnOpOfALaterPart() async throws {
        let service = FakeService(ridesState(), invalid: -1)
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        // Notes between the rides: a ride's index in the call is not its index in its part.
        var records: [any SlotRecord] = []
        for i in 0..<150 { records += [Ride(id: "r-\(i)", fare: i), Note(text: "note \(i)")] }
        // Ride 130 is op 30 of the second part of rides, and record 260 of the call.
        records[260] = Ride(id: "r-130", fare: -1)
        let error = await caught { _ = try await sdk.write(records) }
        #expect(error?.code == "validation_failed")
        #expect(error?.status == 422)
        #expect(error?.records == [260])
        #expect(error?.details?["details"] == [["op": 30, "table": "mail.rides", "field": "fare", "code": "type_mismatch"]])
        #expect(error?.written == WriteResult(records: 300, created: 100))
        #expect(error?.message.contains("write 2 of 4; record 260") == true)
        #expect(service.posts().count == 2)
    }

    @Test func refusesAtInitializeASlotWhoseTableHasAnotherKeyOrAKeyWhenNoneIsDeclared() async throws {
        var other = ridesState()
        other.tables[0].externalKey = ["ride_id"]
        let a = try base(FakeService(other), provider: MailProvider(tables: [rides, notes])).build()
        let error = await caught { try await a.initialize() }
        #expect(error?.code == "schema_mismatch")
        #expect(error?.details == ["tables": [
            ["table": "rides", "externalKey": ["declared": ["origin", "ride_id"], "slot": ["ride_id"]]],
        ]])

        ConnectorClient.reset()
        var unkeyed = rides
        unkeyed.externalKey = nil
        let b = try base(FakeService(ridesState()), provider: MailProvider(tables: [unkeyed, notes])).build()
        #expect(await caught { try await b.initialize() }?.details == ["tables": [
            ["table": "rides", "externalKey": ["declared": nil, "slot": ["origin", "ride_id"]]],
        ]])

        // The same fields in another order are the same key.
        ConnectorClient.reset()
        var reordered = rides
        reordered.externalKey = ["ride_id", "origin"]
        let c = try base(FakeService(ridesState()), provider: MailProvider(tables: [reordered, notes])).build()
        #expect(try await c.initialize() == InitResult(pending: nil))
        #expect(await c.initialized)
    }

    // revokes by source key

    @Test func revokesBySourceKeyGroupedByTableAtMost100ToAWriteWithTheSlotsVersion() async throws {
        let keyedNotes = TableDefinition(
            name: "notes", description: "Notes keyed by their text", time: .none,
            fields: [FieldDefinition("text", .text, "The note")], externalKey: ["text"])
        var state = ridesState()
        state.tables[1] = FakeTable(table: "notes", fields: ["text"], externalKey: ["text"])
        let service = FakeService(state)
        let sdk = try base(service, provider: MailProvider(tables: [rides, keyedNotes])).build()
        try await sdk.initialize()
        // Other fields are ignored; the key fields go in the key's order.
        let gone: [any SlotRecord] = (0..<150).map { Ride(id: "r-\($0)", fare: $0, extra: ["note": "ignored"]) }
        _ = try await sdk.revoke(gone + [Note(text: "old", extra: ["extra": 1])], key: "del-1", task: "清理")
        let posts = service.posts()
        #expect(posts.map { $0.headers["idempotency-key"] }
            == ["del-1.revoke.rides.0", "del-1.revoke.rides.1", "del-1.revoke.notes.0"])
        #expect(posts.map { $0.body?["ops"]?.arrayValue?.count } == [100, 50, 1])
        #expect(posts.map { $0.headers["x-task-id"] } == ["清理", "清理", "清理"])
        #expect(posts[0].body?["sv"] == 2)
        #expect(posts[0].body?["ops"]?.arrayValue?[0]
            == object(#"{"intent":"revoke","table":"mail.rides","external_key":{"origin":"app","ride_id":"r-0"}}"#))
        #expect(posts[2].body
            == object(#"{"sv":2,"ops":[{"intent":"revoke","table":"mail.notes","external_key":{"text":"old"}}]}"#))
    }

    @Test func revokeWithoutAKeySendsANewIdempotencyKeyEachCallAndTheManifestIdAsTask() async throws {
        let service = FakeService(ridesState())
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        _ = try await sdk.revoke([Ride(id: "r-1", fare: 1)])
        _ = try await sdk.revoke([Ride(id: "r-1", fare: 1)])
        let posts = service.posts()
        #expect(posts[0].headers["idempotency-key"] != posts[1].headers["idempotency-key"])
        #expect(posts[0].headers["x-task-id"] == "com.example.mail")
    }

    @Test func countsEachRevokeOnceRevokedAbsentOrReplayed() async throws {
        let sdk = try base(FakeService(ridesState()), provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        _ = try await sdk.write([Ride(id: "r-1", fare: 10), Ride(id: "r-2", fare: 20)])
        let gone = [Ride(id: "r-1", fare: 0), Ride(id: "r-2", fare: 0), Ride(id: "r-3", fare: 0)]
        #expect(try await sdk.revoke(gone, key: "d") == RevokeResult(records: 3, revoked: 2, absent: 1))
        #expect(try await sdk.revoke(gone, key: "d") == RevokeResult(records: 3, replayed: 3))
        // Already revoked: absent.
        #expect(try await sdk.revoke([Ride(id: "r-1", fare: 0)]) == RevokeResult(records: 1, absent: 1))
        // Replayed parts count all their ops, the others as the service answered.
        let many = (0..<150).map { Ride(id: "x-\($0)", fare: 0) }
        _ = try await sdk.revoke(Array(many.prefix(100)), key: "m")
        #expect(try await sdk.revoke(many, key: "m") == RevokeResult(records: 150, absent: 50, replayed: 100))
    }

    @Test func countsAReceiptWithoutRevokedAsAllAbsent() async throws {
        let service = FakeService(ridesState(), changes: ["/v1/writes": { body in
            guard var summary = body["external_key_summary"]?.objectValue else { return body }
            summary["revoked"] = nil
            var o = body.objectValue!
            o["external_key_summary"] = .object(summary)
            return .object(o)
        }])
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        _ = try await sdk.write([Ride(id: "r-1", fare: 10)])
        #expect(try await sdk.revoke([Ride(id: "r-1", fare: 0)]) == RevokeResult(records: 1, absent: 1))
    }

    @Test func revokeRefusesBeforeInitializeATableNotDeclaredAndATableWithoutASourceKeySendingNothing()
        async throws
    {
        struct Lap: SlotRecord {
            func table() -> String { "laps" }
            func fields() -> [String: JSONValue] { [:] }
        }
        let service = FakeService(ridesState())
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        #expect(await caught { _ = try await sdk.revoke([Ride(id: "r-1", fare: 1)]) }?.code == "not_initialized")
        try await sdk.initialize()
        #expect(await caught { _ = try await sdk.revoke([Ride(id: "r-1", fare: 1), Lap()]) }?.code == "unknown_table")
        let unkeyed = await caught { _ = try await sdk.revoke([Ride(id: "r-1", fare: 1), Note(text: "hi")]) }
        #expect(unkeyed?.code == "invalid_argument")
        #expect(unkeyed?.details == ["table": "notes", "record": 1])
        #expect(await caught { _ = try await sdk.revoke([Ride(id: "r-1", fare: 1)], task: " padded ") }?.code
            == "invalid_argument")
        // `<key>.revoke.rides.0` is 257 characters.
        #expect(await caught {
            _ = try await sdk.revoke([Ride(id: "r-1", fare: 1)], key: String(repeating: "k", count: 242))
        }?.code == "invalid_argument")
        #expect(service.posts().isEmpty)
    }

    @Test func revokeRefusesARecordWithoutAKeyFieldOrWithItNullSendingNothing() async throws {
        struct NoId: SlotRecord {
            func table() -> String { "rides" }
            func fields() -> [String: JSONValue] { ["origin": "app"] }
        }
        let service = FakeService(ridesState())
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        let missing = await caught { _ = try await sdk.revoke([Ride(id: "r-1", fare: 1), NoId()]) }
        #expect(missing?.code == "invalid_argument")
        #expect(missing?.details == ["table": "rides", "record": 1, "field": "ride_id"])
        let null = await caught { _ = try await sdk.revoke([Ride(id: "r-1", fare: 1, extra: ["origin": nil])]) }
        #expect(null?.code == "invalid_argument")
        #expect(null?.details == ["table": "rides", "record": 0, "field": "origin"])
        #expect(service.posts().isEmpty)
    }

    @Test func revokeNamesTheCallersRecordWhenTheServiceRefusesAnOpOfALaterPart() async throws {
        let service = FakeService(ridesState(), refuseRevokeOp: 10)
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        let error = await caught { _ = try await sdk.revoke((0..<150).map { Ride(id: "r-\($0)", fare: 0) }) }
        // Part 1 has records 0–99: its op 10 is record 10, refused at once.
        #expect(error?.code == "invalid_argument")
        #expect(error?.records == [10])
        #expect(error?.written == WriteResult(records: 150))
        #expect(error?.message.hasSuffix("(write 1 of 2; record 10)") == true)
    }

    @Test func revokeGivesTheRecordsGivenWithAnyErrorOnceSendingHasStarted() async throws {
        let sdk = try base(
            FakeService(ridesState(), statuses: [200, 200, 200, 200, 401]),
            provider: MailProvider(tables: [rides, notes])
        ).build()
        try await sdk.initialize()
        let error = await caught { _ = try await sdk.revoke((0..<150).map { Ride(id: "r-\($0)", fare: 0) }) }
        #expect(error?.code == "unauthenticated")
        #expect(error?.status == 401)
        #expect(error?.written == WriteResult(records: 150))
    }

    // answers from a later service

    @Test func aFieldItDoesNotKnowANewStatusNoPendingListWriteGoesOn() async throws {
        let service = FakeService(mailState(), changes: ["/v1/writes": { body in
            var o = body.objectValue!
            o["pending"] = nil
            o["status"] = "partially_saved"
            o["receipt_version"] = 2
            return .object(o)
        }])
        let sdk = try base(service).build()
        try await sdk.initialize()
        #expect(try await sdk.write([Note(text: "a")]) == WriteResult(records: 1, created: 1))
    }

    @Test func anAnswerToAWriteBySourceKeyWithoutExternalKeySummaryIsABadReply() async throws {
        let stripped = FakeService(ridesState(), changes: ["/v1/writes": { body in
            var o = body.objectValue!
            o["external_key_summary"] = nil
            return .object(o)
        }])
        let sdk = try base(stripped, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        let error = await caught { _ = try await sdk.write([Ride(id: "r-1", fare: 1)]) }
        #expect(error?.code == "bad_reply")
        #expect(error?.message.hasPrefix("the write answer has no external_key_summary") == true)
        #expect(await caught { _ = try await sdk.revoke([Ride(id: "r-1", fare: 0)]) }?.code == "bad_reply")
        // A table without a source key needs none.
        #expect(try await sdk.write([Note(text: "n")]) == WriteResult(records: 1, created: 1))
    }

    @Test(arguments: [
        ["created": 1, "updated": 0, "pending": 0, "skipped": 0],
        ["created": "1", "updated": 0, "unchanged": 0, "pending": 0, "skipped": 0],
        ["created": 1.5, "updated": 0, "unchanged": 0, "pending": 0, "skipped": 0],
        ["created": -1, "updated": 0, "unchanged": 0, "pending": 0, "skipped": 0],
    ] as [JSONValue])
    func aSummaryWithoutOneOfItsCountsOrWithOneNotAWholeNumberIsABadReply(summary: JSONValue) async throws {
        let service = FakeService(ridesState(), changes: ["/v1/writes": { body in
            var o = body.objectValue!
            o["external_key_summary"] = summary
            return .object(o)
        }])
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        #expect(await caught { _ = try await sdk.write([Ride(id: "r-1", fare: 1)]) }?.code == "bad_reply")
    }

    @Test func aSummaryWithACountItDoesNotKnowWriteGoesOnCountingTheOthers() async throws {
        let service = FakeService(ridesState(), changes: ["/v1/writes": { body in
            var o = body.objectValue!
            o["external_key_summary"] = [
                "created": 1, "updated": 1, "unchanged": 0, "pending": 0, "skipped": 0, "moved": 1,
            ]
            return .object(o)
        }])
        let sdk = try base(service, provider: MailProvider(tables: [rides, notes])).build()
        try await sdk.initialize()
        let r = try await sdk.write([Ride(id: "r-1", fare: 1), Ride(id: "r-2", fare: 2), Ride(id: "r-3", fare: 3)])
        #expect(r == WriteResult(records: 3, created: 1, updated: 1))
    }

    @Test func aCatalogWithoutSlotIdTimezoneOrKindAndWithFieldsItDoesNotKnowInitializeGoesOn() async throws {
        let strip = { @Sendable (t: JSONValue) -> JSONValue in
            var o = t.objectValue!
            o["kind"] = nil
            o["row_count"] = 3
            return .object(o)
        }
        let service = FakeService(mailState(), changes: [
            "/v1/slots/mail": { body in
                var o = body.objectValue!
                o["slots"] = .array(body["slots"]!.arrayValue!.map { s in
                    var slot = s.objectValue!
                    slot["slot_id"] = nil
                    slot["timezone"] = nil
                    slot["tables"] = .array(s["tables"]!.arrayValue!.map(strip))
                    slot["owner"] = "u_x"
                    return .object(slot)
                })
                return .object(o)
            },
            "/v1/slots/mail/tables": { body in
                var o = body.objectValue!
                o["tables"] = .array(body["tables"]!.arrayValue!.map(strip))
                return .object(o)
            },
        ])
        let sdk = try base(service).build()
        try await sdk.initialize()
        #expect(await sdk.initialized)
    }

    @Test(arguments: ["queued", nil] as [JSONValue])
    func aDraftAnswerWhoseOutcomeIsNeitherAppliedNorPendingIsABadReply(outcome: JSONValue) async throws {
        let service = FakeService(nil, changes: ["/v1/drafts": { body in
            var o = body.objectValue!
            o["outcome"] = outcome
            return .object(o)
        }])
        let error = await caught { try await base(service).build().initialize() }
        #expect(error?.code == "bad_reply")
        #expect(error?.message == "the draft answer has no draft or outcome")
    }

    @Test func aDraftAddingToTheSlotWithAnOutcomeItDoesNotKnowIsABadReplyNotAWaitingDraft() async throws {
        let state = SlotState(sv: 3, tables: [
            FakeTable(table: "messages", fields: ["message_id", "received_at", "subject"]),
        ])
        let service = FakeService(state, changes: ["/v1/drafts": { body in
            var o = body.objectValue!
            o["outcome"] = "queued"
            return .object(o)
        }])
        let sdk = try base(service).build()
        #expect(await caught { try await sdk.initialize() }?.code == "bad_reply")
        #expect(await sdk.pending == nil)
        #expect(await sdk.initialized == false)
    }
}

// Rides from an app: a timeless table keyed by (origin, ride_id).
private let rides = TableDefinition(
    name: "rides",
    description: "One ride taken",
    time: .none,
    fields: [
        FieldDefinition("origin", .text, "The app", required: true),
        FieldDefinition("ride_id", .text, "The ride's ID there", required: true),
        FieldDefinition("fare", .integer, "What it cost"),
    ],
    externalKey: ["origin", "ride_id"])

private struct Ride: SlotRecord {
    let id: String
    let fare: Int
    var extra: [String: JSONValue] = [:]
    func table() -> String { "rides" }
    func fields() -> [String: JSONValue] {
        (["origin": "app", "ride_id": .string(id), "fare": .int(fare)] as [String: JSONValue])
            .merging(extra) { _, new in new }
    }
}

private func ridesState() -> SlotState {
    SlotState(sv: 2, tables: [
        FakeTable(table: "rides", fields: ["origin", "ride_id", "fare"], externalKey: ["origin", "ride_id"]),
        FakeTable(table: "notes", fields: ["text"]),
    ])
}
