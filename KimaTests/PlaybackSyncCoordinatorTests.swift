import XCTest
@testable import Kima

/// Queue sync with the server: no polling while a queue is loaded, and saves that reach the
/// server one at a time in the order they were made.
@MainActor
final class PlaybackSyncCoordinatorTests: XCTestCase {

    /// The order test's own host, so its record is scoped to its client (the other tests use `.stubbed()`).
    private static let serverURL = URL(string: "https://playback-sync.test")!
    private static let savePath = "/api/playback-state"
    /// How long a save that must not go out yet is watched for (not measured: the same 0.3 s the repo's other absence
    /// windows use). A reordering is a few awaits, so the mutant fails at the first poll; the check false-greens
    /// only if a reordered save is delayed past the budget.
    private static let absenceBudget = 0.3

    override func tearDown() {
        HeldURLProtocol.reset()
        StubURLProtocol.reset()
    }

    /// The `currentIndex` of each save sent to `serverURL`, in the order they reached the server, whether the
    /// transport parked or answered them.
    private func saveIndices() -> [Int?] {
        StubURLProtocol.posts(to: Self.savePath, host: Self.serverURL.host).map { $0["currentIndex"] as? Int }
    }

    private func controller(queued ids: [String]) throws -> PlaybackController {
        let c = PlaybackController.scripted()
        c.seedQueue(try ids.map(Track.fixture))
        return c
    }

    private func gets() -> Int {
        StubURLProtocol.requests.filter { $0.httpMethod == "GET" && $0.url?.path.hasSuffix("/playback-state") == true }.count
    }

    func testNoPollingWhileAQueueIsLoaded() async throws {
        StubURLProtocol.handler = { _ in (200, Data("null".utf8)) }
        let c = try controller(queued: ["a"])
        let sync = PlaybackSyncCoordinator(controller: c, client: .stubbed())
        sync.pollInterval = .milliseconds(50)
        sync.start()
        try await Task.sleep(for: .milliseconds(450))
        sync.stop()
        XCTAssertEqual(gets(), 1, "only the launch fetch; a loaded queue is never replaced")
    }

    func testPollingWhileNothingIsLoaded() async throws {
        StubURLProtocol.handler = { _ in (200, Data("null".utf8)) }
        let c = try controller(queued: [])
        let sync = PlaybackSyncCoordinator(controller: c, client: .stubbed())
        sync.pollInterval = .milliseconds(50)
        sync.start()
        try await Task.sleep(for: .milliseconds(450))
        sync.stop()
        XCTAssertGreaterThan(gets(), 2)
    }

    func testAnOlderSaveCannotLandAfterANewerOne() async throws {
        // One client whose transport parks a request without blocking the session, so a second request on it can
        // reach the server while the first is unanswered. `StubURLProtocol` answers one request at a time per client:
        // the newer save could never overtake the older one there, and this test could not fail.
        HeldURLProtocol.heldPath = Self.savePath
        StubURLProtocol.handler = { _ in (200, Data(#"{"playbackType":"track","currentIndex":0,"isShuffle":false}"#.utf8)) }
        let c = try controller(queued: ["a", "b"])
        let sync = PlaybackSyncCoordinator(controller: c, client: .held(baseURL: Self.serverURL))
        sync.saveDelay = .milliseconds(10)
        sync.scheduleStateSave()
        await waitUntil(5, message: "precondition: the first save never went out") { self.saveIndices().count == 1 }
        c.seedCursor(at: 1)
        sync.scheduleStateSave()
        // The newer save queues behind the parked older one: it must not reach the server until that is answered.
        await waitUntil(Self.absenceBudget, message: "the newer save reached the server while the older one was unanswered",
                        expectTimeout: true) { self.saveIndices().count > 1 }
        // The held path stays set, so each save parks in turn: one release answers the older, then the newer arrives
        // and parks, and a second release answers it.
        HeldURLProtocol.releaseHeld()
        await waitUntil(5, message: "the newer save never went out after the older one was answered") { self.saveIndices().count == 2 }
        HeldURLProtocol.releaseHeld()
        XCTAssertEqual(saveIndices(), [0, 1], "the saves reached the server in the order they were made")
        withExtendedLifetime((sync, c)) {}
    }

    func testSavesInAQuickRowSendOnlyTheNewest() async throws {
        StubURLProtocol.handler = { _ in (200, Data(#"{"playbackType":"track","currentIndex":0,"isShuffle":false}"#.utf8)) }
        let c = try controller(queued: ["a", "b", "c"])
        let sync = PlaybackSyncCoordinator(controller: c, client: .stubbed())
        sync.saveDelay = .milliseconds(50)
        for i in 0..<3 {
            c.seedCursor(at: i)
            sync.scheduleStateSave()
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(StubURLProtocol.posts(to: "/playback-state").map { $0["currentIndex"] as? Int }, [2])
    }
}
