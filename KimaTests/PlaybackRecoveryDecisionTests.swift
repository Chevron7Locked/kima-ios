import XCTest

@testable import Kima

/// The recovery module on its own: a failure plus the engine's state in, one decision out. No
/// controller, engine or network.
final class PlaybackRecoveryDecisionTests: XCTestCase {

    private typealias Recovery = PlaybackRecovery

    private func situation(
        content: Recovery.Situation.Content = .track, item: String? = "t1", neverReachedReady: Bool = false,
        wasPlaying: Bool = true, pendingSeek: Double? = nil, currentTime: Double = 12, queueCount: Int = 5,
        skipStep: PlayOrder.Step = .go(to: 1)
    ) -> Recovery.Situation {
        Recovery.Situation(
            content: content, itemId: item, neverReachedReady: neverReachedReady, wasPlaying: wasPlaying,
            pendingSeek: pendingSeek, currentTime: currentTime, queueCount: queueCount, skipStep: skipStep)
    }

    private let longForm: [Recovery.Situation.Content] = [.episode, .book(fileOffset: 0)]

    /// Spend a position's whole budget of three rebuilds.
    private func spend(_ r: inout Recovery, _ s: Recovery.Situation) {
        for _ in 0..<3 { _ = r.decide(.itemError, s) }
    }

    // MARK: - Where a rebuild restarts

    func testAPendingSeekIsWhereARebuildStartsBeforeTheEnginesTime() {
        let r = Recovery()
        XCTAssertEqual(r.resumePoint(situation(pendingSeek: 40, currentTime: 12)), 40)
    }

    func testTheEnginesTimeIsWhereARebuildStartsBeforeTheSnapshot() {
        var r = Recovery()
        r.notePlayhead(50)
        XCTAssertEqual(r.resumePoint(situation(currentTime: 12)), 12)
    }

    func testTheSnapshotIsWhereAMusicRebuildStartsWhenTheEngineIsAtTheTop() {
        var r = Recovery()
        r.notePlayhead(50)
        XCTAssertEqual(r.resumePoint(situation(currentTime: 0)), 50)
    }

    func testAnEpisodeIgnoresTheMusicSnapshot() {
        var r = Recovery()
        r.notePlayhead(50)
        XCTAssertEqual(r.resumePoint(situation(content: .episode, currentTime: 0)), 0)
        XCTAssertEqual(r.resumePoint(situation(content: .episode, pendingSeek: 7, currentTime: 0)), 7)
    }

    func testABooksRebuildStartsAtTheLoadedFilesOffsetPlusTheEnginesPlace() {
        var r = Recovery()
        r.notePlayhead(50)
        XCTAssertEqual(r.resumePoint(situation(content: .book(fileOffset: 600), currentTime: 30)), 630)
        XCTAssertEqual(r.resumePoint(situation(content: .book(fileOffset: 600), pendingSeek: 100, currentTime: 30)), 700)
    }

    // MARK: - An item error retries, then the policy

    func testAnItemErrorRetriesAtTheResumePointWithThePlayIntentItFailedWith() {
        var playing = Recovery()
        XCTAssertEqual(playing.decide(.itemError, situation(wasPlaying: true)), .retry(at: 12, autoplay: true))
        var paused = Recovery()
        XCTAssertEqual(paused.decide(.itemError, situation(wasPlaying: false)), .retry(at: 12, autoplay: false))
    }

    func testAMusicRetryKeepsItsPositionAsTheSnapshotSoARacingPlayResumesThere() {
        var r = Recovery()
        r.notePlayhead(3)
        _ = r.decide(.itemError, situation(pendingSeek: 40))
        XCTAssertEqual(r.lastKnownPosition, 40)
    }

    func testALongFormRetryLeavesTheMusicSnapshotAlone() {
        for content in longForm {
            var r = Recovery()
            r.notePlayhead(3)
            _ = r.decide(.itemError, situation(content: content, item: "x"))
            XCTAssertEqual(r.lastKnownPosition, 3)
        }
    }

    func testThreeRetriesAtOnePositionThenTheMusicPolicySkips() {
        var r = Recovery()
        for _ in 0..<3 { XCTAssertEqual(r.decide(.itemError, situation()), .retry(at: 12, autoplay: true)) }
        XCTAssertEqual(r.decide(.itemError, situation()), .skip(.failedTrack(to: 1)))
        XCTAssertEqual(r.strikes, 1)
    }

    func testAPositionMoreThanASecondAwayStartsAFreshBudget() {
        var r = Recovery()
        spend(&r, situation(currentTime: 12))
        XCTAssertEqual(r.decide(.itemError, situation(currentTime: 13.01)), .retry(at: 13.01, autoplay: true))
        XCTAssertEqual(r.attempts, 1)
    }

    func testAPositionExactlyASecondAwayStaysInTheSameBudget() {
        var r = Recovery()
        spend(&r, situation(currentTime: 12))
        XCTAssertEqual(r.decide(.itemError, situation(currentTime: 13)), .skip(.failedTrack(to: 1)))
    }

    func testAPositionBackwardsMoreThanASecondStartsAFreshBudgetToo() {
        var r = Recovery()
        spend(&r, situation(currentTime: 12))
        XCTAssertEqual(r.decide(.itemError, situation(currentTime: 10.5)), .retry(at: 10.5, autoplay: true))
    }

    func testAFirstFailureAtTheTopStartsACycle() {
        var r = Recovery()
        XCTAssertEqual(r.decide(.itemError, situation(currentTime: 0)), .retry(at: 0, autoplay: true))
        XCTAssertEqual(r.attempts, 1)
    }

    func testARefilledBudgetRetriesAgain() {
        var r = Recovery()
        spend(&r, situation())
        r.refillBudget()
        XCTAssertEqual(r.decide(.itemError, situation()), .retry(at: 12, autoplay: true))
        XCTAssertEqual(r.attempts, 1)
    }

    func testALongFormItemPastTheBudgetStopsWithoutAStrike() {
        for content in longForm {
            var r = Recovery()
            let s = situation(content: content, item: "x")
            spend(&r, s)
            XCTAssertEqual(r.decide(.itemError, s), .stop(.unplayable))
            XCTAssertEqual(r.strikes, 0)
        }
    }

    func testNothingLoadedGoesStraightToThePolicyWithoutARetry() {
        var r = Recovery()
        XCTAssertEqual(r.decide(.itemError, situation(item: nil)), .skip(.failedTrack(to: 1)))
        XCTAssertEqual(r.attempts, 0)
    }

    // MARK: - The music policy

    func testTheThirdStrikeInARowStops() {
        var r = Recovery()
        let s = situation()
        spend(&r, s)
        XCTAssertEqual(r.decide(.itemError, s), .skip(.failedTrack(to: 1)))
        XCTAssertEqual(r.decide(.itemError, s), .skip(.failedTrack(to: 1)))
        XCTAssertEqual(r.decide(.itemError, s), .stop(.unplayable))
        XCTAssertEqual(r.strikes, 3)
    }

    func testALoneTrackStopsOnItsFirstStrike() {
        var r = Recovery()
        let s = situation(queueCount: 1)
        spend(&r, s)
        XCTAssertEqual(r.decide(.itemError, s), .stop(.unplayable))
    }

    func testAQueueOfTwoSkips() {
        var r = Recovery()
        let s = situation(queueCount: 2)
        spend(&r, s)
        XCTAssertEqual(r.decide(.itemError, s), .skip(.failedTrack(to: 1)))
    }

    func testAnEndOfQueuePlayOrderStopsInsteadOfSkipping() {
        for step in [PlayOrder.Step.stop, .again] {
            var r = Recovery()
            let s = situation(skipStep: step)
            spend(&r, s)
            XCTAssertEqual(r.decide(.itemError, s), .stop(.unplayable))
        }
    }

    func testTheSkipGoesWhereTheQueueSaysAndClearingTheStrikesStartsOver() {
        var r = Recovery()
        let s = situation(skipStep: .go(to: 4))
        spend(&r, s)
        _ = r.decide(.itemError, s)
        _ = r.decide(.itemError, s)
        r.clearStrikes()
        XCTAssertEqual(r.strikes, 0)
        XCTAssertEqual(r.decide(.itemError, s), .skip(.failedTrack(to: 4)))
    }

    // MARK: - The gone check

    func testAMusicLoadThatNeverPlayedAsksTheServerOncePerTrack() {
        var r = Recovery()
        let s = situation(neverReachedReady: true)
        XCTAssertEqual(r.decide(.itemError, s), .askServer)
        XCTAssertEqual(r.decide(.itemError, s), .retry(at: 12, autoplay: true))
        XCTAssertEqual(r.decide(.itemError, situation(item: "t2", neverReachedReady: true)), .askServer)
    }

    func testAnItemThatPlayedDoesNotAskTheServer() {
        var r = Recovery()
        XCTAssertEqual(r.decide(.itemError, situation(neverReachedReady: false)), .retry(at: 12, autoplay: true))
    }

    func testLongFormNeverAsksTheServerWhetherItIsGone() {
        for content in longForm {
            var r = Recovery()
            XCTAssertEqual(r.decide(.itemError, situation(content: content, item: "x", neverReachedReady: true)),
                           .retry(at: 12, autoplay: true))
        }
    }

    func testNothingLoadedHasNothingToAsk() {
        var r = Recovery()
        XCTAssertEqual(r.decide(.itemError, situation(item: nil, neverReachedReady: true)), .skip(.failedTrack(to: 1)))
    }

    func testANewTrackLoadAsksAgainAndStartsFromItsPlace() {
        var r = Recovery()
        let s = situation(neverReachedReady: true)
        _ = r.decide(.itemError, s)
        spend(&r, s)
        r.trackLoading(at: 31)
        XCTAssertEqual(r.lastKnownPosition, 31)
        XCTAssertEqual(r.decide(.itemError, s), .askServer)
        XCTAssertEqual(r.decide(.itemError, s), .retry(at: 12, autoplay: true))
        XCTAssertEqual(r.attempts, 1)
        r.trackLoading(at: nil)
        XCTAssertEqual(r.lastKnownPosition, 0)
    }

    func testAGoneTrackSkipsWithoutARetryOrAStrike() {
        var r = Recovery()
        XCTAssertEqual(r.decide(.goneTrack, situation()), .skip(.goneTrack))
        XCTAssertEqual(r.strikes, 0)
        XCTAssertEqual(r.attempts, 0)
    }

    // MARK: - Stalls

    private func stall(_ r: inout Recovery, at time: Double, item: String? = "t1") -> Recovery.Decision {
        r.decide(.stall, situation(item: item, currentTime: time))
    }

    func testAStallRetriesLikeAnItemError() {
        var r = Recovery()
        XCTAssertEqual(stall(&r, at: 12), .retry(at: 12, autoplay: true))
        XCTAssertEqual(r.stallCount, 1)
    }

    func testTheFourthStallOfOneItemStopsWithThePlaceKept() {
        var r = Recovery()
        for _ in 0..<3 { _ = stall(&r, at: 12) }
        XCTAssertEqual(stall(&r, at: 12), .stop(.stalling))
        XCTAssertEqual(r.stallCount, 0)
    }

    func testStallsAMinuteApartEachCount() {
        var r = Recovery()
        for position in [0.0, 60, 120] { _ = stall(&r, at: position) }
        XCTAssertEqual(r.stallCount, 3)
        XCTAssertEqual(stall(&r, at: 180), .stop(.stalling))
    }

    func testStallsMoreThanAMinuteApartStartOver() {
        var r = Recovery()
        for position in [0.0, 61, 122, 183, 244] { XCTAssertEqual(stall(&r, at: position), .retry(at: position, autoplay: true)) }
        XCTAssertEqual(r.stallCount, 1)
    }

    func testStallsOfTwoItemsDoNotAddUp() {
        var r = Recovery()
        for _ in 0..<3 { _ = stall(&r, at: 12) }
        XCTAssertEqual(stall(&r, at: 100, item: "t2"), .retry(at: 100, autoplay: true), "another position: a fresh rebuild budget")
        XCTAssertEqual(r.stallCount, 1)
    }

    func testAStallPastTheBudgetFallsThroughToThePolicy() {
        var r = Recovery()
        spend(&r, situation())
        XCTAssertEqual(stall(&r, at: 12), .skip(.failedTrack(to: 1)))
    }

    func testAStallOnAMusicLoadThatNeverPlayedAsksTheServer() {
        var r = Recovery()
        XCTAssertEqual(r.decide(.stall, situation(neverReachedReady: true)), .askServer)
    }

    func testTheStopMessages() {
        XCTAssertEqual(Recovery.Stop.stalling.message, "playback keeps stalling. tap play to try again.")
        XCTAssertEqual(Recovery.Stop.unplayable.message, "couldn't play this. tap play to try again.")
    }
}
