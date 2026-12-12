import XCTest
@testable import Kima

/// Long-form progress saves around the end of a book or episode: the server's last word is
/// "finished", and saves reach it in the order they were made.
@MainActor
final class PlaybackProgressTests: XCTestCase {

    override func tearDown() { StubURLProtocol.reset() }

    private func controller() -> PlaybackController {
        .scripted()
    }

    private var oneFileBook: BookSession {
        BookSession(bookId: "b", totalDuration: 100, files: [AudiobookTrack(index: 1, startOffset: 0, duration: 100)],
                    loadedFileIndex: 1)
    }

    private func pausedBook() -> PlaybackController {
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        let c = controller()
        c.playbackType = .audiobook(oneFileBook)
        c.longFormSession = c.makeLongFormSession(client: .stubbed(), policy: .standard)
        c.scriptedEngine.show(EngineScene(status: .paused))
        return c
    }

    /// Every save sent so far has reached the server.
    private func settle(_ c: PlaybackController) async { await c.longFormSession?.flushed() }

    // MARK: Finishing

    /// The pause at the end can be seen before or after the "file ended" event; either way the
    /// server's last word is "finished".
    func testFinishingABookIsTheLastSaveWhicheverWayThePauseLands() async throws {
        for pauseFirst in [true, false] {
            StubURLProtocol.reset()
            let c = pausedBook()
            c.longFormSession?.enteredItem(at: 90)
            c.scriptedEngine.at(99.4)
            if pauseFirst { c.longFormSession?.saveProgress() }
            c.finishAudiobook(session: oneFileBook)
            c.longFormSession?.saveProgress()   // the pause, the resign observer, the 15 s timer: all after the finish
            await settle(c)
            let saves = StubURLProtocol.posts(to: "/audiobooks/b/progress")
            XCTAssertEqual(saves.last?["isFinished"] as? Bool, true, "pauseFirst=\(pauseFirst)")
            XCTAssertEqual(saves.count, pauseFirst ? 2 : 1, "pauseFirst=\(pauseFirst)")
        }
    }

    func testFinishingAnEpisodeIsNotUndoneByThePauseAtTheEnd() async throws {
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        let c = controller()
        let ep = try Episode.fixture("e1")
        c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])   // last episode
        c.longFormSession = c.makeLongFormSession(client: .stubbed(), policy: .standard)
        c.longFormSession?.enteredItem(at: 1700)
        c.scriptedEngine.show(EngineScene(status: .paused))
        c.scriptedEngine.at(1799.6)
        c.handlePodcastEpisodeEnded()
        c.longFormSession?.saveProgress()
        await settle(c)
        let saves = StubURLProtocol.posts(to: "/podcasts/p/episodes/e1/progress")
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves.last?["isFinished"] as? Bool, true)
    }

    func testSeekingInAFinishedBookSavesAgain() async throws {
        let c = pausedBook()
        c.finishAudiobook(session: oneFileBook)
        c.seek(to: 20)
        c.longFormSession?.saveProgress()
        await settle(c)
        let saves = StubURLProtocol.posts(to: "/audiobooks/b/progress")
        XCTAssertEqual(saves.map { $0["isFinished"] as? Bool }, [true, false])
        XCTAssertEqual(saves.last?["currentTime"] as? Double, 20)
    }

    /// The engine says playback stopped (a pause, an interruption, a route change): the session saves where it is.
    func testThePlayerStoppingSavesThePosition() async throws {
        let c = pausedBook()
        c.scriptedEngine.at(40)
        c.scriptedEngine.show(.paused)
        c.scriptedEngine.playbackStateChanged()
        await settle(c)
        XCTAssertEqual(StubURLProtocol.posts(to: "/audiobooks/b/progress").map { $0["currentTime"] as? Double }, [40])

        c.scriptedEngine.at(70)
        c.scriptedEngine.show(.playing)
        c.scriptedEngine.playbackStateChanged()
        await settle(c)
        XCTAssertEqual(StubURLProtocol.posts(to: "/audiobooks/b/progress").count, 1, "starting to play saved")
    }

    /// A save of the session that ended is still on its way when the next session saves: the new one's goes behind it.
    func testASessionsFirstSaveWaitsForTheLastSaveOfTheOneBefore() async throws {
        let c = pausedBook()
        let hold = AsyncGate()
        var saved: [String] = []
        c.longFormSession?.enqueue { await hold.wait(); await MainActor.run { saved.append("old") } }
        c.stopLongForm()
        let next = c.makeLongFormSession(client: .stubbed(), policy: .standard)
        c.longFormSession = next
        next.enqueue { await MainActor.run { saved.append("new") } }
        await waitUntil(0.3, message: "the new session's save passed the old one's", expectTimeout: true) { !saved.isEmpty }
        hold.open()
        await next.flushed()
        XCTAssertEqual(saved, ["old", "new"])
    }

    func testNoSaveWhileTheNextFileIsLoading() async throws {
        let c = pausedBook()
        c.scriptedEngine.at(50)
        _ = c.scriptedEngine.claimLoad()   // the engine still holds the previous file
        c.longFormSession?.saveProgress()
        await settle(c)
        XCTAssertTrue(StubURLProtocol.posts(to: "/progress").isEmpty)
    }
}
