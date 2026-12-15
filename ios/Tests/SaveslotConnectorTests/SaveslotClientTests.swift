// The internal HTTP client against a fake service: as connector-ts's saveslot-client.test.ts.

import Foundation
import Testing
@testable import SaveslotConnector

private let credential = "sk_conn_fictional"

private func slotJSON(_ slot: String, _ tables: [String] = ["messages"], withZone: Bool = true) -> String {
    let listed = tables.map { #"{"table":"\#($0)","kind":"base","description":""}"# }.joined(separator: ",")
    return #"{"slot":"\#(slot)","slot_id":"sl_\#(slot)","sv":2,"#
        + (withZone ? #""timezone":"Asia/Shanghai","# : "")
        + #""tables":[\#(listed)]}"#
}

private let saved = #"{"status":"saved","sv":2,"seq":7,"ops":[],"pending":[]}"#

/// Collects the waits between tries.
private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Duration] = []
    var all: [Duration] { lock.withLock { list } }
    func add(_ d: Duration) { lock.withLock { list.append(d) } }
}

/// Answers from `answers` first, then from `route`.
private final class Fake: @unchecked Sendable {
    let http: FakeHTTP
    let waits = Waits()
    let client: SaveslotClient

    init(
        _ route: @escaping @Sendable (Seen) -> Answer,
        answers: [Answer] = [],
        credential: String = credential,
        headers: [String: String] = [:]
    ) throws {
        let queue = Queue(answers)
        http = FakeHTTP { queue.next() ?? route($0) }
        let waits = waits
        client = try SaveslotClient(
            baseURL: "https://\(http.host)/base",
            credential: credential,
            session: http.session,
            sleep: { waits.add($0) },
            headers: headers)
    }
}

final class Queue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T]
    init(_ items: [T]) { self.items = items }
    func next() -> T? { lock.withLock { items.isEmpty ? nil : items.removeFirst() } }
}

func caught(_ f: () async throws -> Void) async -> SaveslotError? {
    do {
        try await f()
        return nil
    } catch let e as SaveslotError {
        return e
    } catch {
        Issue.record("not a SaveslotError: \(error)")
        return nil
    }
}

func object(_ text: String) -> JSONValue { try! JSONValue.parse(Data(text.utf8)) }

/// The `tables` query parameter of a catalog request, decoded.
func askedTables(_ path: String) -> [String] {
    let query = path.split(separator: "tables=", maxSplits: 1).last.map(String.init) ?? ""
    return (query.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? query)
        .split(separator: ",").map(String.init)
}

@Suite struct SaveslotClientTests {
    @Test func readsOneSlotOverEveryPageUnderTheBasePathWithTheCredential() async throws {
        let page = { (tables: [String], next: String?) in
            reply(200, #"{"level":"list","total":1,"slots":[\#(slotJSON("mail", tables))]"#
                + (next.map { #","next_cursor":"\#($0)""# } ?? "") + "}")
        }
        let fake = try Fake({ _ in reply(500) }, answers: [page(["a", "b"], "c2"), page(["c"], nil)])
        let slot = try await fake.client.getSlot("mail")
        #expect(slot?.tables.map(\.table) == ["a", "b", "c"])
        #expect(slot?.timezone == "Asia/Shanghai")
        #expect(fake.http.seen.map(\.path) == ["/base/v1/slots/mail", "/base/v1/slots/mail?cursor=c2"])
        #expect(fake.http.seen[0].headers["authorization"] == "Bearer \(credential)")
    }

    @Test func aSlotTheCredentialCannotSeeIsNilOneWithNoTimeZoneIsReadOneWithNoVersionIsABadReply()
        async throws
    {
        let missing = try Fake({ _ in reply(404, #"{"error":{"code":"not_found"}}"#) })
        #expect(try await missing.client.getSlot("mail") == nil)
        // The SDK does not use the time zone: a service without it is still read.
        let zoneless = try Fake({ _ in
            reply(200, #"{"level":"list","total":1,"slots":[\#(slotJSON("mail", withZone: false))]}"#)
        })
        let slot = try await zoneless.client.getSlot("mail")
        #expect(slot?.slot == "mail")
        #expect(slot?.timezone == "")
        // The version is sent back with every write: without it the SDK cannot work.
        let noVersion = slotJSON("mail").replacingOccurrences(of: #""sv":2,"#, with: "")
        let bad = try Fake({ _ in reply(200, #"{"level":"list","total":1,"slots":[\#(noVersion)]}"#) })
        #expect(await caught { _ = try await bad.client.getSlot("mail") }?.code == "bad_reply")
    }

    @Test func readsTablesTenAtATime() async throws {
        let names = (0..<12).map { "t\($0)" }
        let fake = try Fake({ req in
            let listed = askedTables(req.path).map {
                #"{"table":"\#($0)","slot":"mail","sv":2,"kind":"base","fields":[{"name":"message_id"}]}"#
            }
            return reply(200, #"{"level":"table","tables":[\#(listed.joined(separator: ","))]}"#)
        })
        let tables = try await fake.client.getTables("mail", names)
        #expect(tables.count == 12)
        #expect(tables[0] == TableInfo(slot: "mail", table: "t0", sv: 2, kind: "base", fields: ["message_id"]))
        #expect(fake.http.seen.count == 2)
    }

    @Test func writesWithAnIdempotencyKeyAndATask() async throws {
        let fake = try Fake({ _ in reply(200, saved) })
        let request = object(#"{"sv":2,"ops":[{"intent":"insert","table":"mail.messages","set":{}}]}"#)
        let receipt = try await fake.client.write(request, WriteOptions(idempotencyKey: "k1", task: "mail-sync"))
        #expect(receipt.status == "saved")
        #expect(fake.http.seen[0].body == request)
        #expect(fake.http.seen[0].headers["idempotency-key"] == "k1")
        #expect(fake.http.seen[0].headers["x-task-id"] == "mail-sync")
    }

    @Test(arguments: [
        #"{"sv":2,"ops":[],"pending":[]}"#, #"{"status":"partially_saved","pending":[]}"#, #"{"status":1}"#,
    ])
    func aWriteAnswerNeedsAStatusThatIsSavedOrPending(body: String) async throws {
        let fake = try Fake({ _ in reply(200, body) })
        let request = object(#"{"sv":2,"ops":[{"intent":"insert","table":"mail.messages","set":{}}]}"#)
        let error = await caught { _ = try await fake.client.write(request) }
        #expect(error?.code == "bad_reply")
        #expect(error?.message == "the write answer has no status")
    }

    @Test(arguments: ["saved", "pending"])
    func aWriteAnswerSavedOrPendingIsRead(status: String) async throws {
        let fake = try Fake({ _ in reply(200, #"{"status":"\#(status)","pending":[]}"#) })
        let request = object(#"{"sv":2,"ops":[{"intent":"insert","table":"mail.messages","set":{}}]}"#)
        #expect(try await fake.client.write(request).status == status)
    }

    @Test func theFirstAnswerToAWriteWithOpsBySourceKeyNeedsExternalKeySummaryAReplayedOneDoesNot()
        async throws
    {
        let keyed = object(
            #"{"sv":2,"ops":[{"intent":"update","table":"mail.rides","external_key":{"ride_id":"r-1"},"set":{"fare":1}}]}"#)
        let bare = try Fake({ _ in reply(200, saved) })
        let error = await caught { _ = try await bare.client.write(keyed) }
        #expect(error?.code == "bad_reply")
        #expect(error?.message == "the write answer has no external_key_summary")
        let summary = #""external_key_summary":{"created":1,"updated":0,"unchanged":0,"pending":0,"skipped":0}"#
        let counted = try Fake({ _ in reply(200, String(saved.dropLast()) + ",\(summary)}") })
        #expect(try await counted.client.write(keyed).summary?.count == 5)
        let replayed = try Fake({ _ in reply(200, String(saved.dropLast()) + #","replayed":true}"#) })
        #expect(try await replayed.client.write(keyed).replayed)
    }

    @Test(arguments: [#"{"draft":"dr_1"}"#, #"{"draft":"dr_1","outcome":"queued"}"#, #"{"outcome":"applied"}"#])
    func aDraftAnswerNeedsADraftAndAnOutcomeThatIsAppliedOrPending(body: String) async throws {
        let fake = try Fake({ _ in reply(200, body) })
        let error = await caught { _ = try await fake.client.submitDraft(["slot": "mail"]) }
        #expect(error?.code == "bad_reply")
        #expect(error?.message == "the draft answer has no draft or outcome")
    }

    @Test(arguments: ["applied", "pending"])
    func aDraftAnswerAppliedOrPendingIsRead(outcome: String) async throws {
        let fake = try Fake({ _ in reply(200, #"{"draft":"dr_1","outcome":"\#(outcome)"}"#) })
        #expect(try await fake.client.submitDraft(["slot": "mail"]).outcome == outcome)
    }

    @Test func sendsATaskInAnyUnicodeAndRefusesAKeyItCannotSendBeforeSending() async throws {
        let fake = try Fake({ _ in reply(200, saved) })
        let empty = object(#"{"ops":[]}"#)
        _ = try await fake.client.write(empty, WriteOptions(task: "整理账单 · 🧾"))
        #expect(fake.http.seen[0].headers["x-task-id"] == "整理账单 · 🧾")
        #expect(await caught { _ = try await fake.client.write(empty, WriteOptions(task: "a\nb")) }?.code
            == "invalid_argument")
        #expect(await caught {
            _ = try await fake.client.write(empty, WriteOptions(idempotencyKey: String(repeating: "k", count: 257)))
        }?.code == "invalid_argument")
        #expect(fake.http.seen.count == 1)
    }

    @Test func sendsHeaderValuesAsUTF8BytesOnTheWire() async throws {
        let server = try OneShotServer(
            answer: #"{"status":"saved","sv":2,"ops":[],"pending":[]}"#)
        let client = try SaveslotClient(
            baseURL: "http://127.0.0.1:\(server.port)", credential: credential,
            session: URLSession(configuration: .ephemeral))
        _ = try await client.write(object(#"{"ops":[]}"#), WriteOptions(task: "整理账单 · 🧾"))
        let head = String(decoding: server.head(), as: UTF8.self).lowercased()
        #expect(head.contains("x-task-id: 整理账单 · 🧾"), "\(head)")
    }

    @Test func anExtraHeaderThatCannotBeSentIsRefusedAtOnceNotTriedAgain() async throws {
        let fake = try Fake({ _ in reply(200, "{}") }, headers: ["x-trace": "a\r\nb"])
        #expect(await caught { _ = try await fake.client.getSlot("mail") }?.code == "invalid_argument")
        #expect(fake.http.seen.isEmpty)
    }

    @Test func aCredentialThatCannotBeSentIsAnInvalidArgumentWithNoCauseQuotingIt() async throws {
        let fake = try Fake({ _ in reply(200, "{}") }, credential: "slt_secret\nline2")
        let error = await caught { _ = try await fake.client.getSlot("mail") }
        #expect(error?.code == "invalid_argument")
        #expect(error?.details == ["header": "Authorization"])
        #expect(error?.cause == nil)
        #expect(error?.message.contains("secret") == false)
        #expect(fake.http.seen.isEmpty)
    }

    @Test func triesAgainAfter503AsRetryAfterSaysUnderTheSameKey() async throws {
        let fake = try Fake({ _ in reply(200, saved) }, answers: [reply(503, headers: ["Retry-After": "2"])])
        _ = try await fake.client.write(object(#"{"ops":[]}"#), WriteOptions(idempotencyKey: "k1"))
        #expect(fake.waits.all == [.seconds(2)])
        #expect(fake.http.seen.map { $0.headers["idempotency-key"] } == ["k1", "k1"])
    }

    @Test func waitsAtMostMaxWaitWhateverRetryAfterSays() async throws {
        let fake = try Fake({ _ in reply(200, saved) }, answers: [reply(429, headers: ["Retry-After": "86400"])])
        _ = try await fake.client.write(object(#"{"ops":[]}"#))
        #expect(fake.waits.all == [maxWait])
    }

    @Test func givesTheServicesErrorCodeAndNeverTheCredential() async throws {
        let fake = try Fake({ _ in
            reply(401, #"{"error":{"code":"unauthenticated","message":"the token is not valid"}}"#)
        })
        let error = await caught { _ = try await fake.client.getSlot("mail") }
        #expect(error?.code == "unauthenticated")
        #expect(error?.status == 401)
        #expect(error?.message.contains(credential) == false)
    }

    @Test func givesUpAsUnreachableAfterTheRetries() async throws {
        let fake = try Fake({ _ in .fail(URLError(.cannotConnectToHost)) })
        #expect(await caught { _ = try await fake.client.getSlot("mail") }?.code == "unreachable")
        #expect(fake.http.seen.count == 5)
    }

    @Test func refusesABadBaseURLAndAnEmptyCredential() async {
        #expect(await caught { _ = try SaveslotClient(baseURL: "not a url", credential: "x") }?.code
            == "invalid_config")
        #expect(await caught { _ = try SaveslotClient(baseURL: "https://saveslot.example.com", credential: "") }?.code
            == "invalid_config")
    }
}

/// A local HTTP server that answers one request with `answer`, and keeps the request's head.
private final class OneShotServer: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let done = DispatchSemaphore(value: 0)
    private var bytes: [UInt8] = []

    init(answer: String) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 1) == 0 else { throw URLError(.cannotConnectToHost) }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        port = UInt16(bigEndian: addr.sin_port)
        Thread.detachNewThread { [self] in
            let conn = accept(fd, nil, nil)
            var head: [UInt8] = []
            var byte: UInt8 = 0
            while read(conn, &byte, 1) == 1 {
                head.append(byte)
                if head.suffix(4) == [13, 10, 13, 10] { break }
            }
            bytes = head
            let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(answer.utf8.count)\r\nConnection: close\r\n\r\n\(answer)"
            _ = Array(response.utf8).withUnsafeBytes { write(conn, $0.baseAddress, $0.count) }
            close(conn)
            close(fd)
            done.signal()
        }
    }

    /// The request's head, once the server has answered.
    func head() -> [UInt8] {
        done.wait()
        return bytes
    }
}
