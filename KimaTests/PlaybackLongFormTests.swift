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
        c.order.replace(with: [try Track.fixture("a"), try Track.fixture("b")])
        c.sleepTimer.endPolicy = .endOfTrack
        XCTAssertTrue(c.consumeSleepAfterCurrentItem())
        XCTAssertEqual(c.currentIndex, 1)
        XCTAssertEqual(c.sleepTimer.endPolicy, .timed)
    }

    func testSleepEndOfTrackAtQueueEndRestsAtZero() throws {
        let c = makeController()
        c.order.replace(with: [try Track.fixture("a")])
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

    // MARK: Long-form starts leave no music queue behind

    private func controllerWithAMusicQueue() throws -> PlaybackController {
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        let c = PlaybackController.stubbed()
        c.order.replace(with: [try Track.fixture("a"), try Track.fixture("b")])
        return c
    }

    func testStartingAnAudiobookEmptiesTheMusicQueue() async throws {
        let c = try controllerWithAMusicQueue()
        let book = try JSONDecoder().decode(Audiobook.self, from: Data(
            #"{"id":"b1","title":"book","author":"a","duration":600}"#.utf8))
        await c.playAudiobook(book, client: .stubbed())
        XCTAssertTrue(c.queue.isEmpty)
    }

    func testStartingAnEpisodeEmptiesTheMusicQueue() throws {
        let c = try controllerWithAMusicQueue()
        let show = try JSONDecoder().decode(Podcast.self, from: Data(
            #"{"id":"p","title":"show","author":"a","autoDownloadEpisodes":false,"episodes":[]}"#.utf8))
        let episode = try Episode.fixture("e1")
        c.playPodcastEpisode(episode, podcast: show, queue: [episode], client: .stubbed())
        XCTAssertTrue(c.queue.isEmpty)
    }

    func testStartingASampleEmptiesTheMusicQueue() throws {
        let c = try controllerWithAMusicQueue()
        let preview = try JSONDecoder().decode(PodcastPreview.self, from: Data(
            #"{"title":"Show","author":"A","isSubscribed":false}"#.utf8))
        let snippet = PodcastSnippet(title: "First", publishedAt: "2020-01-01T00:00:00Z", duration: 1200)
        c.playPodcastSample(snippet, of: preview, itunesId: "100", client: .stubbed())
        XCTAssertTrue(c.queue.isEmpty)
    }
}
