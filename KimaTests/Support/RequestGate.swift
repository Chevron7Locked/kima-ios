import Foundation

/// Holds a stubbed request on the URL-loading queue until the test opens the gate. A hold gives up
/// after `timeout` seconds, so a test that fails before opening it cannot hang the suite.
final class RequestGate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func hold(timeout: TimeInterval = 10) { _ = semaphore.wait(timeout: .now() + timeout) }
    func open() { semaphore.signal() }
}
