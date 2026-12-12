import XCTest
@testable import Kima

/// The engine's events reach the controller (ticket 54): each callback the controller acts on, fired the way the
/// engine fires it, makes the controller do its part; and the controller's forwards of the snapshot show what the
/// engine says. What the controller does with each event is the other suites' (recovery, queue, prefetch).
@MainActor
final class PlaybackEngineEventsTests: XCTestCase {
    override func tearDown() { StubURLProtocol.reset() }

    func testAnItemThatEndsLoadsTheNextTrack() async throws {
        let c = PlaybackController.scriptedLoading()
        c.seedQueue(try ["a", "b"].map { try Track.fixture($0) })
        c.scriptedEngine.finish()
        await waitUntil(message: "the engine never loaded b") { c.loadedTrackId == "b" }
        XCTAssertEqual(c.currentIndex, 1)
    }

    func testAnItemThatReachesReadyFillsTheRebuildBudgetAgain() {
        let c = PlaybackController.scripted()
        let spent = PlaybackRecovery.Situation(
            content: .episode, itemId: "e1", neverReachedReady: false, wasPlaying: true, pendingSeek: nil,
            currentTime: 5, queueCount: 0, skipStep: .stop)
        for _ in 0..<3 { _ = c.recovery.decide(.itemError, spent) }
        XCTAssertEqual(c.recovery.attempts, 3)
        c.scriptedEngine.ready()
        XCTAssertEqual(c.recovery.attempts, 0)
    }

    func testAnItemThatReachesReadyWarmsTheTrackAfterIt() async throws {
        let c = PlaybackController.scriptedLoading()
        c.apiClient = .stubbed()
        c.seedQueue(try ["a", "b"].map { try Track.fixture($0) })
        c.scriptedEngine.ready()
        await waitUntil(message: "nothing was warmed") { !c.scriptedEngine.preparedStreams.isEmpty }
        XCTAssertEqual(c.scriptedEngine.preparedStreams.last?.path, "/api/library/tracks/b/stream")
    }

    func testTheControllerShowsTheEnginesMessageAndWaiting() {
        let c = PlaybackController.scripted()
        c.scriptedEngine.show(EngineScene(status: .buffering, wantsPlayback: true, audioError: "the server said no"))
        XCTAssertEqual(c.audioError, "the server said no")
        XCTAssertTrue(c.isWaitingForAudio)
    }
}
