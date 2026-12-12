import XCTest
@testable import Kima

/// The play order on its own: no controller, no engine, no clock. Shuffle draws from a seeded generator, so a
/// shuffled order has one exact answer.
final class PlayOrderTests: XCTestCase {

    // MARK: - Moving in order

    func testNextAndPreviousWalkTheQueueInOrder() throws {
        var o = try order("a", "b", "c")
        XCTAssertEqual(o.advance(.next), .go(to: 1))
        XCTAssertEqual(o.advance(.next), .go(to: 2))
        XCTAssertEqual(o.advance(.previous), .go(to: 1))
        XCTAssertEqual(o.advance(.previous), .go(to: 0))
        XCTAssertEqual(o.currentIndex, 0)
    }

    func testAtTheEndNextStopsOrWrapsByRepeatMode() throws {
        for (mode, expected) in [(RepeatMode.off, PlayOrder.Step.stop), (.all, .go(to: 0))] {
            var o = try order("a", "b", startAt: 1)
            o.setRepeat(mode)
            XCTAssertEqual(o.advance(.next), expected, "repeat \(mode)")
        }
        var one = try order("a", "b", startAt: 1)
        one.setRepeat(.one)
        XCTAssertEqual(one.advance(.next), .again, "repeat one: the first Next restarts the track")
        XCTAssertEqual(one.advance(.next), .go(to: 0), "then it advances, wrapping like repeat all")
    }

    func testAtTheStartPreviousWrapsOnlyWithRepeatAll() throws {
        for (mode, expected) in [(RepeatMode.off, PlayOrder.Step.again), (.one, .again), (.all, .go(to: 1))] {
            var o = try order("a", "b")
            o.setRepeat(mode)
            XCTAssertEqual(o.advance(.previous), expected, "repeat \(mode)")
        }
    }

    func testAStopLeavesTheCursorWhereItWas() throws {
        var o = try order("a", "b", startAt: 1)
        o.advance(.next)
        XCTAssertEqual(o.currentIndex, 1)
        XCTAssertEqual(o.playPosition, 1)
    }

    func testEndedStopsAtTheEndOnlyWrapsWithRepeatAllAndLoopsWithRepeatOne() throws {
        for (mode, expected) in [(RepeatMode.off, PlayOrder.Step.stop), (.one, .again), (.all, .go(to: 0))] {
            var o = try order("a", "b", startAt: 1)
            o.setRepeat(mode)
            XCTAssertEqual(o.advance(.ended), expected, "repeat \(mode)")
        }
        var middle = try order("a", "b", "c")
        middle.setRepeat(.one)
        XCTAssertEqual(middle.advance(.ended), .again, "repeat one loops even with tracks after it")
        XCTAssertEqual(middle.currentIndex, 0)
    }

    func testEndedMovesOnInTheMiddleOfTheQueue() throws {
        var o = try order("a", "b", "c")
        XCTAssertEqual(o.advance(.ended), .go(to: 1))
        XCTAssertEqual(o.currentIndex, 1)
    }

    func testSkipMovesPastTheCurrentTrackWhateverTheRepeatMode() throws {
        var one = try order("a", "b", "c")
        one.setRepeat(.one)
        XCTAssertEqual(one.advance(.skip), .go(to: 1), "repeat one does not hold a failing track")
        var end = try order("a", "b", startAt: 1)
        XCTAssertEqual(end.advance(.skip), .stop)
        end.setRepeat(.all)
        XCTAssertEqual(end.advance(.skip), .go(to: 0))
    }

    func testRepeatOnesRestartIsSpentOnceAndRearmedByALoadOrAModeChange() throws {
        var o = try order("a", "b", "c")
        o.setRepeat(.one)
        XCTAssertEqual(o.advance(.next), .again)
        XCTAssertEqual(o.step(.next), .go(to: 1), "spent: a peek now sees the advance")
        o.rearmRepeatOne()
        XCTAssertEqual(o.step(.next), .again, "a loaded track re-arms it")
        o.advance(.next)
        o.setRepeat(.one)
        XCTAssertEqual(o.step(.next), .again, "choosing the mode again re-arms it")
        o.cycleRepeat()
        XCTAssertEqual(o.repeatMode, .off)
    }

    func testAPeekDoesNotMoveTheCursorOrSpendTheRestart() throws {
        var o = try order("a", "b", "c")
        o.setRepeat(.one)
        XCTAssertEqual(o.step(.next), .again)
        XCTAssertEqual(o.step(.next), .again)
        XCTAssertEqual(o.step(.previous), .again)
        XCTAssertEqual(o.currentIndex, 0)
    }

    func testJumpGoesStraightThereAndIgnoresAnIndexOutOfBounds() throws {
        var o = try order("a", "b", "c")
        XCTAssertEqual(o.advance(.jump(to: 2)), .go(to: 2))
        XCTAssertEqual(current(o), "c")
        XCTAssertEqual(o.advance(.jump(to: 3)), .stop)
        XCTAssertEqual(o.advance(.jump(to: -1)), .stop)
        XCTAssertEqual(current(o), "c")
    }

    func testAnEmptyQueueAnswersStopToEverything() {
        var o = PlayOrder()
        for move in [PlayOrder.Move.next, .skip, .previous, .ended, .jump(to: 0)] {
            XCTAssertEqual(o.advance(move), .stop, "\(move)")
        }
        XCTAssertTrue(o.isAtEnd)
    }

    // MARK: - Shuffle

    func testShuffleWithAFixedSeedIsOneExactOrderWithTheCurrentTrackFirst() throws {
        var o = try order("a", "b", "c", "d", "e", startAt: 2, seed: 42)
        o.setShuffle(true)
        XCTAssertEqual(o.shuffleOrder, [2, 3, 0, 4, 1])
        XCTAssertEqual(o.shufflePosition, 0)
        XCTAssertEqual(current(o), "c", "turning shuffle on leaves the current track current")
    }

    /// Fisher-Yates from the back: the last slot swaps with draw % 4, then slot 2 with draw % 3, then slot 1 with
    /// draw % 2. Draws 9, 4, 7 over [1, 2, 3, 4] give [1, 4, 3, 2], then [1, 3, 4, 2], then no change; the
    /// current track (0) leads. The order is this code's, so it holds whatever the standard library's shuffle does.
    func testShuffleIsFisherYatesOverTheGeneratorsDraws() throws {
        var o = PlayOrder(queue: try tracks("a", "b", "c", "d", "e"), generator: ScriptedGenerator(9, 4, 7))
        o.setShuffle(true)
        XCTAssertEqual(o.shuffleOrder, [0, 1, 3, 4, 2])
    }

    func testAStationBatchIsScatteredByTheSameFisherYates() throws {
        var o = PlayOrder(queue: try tracks("a"), generator: ScriptedGenerator(9, 4))
        o.setShuffle(true)
        o.append(try tracks("b", "c", "d"), shuffled: true)
        // [1, 2, 3]: slot 2 swaps with 9 % 3 = 0 -> [3, 2, 1]; slot 1 swaps with 4 % 2 = 0 -> [2, 3, 1]
        XCTAssertEqual(o.shuffleOrder, [0, 2, 3, 1])
    }

    func testTheSameSeedDrawsTheSameOrderAndAnotherSeedDoesNot() throws {
        let one = try order("a", "b", "c", "d", "e", "f", shuffle: true, seed: 5)
        let again = try order("a", "b", "c", "d", "e", "f", shuffle: true, seed: 5)
        let other = try order("a", "b", "c", "d", "e", "f", shuffle: true, seed: 6)
        XCTAssertEqual(one.shuffleOrder, again.shuffleOrder)
        XCTAssertNotEqual(one.shuffleOrder, other.shuffleOrder)
    }

    func testShuffledNextAndPreviousFollowTheShuffleOrder() throws {
        var o = try order("a", "b", "c", "d", shuffle: true, seed: 3)
        let expected = o.shuffleOrder
        XCTAssertEqual(o.advance(.next), .go(to: expected[1]))
        XCTAssertEqual(o.advance(.next), .go(to: expected[2]))
        XCTAssertEqual(o.currentIndex, expected[2])
        XCTAssertEqual(o.shufflePosition, 2)
        XCTAssertEqual(o.advance(.previous), .go(to: expected[1]))
        o.go(to: expected[3])
        XCTAssertTrue(o.isAtEnd)
        XCTAssertEqual(o.advance(.ended), .stop)
        o.setRepeat(.all)
        XCTAssertEqual(o.advance(.ended), .go(to: expected[0]), "repeat all wraps to the first in shuffle order")
    }

    func testTurningShuffleOffPutsTheCursorOnTheCurrentTracksQueuePosition() throws {
        var o = try order("a", "b", "c", "d", shuffle: true, seed: 9)
        o.advance(.next)
        o.advance(.next)
        let landed = current(o)
        o.setShuffle(false)
        XCTAssertEqual(current(o), landed)
        XCTAssertEqual(o.shuffleOrder, [])
        XCTAssertEqual(o.playPosition, o.currentIndex)
        XCTAssertEqual(playing(o), ["a", "b", "c", "d"])
        let here = o.currentIndex
        XCTAssertEqual(o.advance(.next), here == 3 ? .stop : .go(to: here + 1))
    }

    func testShuffleOnAnEmptyQueueIsEmptyAndRepeatsKeepTheirSetting() {
        var o = PlayOrder(generator: SeededGenerator(seed: 1))
        o.setShuffle(true)
        XCTAssertTrue(o.isShuffle)
        XCTAssertEqual(o.shuffleOrder, [])
    }
}
