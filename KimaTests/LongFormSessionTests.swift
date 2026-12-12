import XCTest
@testable import Kima

/// How a long-form session starts (ticket 49): each entry point's own setup, and what every one of them clears of
/// whatever played before. The sample's exceptions are in LongFormSampleTests.
@MainActor
final class LongFormSessionTests: LongFormSessionTestCase {

    // MARK: What each entry point says

    func testAnAudiobookStartsWhereItsProgressLeftOff() async throws {
        let c = try controller()
        try await start(.audiobook, on: c, progress: 123)
        XCTAssertEqual(c.longFormSession?.lastSavedTime, 123)
        await waitUntil(message: "the load carries the start position") { c.scriptedEngine.pendingSeek == 123 }
        guard case .audiobook(let book) = c.playbackType else { return XCTFail("not an audiobook: \(c.playbackType)") }
        XCTAssertEqual(book.bookId, "b1")
        XCTAssertEqual(c.longFormNowPlayingMeta?.title, "book")
        XCTAssertEqual(c.longFormNowPlayingMeta?.artist, "a")
        XCTAssertEqual(c.longFormNowPlayingMeta?.coverURL, c.longFormCoverURL("cv"))
        XCTAssertEqual(c.longFormSession?.policy, .standard)
        XCTAssertEqual(loadedPath(c), "/api/audiobooks/b1/stream")
    }

    func testAnAudiobookStartsAtTheCallersPositionOverItsProgress() async throws {
        let c = try controller()
        try await start(.audiobook, on: c, progress: nil, resumeAt: 200)
        XCTAssertEqual(c.longFormSession?.lastSavedTime, 200)
        await waitUntil(message: "the load carries the start position") { c.scriptedEngine.pendingSeek == 200 }
    }

    func testAnEpisodeStartsWhereItLeftOff() async throws {
        let c = try controller()
        try await start(.episode, on: c, progress: 456)
        XCTAssertEqual(c.longFormSession?.lastSavedTime, 456)
        await waitUntil(message: "the load carries the start position") { c.scriptedEngine.pendingSeek == 456 }
        XCTAssertEqual(playingId(c), "e1")
        XCTAssertEqual(c.longFormNowPlayingMeta?.title, "e1")
        XCTAssertEqual(c.longFormNowPlayingMeta?.artist, "show")
        XCTAssertEqual(c.longFormNowPlayingMeta?.coverURL, c.longFormCoverURL("cv"), "the show's cover, the episode having none")
        XCTAssertEqual(c.longFormSession?.policy, .standard)
        XCTAssertEqual(loadedPath(c), "/api/podcasts/p/episodes/e1/stream")
    }

    func testASampleStartsAtTheBeginningAsTheSamplePolicy() async throws {
        let c = try controller()
        try await start(.sample, on: c, progress: 456)
        XCTAssertEqual(c.longFormSession?.lastSavedTime, 0)
        await waitUntil(message: "the load is under way") { c.scriptedEngine.status == .loading }
        XCTAssertNil(c.scriptedEngine.pendingSeek)
        XCTAssertEqual(playingId(c), "sample-100")
        XCTAssertEqual(c.longFormNowPlayingMeta?.title, "First")
        XCTAssertEqual(c.longFormNowPlayingMeta?.artist, "Show")
        XCTAssertEqual(c.longFormNowPlayingMeta?.coverURL, c.longFormCoverURL("cv"))
        XCTAssertEqual(c.longFormSession?.policy, .sample(itunesId: "100"))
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
            await c.lockScreenSettled()
            XCTAssertTrue(c.scriptedEngine.wantsPlayback, "\(entry)")
            XCTAssertGreaterThan(published, 0, "\(entry)")
        }
    }

    func testARealItemRunsTheProgressTimerAndASampleDoesNot() async throws {
        for entry in Entry.allCases {
            let time = ManualClock()
            let c = try controller()
            c.longFormSettings = .init(clock: time.clock, notifications: NotificationCenter())
            try await start(entry, on: c)
            if entry == .sample {
                await waitUntil(absenceWindow, message: "a sample's timer went to sleep", expectTimeout: true) {
                    time.sleepers(for: .seconds(15)) > 0
                }
            } else {
                await waitUntil(message: "the timer is asleep: \(entry)") { time.sleepers(for: .seconds(15)) == 1 }
            }
        }
    }

    func testEachKindPlaysAtItsOwnSpeed() async throws {
        let expected: [Entry: Float] = [.audiobook: 1.5, .episode: 1.25, .sample: 1.25]
        for entry in Entry.allCases {
            let c = try controller()
            c.audiobookSpeed = 1.5
            c.podcastSpeed = 1.25
            try await start(entry, on: c)
            await waitUntil(message: "the load carries the speed: \(entry)") { c.scriptedEngine.speed == expected[entry] }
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
            c.scriptedEngine.claimAudioSession(mode: .default)
            try await start(entry, on: c)
            XCTAssertEqual(c.scriptedEngine.sessionMode, .spokenAudio, "\(entry)")
        }
    }

    func testMusicAfterAnyKindLeavesNoLongFormSessionBehind() async throws {
        for entry in Entry.allCases {
            let c = try controller()
            try await start(entry, on: c, client: .stubbed())
            c.play(tracks: [try Track.fixture("a")])
            XCTAssertNil(c.longFormSession, "\(entry)")
        }
    }

    func testEachKindDropsTheLongFormStateOfTheSessionBefore() async throws {
        for entry in Entry.allCases {
            let time = ManualClock()
            let c = try controller()
            c.longFormSettings = .init(clock: time.clock, notifications: NotificationCenter())
            let before = KimaAPIClient.stubbed()
            let after = KimaAPIClient.stubbed()
            let old = c.makeLongFormSession(client: before, policy: .standard)
            old.begin()
            old.finishedItemId = "old-item"
            c.longFormSession = old
            for _ in 0..<2 {  // two rebuilds spent at one position
                _ = c.recovery.decide(.itemError, .init(content: .episode, itemId: "old", neverReachedReady: false,
                    wasPlaying: true, pendingSeek: nil, currentTime: 40, queueCount: 0, skipStep: .stop))
            }
            XCTAssertEqual(c.recovery.attempts, 2)
            let oldSkip = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            c.skipTask = oldSkip
            defer { oldSkip.cancel() }
            await waitUntil(message: "the old timer is asleep") { time.sleepers(for: .seconds(15)) == 1 }

            try await start(entry, on: c, client: after)

            XCTAssertFalse(c.longFormSession === old, "\(entry)")
            XCTAssertTrue(c.longFormSession?.client === after, "\(entry)")
            XCTAssertNotEqual(c.longFormSession?.policy, .sample(itunesId: "old"), "\(entry)")
            XCTAssertNil(old.finishedItemId, "the old session was ended: \(entry)")
            XCTAssertNil(c.longFormSession?.finishedItemId, "\(entry)")
            XCTAssertEqual(c.recovery.attempts, 0, "\(entry)")
            XCTAssertTrue(oldSkip.isCancelled, "\(entry)")
            XCTAssertNil(c.skipTask, "\(entry)")
            // Only the new session's timer is left (a sample runs none).
            await waitUntil(message: "the old progress timer keeps running: \(entry)") {
                time.sleepers(for: .seconds(15)) == (entry == .sample ? 0 : 1)
            }
        }
    }

    /// Ticket 49 left open: an entry point whose setup cannot be built (the book's tracks cannot be fetched) must
    /// not have stopped what was playing.
    func testABookThatCannotBeOpenedLeavesTheSessionBeforeUntouched() async throws {
        let c = try controller()
        try await start(.episode, on: c)
        let before = c.longFormSession
        let epoch = c.scriptedEngine.loadEpoch
        let book = try JSONDecoder().decode(Audiobook.self, from: Data(
            #"{"id":"b2","title":"book","author":"a","duration":600,"trackCount":3}"#.utf8))
        StubURLProtocol.handler = { _ in (500, Data()) }   // the full detail, with its tracks, fails
        await c.playAudiobook(book, client: .stubbed())
        XCTAssertTrue(c.longFormSession === before, "the failed start replaced the session")
        XCTAssertEqual(playingId(c), "e1")
        XCTAssertEqual(c.scriptedEngine.loadEpoch, epoch, "the failed start loaded something")
        XCTAssertNotNil(c.playerNotice)
        XCTAssertTrue(c.scriptedEngine.wantsPlayback, "the failed start stopped what was playing")
    }

    /// Ticket 49 left open: a recovery rebuild of a sample loads its snippet again, not an episode's stream.
    func testARebuildOfASampleStreamsTheSnippetAgain() async throws {
        let c = try controller()
        try await start(.sample, on: c)
        let epoch = c.scriptedEngine.loadEpoch
        c.loadCurrentItem(from: .at(10), autoplay: true)
        await waitUntil(message: "the rebuild loaded") { c.scriptedEngine.snapshot.loadEpoch > epoch && !c.scriptedEngine.snapshot.isLoadPending }
        XCTAssertEqual(loadedPath(c), "/api/podcasts/preview/100/snippet")
    }

    func testASampleAfterASampleIsTheNewSample() async throws {
        let c = try controller()
        try await start(.sample, on: c)
        let preview = try PodcastPreview.fixture(title: "Other", author: "B", coverUrl: nil)
        c.playPodcastSample(PodcastSnippet(title: "Second", publishedAt: "2021-01-01T00:00:00Z", duration: 60),
                            of: preview, itunesId: "200", client: .stubbed())
        XCTAssertEqual(c.longFormSession?.policy, .sample(itunesId: "200"))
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
