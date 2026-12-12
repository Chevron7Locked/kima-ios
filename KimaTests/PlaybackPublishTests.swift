import XCTest
@testable import Kima

/// Every way the current index moves to a track that loads shows it on the lock screen and saves the
/// queue's place: next, previous, a jump, the sleep timer's lined-up track and a recovery skip.
@MainActor
final class PlaybackPublishTests: PendingLoadTestCase {

    private struct Counts { var lockScreen = 0, saves = 0 }

    /// Two tracks, a load that stays pending (a host that never answers), and the two hooks counted.
    private func rig(at index: Int = 0) async throws -> (PlaybackController, () -> Counts) {
        let c = PlaybackController.silentLoading(baseURL: "https://192.0.2.1")
        c.apiClient = .stubbed()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b")])
        c.seedCursor(at: index)
        clearAtTearDown(c)
        await c.lockScreenSettled()   // the seed's own publish is not what is counted
        var counts = Counts()
        c.nowPlayingHook = { counts.lockScreen += 1 }
        c.syncHook = { counts.saves += 1 }
        return (c, { counts })
    }

    /// The load asked for its ticket (nothing is left to record into the next test's stub) and the lock
    /// screen's feed has taken its turn.
    private func loadStarted(_ c: PlaybackController) async {
        await waitUntil(message: "the load never asked for a ticket") {
            StubURLProtocol.requests.contains { $0.url?.path.hasSuffix("/auth/stream-ticket") == true }
        }
        await c.lockScreenSettled()
    }

    private func assertPublished(_ counts: Counts, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThan(counts.lockScreen, 0, "\(what) shows the new track on the lock screen", file: file, line: line)
        XCTAssertEqual(counts.saves, 1, "\(what) saves the queue's place once", file: file, line: line)
    }

    func testNextPublishesTheNewTrack() async throws {
        let (c, counts) = try await rig()
        c.next()
        XCTAssertEqual(c.currentIndex, 1)
        await loadStarted(c)
        assertPublished(counts(), "next")
    }

    func testPreviousPublishesTheNewTrack() async throws {
        let (c, counts) = try await rig(at: 1)
        c.engine.currentTime = 0
        c.previous()
        XCTAssertEqual(c.currentIndex, 0)
        await loadStarted(c)
        assertPublished(counts(), "previous")
    }

    func testAJumpPublishesTheNewTrack() async throws {
        let (c, counts) = try await rig()
        c.jumpTo(index: 1)
        XCTAssertEqual(c.currentIndex, 1)
        await loadStarted(c)
        assertPublished(counts(), "a jump")
    }

    func testTheSleepTimersLinedUpTrackIsPublished() async throws {
        let (c, counts) = try await rig()
        c.sleepTimer.endPolicy = .endOfTrack
        XCTAssertTrue(c.consumeSleepAfterCurrentItem())
        XCTAssertEqual(c.currentIndex, 1)
        await loadStarted(c)
        assertPublished(counts(), "the sleep timer")
    }

    func testARecoverySkipPublishesTheNewTrack() async throws {
        let (c, counts) = try await rig()
        c.spendTheRebuildBudget()
        c.handleFailed()
        XCTAssertEqual(c.currentIndex, 1)
        await loadStarted(c)
        assertPublished(counts(), "a recovery skip")
    }
}
