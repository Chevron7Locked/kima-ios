import XCTest
@testable import Kima

/// The controller as the recovery module's adapter: each decision is carried out through the one load path.
/// The decisions themselves are `PlaybackRecoveryDecisionTests`; here the engine is scripted and the queue is real
/// (`scriptedLoading`), the server is the stub.
@MainActor
final class PlaybackRecoveryLoadTests: PendingLoadTestCase {

    /// What the stub's stream status answers for `a`; the ticket endpoint always answers.
    private func controller(streamStatus: Int, _ ids: String...) throws -> PlaybackController {
        let c = PlaybackController.scriptedLoading(baseURL: "https://192.0.2.1")  // never answers: a load stays pending
        c.apiClient = .stubbed()
        StubURLProtocol.handler = { req in
            if req.url?.path.hasSuffix("/auth/stream-ticket") == true {
                return (200, Data(#"{"ticket":"t","expiresIn":14400}"#.utf8))
            }
            return (streamStatus, Data())
        }
        c.seedQueue(try ids.map { try Track.fixture($0) })
        clearAtTearDown(c)
        return c
    }

    private var statusAsks: Int {
        StubURLProtocol.requests.filter { $0.url?.path == "/api/library/tracks/a/stream" }.count
    }

    private var ticketAsks: Int {
        StubURLProtocol.requests.filter { $0.url?.path.hasSuffix("/auth/stream-ticket") == true }.count
    }

    // MARK: - Ask the server

    func testALoadThatNeverPlayedAsksTheServerAndAGoneTrackLeavesTheQueue() async throws {
        let c = try controller(streamStatus: 404, "a", "b")
        c.handleFailed()
        await waitUntil(message: "the next track never loaded") { c.loadedTrackId == "b" }
        XCTAssertEqual(c.queue.map(\.id), ["b"])
        XCTAssertNotNil(c.playerNotice)
        XCTAssertEqual(statusAsks, 1)
    }

    func testAnyOtherAnswerRebuildsTheTrackAndTheServerIsNotAskedTwice() async throws {
        let c = try controller(streamStatus: 500, "a", "b")
        c.handleFailed()
        await waitUntil(message: "the rebuild never loaded") { c.loadedTrackId == "a" }
        XCTAssertEqual(c.queue.map(\.id), ["a", "b"], "a track that answers is not gone")
        c.handleFailed()
        await waitUntil(message: "the second rebuild never asked for a ticket") { self.ticketAsks == 2 }
        XCTAssertEqual(statusAsks, 1, "one gone check per load")
    }

    func testAnAnswerAfterANewerIntentIsDropped() async throws {
        let c = try controller(streamStatus: 404, "a", "b")
        c.handleFailed()
        _ = c.scriptedEngine.claimLoad()  // the user moved on while the server was being asked
        await waitUntil(message: "the server was never asked") { self.statusAsks == 1 }
        // The request is in and the answer is a main-actor hop away, so 0.3 s is slack; a guard that let
        // the answer through is caught by the mutant that removes it.
        await waitUntil(0.3, message: "a stale answer skipped the track", expectTimeout: true) {
            c.playerNotice != nil
        }
        XCTAssertEqual(c.queue.map(\.id), ["a", "b"])
    }

    // MARK: - Retry

    func testARetryFetchesAFreshTicketEachTime() async throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.ready(announcing: false)
        c.scriptedEngine.at(42)
        c.handleFailed()
        await waitUntil(message: "the first rebuild never asked for a ticket") { self.ticketAsks == 1 }
        c.scriptedEngine.ready(announcing: false)
        c.scriptedEngine.at(42)
        c.handleFailed()
        await waitUntil(message: "the second rebuild reused the rejected ticket") { self.ticketAsks == 2 }
        XCTAssertEqual(c.recovery.attempts, 2)
    }

    // MARK: - Skip and stop

    func testAMusicFailurePastTheBudgetSkipsToTheNextTrackAndSavesTheQueue() async throws {
        let c = try controller(streamStatus: 500, "a", "b")
        var saves = 0
        c.syncHook = { saves += 1 }
        c.spendTheRebuildBudget()
        c.handleFailed()
        await waitUntil(message: "the next track never loaded") { c.loadedTrackId == "b" }
        XCTAssertEqual(c.currentIndex, 1)
        XCTAssertEqual(saves, 1, "the queue's new place is saved")
    }

    func testAMusicStopKeepsTheQueueAndShowsTheUnplayableMessage() async throws {
        let c = try controller(streamStatus: 500, "a")
        c.spendTheRebuildBudget()
        await c.lockScreenSettled()
        var lockScreen = 0
        c.nowPlayingHook = { lockScreen += 1 }
        c.handleFailed()
        await c.lockScreenSettled()
        XCTAssertEqual(c.scriptedEngine.status, .error)
        XCTAssertEqual(c.scriptedEngine.audioError, "couldn't play this. tap play to try again.")
        XCTAssertEqual(c.queue.map(\.id), ["a"])
        XCTAssertEqual(lockScreen, 1, "the retry glyph is published once")
    }

    func testASingleTrackOnRepeatAllStopsInsteadOfSkippingToItself() throws {
        let c = try controller(streamStatus: 500, "a")
        c.seedRepeat(.all)
        c.spendTheRebuildBudget()
        c.handleFailed()
        XCTAssertEqual(c.scriptedEngine.status, .error)
        XCTAssertEqual(c.currentIndex, 0)
    }

    func testAnAnswerForATrackThatIsNoLongerCurrentIsDropped() async throws {
        let c = try controller(streamStatus: 404, "a", "b")
        c.handleFailed()
        c.seedQueue([try Track.fixture("b")])  // the queue changed without a new load
        await waitUntil(message: "the server was never asked") { self.statusAsks == 1 }
        await waitUntil(0.3, message: "an answer about another track skipped this one", expectTimeout: true) {
            c.playerNotice != nil
        }
        XCTAssertEqual(c.queue.map(\.id), ["b"])
    }

    // MARK: - The skip debounce

    func testARetryCancelsAPendingSkip() async throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.ready(announcing: false)
        let skip = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { skip.cancel() }
        c.skipTask = skip
        c.handleStalled()
        XCTAssertNil(c.skipTask, "a pending skip must not seek the rebuilt item")
        XCTAssertTrue(skip.isCancelled)
        await waitUntil(message: "the rebuild never asked for a ticket") { self.ticketAsks == 1 }  // no stray into the next test
    }

    func testTheStopForRepeatedStallsLeavesAPendingSkipAlone() throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.ready(announcing: false)
        for _ in 0..<PlaybackRecovery.maxAttempts { _ = c.recovery.decide(.stall, c.recoverySituation) }
        let skip = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { skip.cancel() }
        c.skipTask = skip
        c.handleStalled()
        XCTAssertEqual(c.scriptedEngine.audioError, PlaybackRecovery.Stop.stalling.message)
        XCTAssertFalse(skip.isCancelled)
        XCTAssertNotNil(c.skipTask)
    }

    // MARK: - The last known position

    func testPausingNotesWhereMusicWas() throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.at(42)
        c.pause()
        XCTAssertEqual(c.recovery.lastKnownPosition, 42)
    }

    func testTappingPauseNotesWhereMusicWas() throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.show(.playing)
        c.scriptedEngine.at(42)
        c.togglePlayPause()
        XCTAssertEqual(c.recovery.lastKnownPosition, 42)
    }

    func testTappingPauseWhileALoadIsInFlightKeepsTheOlderPosition() throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.at(42)
        c.pause()
        c.scriptedEngine.show(EngineScene(status: .loading, wantsPlayback: true))
        c.scriptedEngine.at(7)  // a load in flight has no position of its own yet
        c.togglePlayPause()
        XCTAssertEqual(c.recovery.lastKnownPosition, 42)
    }

    func testThePlayheadTickNotesWhereMusicIs() throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.tick(at: 31)
        XCTAssertEqual(c.recovery.lastKnownPosition, 31)
    }

    // MARK: - Strikes

    func testSomethingPlayingEndsTheRunOfFailedTracks() throws {
        let c = try controller(streamStatus: 500, "a", "b", "c")
        c.spendTheRebuildBudget(strikes: 2)
        XCTAssertEqual(c.recovery.strikes, 2)
        c.scriptedEngine.startPlaying()
        XCTAssertEqual(c.recovery.strikes, 0)
    }

    func testStartingNewPlaybackEndsTheRunOfFailedTracks() async throws {
        let c = try controller(streamStatus: 500, "a", "b", "c")
        c.spendTheRebuildBudget(strikes: 2)
        c.play(tracks: [try Track.fixture("d")])
        XCTAssertEqual(c.recovery.strikes, 0)
        await waitUntil(message: "the new track never asked for a ticket") { self.ticketAsks == 1 }  // no stray into the next test
    }

    func testAnAudiobooksTimeIsNotTheMusicPosition() throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.at(42)
        c.pause()
        c.playbackType = .audiobook(.singleFile())
        c.scriptedEngine.at(77)
        c.pause()
        XCTAssertEqual(c.recovery.lastKnownPosition, 42)
    }

    // MARK: - One load path

    func testTappingPlayOnAnErroredBookRebuildsItPlaying() async throws {
        let c = try controller(streamStatus: 500, "a")
        c.playbackType = .audiobook(.singleFile())
        c.longFormSession = c.makeLongFormSession(client: .stubbed(), policy: .standard)
        c.scriptedEngine.show(EngineScene(status: .error))
        c.togglePlayPause()
        await waitUntil(message: "the book never reloaded") { !c.scriptedEngine.loads.isEmpty }
        XCTAssertTrue(c.scriptedEngine.wantsPlayback)
    }

    func testTappingPlayOnAnErroredEpisodeRebuildsItPlaying() async throws {
        let c = try controller(streamStatus: 500)   // long-form runs with an empty queue
        let ep = try Episode.fixture("e1")
        c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
        c.longFormSession = c.makeLongFormSession(client: .stubbed(), policy: .standard)
        c.scriptedEngine.show(EngineScene(status: .error))
        c.togglePlayPause()
        await waitUntil(message: "the episode never reloaded") { !c.scriptedEngine.loads.isEmpty }
        XCTAssertTrue(c.scriptedEngine.wantsPlayback)
    }

    /// A load that lands moves the playhead to the new stream's start: the lock screen is told even when the item and
    /// the display state are what they were (a rebuild, a book's next file, the same track played again).
    func testALoadLandingPublishesEvenWhenItemAndDisplayAreUnchanged() async throws {
        let c = try controller(streamStatus: 500, "a")
        c.scriptedEngine.show(EngineScene(status: .loading, wantsPlayback: true))
        await c.lockScreenSettled()
        var lockScreen = 0
        c.nowPlayingHook = { lockScreen += 1 }
        c.loadCurrentTrack(autoplay: true)
        await waitUntil(message: "the load never landed") { !c.scriptedEngine.loads.isEmpty }
        await c.lockScreenSettled()
        XCTAssertEqual(lockScreen, 1)
    }

    func testReloadingWithNothingQueuedClaimsNothing() throws {
        let c = PlaybackController.scriptedLoading()
        c.loadCurrentItem(from: .resumePoint, autoplay: true)
        XCTAssertEqual(c.scriptedEngine.loadEpoch, 0)
    }
}
