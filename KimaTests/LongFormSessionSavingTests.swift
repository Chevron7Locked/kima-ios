import XCTest
import UIKit
import os
@testable import Kima

/// When a long-form session saves progress (ticket 50), through the session's own seam: a manual clock for the timer,
/// a private notification center for the resign, the stub client for the saves. The save points are the same as
/// before the session owned them: every 15 s while playing, on pause, on resign, and at the end.
@MainActor
final class LongFormSessionSavingTests: LongFormNextTestCase {
    override func setUp() {
        StubURLProtocol.handler = NextAnswers.other
    }

    private func book(loaded: Bool = true) -> LongFormPlaybackType {
        .audiobook(BookSession(bookId: "b", totalDuration: 300, files: [
            AudiobookTrack(index: 1, startOffset: 0, duration: 100),
            AudiobookTrack(index: 2, startOffset: 100, duration: 200)], loadedFileIndex: loaded ? 2 : 9))
    }

    private func currentTimes(_ r: LongFormSessionRig) -> [Double] { r.saves.compactMap { $0.body["currentTime"] as? Double } }

    // MARK: The timer

    func testTheTimerSavesEvery15SecondsWhilePlaying() async throws {
        let r = try rig()
        r.session.begin()
        await waitUntil(message: "the timer is asleep for 15 s") { r.time.sleepers(for: .seconds(15)) == 1 }
        XCTAssertTrue(r.saves.isEmpty)

        r.time.advance(by: .seconds(15))
        await waitUntil(message: "the first tick saved") { r.saves.count == 1 }
        XCTAssertEqual(r.saves[0].path, "/api/podcasts/p/episodes/e2/progress")
        XCTAssertEqual(currentTimes(r), [20])
        XCTAssertEqual(r.saves[0].body["isFinished"] as? Bool, false)

        r.reading.currentTime = 35
        await waitUntil(message: "the timer is asleep again") { r.time.sleepers(for: .seconds(15)) == 1 }
        r.time.advance(by: .seconds(15))
        await waitUntil(message: "the second tick saved") { r.saves.count == 2 }
        XCTAssertEqual(currentTimes(r), [20, 35])
    }

    func testATickWhileNotPlayingSavesNothing() async throws {
        let r = try rig()
        r.reading.isPlaying = false
        r.reading.status = .paused
        r.session.begin()
        await waitUntil(message: "asleep") { r.time.sleepers(for: .seconds(15)) == 1 }
        r.time.advance(by: .seconds(15))
        await waitUntil(message: "the tick ran and the timer slept again") { r.time.sleepers(for: .seconds(15)) == 1 }
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty, "the timer saved a paused item")
    }

    func testAStoppedSessionsTimerIsGone() async throws {
        let r = try rig()
        r.session.begin()
        await waitUntil(message: "asleep") { r.time.sleepers(for: .seconds(15)) == 1 }
        r.session.stop()
        await waitUntil(message: "the sleep was cancelled") { r.time.sleepers(for: .seconds(15)) == 0 }
        r.time.advance(by: .seconds(30))
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty)
    }

    // MARK: Pause and resign

    func testAPauseSavesThePosition() async throws {
        let r = try rig()
        r.reading.isPlaying = false
        r.reading.status = .paused
        r.session.saveProgress()   // the controller's pause hook
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [20])
    }

    func testTheAppResigningSavesThePosition() async throws {
        let r = try rig()
        r.session.begin()
        r.center.post(name: UIApplication.willResignActiveNotification, object: nil)
        await waitUntil(message: "the resign saved") { r.saves.count == 1 }
        XCTAssertEqual(currentTimes(r), [20])
    }

    func testAStoppedSessionDoesNotSaveOnResign() async throws {
        let r = try rig()
        r.session.begin()
        r.session.stop()
        r.center.post(name: UIApplication.willResignActiveNotification, object: nil)
        await r.flushSaves()
        await r.drainMain()   // the resign block hops through the main queue and then the main actor
        XCTAssertTrue(r.saves.isEmpty)
    }

    // MARK: What a save skips

    func testASaveWithinHalfASecondOfTheLastIsSkipped() async throws {
        let r = try rig()
        r.session.enteredItem(at: 20)
        r.reading.currentTime = 20.4
        r.session.saveProgress()
        r.reading.currentTime = 19.6
        r.session.saveProgress()
        r.reading.currentTime = 20.5
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty, "a move of 0.5 s or less saved")
        r.reading.currentTime = 20.6
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [20.6])
        r.reading.currentTime = 20.7
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [20.6], "the dedup is against the last save, not the item's start")
    }

    func testAFirstSaveAtTheStartFires() async throws {
        let r = try rig(currentTime: 0)
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [0], "a new session starts below zero so its first save always goes")
    }

    func testNoSaveWhileTheEngineHoldsNoItemOrLoads() async throws {
        let r = try rig()
        for status: EngineStatus in [.idle, .loading, .error] {
            r.reading.status = status
            r.session.saveProgress()
        }
        r.reading.status = .playing
        r.reading.isLoadPending = true
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty, "mid-load engine time is not a position")
        r.reading.isLoadPending = false
        for status: EngineStatus in [.paused, .buffering, .blocked] {
            r.reading.status = status
            r.reading.currentTime += 5
            r.session.saveProgress()
        }
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [25, 30, 35], "an item the engine holds saves in each of these states")
    }

    func testNoSaveForMusic() async throws {
        let r = try rig(playing: .track)
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty)
    }

    func testNoSaveWithoutAnAudiobookFileLoaded() async throws {
        let r = try rig(playing: book(loaded: false))
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty)
    }

    func testAnAudiobookSavesItsBookTime() async throws {
        let r = try rig(playing: book(), currentTime: 12)
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertEqual(r.saves.map(\.path), ["/api/audiobooks/b/progress"])
        XCTAssertEqual(currentTimes(r), [112], "the second file starts at 100 s of the book")
        XCTAssertEqual(r.saves[0].body["duration"] as? Double, 300)
    }

    func testABookSaveWithinHalfASecondOfTheLastIsSkipped() async throws {
        let r = try rig(playing: book(), currentTime: 12.5)
        r.session.enteredItem(at: 112)   // book time: the second file starts at 100 s
        r.session.saveProgress()         // 112.5: exactly half a second on
        r.reading.currentTime = 12.2
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty, "a move of 0.5 s or less saved")
        r.reading.currentTime = 13
        r.session.saveProgress()
        r.reading.currentTime = 13.3
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [113], "the dedup is against the last save")
    }

    func testAStoppedSessionSavesNothing() async throws {
        let r = try rig()
        r.session.stop()
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty)
    }

    // MARK: Finished

    func testAFinishedBookSavesFinishedAndNothingAfter() async throws {
        let r = try rig(playing: book(), currentTime: 12)
        guard case .audiobook(let session) = r.reading.playbackType else { return XCTFail() }
        r.session.bookFinished(session)
        r.session.saveProgress()   // the pause at the end
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [300])
        XCTAssertEqual(r.saves[0].body["isFinished"] as? Bool, true)

        r.session.seeked()   // listening again
        r.reading.currentTime = 40
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [300, 140], "a seek in a finished book saves again")
    }

    func testAFinishedBooksPositionIsItsLastSaveAfterASeekToTheEnd() async throws {
        let r = try rig(playing: book(), currentTime: 200)   // book time 300: the end
        guard case .audiobook(let session) = r.reading.playbackType else { return XCTFail() }
        r.session.bookFinished(session)
        r.session.seeked()
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [300], "a seek back to the end saved the same position again")
    }

    func testAFinishedEpisodeSavesFinishedAndNothingAfterUntilASeek() async throws {
        serve(next: NextAnswers.endOfShow)
        let r = try rig()
        await r.session.episodeEnded(autoplay: false).value
        r.reading.status = .paused
        r.reading.currentTime = 1800
        r.session.saveProgress()
        await r.flushSaves()
        let finished = r.saves.filter { $0.body["isFinished"] as? Bool == true }
        XCTAssertEqual(finished.count, 1)
        XCTAssertEqual(finished.first?.path, "/api/podcasts/p/episodes/e2/progress")
        XCTAssertEqual(r.saves.count, 1, "the pause at the end saved the episode as unfinished")

        r.session.seeked()
        r.reading.currentTime = 900
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r).last, 900, "a seek in a finished episode saves again")
    }

    // MARK: A finished save that fails

    /// The server refuses the first `failures` progress saves (the finished one is the first these tests send), then
    /// answers; everything else it answers.
    private func failFirstSaves(_ failures: Int) {
        let refused = OSAllocatedUnfairLock(initialState: 0)
        StubURLProtocol.handler = { request in
            guard request.url?.path.hasSuffix("/progress") == true else { return (200, Data(NextAnswers.endOfShow.utf8)) }
            let refuse = refused.withLock { count -> Bool in count += 1; return count <= failures }
            return refuse ? (500, Data("{}".utf8)) : NextAnswers.other(request)
        }
    }

    private func finishedSaves(_ r: LongFormSessionRig) -> [(path: String, body: [String: Any])] {
        r.saves.filter { $0.body["isFinished"] as? Bool == true }
    }

    func testAFinishedBookSaveThatFailsOnceIsSentAgain() async throws {
        failFirstSaves(1)
        let r = try rig(playing: book(), currentTime: 12)
        guard case .audiobook(let session) = r.reading.playbackType else { return XCTFail() }
        r.session.bookFinished(session)
        await r.flushSaves()
        XCTAssertEqual(finishedSaves(r).map(\.path), ["/api/audiobooks/b/progress", "/api/audiobooks/b/progress"],
                       "the refused finished save was not sent again")
        XCTAssertEqual(r.saves.count, 2, "nothing but the finished save and its retry went out")
    }

    func testAFinishedEpisodeSaveThatFailsOnceIsSentAgain() async throws {
        failFirstSaves(1)
        let r = try rig()
        await r.session.episodeEnded(autoplay: false).value
        await r.flushSaves()
        XCTAssertEqual(finishedSaves(r).map(\.path), Array(repeating: "/api/podcasts/p/episodes/e2/progress", count: 2),
                       "the refused finished save was not sent again")
    }

    func testAFinishedSaveIsSentAgainOnlyOnce() async throws {
        failFirstSaves(.max)
        let r = try rig(playing: book(), currentTime: 12)
        guard case .audiobook(let session) = r.reading.playbackType else { return XCTFail() }
        r.session.bookFinished(session)
        await r.flushSaves()
        XCTAssertEqual(finishedSaves(r).count, 2, "one send and one retry, then it gives up")
    }

    // MARK: A sample

    func testASampleRunsNoTimerAndNoResignObserver() async throws {
        let r = try rig(.sample(itunesId: "1"))
        r.session.begin()
        await waitUntil(0.3, message: "a sample's timer went to sleep", expectTimeout: true) {
            r.time.sleepers(for: .seconds(15)) > 0
        }
        r.center.post(name: UIApplication.willResignActiveNotification, object: nil)
        await r.drainMain()   // the observer's hop through the main queue and the main actor
        XCTAssertTrue(r.saves.isEmpty)
    }

    func testASampleSavesNothingOnAPause() async throws {
        let r = try rig(.sample(itunesId: "1"))
        r.reading.status = .paused
        r.reading.isPlaying = false
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty)
    }

    func testASampleSavesNothingForABookEither() async throws {
        let r = try rig(.sample(itunesId: "1"), playing: book())
        r.session.saveProgress()
        await r.flushSaves()
        XCTAssertTrue(r.saves.isEmpty)
    }

    // MARK: The save chain

    func testSavesReachTheServerInOrderEvenWhenAnEarlierOneIsSlow() async throws {
        let r = try rig()
        let gate = AsyncGate()
        r.session.enqueue { await gate.wait() }   // a save still on its way
        r.session.saveProgress()                  // the next one, behind it
        // Wait the length of an absence for a save that must not go out yet.
        await waitUntil(0.3, message: "a save passed the one before it", expectTimeout: true) { !r.saves.isEmpty }
        gate.open()
        await r.flushSaves()
        XCTAssertEqual(currentTimes(r), [20])
    }

    func testTheEndedSaveGoesBehindASaveOnItsWay() async throws {
        let r = try rig(currentTime: 60)
        let gate = AsyncGate()
        r.session.enqueue { await gate.wait() }
        r.session.saveProgress()
        let chosen = r.session.episodeEnded(autoplay: false)
        await waitUntil(0.3, message: "the finished save passed the one before it", expectTimeout: true) { !r.saves.isEmpty }
        gate.open()
        await chosen.value
        await r.flushSaves()
        XCTAssertEqual(r.saves.compactMap { $0.body["isFinished"] as? Bool }, [false, true],
                       "an older position reached the server after finished")
    }
}
