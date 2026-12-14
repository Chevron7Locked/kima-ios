import XCTest
@testable import Kima

/// What the Downloads page shows (`isLoading`, `error`) is read off its two lists' load phases, so a load that a
/// newer one supersedes cannot leave the page with a failure nobody reported.
@MainActor
final class ActiveDownloadsPhaseTests: StubHostTestCase {
    override class var hostName: String { "downloads-phase.test" }

    private var heldClient: KimaAPIClient { .held(baseURL: host) }

    private let activePath = "/api/notifications/downloads/active"

    /// What the server answers per list; a test changes it between loads.
    private final class Statuses: @unchecked Sendable {
        let lock = NSLock()
        private var values: (active: Int, failed: Int)
        init(active: Int, failed: Int) { values = (active, failed) }
        var current: (active: Int, failed: Int) {
            get { lock.withLock { values } }
            set { lock.withLock { values = newValue } }
        }
    }

    @discardableResult
    private func serve(active: Int, failed: Int) -> Statuses {
        let activePath = activePath
        let statuses = Statuses(active: active, failed: failed)
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            let now = statuses.current
            let status = path == activePath ? now.active : now.failed
            return (status, status == 200 ? Data("[]".utf8) : Data(#"{"error":"nope"}"#.utf8))
        }
        return statuses
    }

    /// Starts a first load whose active-list request is parked at the transport, and waits until it is.
    private func startHeldFirstLoad(_ vm: ActiveDownloadsViewModel, holding held: String? = nil) async -> Task<Void, Never> {
        let held = held ?? activePath
        HeldURLProtocol.heldPath = held
        let client = heldClient
        let task = Task { @MainActor in await vm.initialLoad(client: client) }
        await waitUntil(message: "the first load's request reached the server") { self.paths.contains(held) }
        HeldURLProtocol.heldPath = nil
        return task
    }

    func testAFirstLoadSupersededByAFailingRefreshLeavesTheError() async {
        let server = serve(active: 200, failed: 200)
        let vm = ActiveDownloadsViewModel()
        let first = await startHeldFirstLoad(vm)   // its failed list answers, its active list is parked
        server.current = (active: 500, failed: 500)
        await vm.cancelDownload(id: "zzz", client: heldClient, toast: ToastCenter())   // ends in a refresh that fails
        HeldURLProtocol.releaseHeld()
        await first.value
        XCTAssertNotNil(vm.error, "the refresh's failure is what the page shows")
        XCTAssertFalse(vm.isLoading)
        XCTAssertTrue(vm.downloads.isEmpty)
    }

    func testTheSpinnerShowsWhileTheFirstLoadIsInFlight() async {
        serve(active: 200, failed: 200)
        let vm = ActiveDownloadsViewModel()
        let first = await startHeldFirstLoad(vm)
        XCTAssertTrue(vm.isLoading)
        XCTAssertNil(vm.error)
        HeldURLProtocol.releaseHeld()
        await first.value
        XCTAssertFalse(vm.isLoading)
        XCTAssertNil(vm.error)
    }

    func testTheSpinnerShowsWhileOnlyTheFailedListIsStillLoading() async {
        serve(active: 200, failed: 200)
        let vm = ActiveDownloadsViewModel()
        let first = await startHeldFirstLoad(vm, holding: "/api/downloads/failed")
        XCTAssertTrue(vm.isLoading)
        HeldURLProtocol.releaseHeld()
        await first.value
        XCTAssertFalse(vm.isLoading)
    }

    func testAFailedFailedListAloneShowsItsError() async {
        serve(active: 200, failed: 500)
        let vm = ActiveDownloadsViewModel()
        await vm.initialLoad(client: client)
        XCTAssertNotNil(vm.error)
    }

    func testTheActiveListsErrorComesBeforeTheFailedListsError() async {
        serve(active: 500, failed: 404)
        let vm = ActiveDownloadsViewModel()
        await vm.initialLoad(client: client)
        let activeOnly = ActiveDownloadsViewModel()
        serve(active: 500, failed: 200)
        await activeOnly.initialLoad(client: client)
        XCTAssertNotNil(vm.error)
        XCTAssertEqual(vm.error, activeOnly.error)
    }
}
