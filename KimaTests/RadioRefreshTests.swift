import XCTest
@testable import Kima

/// What a pull-to-refresh on Radio reports: the screen toasts "couldn't refresh radio stations" only for `.failed`.
/// A pull the user's task cancelled is not a failure (the rule `PageLoad` follows).
@MainActor
final class RadioRefreshTests: StubHostTestCase {
    override class var hostName: String { "radio-refresh.test" }

    private func stub(failing: Bool) {
        StubURLProtocol.handler = { req in
            if failing { return (500, Data()) }
            switch req.url?.path ?? "" {
            case "/api/library/radio/stations": return (200, Data(#"{"stations":[]}"#.utf8))
            case "/api/library/genres": return (200, Data(#"{"genres":[]}"#.utf8))
            case "/api/library/decades": return (200, Data(#"{"decades":[]}"#.utf8))
            default: return (404, Data())
            }
        }
    }

    func testARefreshThatLoadsEverythingIsLoaded() async {
        stub(failing: false)
        let result = await RadioViewModel().refresh(using: client)
        XCTAssertEqual(result, .loaded)
    }

    func testARefreshWhoseFetchesFailIsFailed() async {
        stub(failing: true)
        let vm = RadioViewModel()
        let result = await vm.refresh(using: client)
        XCTAssertEqual(result, .failed)
        XCTAssertFalse(vm.moodsPhase.isLoaded)
    }

    func testACancelledRefreshIsCancelledNotFailed() async {
        stub(failing: true)
        let vm = RadioViewModel()
        let client = self.client
        let task = Task { await vm.refresh(using: client) }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .cancelled, "a cancelled pull reads as a failure and would toast")
    }
}
