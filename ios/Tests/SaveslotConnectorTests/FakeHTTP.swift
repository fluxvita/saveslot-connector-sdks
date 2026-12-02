// A fake service behind URLSession: a URLProtocol that answers every request without the network.
// Each fake has its own host, so tests running at once do not see each other's requests.

import Foundation
@testable import SaveslotConnector

/// A request as the fake service saw it.
struct Seen: Sendable {
    let method: String
    /// The path and query, as sent (percent-encoded).
    let path: String
    /// Header names in lower case; values as the bytes on the wire, read as UTF-8.
    let headers: [String: String]
    let raw: Data?

    var body: JSONValue? { raw.flatMap { try? JSONValue.parse($0) } }
}

/// An answer of the fake service: a status, a JSON body and headers, or a failure to connect.
enum Answer: Sendable {
    case reply(Int, String?, [String: String])
    case fail(URLError)
}

func reply(_ status: Int, _ body: String? = nil, headers: [String: String] = [:]) -> Answer {
    .reply(status, body, headers)
}

/// The requests a fake saw, and its route.
final class FakeHTTP: @unchecked Sendable {
    let host = "s\(UUID().uuidString.lowercased().prefix(8)).saveslot.example.com"
    private let lock = NSLock()
    private var seenList: [Seen] = []
    private let route: @Sendable (Seen) -> Answer

    init(route: @escaping @Sendable (Seen) -> Answer) {
        self.route = route
        FakeProtocol.register(self)
    }

    var seen: [Seen] { lock.withLock { seenList } }

    func posts() -> [Seen] { seen.filter { $0.method == "POST" } }

    /// A session whose requests to this fake's host are answered by its route.
    var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProtocol.self]
        return URLSession(configuration: config)
    }

    fileprivate func answer(_ s: Seen) -> Answer {
        lock.withLock { seenList.append(s) }
        return route(s)
    }
}

final class FakeProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var fakes: [String: FakeHTTP] = [:]
    private static let lock = NSLock()

    static func register(_ fake: FakeHTTP) { lock.withLock { fakes[fake.host] = fake } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let fake = Self.lock.withLock({ Self.fakes[url.host ?? ""] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = (components?.percentEncodedPath ?? "")
            + (components?.percentEncodedQuery.map { "?\($0)" } ?? "")
        var headers: [String: String] = [:]
        for (k, v) in request.allHTTPHeaderFields ?? [:] { headers[k.lowercased()] = wireText(v) }
        let seen = Seen(method: request.httpMethod ?? "GET", path: path, headers: headers, raw: bodyData())
        switch fake.answer(seen) {
        case let .fail(error):
            client?.urlProtocol(self, didFailWithError: error)
        case let .reply(status, body, extra):
            var all = ["Content-Type": "application/json"]
            for (k, v) in extra { all[k] = v }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: all)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    /// URLSession hands a protocol the body as a stream.
    private func bodyData() -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

/// A header value as the bytes URLSession puts on the wire (one per character), read as UTF-8.
func wireText(_ value: String) -> String {
    let bytes = value.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
    return String(decoding: bytes, as: UTF8.self)
}
