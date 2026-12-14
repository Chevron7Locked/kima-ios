import XCTest
@testable import Kima

/// The first-run screen hands control on exactly once, whichever of "skip" and the finished-scan pause
/// gets there first, and a pause the screen left behind never hands control on.
@MainActor
final class SyncProgressCompletionTests: ScanJobTestCase {
    private var completions = 0

    private func firstRun(pause: Duration = .zero) -> SyncProgressViewModel {
        SyncProgressViewModel(server: KimaServer(baseURL: URL(string: "https://stub.test")!),
                              job: makeJob(),
                              makeClient: { _ in .stubbed() },
                              completionPause: pause,
                              onComplete: { [unowned self] in completions += 1 })
    }

    func testSkippingTwiceHandsControlOnOnce() {
        let vm = firstRun()
        vm.complete()
        vm.complete()

        XCTAssertEqual(completions, 1)
    }

    func testTheFinishedPauseThenSkipHandsControlOnOnce() async {
        let vm = firstRun()
        await vm.completeAfterPause()
        vm.complete()

        XCTAssertEqual(completions, 1)
    }

    func testSkipThenTheFinishedPauseHandsControlOnOnce() async {
        let vm = firstRun()
        vm.complete()
        await vm.completeAfterPause()

        XCTAssertEqual(completions, 1)
    }

    func testAPauseTheScreenLeftBehindHandsNothingOn() async {
        let vm = firstRun(pause: .seconds(60))
        let pause = Task { await vm.completeAfterPause() }
        pause.cancel()
        await pause.value

        XCTAssertEqual(completions, 0)
        vm.complete()
        XCTAssertEqual(completions, 1, "a cancelled pause must not use up the single hand-on")
    }
}
