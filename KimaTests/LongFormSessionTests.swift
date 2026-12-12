import XCTest
import UIKit
@testable import Kima

/// How a long-form session starts (ticket 49): each entry point's own setup, and what every one of them clears of
/// whatever played before. The sample's exceptions are in LongFormSampleTests.
@MainActor
final class LongFormSessionTests: LongFormSessionTestCase {

    // MARK: What each entry point says

    func testAnAudiobookStartsWhereItsProgressLeftOff() async throws {
        let c = try controller()
        try await start(.audiobook, on: c, progress: 123)
        XCTAssertEqual(c.lastSavedProgressTime, 123)
        await waitUntil(message: "the load carries the start position") { c.engine.pendingSeek == 123 }
        guard case .audiobook(let book) = c.playbackType else { return XCTFail("not an audiobook: \(c.playbackType)") }
        XCTAssertEqual(book.bookId, "b1")
        XCTAssertEqual(c.longFormNowPlayingMeta?.title, "book")
        XCTAssertEqual(c.longFormNowPlayingMeta?.artist, "a")
        XCTAssertEqual(c.longFormNowPlayingMeta?.coverURL, c.longFormCoverURL("cv"))
        XCTAssertEqual(c.longFormPolicy, .standard)
        XCTAssertEqual(loadedPath(c), "/api/audiobooks/b1/stream")
    }

    func testAnAudiobookStartsAtTheCallersPositionOverItsProgress() async throws {
        let c = try controller()
        try await start(.audiobook, on: c, progress: nil, resumeAt: 200)
        XCTAssertEqual(c.lastSavedProgressTime, 200)
        await waitUntil(message: "the load carries the start position") { c.engine.pendingSeek == 200 }
    }

    func testAnEpisodeStartsWhereItLeftOff() async throws {
        let c = try controller()
        try await start(.episode, on: c, progress: 456)
        XCTAssertEqual(c.lastSavedProgressTime, 456)
        await waitUntil(message: "the load carries the start position") { c.engine.pendingSeek == 456 }
        XCTAssertEqual(playingId(c), "e1")
        XCTAssertEqual(c.longFormNowPlayingMeta?.title, "e1")
        XCTAssertEqual(c.longFormNowPlayingMeta?.artist, "show")
        XCTAssertEqual(c.longFormNowPlayingMeta?.coverURL, c.longFormCoverURL("cv"), "the show's cover, the episode having none")
        XCTAssertEqual(c.longFormPolicy, .standard)
        XCTAssertEqual(loadedPath(c), "/api/podcasts/p/episodes/e1/stream")
    }

    func testASampleStartsAtTheBeginningAsTheSamplePolicy() async throws {
        let c = try controller()
        try await start(.sample, on: c, progress: 456)
        XCTAssertEqual(c.lastSavedProgressTime, 0)
        await waitUntil(message: "the load is under way") { c.engine.status == .loading }
        XCTAssertNil(c.engine.pendingSeek)
        XCTAssertEqual(playingId(c), "sample-100")
        XCTAssertEqual(c.longFormNowPlayingMeta?.title, "First")
        XCTAssertEqual(c.longFormNowPlayingMeta?.artist, "Show")
        XCTAssertEqual(c.longFormNowPlayingMeta?.coverURL, c.longFormCoverURL("cv"))
        XCTAssertEqual(c.longFormPolicy, .sample(itunesId: "100"))
        XCTAssertEqual(loadedPath(c), "/api/podcasts/preview/100/snippet", "the snippet stream, not an episode's")
        guard case .podcastEpisode(let showId, _, let list) = c.playbackType else { return XCTFail("not an episode") }
        XCTAssertEqual(showId, "100", "the Apple id: go to show opens the preview page")
        XCTAssertEqual(list.map(\.id), ["sample-100"])
        XCTAssertTrue(c.ownsSampleSession(of: "100"))
    }

    func testEachKindStartsPlayingAndPublishesItself() async throws {
        for entry in Entry.allCases {
            let c = try controller()
            var published = 0
            c.nowPlayingHook = { published += 1 }
            try await start(entry, on: c)
            XCTAssertTrue(c.engine.wantsPlayback, "\(entry)")
            XCTAssertGreaterThan(published, 0, "\(entry)")
        }
    }

    func testARealItemSavesItsProgressOnATimerAndWhenTheAppResigns() async throws {
        for entry in [Entry.audiobook, .episode] {
            let c = try controller()
            try await start(entry, on: c)
            XCTAssertNotNil(c.progressTimerTask, "\(entry)")
            XCTAssertNotNil(c.progressResignToken, "\(entry)")
        }
    }

    func testASampleRunsNoProgressTimerOrResignObserver() async throws {
        let c = try controller()
        try await start(.sample, on: c)
        XCTAssertNil(c.progressTimerTask)
        XCTAssertNil(c.progressResignToken)
    }

    func testEachKindPlaysAtItsOwnSpeed() async throws {
        let expected: [Entry: Float] = [.audiobook: 1.5, .episode: 1.25, .sample: 1.25]
        for entry in Entry.allCases {
            let c = try controller()
            c.audiobookSpeed = 1.5
            c.podcastSpeed = 1.25
            try await start(entry, on: c)
            c.engine.onPlaying?()
            XCTAssertEqual(c.engine.player.rate, expected[entry], "\(entry)")
        }
    }

    // MARK: What a start clears of the session before

    /// A shuffled queue with the cursor away from the start: index and shuffle position both non-zero.
    private func controllerWithAShuffledQueueMidway() throws -> PlaybackController {
        let c = try controller(orderSeed: 3)
        c.seedQueue(try ["a", "b", "c", "d"].map { try Track.fixture($0) }, shuffle: true)
        c.seedCursor(at: c.order.playOrder[2])
        XCTAssertNotEqual(c.currentIndex, 0, "the precondition: the cursor is away from the start")
        XCTAssertEqual(c.order.shufflePosition, 2)
        return c
    }

    func testEachKindLeavesNoMusicQueueAndResetsTheCursorAndShufflePosition() async throws {
        for entry in Entry.allCases {
            let c = try controllerWithAShuffledQueueMidway()
            try await start(entry, on: c)
            XCTAssertTrue(c.queue.isEmpty, "\(entry)")
            XCTAssertEqual(c.order.currentIndex, 0, "\(entry)")
            XCTAssertEqual(c.order.shufflePosition, 0, "\(entry)")
            XCTAssertTrue(c.order.shuffleOrder.isEmpty, "\(entry)")
            XCTAssertTrue(c.isShuffle, "the listener's shuffle setting is kept: \(entry)")
        }
    }

    func testEachKindEndsAStationThatWasPlaying() async throws {
        for entry in Entry.allCases {
            let c = try controller()
            // Two songs, so the station is not at its tail and no top-up fetch ends it on its own.
            c.playStation([try Track.fixture("a"), try Track.fixture("b")], serverOrdered: false) { [] }
            XCTAssertNotNil(c.stationSession, "the precondition: a station plays")
            try await start(entry, on: c)
            XCTAssertNil(c.stationSession, "\(entry)")
        }
    }

    func testEachKindClaimsTheSpokenAudioSession() async throws {
        for entry in Entry.allCases {
            let c = try controller()
            c.engine.claimAudioSession(mode: .default)
            try await start(entry, on: c)
            XCTAssertEqual(c.engine.sessionMode, .spokenAudio, "\(entry)")
        }
    }

    func testMusicAfterAnyKindLeavesNoLongFormSessionBehind() async throws {
        for entry in Entry.allCases {
            let c = try controller()
            try await start(entry, on: c, client: .stubbed())
            c.play(tracks: [try Track.fixture("a")])
            XCTAssertNil(c.longFormAPIClient, "\(entry)")
            XCTAssertEqual(c.longFormPolicy, .standard, "\(entry)")
            XCTAssertNil(c.finishedLongFormId, "\(entry)")
        }
    }

    func testEachKindDropsTheLongFormStateOfTheSessionBefore() async throws {
        for entry in Entry.allCases {
            let c = try controller()
            let before = KimaAPIClient.stubbed()
            let after = KimaAPIClient.stubbed()
            c.longFormAPIClient = before
            c.longFormPolicy = .sample(itunesId: "old")
            c.finishedLongFormId = "old-item"
            c.recoveryAttempts = 2
            c.recoveryPosition = 40
            let oldTimer = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            c.progressTimerTask = oldTimer
            let oldSkip = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            c.skipTask = oldSkip
            var oldObserverFired = 0
            c.progressResignToken = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in oldObserverFired += 1 }
            defer { oldTimer.cancel(); oldSkip.cancel() }

            try await start(entry, on: c, client: after)

            XCTAssertTrue(c.longFormAPIClient === after, "\(entry)")
            XCTAssertNotEqual(c.longFormPolicy, .sample(itunesId: "old"), "\(entry)")
            XCTAssertNil(c.finishedLongFormId, "\(entry)")
            XCTAssertEqual(c.recoveryAttempts, 0, "\(entry)")
            XCTAssertEqual(c.recoveryPosition, -1, "\(entry)")
            XCTAssertTrue(oldTimer.isCancelled, "the old progress timer keeps running: \(entry)")
            XCTAssertTrue(oldSkip.isCancelled, "\(entry)")
            XCTAssertNil(c.skipTask, "\(entry)")
            NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
            await waitUntil(absenceWindow, message: "the old observer stays removed", expectTimeout: true) { oldObserverFired > 0 }
        }
    }

    func testASampleAfterASampleIsTheNewSample() async throws {
        let c = try controller()
        try await start(.sample, on: c)
        let preview = try PodcastPreview.fixture(title: "Other", author: "B", coverUrl: nil)
        c.playPodcastSample(PodcastSnippet(title: "Second", publishedAt: "2021-01-01T00:00:00Z", duration: 60),
                            of: preview, itunesId: "200", client: .stubbed())
        XCTAssertEqual(c.longFormPolicy, .sample(itunesId: "200"))
        XCTAssertFalse(c.ownsSampleSession(of: "100"))
        XCTAssertEqual(playingId(c), "sample-200")
    }

    func testOnlyTheSamplePolicyGivesUpTheThreeThings() {
        XCTAssertTrue(LongFormPolicy.standard.savesProgress)
        XCTAssertTrue(LongFormPolicy.standard.marksFinished)
        XCTAssertTrue(LongFormPolicy.standard.playsAfter)
        XCTAssertNil(LongFormPolicy.standard.sampleItunesId)
        XCTAssertFalse(LongFormPolicy.sample(itunesId: "1").savesProgress)
        XCTAssertFalse(LongFormPolicy.sample(itunesId: "1").marksFinished)
        XCTAssertFalse(LongFormPolicy.sample(itunesId: "1").playsAfter)
        XCTAssertEqual(LongFormPolicy.sample(itunesId: "1").sampleItunesId, "1")
    }
}
