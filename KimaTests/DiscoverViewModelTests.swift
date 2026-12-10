import XCTest
@testable import Kima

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

    func testBuildPastTheTimeoutRefetchesAndSaysSo() async throws {
        let active = #"{"active":true,"status":"downloading"}"#
        StubURLProtocol.handler = { [weekly] req in
            (200, Data((req.url?.path.hasSuffix("batch-status") == true ? active : weekly).utf8))
        }
        let vm = DiscoverViewModel(pollInterval: .milliseconds(50), pollTimeout: 0.1)
        let client = KimaAPIClient.stubbed()
        await vm.load(using: client)
        XCTAssertTrue(vm.isGenerating)
        let fetchesBefore = StubURLProtocol.requests.filter { $0.url?.path.hasSuffix("/discover/current") == true }.count

        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(vm.isGenerating)
        XCTAssertTrue(vm.stoppedWatchingBuild)
        let fetchesAfter = StubURLProtocol.requests.filter { $0.url?.path.hasSuffix("/discover/current") == true }.count
        XCTAssertGreaterThan(fetchesAfter, fetchesBefore)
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

    private func serve(status: @escaping () -> String) {
        StubURLProtocol.handler = { [weekly] req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("batch-status") { return (200, Data(status().utf8)) }
            if path.hasSuffix("/discover/generate") { return (200, Data(#"{"message":"queued"}"#.utf8)) }
            return (200, Data(weekly.utf8))
        }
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
        final class Reply: @unchecked Sendable { var body = #"{"active":false,"generating":true}"# }
        let reply = Reply()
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
        await waitUntil(message: "batch-status was not read again") {
            StubURLProtocol.requests.filter { $0.url?.path.hasSuffix("batch-status") == true }.count >= 3
        }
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
        let started = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertTrue(started)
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
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .milliseconds(20))
        await vm.load(using: KimaAPIClient.stubbed())
        try await Task.sleep(for: .milliseconds(300))
        let reads = StubURLProtocol.requests.filter { $0.url?.path.hasSuffix("batch-status") == true }.count
        XCTAssertEqual(reads, 1, "a running week is read on the week interval, whatever `generating` says")
        vm.stopPolling()
    }

    func testPendingGenerateStaysWhenTheReadSaysAWeekIsRunning() async {
        serve { #"{"active":true,"status":"scanning","generating":false}"# }
        let vm = DiscoverViewModel(pollInterval: .seconds(60), generationPollInterval: .seconds(60))
        _ = await vm.generate(using: KimaAPIClient.stubbed())
        XCTAssertTrue(vm.isGenerating)
        vm.stopPolling()
    }
}
