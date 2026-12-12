import Foundation
@testable import Kima

/// A transport that answers like `StubURLProtocol` (same record, same `handler`) except for one path: a request to
/// `heldPath` waits until `releaseHeld()`, so a test can make an older request answer after a newer one. Unlike a
/// handler that blocks on a semaphore, it parks the request without holding a URLSession thread (a blocked handler
/// stalls the other clients' requests too). Install it on one client with `KimaAPIClient.held(baseURL:)`; other
/// clients keep `StubURLProtocol`. Requests are recorded in `StubURLProtocol`'s record when they start, held or not,
/// so a test scopes them by host like any other.
final class HeldURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held: String?
    nonisolated(unsafe) private static var parked: [HeldURLProtocol] = []

    /// The path whose request waits for `releaseHeld()`; nil holds nothing.
    static var heldPath: String? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }

    /// Answers the parked requests. The handler runs now, so a test sets it before the release.
    static func releaseHeld() {
        let waiting = lock.withLock { () -> [HeldURLProtocol] in defer { parked = [] }; return parked }
        waiting.forEach { StubURLProtocol.reply(to: $0) }
    }

    static func reset() { lock.withLock { held = nil; parked = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        StubURLProtocol.recordRequest(request)
        let hold = Self.lock.withLock { () -> Bool in
            guard request.url?.path == Self.held else { return false }
            Self.parked.append(self)
            return true
        }
        if !hold { StubURLProtocol.reply(to: self) }
    }

    override func stopLoading() {
        Self.lock.withLock { Self.parked.removeAll { $0 === self } }
    }
}

extension KimaAPIClient {
    /// A client whose transport is `HeldURLProtocol`.
    static func held(baseURL: URL) -> KimaAPIClient {
        KimaAPIClient(server: KimaServer(baseURL: baseURL), credential: .jwt("test"),
                      sessions: StubSessionFactory(protocolClasses: [HeldURLProtocol.self]))
    }
}
