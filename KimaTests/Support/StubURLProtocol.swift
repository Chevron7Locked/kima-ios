import Foundation
import XCTest
@testable import Kima

/// Canned HTTP responses for unit tests, installed by `StubSessionFactory`. Set `handler` per
/// test; every request (and its body) is recorded before the handler runs.
///
/// Serialization is part of the contract: URLSession calls `startLoading` inline on one serial
/// queue per session, so requests through ONE client run one at a time — a `Thread.sleep` in a
/// handler blocks its sibling requests on that client. Separate `.stubbed()` clients are separate
/// sessions answering concurrently. A test whose timing depends on one request waiting for
/// another must therefore wire those requests through a single shared client — which is also how
/// production wires every path (one `env.client`).
///
/// When a test scopes this record by identity — its own stub host — scope every
/// observable channel with it: a handler counter that mints response bodies shifts assertions
/// on content even while the host-filtered counts stay clean.
final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (status: Int, body: Data))?
    /// The record is written by URLSession's threads and read and reset by the test's: every access takes the lock
    /// (a stray request from an earlier test's client landing during `reset()` crashed the runner under load).
    nonisolated(unsafe) private static var record: (requests: [URLRequest], bodies: [Data]) = ([], [])
    private static let recordLock = NSLock()

    static var requests: [URLRequest] {
        get { recordLock.withLock { record.requests } }
        set { recordLock.withLock { record.requests = newValue } }
    }
    static var bodies: [Data] {
        get { recordLock.withLock { record.bodies } }
        set { recordLock.withLock { record.bodies = newValue } }
    }

    static func reset() { handler = nil; recordLock.withLock { record = ([], []) } }

    /// Requests whose path ends with `suffix`, with their bodies decoded as JSON objects.
    /// With `host`, only requests to that host — how a test scopes the record to its own
    /// client when earlier tests' cancelled strays might still land.
    static func posts(to suffix: String, host: String? = nil) -> [[String: Any]] {
        zip(requests, bodies).compactMap { req, body in
            guard req.url?.path.hasSuffix(suffix) == true else { return nil }
            if let host, req.url?.host != host { return nil }
            return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        }
    }

    /// A stream-ticket mint's answer (`POST /auth/stream-ticket`). `expiresIn` defaults to the server's four hours.
    static func ticketReply(_ ticket: String = "t", expiresIn: Int = 14400) -> (status: Int, body: Data) {
        (200, Data(#"{"ticket":"\#(ticket)","expiresIn":\#(expiresIn)}"#.utf8))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.recordRequest(request)
        Self.reply(to: self)
    }
    override func stopLoading() {}

    /// Writes `request` (and its body) to the record, before any handler runs.
    static func recordRequest(_ request: URLRequest) {
        let sent = body(of: request)
        recordLock.withLock {
            record.requests.append(request)
            record.bodies.append(sent)
        }
    }

    /// Answers `proto`'s request from `handler` (404 when none is set). Another transport that answers like this
    /// one (`HeldURLProtocol`) calls it, so the response is built in one place.
    static func reply(to proto: URLProtocol) {
        let request = proto.request
        let (status, body) = handler?(request) ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
        proto.client?.urlProtocol(proto, didLoad: body)
        proto.client?.urlProtocolDidFinishLoading(proto)
    }

    /// URLSession hands a protocol its upload body as a stream.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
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

/// The test-stub adapter: production's posture by construction — one shared
/// `makeSession` includes the trust delegate — with stub transports answering instead of the
/// network. It cannot drift from what it claims to mirror; that is the point of two adapters
/// over duplicated bodies.
struct StubSessionFactory: SessionFactory {
    var protocolClasses: [AnyClass]? = [StubURLProtocol.self]
}

/// A transport that never answers: every request fails at the connection level, no HTTP status,
/// for the branches that must tell *server unreachable* from any HTTP reply (`APIError.network`).
/// `failure` picks which transport error (offline by default); a test that changes it restores it.
final class FailingURLProtocol: URLProtocol {
    nonisolated(unsafe) static var failure = URLError(.notConnectedToInternet)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: Self.failure) }
    override func stopLoading() {}
}

extension XCTestCase {
    /// Answers every request with `status` and `body` until the test sets another handler.
    func respond(_ status: Int, _ body: String = "") {
        StubURLProtocol.handler = { _ in (status, Data(body.utf8)) }
    }

    /// A recorded request's query items as a dictionary, for asserting on request shape.
    @MainActor
    func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
}

extension KimaAPIClient {
    /// A client answering from `StubURLProtocol`. Pass `baseURL` to put the client and an
    /// SSE manager on one host, so request-record filters can scope to that pair.
    static func stubbed(credential: KimaCredential = .jwt("test"),
                        baseURL: URL = URL(string: "https://stub.test")!) -> KimaAPIClient {
        KimaAPIClient(server: KimaServer(baseURL: baseURL),
                      credential: credential, sessions: StubSessionFactory())
    }
}

extension KimaAPIClient {
    /// A client whose every request fails at the connection level (`FailingURLProtocol`): no HTTP status.
    static func offline(baseURL: URL = URL(string: "https://stub.test")!) -> KimaAPIClient {
        KimaAPIClient(server: KimaServer(baseURL: baseURL), credential: .jwt("test"),
                      sessions: StubSessionFactory(protocolClasses: [FailingURLProtocol.self]))
    }
}
