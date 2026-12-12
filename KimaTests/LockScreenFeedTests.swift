import XCTest
@testable import Kima

/// The lock screen's one change point (ticket 56): each kind of change of what is loaded, what is audible, the speed
/// or the playhead publishes once, however many writes it took, and a write that moves none of them publishes nothing.
/// Each step settles before it counts, so a count is the publishes of that step alone.
@MainActor
final class LockScreenFeedTests: XCTestCase {

    private var published = 0

    private func controller() -> PlaybackController {
        published = 0
        let c = PlaybackController.silent()
        c.nowPlayingHook = { [unowned self] in published += 1 }
        return c
    }

    /// Run `change`, let the feed see it, and return how many times it published.
    @discardableResult
    private func publishes(_ c: PlaybackController, _ change: () throws -> Void) async rethrows -> Int {
        let before = published
        try change()
        await c.lockScreenSettled()
        return published - before
    }

    private func book(on file: Int = 1) -> BookSession {
        BookSession(bookId: "b1", totalDuration: 200, files: [
            AudiobookTrack(index: 1, startOffset: 0, duration: 100),
            AudiobookTrack(index: 2, startOffset: 100, duration: 100)], loadedFileIndex: file)
    }

    private let meta = LongFormNowPlayingMeta(title: "t", artist: "a", coverURL: nil)

    // MARK: - What is loaded

    func testNothingPublishesWhileNothingChanges() async {
        let c = controller()
        await c.lockScreenSettled()
        XCTAssertEqual(published, 0)
    }

    func testATrackPublishesOnceWhenItIsLoadedAndOnceWhenItChanges() async throws {
        let c = controller()
        let loaded = try await publishes(c) { c.seedQueue([try Track.fixture("a"), try Track.fixture("b")]) }
        XCTAssertEqual(loaded, 1)
        let changed = await publishes(c) { c.seedCursor(at: 1) }
        XCTAssertEqual(changed, 1)
    }

    func testAnEpisodePublishesOnceHoweverManyWritesStartedIt() async throws {
        let c = controller()
        let ep = try Episode.fixture("e1")
        let count = await publishes(c) {
            c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
            c.longFormNowPlayingMeta = meta
        }
        XCTAssertEqual(count, 1)
    }

    func testAnAudiobooksNewChapterPublishesOnce() async {
        let c = controller()
        _ = await publishes(c) {
            c.playbackType = .audiobook(book())
            c.longFormNowPlayingMeta = meta
        }
        let chapter = await publishes(c) { c.playbackType = .audiobook(book(on: 2)) }
        XCTAssertEqual(chapter, 1)
    }

    func testASamplePublishesOnce() async throws {
        let c = controller()
        let sample = try Episode.fixture(PlaybackController.podcastSampleEpisodeId(for: "100"))
        let count = await publishes(c) {
            c.playbackType = .podcastEpisode(podcastId: "100", episode: sample, queue: [sample])
            c.longFormNowPlayingMeta = meta
        }
        XCTAssertEqual(count, 1)
    }

    func testAMusicQueueEditThatKeepsTheTrackPublishesNothing() async throws {
        let c = controller()
        _ = try await publishes(c) { c.seedQueue([try Track.fixture("a")]) }
        let count = try await publishes(c) { c.seedQueue([try Track.fixture("a"), try Track.fixture("b")]) }
        XCTAssertEqual(count, 0, "the lock screen shows the track, not the queue behind it")
    }

    func testACoverThatArrivesLaterPublishes() async throws {
        let c = controller()
        _ = try await publishes(c) { c.seedQueue([try Track.fixture("a")]) }
        let covered = try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":"a","title":"a","duration":100,"album":{"id":"al","title":"al","coverArt":"cov"}}"#.utf8))
        let count = try await publishes(c) { c.seedQueue([covered]) }
        XCTAssertEqual(count, 1)
    }

    // MARK: - What is audible

    func testPlayPublishesOnceAndPausePublishesOnce() async throws {
        let c = controller()
        _ = try await publishes(c) { c.seedQueue([try Track.fixture("a")]) }
        let play = await publishes(c) {
            c.engine.wantsPlayback = true
            c.engine.isPlaying = true
            c.engine.status = .playing
        }
        XCTAssertEqual(play, 1, "three writes, one change")
        let pause = await publishes(c) {
            c.engine.isPlaying = false
            c.engine.wantsPlayback = false
            c.engine.status = .paused
        }
        XCTAssertEqual(pause, 1)
    }

    func testOnlyAChangeOfDisplayStatePublishes() async throws {
        let c = controller()
        _ = try await publishes(c) { c.seedQueue([try Track.fixture("a")]) }
        _ = await publishes(c) { c.engine.status = .paused }
        let count = await publishes(c) { c.engine.status = .idle }
        XCTAssertEqual(count, 1, "paused to stopped is a change")
        let same = await publishes(c) { c.engine.status = .loading }   // play not wanted: still stopped
        XCTAssertEqual(c.transportDisplayState, .stopped)
        XCTAssertEqual(same, 0, "stopped to stopped is not")
    }

    func testAPodcastPlayAndPausePublishOnce() async throws {
        let c = controller()
        let ep = try Episode.fixture("e1")
        _ = await publishes(c) {
            c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
            c.longFormNowPlayingMeta = meta
        }
        let play = await publishes(c) { c.engine.isPlaying = true }
        XCTAssertEqual(play, 1)
        let pause = await publishes(c) { c.engine.isPlaying = false; c.engine.status = .paused }
        XCTAssertEqual(pause, 1)
    }

    // MARK: - Speed and playhead

    func testALongFormSpeedChangePublishesOnceAndAMusicOneNot() async throws {
        let c = controller()
        let ep = try Episode.fixture("e1")
        _ = await publishes(c) {
            c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
            c.longFormNowPlayingMeta = meta
        }
        let faster = await publishes(c) { c.podcastSpeed = 1.5 }
        XCTAssertEqual(faster, 1)
        let other = await publishes(c) { c.audiobookSpeed = 2 }
        XCTAssertEqual(other, 0, "the audiobook's speed is not what this episode publishes")
    }

    func testAPlayheadJumpPublishesOnceEvenToTheSameTime() async throws {
        let c = controller()
        _ = try await publishes(c) { c.seedQueue([try Track.fixture("a")]) }
        let first = await publishes(c) { c.movePlayhead(to: 30) }
        XCTAssertEqual(first, 1)
        let again = await publishes(c) { c.movePlayhead(to: 30) }
        XCTAssertEqual(again, 1, "a seek to where it already is still pushes the position")
    }

    /// Every way the controller moves the playhead goes through the one jump, so each kind of seek publishes once.
    func testASeekPublishesOnceInEveryKind() async throws {
        let c = controller()
        _ = try await publishes(c) { c.seedQueue([try Track.fixture("a")]) }
        let music = await publishes(c) { c.seek(to: 30) }
        XCTAssertEqual(music, 1, "a music seek")

        let ep = try Episode.fixture("e1")
        _ = await publishes(c) {
            c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
            c.longFormNowPlayingMeta = meta
        }
        let podcast = await publishes(c) { c.seek(to: 30) }
        XCTAssertEqual(podcast, 1, "a podcast seek")

        _ = await publishes(c) { c.playbackType = .audiobook(book()) }
        let inFile = await publishes(c) { c.seek(to: 30) }
        XCTAssertEqual(inFile, 1, "an audiobook seek inside the loaded file")
    }

    /// The repeat-one loop and a restart move the playhead to the top without a reload: the lock screen is told.
    func testALoopAndARestartPublishOnce() async throws {
        let c = controller()
        _ = try await publishes(c) { c.seedQueue([try Track.fixture("a")]) }
        c.engine.isPlaying = true
        _ = await publishes(c) {}
        let restart = await publishes(c) { c.restartCurrent() }
        XCTAssertEqual(restart, 1, "a restart")
        c.seedRepeat(.one)
        _ = await publishes(c) {}
        let loop = await publishes(c) { c.handleEnded() }
        XCTAssertEqual(loop, 1, "a repeat-one loop")
    }
}
