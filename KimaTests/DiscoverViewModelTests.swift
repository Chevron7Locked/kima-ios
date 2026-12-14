import XCTest
@testable import Kima

/// A stub reply a test changes while the model is polling.
private final class Reply: @unchecked Sendable {
    var body: String
    init(_ body: String) { self.body = body }
}

@MainActor
final class DiscoverViewModelTests: XCTestCase {
    override func tearDown() { StubURLProtocol.reset() }

    private let weekly = #"{"weekStart":"2026-10-05","weekEnd":"2026-10-11","tracks":[],"unavailable":[],"totalCount":0,"unavailableCount":0}"#
    private let idle = #"{"active":false}"#

    func testFailedRefreshKeepsLoadedFeed() async {
        StubURLProtocol.handler = { [weekly, idle] req in
            (200, Data((req.url?.path.hasSuffix("batch-status") == true ? idle : weekly).utf8))
        }
        let vm = DiscoverViewModel()
        let client = KimaAPIClient.stubbed()
        await vm.load(using: client)
        guard case .loaded = vm.playlistPhase else { return XCTFail("expected loaded") }

        StubURLProtocol.handler = { _ in (500, Data()) }
        await vm.load(using: client)
        guard case .loaded(let p) = vm.playlistPhase else { return XCTFail("feed was blanked") }
        XCTAssertEqual(p.weekStart, "2026-10-05")
    }

    func testFirstLoadFailureShowsFailed() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = DiscoverViewModel()
        await vm.load(using: KimaAPIClient.stubbed())
        guard case .failed = vm.playlistPhase else { return XCTFail("expected failed") }
    }

    func testBuildPastTheTimeoutRefetchesAndSaysSo() async {
        let active = #"{"active":true,"status":"downloading"}"#
        StubURLProtocol.handler = { [weekly] req in
            (200, Data((req.url?.path.hasSuffix("batch-status") == true ? active : weekly).utf8))
        }
        let vm = DiscoverViewModel(pollInterval: .milliseconds(50), pollTimeout: 0.1)
        let client = KimaAPIClient.stubbed()
        await vm.load(using: client)
        XCTAssertTrue(vm.isGenerating)
        let fetches = { StubURLProtocol.requests.filter { $0.url?.path.hasSuffix("/discover/current") == true }.count }
        let fetchesBefore = fetches()

        await waitUntil(message: "the week was never given up on") { vm.stoppedWatchingBuild }
        XCTAssertFalse(vm.isGenerating)
        // the flag is set before the refetch is sent, so the refetch is a condition to wait for, not to read
        await waitUntil(message: "the playlist was never refetched") { fetches() > fetchesBefore }
        vm.stopPolling()
    }

    func testReloadThatFindsNoBuildEndsBuilding() async {
        let active = #"{"active":true,"status":"downloading"}"#
        StubURLProtocol.handler = { [weekly] req in
            (200, Data((req.url?.path.hasSuffix("batch-status") == true ? active : weekly).utf8))
        }
        let vm = DiscoverViewModel(pollInterval: .seconds(60))
        let client = KimaAPIClient.stubbed()
        await vm.load(using: client)
        XCTAssertTrue(vm.isGenerating)

        StubURLProtocol.handler = { [weekly, idle] req in
            (200, Data((req.url?.path.hasSuffix("batch-status") == true ? idle : weekly).utf8))
        }
        await vm.load(using: client)   // what a live discover:complete event triggers
        XCTAssertFalse(vm.isGenerating)
    }

    // MARK: - generating (server 1.13.1): a generation not yet making its week

    private func serve(generate: Int = 200, statusCode: Int = 200, status: @escaping () -> String) {
        StubURLProtocol.handler = { [weekly] req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("batch-status") { return (statusCode, Data(status().utf8)) }
            if path.hasSuffix("/discover/generate") { return (generate, Data(#"{"message":"queued"}"#.utf8)) }
            return (200, Data(weekly.utf8))
        }
    }

    private func batchReads() -> Int {
        StubURLProtocol.requests.filter { $0.url?.path.hasSuffix("batch-status") == true }.count
    }

    func testFreshModelWhoseFirstReadSaysGeneratingShowsGenerating() async {
        serve { #"{"active":false,"status":null,"progress":null,"generating":true}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        await vm.load(using: KimaAPIClient.stubbed())
        XCTAssertTrue(vm.isGenerating)
        XCTAssertEqual(vm.progressLabel, "working…")
        vm.stopPolling()
    }

    func testGeneratingThatTurnsFalseWithNoWeekStopsGenerating() async {
        let reply = Reply(#"{"active":false,"generating":true}"#)
        serve { reply.body }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .milliseconds(30))
        let client = KimaAPIClient.stubbed()
        await vm.load(using: client)
        XCTAssertTrue(vm.isGenerating)

        reply.body = #"{"active":false,"generating":false}"#   // refused or failed for good before it made a week
        await waitUntil(message: "the generation read never ended generating") { !vm.isGenerating }
        XCTAssertFalse(vm.stoppedWatchingBuild)
        vm.stopPolling()
    }

    func testGeneratingIsReadAgainOnItsOwnShorterInterval() async {
        serve { #"{"active":false,"generating":true}"# }
        // the running-week interval is far longer than the wait, so only the generation interval can drive reads
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .milliseconds(30))
        await vm.load(using: KimaAPIClient.stubbed())
        await waitUntil(message: "batch-status was not read again") { self.batchReads() >= 3 }
        XCTAssertTrue(vm.isGenerating)
        vm.stopPolling()
    }

    func testRunningWeekReplyWithNoGeneratingKeyStillDrivesGenerating() async {
        serve { #"{"active":true,"status":"downloading","completed":1,"total":4}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        await vm.load(using: KimaAPIClient.stubbed())
        XCTAssertTrue(vm.isGenerating)
        XCTAssertNil(vm.batchStatus?.generating)
        XCTAssertEqual(vm.progressLabel, "downloading (1 / 4)…")
        vm.stopPolling()
    }

    func testPendingGenerateEndsAtTheFirstReadThatSaysNotGenerating() async {
        serve { #"{"active":false,"generating":false}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        let outcome = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertEqual(outcome, .started)
        XCTAssertFalse(vm.isGenerating)
        vm.stopPolling()
    }

    func testPendingGenerateStaysWhenTheReadSaysGenerating() async {
        serve { #"{"active":false,"generating":true}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        _ = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertTrue(vm.isGenerating)
        vm.stopPolling()
    }

    func testPendingGenerateOnAServerWithNoGeneratingKeyStaysPending() async {
        // before 1.13.1 an idle read straight after the request proves nothing: the build may not show yet
        serve { #"{"active":false}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        _ = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertTrue(vm.isGenerating)
        vm.stopPolling()
    }

    func testARunningWeekIsReadOnItsOwnIntervalNotTheGenerationOne() async throws {
        serve { #"{"active":true,"status":"downloading","generating":true}"# }
        let time = ManualClock()
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .milliseconds(20), clock: time.clock)
        await vm.load(using: KimaAPIClient.stubbed())
        await waitUntil(message: "the poll never waited out the week interval") { time.sleepers(for: .seconds(60)) == 1 }
        XCTAssertEqual(time.sleepers(for: .milliseconds(20)), 0, "a running week is read on the week interval, whatever `generating` says")
        XCTAssertEqual(batchReads(), 1)
        vm.stopPolling()
    }

    func testPendingGenerateStaysWhenTheReadSaysAWeekIsRunning() async {
        serve { #"{"active":true,"status":"scanning","generating":false}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        _ = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertTrue(vm.isGenerating)
        vm.stopPolling()
    }

    // MARK: - parity gaps (ticket 40): the watch limit, a 409, a failed read after generate

    func testAGenerationWithNoWeekIsStillWatchedPastTheTimeout() async {
        serve { #"{"active":false,"generating":true}"# }
        // the limit is shorter than the first read's wait, so a watch clock running from the start would trip at once
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .milliseconds(20), pollTimeout: 0.01)
        await vm.load(using: KimaAPIClient.stubbed())
        await waitUntil(message: "the queued generation was not read again") { self.batchReads() >= 5 }
        XCTAssertTrue(vm.isGenerating)
        XCTAssertFalse(vm.stoppedWatchingBuild)
        let reads = batchReads()
        await waitUntil(message: "the poll stopped reading") { self.batchReads() > reads }
        vm.stopPolling()
    }

    func testTheWeekGetsTheLimitFromWhenItAppeared() async throws {
        let reply = Reply(#"{"active":false,"generating":true}"#)
        serve { reply.body }
        // 0.4 s is the week's limit; the generation waits past it first, on a clock the test moves by hand.
        let time = ManualClock()
        let vm = DiscoverViewModel(pollInterval: .milliseconds(30), generationPollInterval: .milliseconds(20),
                                   pollTimeout: 0.4, clock: time.clock)
        await vm.load(using: KimaAPIClient.stubbed())
        await waitUntil(message: "the generation was never waited on") { time.sleepers(for: .milliseconds(20)) == 1 }
        time.advance(by: .milliseconds(600))
        await waitUntil(message: "the generation was not read again") { time.sleepers(for: .milliseconds(20)) == 1 }
        XCTAssertFalse(vm.stoppedWatchingBuild)
        reply.body = #"{"active":true,"status":"downloading"}"#
        time.advance(by: .milliseconds(20))
        await waitUntil(message: "the week never showed") { time.sleepers(for: .milliseconds(30)) == 1 }
        XCTAssertEqual(vm.batchStatus?.active, true)
        XCTAssertFalse(vm.stoppedWatchingBuild, "the time the generation waited does not count against the week")
        XCTAssertTrue(vm.isGenerating)
        time.advance(by: .milliseconds(300))   // inside the week's limit
        await waitUntil(message: "the week was not read again") { time.sleepers(for: .milliseconds(30)) == 1 }
        XCTAssertFalse(vm.stoppedWatchingBuild)
        time.advance(by: .milliseconds(200))   // past it
        await waitUntil(message: "the week was never given up on") { vm.stoppedWatchingBuild }
        vm.stopPolling()
    }

    func testTheWeekClockStartsWhenItWasFirstSeenNotAPollLater() async {
        serve { #"{"active":true,"status":"downloading"}"# }
        // the limit is shorter than the first wait, so the week seen by the load is already past it at the
        // first poll: that poll stops watching without reading again
        let vm = DiscoverViewModel(pollInterval: .milliseconds(100), pollTimeout: 0.01)
        await vm.load(using: KimaAPIClient.stubbed())
        await waitUntil(message: "the week was never given up on") { vm.stoppedWatchingBuild }
        XCTAssertEqual(batchReads(), 1, "the load's read started the clock; a poll read would start it a poll late")
        vm.stopPolling()
    }

    func testAGenerateAnswered409ShowsTheGenerationThatIsRunning() async {
        serve(generate: 409) { #"{"active":false,"generating":true}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        let outcome = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertEqual(outcome, .alreadyGenerating)
        XCTAssertEqual(batchReads(), 1, "a 409 reads the status again")
        XCTAssertTrue(vm.isGenerating)
        XCTAssertEqual(vm.batchStatus?.generating, true)
        vm.stopPolling()
    }

    func testAGenerate409ThatFindsNothingRunningEndsPending() async {
        serve(generate: 409) { #"{"active":false,"generating":false}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        let outcome = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertEqual(outcome, .alreadyGenerating)
        XCTAssertFalse(vm.isGenerating)
    }

    func testAGenerateThatFailsOtherwiseIsAFailureAndReadsNothing() async {
        serve(generate: 503) { #"{"active":false}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        let outcome = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertEqual(outcome, .failed)
        XCTAssertFalse(vm.isGenerating)
        XCTAssertEqual(batchReads(), 0)
    }

    func testPendingGenerateEndsWhenTheStatusReadFails() async {
        serve(statusCode: 500) { "" }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        let outcome = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertEqual(outcome, .started)
        XCTAssertFalse(vm.isGenerating, "web ends pending right after the read, whatever it answered")
        vm.stopPolling()
    }

    func testAPollStartedAfterAFailedReadShowsTheBuildWhenItReadsOne() async {
        // web's cache says generating after the request, so a failed read still ends up showing the build
        for generate in [200, 409] {
            StubURLProtocol.reset()
            let reply = Reply(#"{"active":false,"generating":true}"#)
            let code = Reply("500")
            StubURLProtocol.handler = { [weekly] req in
                let path = req.url?.path ?? ""
                if path.hasSuffix("batch-status") { return (Int(code.body)!, Data(reply.body.utf8)) }
                if path.hasSuffix("/discover/generate") { return (generate, Data(#"{"message":"queued"}"#.utf8)) }
                return (200, Data(weekly.utf8))
            }
            let vm = DiscoverViewModel(pollInterval: .milliseconds(30), generationPollInterval: .milliseconds(30))
            _ = await vm.generate(using: KimaAPIClient.stubbed())
            XCTAssertFalse(vm.isGenerating, "generate answered \(generate): the failed read ends pending")
            code.body = "200"
            await waitUntil(message: "generate answered \(generate): the poll never showed the build") { vm.isGenerating }
            vm.stopPolling()
        }
    }

    func testACancelDuringAPollReadIsNotUndoneByTheReadsAnswer() async throws {
        final class Counter: @unchecked Sendable {
            var reads = 0
            let slowRead = DispatchSemaphore(value: 0)
            var didAnswer = false
        }
        let counter = Counter()
        StubURLProtocol.handler = { [weekly] req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("batch-status") {
                counter.reads += 1
                if counter.reads > 1 {   // the poll's read is slow: it answers when the test says
                    _ = counter.slowRead.wait(timeout: .now() + 5)
                    counter.didAnswer = true
                }
                return (200, Data(#"{"active":false,"generating":true}"#.utf8))
            }
            if path.hasSuffix("/discover/batch") { return (200, Data("{}".utf8)) }
            return (200, Data(weekly.utf8))
        }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .milliseconds(20))
        await vm.load(using: KimaAPIClient.stubbed())
        await waitUntil(message: "the poll never began its read") { counter.reads >= 2 }
        let cancelled = await vm.cancelGeneration(using: KimaAPIClient.stubbed())   // its own session: not behind the slow read
        XCTAssertTrue(cancelled)
        XCTAssertFalse(vm.isGenerating)
        counter.slowRead.signal()   // the slow read answers "generating" now
        await waitUntil(message: "the slow read never answered") { counter.didAnswer }
        await waitUntil(0.3, message: "an answer read before the cancel put generating back", expectTimeout: true) {
            vm.isGenerating
        }
        XCTAssertFalse(vm.isGenerating, "an answer read before the cancel must not put generating back")
    }

    func testEachGenerateOutcomeHasItsToast() {
        typealias Outcome = DiscoverViewModel.GenerateOutcome
        XCTAssertEqual(Outcome.started.notice.message, "building this week's playlist")
        XCTAssertEqual(Outcome.started.notice.style, .success)
        XCTAssertEqual(Outcome.alreadyGenerating.notice.message, "a discover playlist is already being generated")
        XCTAssertEqual(Outcome.alreadyGenerating.notice.style, .info)
        XCTAssertEqual(Outcome.failed.notice.message, "couldn't start. try again.")
        XCTAssertEqual(Outcome.failed.notice.style, .error)
    }
}
