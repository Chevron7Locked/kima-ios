import XCTest
@testable import Kima

/// The seam's second adapter (ticket 55): a controller plays out "ready, playing, stall, error" through
/// `ScriptedEngine`, and the adapter answers the controller's commands the way `PlaybackEngine` does. No audio
/// plays and no timer runs: the story is in the test.
@MainActor
final class ScriptedEngineTests: PendingLoadTestCase {
    /// A controller playing track "a" (of a, b) whose first load has landed.
    private func playing() async throws -> PlaybackController {
        let c = PlaybackController.scriptedLoading()
        clearAtTearDown(c)
        c.play(tracks: [try Track.fixture("a"), try Track.fixture("b")])
        await waitUntil(message: "the engine never loaded a") { c.loadedTrackId == "a" }
        return c
    }

    /// The first load reached ready, started to play, and has been playing up to `seconds`.
    private func playingUp(to seconds: Double, _ c: PlaybackController) {
        c.scriptedEngine.ready()
        c.scriptedEngine.startPlaying()
        c.scriptedEngine.tick(at: seconds)
    }

    func testAPlayIsALoadThatWaitsForTheItemToBeReady() async throws {
        let c = try await playing()
        XCTAssertEqual(c.scriptedEngine.loads.count, 1)
        XCTAssertTrue(c.scriptedEngine.loads.first?.autoplay == true)
        XCTAssertTrue(c.isWaitingForAudio, "loading, and the listener wants sound")
        XCTAssertFalse(c.isPlaying)
    }

    func testReadyThenPlayingIsAudibleAndWarmsTheNextTrack() async throws {
        let c = try await playing()
        c.apiClient = .stubbed()
        c.scriptedEngine.ready()
        c.scriptedEngine.startPlaying()
        XCTAssertTrue(c.isPlaying)
        XCTAssertFalse(c.isWaitingForAudio)
        await waitUntil(message: "nothing was warmed") { !c.scriptedEngine.preparedStreams.isEmpty }
        XCTAssertEqual(c.scriptedEngine.preparedStreams.last?.path, "/api/library/tracks/b/stream")
    }

    func testAStallRebuildsTheTrackWhereItStoppedAndKeepsPlaying() async throws {
        let c = try await playing()
        playingUp(to: 42, c)
        c.scriptedEngine.stall()
        await waitUntil(message: "no rebuild after the stall") { c.scriptedEngine.loads.count == 2 }
        let rebuild = try XCTUnwrap(c.scriptedEngine.loads.last)
        XCTAssertEqual(rebuild.url.path, "/api/library/tracks/a/stream")
        XCTAssertEqual(rebuild.seekTo, 42, "the rebuild starts where the stream stopped")
        XCTAssertTrue(rebuild.autoplay)
        XCTAssertEqual(c.currentIndex, 0, "a stall never skips")
    }

    func testAStallThatKeepsHappeningAtOnePlaceStopsAfterTheBudgetWithTheEnginesMessage() async throws {
        let c = try await playing()
        playingUp(to: 42, c)
        for rebuild in 1...PlaybackRecovery.maxAttempts {
            c.scriptedEngine.stall()
            await waitUntil(message: "no rebuild \(rebuild)") { c.scriptedEngine.loads.count == rebuild + 1 }
        }
        c.scriptedEngine.stall()
        XCTAssertEqual(c.audioError, "playback keeps stalling. tap play to try again.")
        XCTAssertEqual(c.scriptedEngine.loads.count, PlaybackRecovery.maxAttempts + 1, "no rebuild past the budget")
    }

    func testAnItemErrorAfterPlayingRebuildsTheTrackAtItsPosition() async throws {
        let c = try await playing()
        playingUp(to: 17, c)
        c.scriptedEngine.fail()
        XCTAssertEqual(c.audioError, "playback failed — tap to retry", "the engine's own message shows until the rebuild")
        await waitUntil(message: "no rebuild after the failure") { c.scriptedEngine.loads.count == 2 }
        XCTAssertEqual(c.scriptedEngine.loads.last?.seekTo, 17)
    }

    func testAnItemThatPlaysToItsEndLoadsTheNextTrack() async throws {
        let c = try await playing()
        playingUp(to: 200, c)
        c.scriptedEngine.finish()
        await waitUntil(message: "the engine never loaded b") { c.loadedTrackId == "b" }
        XCTAssertEqual(c.currentIndex, 1)
    }

    // MARK: - The adapter answers commands as the real engine does

    func testAnIdleOrFailedEngineIgnoresPlay() {
        let e = ScriptedEngine()
        e.play()
        XCTAssertFalse(e.snapshot.isWaitingForAudio)
        e.show(EngineScene(status: .error, audioError: "x"))
        e.play()
        XCTAssertEqual(e.snapshot.audioError, "x")
        XCTAssertEqual(e.playCalls, 2, "the call is recorded even when the engine ignores it")
    }

    func testALoadClaimsThePlayerAndASeekBeforeReadyBecomesTheStart() throws {
        let e = ScriptedEngine()
        let epoch = e.snapshot.loadEpoch
        e.load(url: try XCTUnwrap(URL(string: "https://stub.test/a")), autoplay: false, seekTo: nil, speed: 1)
        XCTAssertEqual(e.snapshot.loadEpoch, epoch + 1)
        XCTAssertEqual(e.snapshot.status, .loading)
        e.seek(to: 30)
        XCTAssertEqual(e.snapshot.pendingSeek, 30)
        e.ready()
        XCTAssertNil(e.snapshot.pendingSeek)
        XCTAssertEqual(e.currentTime, 30)
        XCTAssertEqual(e.snapshot.status, .paused)
    }
}
