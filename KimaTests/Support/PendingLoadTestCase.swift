import XCTest
@testable import Kima

/// Base for tests whose controller starts loads that never finish (`scriptedLoading` against a host that never
/// answers). The engines are cleared in the awaited `tearDown()`, before the stub resets, so a load still
/// pending cannot reach the next test's handler.
@MainActor
class PendingLoadTestCase: XCTestCase {
    private var controllers: [PlaybackController] = []

    /// Keep `c` so `tearDown` clears its engine.
    func clearAtTearDown(_ c: PlaybackController) { controllers.append(c) }

    override func tearDown() {
        controllers.forEach { $0.engine.clear() }
        controllers = []
        StubURLProtocol.reset()
    }
}
