import XCTest
@testable import Kima

@MainActor
final class PlaybackLongFormTests: XCTestCase {
    private func makeController() -> PlaybackController {
        PlaybackController(server: KimaServer(baseURL: URL(string: "https://stub.test")!))
    }

    override func tearDown() { StubURLProtocol.reset() }

    func testSaveProgressSkippedWhileLoading() async throws {
        let c = makeController()
        c.playbackType = .audiobook(BookSession(bookId: "b", totalDuration: 200,
            files: [AudiobookTrack(index: 1, startOffset: 0, duration: 100),
                    AudiobookTrack(index: 2, startOffset: 100, duration: 100)],
            loadedFileIndex: 1))
        c.longFormAPIClient = .stubbed()
        c.lastSavedProgressTime = 50
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }

        c.engine.status = .loading
        c.saveProgress()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)

        c.engine.status = .paused
        c.engine.currentTime = 60
        c.saveProgress()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testSleepEndOfTrackQueuesNextPaused() throws {
        let c = makeController()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b")])
        c.sleepTimer.endPolicy = .endOfTrack
        XCTAssertTrue(c.consumeSleepAfterCurrentItem())
        XCTAssertEqual(c.currentIndex, 1)
        XCTAssertEqual(c.sleepTimer.endPolicy, .timed)
    }

    func testSleepEndOfTrackAtQueueEndRestsAtZero() throws {
        let c = makeController()
        c.seedQueue([try Track.fixture("a")])
        c.sleepTimer.endPolicy = .endOfTrack
        XCTAssertTrue(c.consumeSleepAfterCurrentItem())
        XCTAssertEqual(c.currentIndex, 0)
        XCTAssertEqual(c.displayTime, 0)
    }

    func testRecoveryBudgetIsPerPosition() {
        let c = makeController()
        for _ in 0..<c.maxRecoveryAttempts { XCTAssertTrue(c.consumeRecoveryBudget(at: 10)) }
        XCTAssertFalse(c.consumeRecoveryBudget(at: 10.5))
        XCTAssertTrue(c.consumeRecoveryBudget(at: 40))  // moved position starts a fresh cycle
    }

    // MARK: Long-form starts leave no music queue behind, and the cursor and shuffle position back at the start

    /// A shuffled queue with the cursor away from the start: index and shuffle position both non-zero.
    private func controllerWithAShuffledQueueMidway() throws -> PlaybackController {
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        let c = PlaybackController.stubbed(orderSeed: 3)
        c.seedQueue(try ["a", "b", "c", "d"].map { try Track.fixture($0) }, shuffle: true)
        c.seedCursor(at: c.order.playOrder[2])
        XCTAssertNotEqual(c.currentIndex, 0, "the precondition: the cursor is away from the start")
        XCTAssertEqual(c.order.shufflePosition, 2)
        return c
    }

    private func assertCursorAndShuffleReset(_ c: PlaybackController, line: UInt = #line) {
        XCTAssertTrue(c.queue.isEmpty, line: line)
        XCTAssertEqual(c.order.currentIndex, 0, line: line)
        XCTAssertEqual(c.order.shufflePosition, 0, line: line)
        XCTAssertTrue(c.order.shuffleOrder.isEmpty, line: line)
        XCTAssertTrue(c.isShuffle, "the listener's shuffle setting is kept", line: line)
    }

    func testStartingAnAudiobookResetsTheCursorAndShufflePosition() async throws {
        let c = try controllerWithAShuffledQueueMidway()
        let book = try JSONDecoder().decode(Audiobook.self, from: Data(
            #"{"id":"b1","title":"book","author":"a","duration":600}"#.utf8))
        await c.playAudiobook(book, client: .stubbed())
        assertCursorAndShuffleReset(c)
    }

    func testStartingAnEpisodeResetsTheCursorAndShufflePosition() throws {
        let c = try controllerWithAShuffledQueueMidway()
        let show = try JSONDecoder().decode(Podcast.self, from: Data(
            #"{"id":"p","title":"show","author":"a","autoDownloadEpisodes":false,"episodes":[]}"#.utf8))
        let episode = try Episode.fixture("e1")
        c.playPodcastEpisode(episode, podcast: show, queue: [episode], client: .stubbed())
        assertCursorAndShuffleReset(c)
    }

    func testStartingASampleResetsTheCursorAndShufflePosition() throws {
        let c = try controllerWithAShuffledQueueMidway()
        let preview = try JSONDecoder().decode(PodcastPreview.self, from: Data(
            #"{"title":"Show","author":"A","isSubscribed":false}"#.utf8))
        let snippet = PodcastSnippet(title: "First", publishedAt: "2020-01-01T00:00:00Z", duration: 1200)
        c.playPodcastSample(snippet, of: preview, itunesId: "100", client: .stubbed())
        assertCursorAndShuffleReset(c)
    }
}
