import XCTest
@testable import Kima

/// The words the two screens show for each state of the scan job (ticket 47): the first-run screen's
/// `SyncProgressViewModel` and More's sync row. What the job decides is `ScanJobTests`'.
@MainActor
final class ScanJobScreensTests: ScanJobTestCase {
    private func firstRun(session: Bool = true) -> SyncProgressViewModel {
        SyncProgressViewModel(server: KimaServer(baseURL: URL(string: "https://stub.test")!),
                              job: makeJob(startRetryInterval: SyncProgressViewModel.startRetryInterval),
                              makeClient: { _ in session ? .stubbed() : nil })
    }

    // MARK: the first-run screen

    func testTheFirstRunScreenRetriesTheStartEveryTenSeconds() {
        XCTAssertEqual(SyncProgressViewModel.startRetryInterval, .seconds(10))
    }

    func testTheScreensOwnJobRetriesAStartTheServerCannotAnswer() async {
        // No job handed in: the model builds its own, which must be the retrying one.
        server.onStart = { _ in ScanServer.unavailable }
        let vm = SyncProgressViewModel(server: KimaServer(baseURL: URL(string: "https://stub.test")!),
                                       makeClient: { _ in .stubbed() })
        vm.start()
        await waitUntil(message: "a start the server could not answer was not retried") {
            vm.phase == .lostTouch(scanStarted: false)
        }
        vm.stop()
    }

    func testAServerThatCannotStartTheScanShowsWebsLostTouchText() async {
        server.onStart = { _ in ScanServer.unavailable }
        sleeps.holdAt = 1
        let vm = firstRun()
        vm.start()
        await waitForSleeps(sleeps, 1)

        XCTAssertEqual(vm.phase, .lostTouch(scanStarted: false))
        XCTAssertEqual(vm.title, "lost touch with the server")
        XCTAssertEqual(vm.statusMessage, "the server is not answering, so the scan has not started. this page keeps trying.")
        XCTAssertFalse(vm.isActive)
        XCTAssertEqual(vm.displayProgress, 0)
    }

    func testAScanTheServerStoppedAnsweringShowsWebsLostTouchText() async {
        server.onRead = { _ in ScanServer.serverError }
        sleeps.holdAt = 6
        let vm = firstRun()
        vm.start()
        await waitUntil(message: "the scan never read unreachable") { vm.phase == .lostTouch(scanStarted: true) }

        XCTAssertEqual(vm.title, "lost touch with the server")
        XCTAssertEqual(vm.statusMessage, "the server stopped answering, so the scan's outcome is not known. this page keeps checking.")
        XCTAssertFalse(vm.isActive)
    }

    func testARunningScanShowsItsProgressAndSteps() async {
        server.onRead = { _ in ScanServer.running(55) }
        sleeps.holdAt = 1
        let vm = firstRun()
        vm.start()
        await waitUntil(message: "the progress never showed") { vm.phase == .scanning(progress: 55) }

        XCTAssertEqual(vm.title, "scanning your library")
        XCTAssertEqual(vm.displayProgress, 55)
        XCTAssertEqual(vm.completedStepIds, ["tracks", "library", "albums"])
        XCTAssertTrue(vm.isActive)
    }

    func testACompletedScanIsDoneAndA404IsToo() async {
        server.onRead = { _ in ScanServer.notFound }
        let vm = firstRun()
        vm.start()
        await waitUntil(message: "the scan never completed") { vm.phase == .completed }

        XCTAssertEqual(vm.title, "done")
        XCTAssertEqual(vm.displayProgress, 100)
    }

    func testAFailedScanKeepsItsText() async {
        server.onRead = { _ in ScanServer.failed }
        let vm = firstRun()
        vm.start()
        await waitUntil(message: "the scan never failed") {
            vm.phase == .failed("library scan failed. you can scan again from kima's web settings.")
        }
    }

    func testARefusedStartKeepsItsText() async {
        server.onStart = { _ in (403, "{}") }
        let vm = firstRun()
        vm.start()
        await waitUntil(message: "the refusal never showed") {
            vm.phase == .failed("couldn't start the library scan. tap skip; you can scan later from kima's web settings.")
        }
    }

    func testAGoneSessionFailsWithNoRequest() {
        let vm = firstRun(session: false)
        vm.start()

        XCTAssertEqual(vm.phase, .failed("session expired — go back and sign in again."))
        XCTAssertEqual(server.starts, 0)
    }

    // MARK: More's sync row

    func testTheRowRestsWhileTheScanIsUnreachable() async {
        let job = await startUnreachableJob()

        XCTAssertEqual(job.syncRowDescription, "scan your music folder for new files")
    }

    func testTheRowShowsProgressThenTheOutcome() {
        let job = makeJob()
        XCTAssertEqual(job.syncRowDescription, "scan your music folder for new files")
        job.apply(event(job: "7", progress: 0))
        XCTAssertEqual(job.syncRowDescription, "scanning…")
        job.apply(event(job: "7", progress: 42.9))
        XCTAssertEqual(job.syncRowDescription, "scanning — 42%")
        job.apply(event(job: "7", progress: 100, finished: true))
        XCTAssertEqual(job.syncRowDescription, "scan finished. new music is analysed in the background")
    }

    func testTheRowSaysAFailedScanFailed() {
        let job = makeJob()
        job.apply(event(job: "7", progress: 100, finished: true, failed: true))
        XCTAssertEqual(job.syncRowDescription, "the library scan failed")
    }

    func testTheRowSaysWhenTheScanCouldNotStart() async {
        server.onStart = { _ in ScanServer.unavailable }
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the failed start never showed") { job.state == .startFailed }

        XCTAssertEqual(job.syncRowDescription, "couldn't start the library scan")
    }
}
