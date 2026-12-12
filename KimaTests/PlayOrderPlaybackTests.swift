import XCTest
@testable import Kima

/// The controller acts on the play order's answer: the track it answers is the track the engine is told to load,
/// and a stop or a replay loads nothing. The answers themselves are PlayOrderTests'.
@MainActor
final class PlayOrderPlaybackTests: XCTestCase {
    override func tearDown() { StubURLProtocol.reset() }

    private func controller(_ ids: String..., startAt: Int = 0, seed: UInt64 = 1, shuffle: Bool = false) throws -> PlaybackController {
        StubURLProtocol.handler = { _ in (200, Data(#"{"ticket":"t","expiresIn":14400}"#.utf8)) }
        let c = PlaybackController.silent()
        c.engine.activateSession = { _ in }
        c.syncHook = nil
        c.streamSource = StreamSource(server: c.server, client: .stubbed())
        c.order = PlayOrder(generator: SeededGenerator(seed: seed))
        c.order.replace(with: try ids.map { try Track.fixture($0) }, startAt: startAt, shuffle: shuffle)
        return c
    }

    /// The track id the engine's current stream URL is for.
    private func loadedId(_ c: PlaybackController) -> String? {
        let parts = c.engine.flacSeek.source?.pathComponents ?? []
        guard let at = parts.firstIndex(of: "tracks"), parts.indices.contains(at + 1) else { return nil }
        return parts[at + 1]
    }

    private func waitForLoad(of id: String, _ c: PlaybackController, line: UInt = #line) async {
        await waitUntil(message: "the engine never loaded \(id)", line: line) { self.loadedId(c) == id }
    }

    func testNextLoadsTheTrackPlayOrderAnswers() async throws {
        let c = try controller("a", "b", "c")
        c.next()
        await waitForLoad(of: "b", c)
        XCTAssertEqual(c.currentIndex, 1)
    }

    func testNextUnderShuffleLoadsTheNextInShuffleOrder() async throws {
        let c = try controller("a", "b", "c", "d", "e", seed: 11, shuffle: true)
        let expected = c.queue[c.order.playOrder[1]].id
        c.next()
        await waitForLoad(of: expected, c)
    }

    func testPreviousLoadsTheTrackBeforeWhenNearTheStartOfTheCurrentOne() async throws {
        let c = try controller("a", "b", "c", startAt: 2)
        c.previous()
        await waitForLoad(of: "b", c)
    }

    func testPreviousPastThreeSecondsRestartsTheCurrentTrackInstead() async throws {
        let c = try controller("a", "b", "c", startAt: 1)
        c.engine.currentTime = 4
        let epoch = c.engine.loadEpoch
        c.previous()
        XCTAssertEqual(c.currentIndex, 1)
        XCTAssertEqual(c.engine.loadEpoch, epoch, "a restart reloads nothing")
    }

    func testTrackEndedLoadsTheNextTrack() async throws {
        let c = try controller("a", "b")
        c.handleEnded()
        await waitForLoad(of: "b", c)
    }

    func testTrackEndedAtTheEndOfTheQueueLoadsNothing() async throws {
        let c = try controller("a", "b", startAt: 1)
        let epoch = c.engine.loadEpoch
        c.handleEnded()
        XCTAssertEqual(c.engine.loadEpoch, epoch)
        XCTAssertEqual(c.currentIndex, 1)
    }

    func testTrackEndedWithRepeatOneLoopsWithoutReloading() async throws {
        let c = try controller("a", "b")
        c.order.setRepeat(.one)
        let epoch = c.engine.loadEpoch
        c.handleEnded()
        XCTAssertEqual(c.engine.loadEpoch, epoch)
        XCTAssertEqual(c.currentIndex, 0)
    }

    func testTrackEndedWithRepeatOneRestartsAPausedItemAndPlaysIt() async throws {
        let c = try controller("a", "b")
        c.order.setRepeat(.one)
        c.engine.status = .paused      // an idle engine ignores play(), so the loop's play() would be unseen
        c.handleEnded()
        XCTAssertTrue(c.engine.wantsPlayback, "the loop plays again, it does not wait for a tap")
    }

    func testJumpLoadsThatTrackAndIgnoresAnIndexOutOfBounds() async throws {
        let c = try controller("a", "b", "c")
        c.jumpTo(index: 7)
        XCTAssertEqual(c.currentIndex, 0)
        XCTAssertEqual(c.engine.loadEpoch, 0, "nothing was claimed")
        c.jumpTo(index: 2)
        await waitForLoad(of: "c", c)
    }

    func testAFailureSkipsToTheTrackAfterAndLoadsIt() async throws {
        let c = try controller("a", "b", "c")
        c.applyMusicFailurePolicy()
        await waitForLoad(of: "b", c)
    }

    func testTheSleepTimerLinesUpTheNextTrackPaused() async throws {
        let c = try controller("a", "b")
        c.sleepTimer.endPolicy = .endOfTrack
        c.handleEnded()
        await waitForLoad(of: "b", c)
        XCTAssertEqual(c.currentIndex, 1)
        XCTAssertFalse(c.engine.isPlaying)
    }

    func testAFailureUnderRepeatOneStillSkipsAhead() async throws {
        let c = try controller("a", "b", "c")
        c.order.setRepeat(.one)
        c.applyMusicFailurePolicy()
        await waitForLoad(of: "b", c)
        XCTAssertEqual(c.currentIndex, 1)
    }

    func testPlayStartsAtTheGivenTrack() async throws {
        let c = try controller("a")
        c.play(tracks: try ["x", "y", "z"].map { try Track.fixture($0) }, startAt: 2)
        await waitForLoad(of: "z", c)
        XCTAssertEqual(c.currentIndex, 2)
    }

    func testARestoredQueueRestsAtItsCursorWithNothingLoaded() throws {
        let c = try controller()
        c.hydrateFromServer(queue: try ["x", "y", "z"].map { try Track.fixture($0) }, currentIndex: 1, isShuffle: false)
        XCTAssertEqual(c.queue.map(\.id), ["x", "y", "z"])
        XCTAssertEqual(c.currentIndex, 1)
        XCTAssertNil(loadedId(c))
    }

    // MARK: A track gone from the server

    func testAGoneTrackLeavesTheQueueAndTheNextOneLoads() async throws {
        let c = try controller("a", "b", "c")
        c.skipGoneTrack()
        XCTAssertEqual(c.queue.map(\.id), ["b", "c"])
        await waitForLoad(of: "b", c)
        XCTAssertNotNil(c.playerNotice)
    }

    func testPrefetchWarmsTheTrackPlayOrderAnswersAfterTheEnd() async throws {
        let c = try controller("a", "b", "c", "d", "e", seed: 11, shuffle: true)
        c.apiClient = .stubbed()
        let expected = c.queue[c.order.playOrder[1]].id
        c.prefetchNextStream()
        await waitUntil(message: "nothing was warmed") { c.engine.prefetchedAsset != nil }
        XCTAssertEqual(c.engine.prefetchedAsset?.url.path, "/api/library/tracks/\(expected)/stream")
    }

    // MARK: Repeat one

    func testUnderRepeatOneTheFirstNextRestartsAndAFreshlyLoadedTrackArmsItAgain() async throws {
        let c = try controller("a", "b", "c")
        c.order.setRepeat(.one)
        let epoch = c.engine.loadEpoch
        c.next()
        XCTAssertEqual(c.engine.loadEpoch, epoch, "the first next restarts the track")
        XCTAssertEqual(c.currentIndex, 0)
        c.next()
        await waitForLoad(of: "b", c)
        let loaded = c.engine.loadEpoch
        c.next()
        XCTAssertEqual(c.engine.loadEpoch, loaded, "the newly loaded track restarts on its first next too")
        XCTAssertEqual(c.currentIndex, 1)
    }

    func testARestartAlreadyUsedDoesNotStopTheTrackEndingFromLooping() async throws {
        let c = try controller("a", "b", "c")
        c.order.setRepeat(.one)
        c.next()
        let epoch = c.engine.loadEpoch
        c.handleEnded()
        XCTAssertEqual(c.engine.loadEpoch, epoch)
        XCTAssertEqual(c.currentIndex, 0)
    }

    func testTheRepeatButtonCyclesOffAllOne() throws {
        let c = try controller("a")
        c.cycleRepeat()
        XCTAssertEqual(c.repeatMode, .all)
        c.cycleRepeat()
        XCTAssertEqual(c.repeatMode, .one)
    }

    func testRepeatOneWarmsNothingBecauseTheTrackLoopsOnItself() async throws {
        let c = try controller("a", "b")
        c.apiClient = .stubbed()
        c.order.setRepeat(.one)
        c.prefetchNextStream()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(c.engine.prefetchedAsset)
    }

    // MARK: Queue edits and a restored queue

    func testPlayNextPutsTheTrackRightAfterTheCurrentOne() throws {
        let c = try controller("a", "b", "c")
        c.playNext(try Track.fixture("x"))
        XCTAssertEqual(c.queue.map(\.id), ["a", "x", "b", "c"])
    }

    func testClearingTheUpcomingTracksSyncsOnlyWhenSomethingWasRemoved() throws {
        let c = try controller("a", "b")
        var syncs = 0
        c.syncHook = { syncs += 1 }
        c.clearUpcoming()
        XCTAssertEqual(c.queue.map(\.id), ["a"])
        XCTAssertEqual(syncs, 1)
        c.clearUpcoming()
        XCTAssertEqual(syncs, 1, "nothing was left to clear")
    }

    func testARestoredShuffledQueueKeepsItsShuffleAndLeadsWithItsCurrentTrack() throws {
        let c = try controller()
        c.hydrateFromServer(queue: try ["x", "y", "z"].map { try Track.fixture($0) }, currentIndex: 1, isShuffle: true)
        XCTAssertTrue(c.isShuffle)
        XCTAssertEqual(c.order.shuffleOrder.first, 1)
        XCTAssertEqual(c.order.shuffleOrder.sorted(), [0, 1, 2])
    }

    func testAFullerCopyOfTheCurrentTrackReplacesTheBareOneInTheQueue() throws {
        let c = try controller("a", "b")
        c.hydratedTracks["a"] = Track.fixture("a", artist: .ref(id: "ar", name: "Ann"))
        c.hydrateCurrentTrackCoverIfNeeded()
        XCTAssertEqual(c.queue[0].artist?.name, "Ann")
        XCTAssertNil(c.queue[1].artist)
    }

    // MARK: The engine lets go of a gone track

    func testTheEngineLetsGoOfTheOnlyTrackWhenItGoesMissing() async throws {
        let c = try controller("a")
        c.jumpTo(index: 0)
        await waitForLoad(of: "a", c)
        c.skipGoneTrack()
        XCTAssertTrue(c.queue.isEmpty)
        XCTAssertNil(loadedId(c), "the engine let go of the gone track")
        XCTAssertEqual(c.engine.status, .idle)
    }

    func testTheEngineLetsGoOfAGoneLastTrackToo() async throws {
        let c = try controller("a", "b")
        c.jumpTo(index: 1)
        await waitForLoad(of: "b", c)
        c.skipGoneTrack()
        XCTAssertEqual(c.queue.map(\.id), ["a"])
        XCTAssertEqual(c.currentIndex, 0, "it rests on the last real track")
        XCTAssertNil(loadedId(c))
    }
}
