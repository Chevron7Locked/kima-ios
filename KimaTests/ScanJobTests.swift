import XCTest
@testable import Kima

/// The scan job (ticket 47): the one place that decides how a library scan is followed and when it has
/// ended, for the first-run screen and More's sync row. Seam: the job over `StubURLProtocol`, with its
/// waits recorded (`RecordedSleeps`) so the 2 s and 10 s intervals are read, not waited out.
@MainActor
final class ScanJobTests: ScanJobTestCase {
    // MARK: ending

    func testRunningThenCompleted() async {
        server.onRead = { $0 == 1 ? ScanServer.running(40) : ScanServer.completed }
        sleeps.holdAt = 1
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the first read never showed") { job.state == .running(progress: 40) }
        XCTAssertTrue(job.isRunning)

        sleeps.holdAt = nil
        await waitUntil(message: "the scan never completed") { job.state == .completed }
        XCTAssertFalse(job.isRunning)
        XCTAssertEqual(server.reads, 2)
        XCTAssertEqual(sleeps.requested, [poll], "one wait between the two reads, none after the end")
    }

    func testRunningThenFailed() async {
        server.onRead = { $0 == 1 ? ScanServer.running(40) : ScanServer.failed }
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the scan never failed") { job.state == .failed }

        XCTAssertFalse(job.isRunning)
        XCTAssertEqual(server.reads, 2)
    }

    func testA404ReadsAsCompletedAndIsReadOnce() async {
        server.onRead = { _ in ScanServer.notFound }
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the 404 never ended the scan") { job.state == .completed }

        XCTAssertEqual(server.reads, 1, "a finished scan is read once, not polled on")
        XCTAssertEqual(sleeps.requested, [])
    }

    func testAnEndedScanIsNotPolledAgain() async throws {
        let job = await startCompletedJob()

        await waitUntil(quiet, message: "the job read a finished scan again", expectTimeout: true) { server.reads > 1 }
    }

    // MARK: unreachable

    func testFiveFailedReadsAreStillRunningTheSixthIsUnreachableAndALaterAnswerIsTheStatus() async {
        server.onRead = { $0 <= 7 ? ScanServer.serverError : ScanServer.running(50) }
        sleeps.holdAt = 5
        let job = makeJob()
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 5)

        XCTAssertEqual(server.reads, 5)
        XCTAssertEqual(job.state, .running(progress: 0), "five failed reads in a row are not yet unreachable")
        XCTAssertTrue(job.isRunning)

        sleeps.holdAt = 6
        await waitUntil(message: "the sixth failed read never read unreachable") { job.state == .unreachable }
        XCTAssertFalse(job.isRunning, "unreachable is not syncing")

        sleeps.holdAt = 8
        await waitForSleeps(sleeps, 8)
        XCTAssertEqual(job.state, .running(progress: 50), "an answer after unreachable is the status")
        XCTAssertEqual(sleeps.requested, Array(repeating: poll, count: 5) + [slow, slow, poll],
                       "polling goes on at the slow interval with no cap, and back to 2 s once it answers")
    }

    func testAnAnswerBetweenFailuresRestartsTheCount() async {
        // Five failures, one answer, five failures: never six in a row.
        server.onRead = { ($0 == 6) ? ScanServer.running(20) : ($0 <= 11 ? ScanServer.serverError : ScanServer.completed) }
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the scan never completed") { job.state == .completed }

        XCTAssertFalse(sleeps.requested.contains(slow), "the job was never unreachable")
    }

    func testANewScanStartsTheFailedReadCountOver() async {
        // Job 1: five failed reads, then it is cancelled. Job 2's first failed read is its first.
        server.onRead = { _ in ScanServer.serverError }
        sleeps.holdAt = 5
        let job = makeJob()
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 5)
        job.cancel()
        XCTAssertEqual(job.state, .idle)

        sleeps.holdAt = 6
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 6)
        XCTAssertEqual(job.state, .running(progress: 0), "one failed read of a new scan is not the sixth")
    }

    func testAnUnreachableScanCanBeStartedAgain() async {
        let job = await startUnreachableJob()
        server.onRead = { $0 <= 6 ? ScanServer.serverError : ScanServer.completed }

        job.start(client: .stubbed())
        XCTAssertEqual(job.state, .starting)
        sleeps.holdAt = nil
        await waitUntil(message: "the new scan never completed") { job.state == .completed }
        XCTAssertEqual(server.starts, 2)
    }

    // MARK: starting

    func testAStartTheServerCannotAnswerIsRetried() async {
        server.onStart = { $0 <= 2 ? ScanServer.unavailable : (200, #"{"jobId":"7"}"#) }
        server.onRead = { _ in ScanServer.completed }
        sleeps.holdAt = 2
        let job = makeJob(startRetryInterval: slow)
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 2)

        XCTAssertEqual(job.state, .waitingToStart)
        XCTAssertTrue(job.isRunning)
        XCTAssertEqual(server.starts, 2)

        sleeps.holdAt = nil
        await waitUntil(message: "the retried start never ran the scan") { job.state == .completed }
        XCTAssertEqual(server.starts, 3)
        XCTAssertEqual(sleeps.requested, [slow, slow])
    }

    func testAStartWithNoConnectionIsRetried() async {
        sleeps.holdAt = 1
        let job = makeJob(startRetryInterval: slow)
        job.start(client: .offline())
        await waitForSleeps(sleeps, 1)

        XCTAssertEqual(job.state, .waitingToStart)
    }

    func testAStartAnsweredWithAPageNotAScanIsRetried() async {
        // A proxy answering 200 with HTML: no status to refuse on, so web keeps trying.
        server.onStart = { _ in (200, "<html>bad gateway</html>") }
        sleeps.holdAt = 1
        let job = makeJob(startRetryInterval: slow)
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 1)

        XCTAssertEqual(job.state, .waitingToStart)
    }

    func testARefusedStartIsNotRetried() async {
        server.onStart = { _ in (403, "{}") }
        let job = makeJob(startRetryInterval: slow)
        job.start(client: .stubbed())
        await waitUntil(message: "the refusal never ended the start") { job.state == .startFailed }

        XCTAssertEqual(server.starts, 1)
        XCTAssertEqual(sleeps.requested, [])
        XCTAssertFalse(job.isRunning)
    }

    func testAFailedStartIsFinalWhereTheScreenDoesNotRetry() async {
        server.onStart = { _ in ScanServer.unavailable }
        let job = makeJob(startRetryInterval: nil)
        job.start(client: .stubbed())
        await waitUntil(message: "the failed start never ended") { job.state == .startFailed }

        XCTAssertEqual(server.starts, 1)
    }

    // MARK: live events

    func testLiveEventsMoveTheStateWithNoRead() async {
        server.onRead = { _ in ScanServer.running(10) }
        sleeps.holdAt = 1
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the first read never showed") { job.state == .running(progress: 10) }

        job.apply(event(job: "7", progress: 55))
        XCTAssertEqual(job.state, .running(progress: 55))
        job.apply(event(job: "9", progress: 80))
        XCTAssertEqual(job.state, .running(progress: 55), "an event for another scan is ignored")
        XCTAssertEqual(server.reads, 1)

        job.apply(event(job: "7", progress: 100, finished: true))
        XCTAssertEqual(job.state, .completed)
        sleeps.holdAt = nil
        await waitUntil(quiet, message: "polling went on after the end", expectTimeout: true) { server.reads > 1 }
    }

    func testAFailedEventEndsTheScanAsFailed() async {
        let job = makeJob()
        job.apply(event(job: nil, progress: 100, finished: true, failed: true))
        XCTAssertEqual(job.state, .failed)
    }

    func testAnEventForAScanStartedElsewhereIsShown() async {
        let job = makeJob()
        job.apply(event(job: "3", progress: 30))
        XCTAssertEqual(job.state, .running(progress: 30))
    }

    func testAnEventDuringTheStartDoesNotHideIt() async {
        server.onStart = { _ in ScanServer.unavailable }
        sleeps.holdAt = 1
        let job = makeJob(startRetryInterval: slow)
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 1)
        job.apply(event(job: nil, progress: 30))
        XCTAssertEqual(job.state, .waitingToStart)
    }

    func testWithNoEventSourcePollingAloneEndsTheJob() async {
        server.onRead = { $0 < 3 ? ScanServer.running(Double($0) * 30) : ScanServer.completed }
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "polling alone never ended the scan") { job.state == .completed }

        XCTAssertEqual(server.reads, 3)
    }

    // MARK: cancelling

    func testCancelGoesIdleAndStopsReading() async {
        sleeps.holdAt = 1
        let job = makeJob()
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 1)
        job.cancel()
        XCTAssertEqual(job.state, .idle)

        sleeps.holdAt = nil
        await waitUntil(quiet, message: "the job read after it was cancelled", expectTimeout: true) { server.reads > 1 }
    }

    func testAJobThatIsGoneStopsPolling() async throws {
        sleeps.holdAt = nil
        var gone: ScanJob? = sleeps.job()
        weak let weakJob = gone
        gone?.start(client: .stubbed())
        await waitUntil(message: "scan polling never started") { server.reads >= 3 }
        gone = nil
        await waitUntil(message: "a closed screen was kept alive by its own scan") { weakJob == nil }

        await waitUntil(message: "a read was still being answered") { server.inFlight == 0 }
        let settled = server.reads
        await waitUntil(quiet, message: "a gone job went on reading", expectTimeout: true) { server.reads > settled }
    }

    func testAReadThatBeganBeforeANewScanDoesNotCountAgainstIt() async {
        // The first scan's read is slow to answer (the stub holds the whole transport while it does, so
        // the new scan's first request waits behind it); the screen starts over; the old read fails; the
        // new scan then fails five reads, one short of unreachable. The old failure is dropped, so the
        // new scan is still not unreachable. Counted, it would be the sixth.
        server.onRead = { number in
            if number == 1 { Thread.sleep(forTimeInterval: 0.3) }
            return ScanServer.serverError
        }
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the first read never began") { server.reads == 1 }
        job.cancel()

        sleeps.holdAt = 5
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 5)
        XCTAssertEqual(server.reads, 6, "the old read and the new scan's five")

        await waitUntil(quiet, message: "the old scan's failed read counted against the new one",
                        expectTimeout: true) { job.state == .unreachable }
        XCTAssertEqual(job.state, .running(progress: 0))
    }

    func testCancelLeavesAnUnreachableScanIdle() async {
        let job = await startUnreachableJob()
        job.cancel()
        XCTAssertEqual(job.state, .idle)
    }

    func testStartingWhileAScanRunsStartsNothing() async {
        server.onRead = { _ in ScanServer.running(10) }
        sleeps.holdAt = 1
        let job = makeJob()
        job.start(client: .stubbed())
        await waitForSleeps(sleeps, 1)
        job.start(client: .stubbed())

        XCTAssertEqual(job.state, .running(progress: 10))
        XCTAssertEqual(server.starts, 1)
    }

    func testCancelKeepsAnEndedScansOutcome() async {
        let job = await startCompletedJob()
        job.cancel()
        XCTAssertEqual(job.state, .completed)
    }
}
