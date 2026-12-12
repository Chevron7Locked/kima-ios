import XCTest
@testable import Kima

@MainActor
final class PlaybackQueueTests: XCTestCase {

    override func tearDown() { StubURLProtocol.reset() }

    private func controller() -> PlaybackController {
        PlaybackController.scripted(baseURL: "http://test.local")
    }

    func testFullStopOnSingleTrackKeepsQueue() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a")])
        c.spendTheRebuildBudget()
        c.handleFailed()
        XCTAssertEqual(c.queue.map(\.id), ["a"])
        XCTAssertEqual(c.scriptedEngine.status, .error)
        XCTAssertNotNil(c.scriptedEngine.audioError)
    }

    func testThirdFailureKeepsQueueAndPlace() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b"), try Track.fixture("c")], startAt: 1)
        c.spendTheRebuildBudget(strikes: 2)
        c.handleFailed()
        XCTAssertEqual(c.currentIndex, 1)
        XCTAssertEqual(c.queue.count, 3)
        XCTAssertEqual(c.scriptedEngine.status, .error)
    }

    func testEnqueueUnderShuffleExtendsPlayOrder() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b"), try Track.fixture("c")], startAt: 1, shuffle: true)
        let before = c.order.shuffleOrder
        c.enqueue(tracks: [try Track.fixture("d"), try Track.fixture("e")])
        XCTAssertEqual(c.order.shuffleOrder, before + [3, 4])
        XCTAssertEqual(c.queue.count, 5)
    }

    func testPausedSeekUpdatesTimes() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a")])
        c.seek(to: 42)
        XCTAssertEqual(c.displayTime, 42)
        XCTAssertEqual(c.scriptedEngine.currentTime, 42)
        XCTAssertEqual(c.recovery.lastKnownPosition, 42)
    }

    func testLoadKeepsSessionMode() {
        let c = controller()
        c.scriptedEngine.claimAudioSession(mode: .spokenAudio)
        c.scriptedEngine.claimAudioSession(mode: nil)
        XCTAssertEqual(c.scriptedEngine.sessionMode, .spokenAudio)
    }

    func testPlayClearsVibeSession() throws {
        let c = controller()
        c.playVibeQueue([try Track.fixture("a")], origin: .playSimilar, similarities: ["a": 1])
        XCTAssertTrue(c.isVibeQueue)
        c.play(tracks: [try Track.fixture("b")])
        XCTAssertFalse(c.isVibeQueue)
        XCTAssertNil(c.queueOrigin)
        XCTAssertTrue(c.vibeSimilarities.isEmpty)
    }

    func testEveryVibeQueueTurnsTheButtonOnButOnlyPlaySimilarShowsAScore() throws {
        let c = controller()
        for origin in [QueueOrigin.songPath, .blend] {
            c.playVibeQueue([try Track.fixture("a"), try Track.fixture("b")], origin: origin, similarities: ["a": 0.9])
            XCTAssertTrue(c.isVibeQueue, origin.name)
            XCTAssertNil(c.vibeMatchScore, origin.name)
        }
        c.playVibeQueue([try Track.fixture("a"), try Track.fixture("b")], origin: .playSimilar, similarities: ["a": 1, "b": 0.42])
        XCTAssertEqual(c.vibeMatchScore, 100)
        XCTAssertFalse(c.isShuffle)
    }

    func testShuffleIgnoredDuringVibeQueue() throws {
        let c = controller()
        c.play(tracks: [try Track.fixture("a"), try Track.fixture("b")])
        c.queueOrigin = .songPath
        c.toggleShuffle()
        XCTAssertFalse(c.isShuffle)
        c.queueOrigin = nil
        c.toggleShuffle()
        XCTAssertTrue(c.isShuffle)
    }

    func testReplaceGateAsksOnlyDuringVibeQueue() async {
        let c = controller()
        let free = await c.confirmVibeReplace(with: .blend)
        XCTAssertTrue(free)
        c.queueOrigin = .songPath
        let answer = Task { await c.confirmVibeReplace(with: .playSimilar) }
        await waitUntil { c.vibeReplacePrompt != nil }   // the next assert is the fact this waited for
        XCTAssertEqual(c.vibeReplacePrompt?.question, "replace the song path with similar tracks?")
        c.resolveVibeReplace(true)
        let confirmed = await answer.value
        XCTAssertTrue(confirmed)
        XCTAssertNil(c.vibeReplacePrompt)
    }

    private var book: LongFormPlaybackType {
        .audiobook(BookSession(bookId: "b", totalDuration: 10, files: [AudiobookTrack(index: 1, startOffset: 0, duration: 10)]))
    }

    private func podcast() throws -> LongFormPlaybackType {
        let ep = try JSONDecoder().decode(Episode.self, from: Data(
            #"{"id":"e","title":"e","duration":10,"publishedAt":"2026-01-01T00:00:00Z"}"#.utf8))
        return .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
    }

    func testPlayNextDuringLongFormSaysWhatStopped() throws {
        let c = controller()
        c.playbackType = book
        XCTAssertEqual(c.playNext(try Track.fixture("a")), .stoppedAudiobook)
        c.playbackType = try podcast()
        XCTAssertEqual(c.playNext(try Track.fixture("a")), .stoppedPodcast)
    }

    func testAddToQueueDuringAnAudiobookReplacesItAndSaysSo() throws {
        let c = controller()
        c.playbackType = book
        XCTAssertEqual(c.enqueue(track: try Track.fixture("a")), .stoppedAudiobook)
        XCTAssertEqual(c.queue.map(\.id), ["a"])
        XCTAssertFalse(c.playbackType.isLongForm)
    }

    func testAddToQueueDuringAPodcastReplacesItAndSaysSo() throws {
        let c = controller()
        c.playbackType = try podcast()
        XCTAssertEqual(c.enqueue(tracks: [try Track.fixture("a"), try Track.fixture("b")]), .stoppedPodcast)
        XCTAssertEqual(c.queue.map(\.id), ["a", "b"])
    }

    func testAddToQueueWhenIdleStartsAndWithAQueueAppends() throws {
        let c = controller()
        XCTAssertEqual(c.enqueue(track: try Track.fixture("a")), .startedIdle)
        XCTAssertEqual(c.enqueue(track: try Track.fixture("b")), .added)
        XCTAssertEqual(c.queue.map(\.id), ["a", "b"])
        XCTAssertEqual(c.currentIndex, 0, "adding never moves the current track")
    }

    func testRestoredTrackShowsItsOwnLengthAndCanBeSeekedBeforePlay() throws {
        let c = controller()
        c.hydrateFromServer(queue: [try Track.fixture("a")], currentIndex: 0, isShuffle: false)
        XCTAssertEqual(c.engineStatus, .idle)
        XCTAssertEqual(c.duration, 100, "the track's own length until the stream loads")
        XCTAssertTrue(c.canSeek)
        c.seek(to: 30)
        XCTAssertEqual(c.recovery.lastKnownPosition, 30, "play starts here")
        c.scriptedEngine.lasts(98.5)
        XCTAssertEqual(c.duration, 98.5, "the loaded stream's length wins")
    }

    func testNothingLoadedHasNoLengthAndNoSeek() {
        let c = controller()
        XCTAssertEqual(c.duration, 0)
        XCTAssertFalse(c.canSeek)
    }

    // MARK: - Transport button capabilities at the queue ends

    func testNextGreyedOnLastTrackOnlyWithoutRepeat() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b")], startAt: 1)
        XCTAssertFalse(c.canGoNext, "last track, repeat off: next has nowhere to go")
        c.seedRepeat(.all)
        XCTAssertTrue(c.canGoNext, "repeat-all wraps to the first track")
        c.seedRepeat(.one)
        XCTAssertTrue(c.canGoNext, "repeat-one's first Next restarts the current track")
        c.seedRepeat(.one, restartSpent: true)
        XCTAssertTrue(c.canGoNext, "after the restart, repeat-one behaves like repeat-all")
    }

    func testPreviousGreyedOnFirstTrackAtTheTop() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b")])
        XCTAssertFalse(c.canGoPrevious, "first track at the top: previous has nowhere to go")
        c.scriptedEngine.at(3.5)
        XCTAssertTrue(c.canGoPrevious, "3 s in, previous means restart this track")
        c.scriptedEngine.at(0)
        c.seedRepeat(.all)
        XCTAssertTrue(c.canGoPrevious, "repeat-all wraps to the last track")
    }

    func testTransportCapabilitiesFollowPlayOrderUnderShuffle() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b"), try Track.fixture("c")], shuffle: true)
        XCTAssertTrue(c.canGoNext)
        XCTAssertFalse(c.canGoPrevious, "first in shuffle order, nothing before it")
        c.seedCursor(at: c.order.playOrder[2])
        XCTAssertFalse(c.canGoNext, "last in shuffle order, nothing after it")
        XCTAssertTrue(c.canGoPrevious)
    }

    func testTransportButtonsGreyedWithNothingLoaded() {
        let c = controller()
        XCTAssertFalse(c.canGoNext)
        XCTAssertFalse(c.canGoPrevious)
    }

    func testManualNextWrapsAtTheEndWithRepeatAllAndRepeatOneButNotOff() throws {
        StubURLProtocol.handler = { _ in (404, Data()) }
        for (mode, expected) in [(RepeatMode.off, 1), (.one, 0), (.all, 0)] {
            let c = PlaybackController.scripted()
            c.apiClient = .stubbed()
            c.seedQueue([try Track.fixture("a"), try Track.fixture("b")], startAt: 1)
            c.seedRepeat(mode, restartSpent: mode == .one)   // the first Next under repeat one only restarts: spend it
            c.next()
            XCTAssertEqual(c.currentIndex, expected, "repeat \(mode)")
        }
    }
}
