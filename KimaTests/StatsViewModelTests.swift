import XCTest
@testable import Kima

/// What the stats page loads: the figures for one period, the failure line of a first load, the figures kept when a
/// period switch fails (and the period the control then follows), and a retry. Seam: `StatsViewModel` over
/// `StubURLProtocol`.
@MainActor
final class StatsViewModelTests: StubHostTestCase {
    override class var hostName: String { "stats-vm.test" }

    /// A whole `/api/stats` body for `period`, with `plays` so two answers differ.
    private static func body(period: String, plays: Int = 1) -> Data {
        let counts = #"{"total":0,"heard":0}"#
        return Data("""
        {"period":"\(period)","listening":{"plays":\(plays),"estimatedSeconds":0,"distinctTracks":0,"distinctArtists":0,
        "distinctAlbums":0,"firstPlay":null,"lastPlay":null,"bySource":{},"clock":[],"peak":null,"shape":[],"drift":[],
        "topArtists":[],"topTracks":[]},
        "shelf":{"tracks":\(counts),"albums":\(counts),"artists":\(counts),
        "analysis":{"done":0,"pending":0,"failed":0,"total":0},"neverPlayed":0,"decades":[]},
        "spoken":{"audiobooks":{"seconds":0,"finished":0,"inProgress":0,"setAside":0,"topAuthors":[],"current":null},
        "podcasts":{"seconds":0,"finished":0,"inProgress":0,"subscriptions":0,"backlog":0}},
        "signature":{"concentration":null,"albumHabit":null,"era":null,"key":null,"ownedVsPlayed":[],"hourly":[]}}
        """.utf8)
    }

    /// The period a stats request asked for.
    private static func requested(_ request: URLRequest) -> String {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "period" }?.value ?? ""
    }

    /// Answers every request with the figures for the period it asked for.
    private func serveEveryPeriod() {
        StubURLProtocol.handler = { req in (200, Self.body(period: Self.requested(req))) }
    }

    /// A page already showing "all", with the request record cleared.
    private func loadedPage() async -> StatsViewModel {
        serveEveryPeriod()
        let vm = StatsViewModel(client: client)
        vm.load()
        await waitUntil(message: "the first load shows the figures") { vm.data != nil }
        StubURLProtocol.requests = []
        return vm
    }

    /// A page whose first load failed (the server answers 500), showing the error line.
    private func failedFirstLoad() async -> StatsViewModel {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = StatsViewModel(client: client)
        vm.load()
        await waitUntil(message: "the load fails") { vm.phase.failureText != nil }
        return vm
    }

    /// A page showing "all" whose switch to 30 days failed, keeping the figures.
    private func failedSwitch() async -> StatsViewModel {
        let vm = await loadedPage()
        StubURLProtocol.handler = { _ in (500, Data()) }
        vm.period = .d30
        await waitUntil(message: "the switch fails") { vm.failed }
        return vm
    }

    // MARK: - First load

    func testALoadShowsTheFiguresForThePeriod() async {
        serveEveryPeriod()
        let vm = StatsViewModel(client: client)
        XCTAssertNil(vm.data, "nothing before the first load")
        vm.load()
        await waitUntil(message: "the figures show") { vm.data != nil }
        XCTAssertEqual(vm.data?.period, "all")
        XCTAssertEqual(paths, ["/api/stats"])
        XCTAssertFalse(vm.failed)
        XCTAssertFalse(vm.reloading)
    }

    func testAFailedFirstLoadShowsTheErrorLine() async {
        let vm = await failedFirstLoad()
        XCTAssertEqual(vm.phase.failureText, "couldn't load stats")
        XCTAssertNil(vm.data)
        XCTAssertTrue(vm.failed)
    }

    func testARetryAfterAFailedFirstLoadLoadsIt() async {
        let vm = await failedFirstLoad()

        serveEveryPeriod()
        vm.retry()
        await waitUntil(message: "the retry shows the figures") { vm.data != nil }
        XCTAssertFalse(vm.failed)
        XCTAssertNil(vm.phase.failureText)
    }

    // MARK: - Period switch

    func testSwitchingThePeriodLoadsItAndShowsItsFigures() async {
        let vm = await loadedPage()
        vm.period = .d30
        await waitUntil(message: "the 30 day figures show") { vm.data?.period == "30d" }
        XCTAssertEqual(vm.shownPeriod, .d30)
        XCTAssertEqual(paths, ["/api/stats"])
        XCTAssertEqual(StubURLProtocol.requests.compactMap { Self.requested($0) }, ["30d"])
        await waitUntil(message: "the busy flag clears") { !vm.reloading }
    }

    func testTheOldFiguresStayWhileANewPeriodLoads() async {
        let vm = await loadedPage()
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { req in
            gate.wait()
            return (200, Self.body(period: Self.requested(req), plays: 9))
        }
        vm.period = .m12
        await waitUntil(message: "the page marks itself busy") { vm.reloading }
        XCTAssertEqual(vm.data?.period, "all", "the old figures stay on screen while the new ones load")
        XCTAssertEqual(vm.shownPeriod, .m12, "the control follows the tap while the switch is loading")
        gate.signal()
        await waitUntil(message: "the new figures replace them") { vm.data?.period == "12mo" }
        await waitUntil(message: "the busy flag clears") { !vm.reloading }
    }

    func testAFailedSwitchKeepsTheFiguresAndTheControlFollowsThem() async {
        let vm = await failedSwitch()
        XCTAssertEqual(vm.data?.period, "all", "the figures stay")
        XCTAssertEqual(vm.shownPeriod, .all, "the control follows the figures, not the tap")
        XCTAssertEqual(vm.period, .d30, "the failure never writes the period back")
        XCTAssertNil(vm.phase.failureText, "the page keeps its content, no error state")
        await waitUntil(message: "the busy flag clears") { !vm.reloading }
    }

    func testARetryAfterAFailedSwitchLoadsThePeriodAskedFor() async {
        let vm = await failedSwitch()

        serveEveryPeriod()
        vm.retry()
        await waitUntil(message: "the retry shows the 30 day figures") { vm.data?.period == "30d" }
        XCTAssertFalse(vm.failed)
        XCTAssertEqual(vm.shownPeriod, .d30)
    }

    func testASwitchThatLandsAfterAFailedOneClearsTheFailure() async {
        let vm = await failedSwitch()

        serveEveryPeriod()
        vm.period = .m12
        await waitUntil(message: "the 12 month figures show") { vm.data?.period == "12mo" }
        await waitUntil(message: "the busy flag clears") { !vm.reloading }
        XCTAssertFalse(vm.failed, "figures that landed still read as a failure")
        XCTAssertEqual(vm.shownPeriod, .m12)
    }

    func testARetryClearsTheFailureAtOnceNotWhenItLands() async {
        let vm = await failedFirstLoad()

        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { req in
            gate.wait()
            return (200, Self.body(period: Self.requested(req)))
        }
        vm.retry()
        XCTAssertFalse(vm.failed, "the failure line stays up while the retry loads")
        gate.signal()
        await waitUntil(message: "the retry shows the figures") { vm.data != nil }
    }

    /// Two switches while the first is still in flight: the first one's figures never show, even though its
    /// answer arrives before the second's.
    func testASupersededSwitchNeverLands() async {
        let vm = await loadedPage()
        let first = DispatchSemaphore(value: 0)
        let second = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { req in
            let period = Self.requested(req)
            (period == "30d" ? first : second).wait()
            return (200, Self.body(period: period))
        }
        vm.period = .d30
        await waitUntil(message: "the first request starts") { StubURLProtocol.requests.count == 1 }
        vm.period = .m12
        first.signal()
        await waitUntil(message: "the second request starts") { StubURLProtocol.requests.count == 2 }
        XCTAssertEqual(vm.data?.period, "all", "the superseded switch's figures landed")
        // Let the cancelled load finish (the first response is out by now): it must not end the newer one's spinner.
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(vm.reloading, "the cancelled load cleared the flag of the load that replaced it")
        second.signal()
        await waitUntil(message: "the last switch's figures show") { vm.data?.period == "12mo" }
    }

    func testSettingTheSamePeriodAgainDoesNotLoad() async {
        let vm = await loadedPage()
        vm.period = .all
        await waitUntil(0.2, message: "setting the same period sent a request", expectTimeout: true) { !paths.isEmpty }
    }

    func testTwoQuickSwitchesShowTheLastOne() async {
        let vm = await loadedPage()
        vm.period = .d30
        vm.period = .m12
        await waitUntil(message: "the last period's figures show") { vm.data?.period == "12mo" && !vm.reloading }
        XCTAssertEqual(vm.shownPeriod, .m12)
        XCTAssertFalse(vm.failed)
    }
}
