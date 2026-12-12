import XCTest
@testable import Kima

/// Editing the play order on its own: a shuffled order stays every track exactly once and the current track stays
/// current through each edit. No controller, no engine.
final class PlayOrderEditingTests: XCTestCase {

    private func assertSound(_ o: PlayOrder, current expected: String?, _ note: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(o.shuffleOrder.sorted(), Array(o.queue.indices), "covers every track once: \(note)", file: file, line: line)
        XCTAssertEqual(o.shuffleOrder[o.shufflePosition], o.currentIndex, "cursor is on the current track: \(note)", file: file, line: line)
        if let expected { XCTAssertEqual(current(o), expected, "current unchanged: \(note)", file: file, line: line) }
    }

    func testAppendUnderShuffleAddsToTheEndOfThePlayOrder() throws {
        var o = try order("a", "b", "c", startAt: 1, shuffle: true, seed: 4)
        let before = o.shuffleOrder
        o.append(try tracks("d", "e"))
        XCTAssertEqual(o.shuffleOrder, before + [3, 4])
        assertSound(o, current: "b", "append")
    }

    func testAppendShuffledScattersTheNewBatchAmongItselfAtTheEnd() throws {
        var o = try order("a", "b", shuffle: true, seed: 4)
        let before = o.shuffleOrder
        o.append(try tracks("c", "d", "e", "f"), shuffled: true)
        XCTAssertEqual(Array(o.shuffleOrder.prefix(2)), before)
        XCTAssertEqual(Set(o.shuffleOrder.suffix(4)), [2, 3, 4, 5])
        XCTAssertNotEqual(Array(o.shuffleOrder.suffix(4)), [2, 3, 4, 5], "the batch is scattered")
        assertSound(o, current: nil, "scattered append")
    }

    func testAppendWithShuffleOffJustAddsToTheQueue() throws {
        var o = try order("a", "b")
        o.append(try tracks("c"))
        XCTAssertEqual(ids(o), ["a", "b", "c"])
        XCTAssertEqual(o.shuffleOrder, [])
    }

    func testPlayNextPutsTheTracksRightAfterTheCurrentOne() throws {
        var o = try order("a", "b", "c", startAt: 1)
        o.insertNext(try tracks("x", "y"))
        XCTAssertEqual(ids(o), ["a", "b", "x", "y", "c"])
        XCTAssertEqual(current(o), "b")
        XCTAssertEqual(o.advance(.next), .go(to: 2))
    }

    func testPlayNextUnderShuffleKeepsTheCurrentTrackAndPlaysTheNewOnesNext() throws {
        for seed in UInt64(1)...6 {
            var o = try order("a", "b", "c", "d", startAt: 2, shuffle: true, seed: seed)
            o.advance(.next)
            let before = current(o)
            o.insertNext(try tracks("x", "y"))
            assertSound(o, current: before, "play next, seed \(seed)")
            let after = o.shuffleOrder.dropFirst().prefix(2).map { o.queue[$0].id }
            XCTAssertEqual(Set(after), ["x", "y"], "the inserted tracks come straight after the current one")
        }
    }

    func testPlayNextOnAnEmptyQueueHasNothingToGoAfterAndChangesNothing() throws {
        var o = PlayOrder()
        o.insertNext(try tracks("x", "y"))
        XCTAssertTrue(o.queue.isEmpty, "the controller starts those tracks instead; the order never invents a current one")
        XCTAssertEqual(o.currentIndex, 0)
        o.setShuffle(true)
        o.insertNext(try tracks("x"))
        XCTAssertTrue(o.queue.isEmpty)
        XCTAssertTrue(o.shuffleOrder.isEmpty)
    }

    func testRemovingBeforeAtAndAfterTheCursorUnderShuffleKeepsTheOrderSound() throws {
        for seed in UInt64(1)...6 {
            var base = try order("a", "b", "c", "d", "e", shuffle: true, seed: seed)
            base.advance(.next)
            base.advance(.next)
            let at = base.currentIndex
            let before = base.shuffleOrder[0], after = base.shuffleOrder[4]
            let name = current(base)

            var gone = base
            XCTAssertEqual(gone.remove([before]), .currentKept)
            assertSound(gone, current: name, "before the cursor, seed \(seed)")

            gone = base
            XCTAssertEqual(gone.remove([after]), .currentKept)
            assertSound(gone, current: name, "after the cursor, seed \(seed)")

            gone = base
            XCTAssertEqual(gone.remove([at]), .advanced)
            assertSound(gone, current: ids(base)[base.shuffleOrder[3]], "at the cursor takes the next in play order, seed \(seed)")
            XCTAssertEqual(gone.queue.count, 4)
        }
    }

    func testRemovingTheCurrentTrackAtTheEndRestsOnTheNewLastUnlessRepeatWraps() throws {
        var rest = try order("a", "b", "c", startAt: 2)
        XCTAssertEqual(rest.remove([2]), .restedAtEnd)
        XCTAssertEqual(current(rest), "b")
        var wrap = try order("a", "b", "c", startAt: 2)
        wrap.setRepeat(.all)
        XCTAssertEqual(wrap.remove([2]), .advanced)
        XCTAssertEqual(current(wrap), "a")
    }

    func testRemovingEveryTrackEmptiesTheQueueAndKeepsShuffleAndRepeat() throws {
        var o = try order("a", "b", shuffle: true)
        o.setRepeat(.all)
        XCTAssertEqual(o.remove([0, 1]), .emptied)
        XCTAssertEqual(o.queue.count, 0)
        XCTAssertEqual(o.shuffleOrder, [])
        XCTAssertEqual(o.currentIndex, 0)
        XCTAssertTrue(o.isShuffle)
        XCTAssertEqual(o.repeatMode, .all)
    }

    func testRemovingNothingOrAnIndexOutOfRangeChangesNothing() throws {
        var o = try order("a", "b", startAt: 1)
        XCTAssertEqual(o.remove([]), .currentKept)
        XCTAssertEqual(o.remove([5]), .currentKept)
        XCTAssertEqual(ids(o), ["a", "b"])
        XCTAssertEqual(o.currentIndex, 1)
    }

    func testRemovingFromAnEmptyQueueChangesNothingAndDoesNotReportItEmptied() {
        var o = PlayOrder()
        XCTAssertEqual(o.remove([]), .currentKept)
        XCTAssertEqual(o.remove([0]), .currentKept)
    }

    func testRemovingTheCurrentTrackAlongWithEarlierOnesLandsOnTheTrackThatTookItsPlace() throws {
        var o = try order("a", "b", "c", "d", "e", startAt: 2)
        XCTAssertEqual(o.remove([0, 2]), .advanced)
        XCTAssertEqual(ids(o), ["b", "d", "e"])
        XCTAssertEqual(current(o), "d")
    }

    func testPlayNextOfNothingLeavesAShuffledOrderAndItsPositionAlone() throws {
        var o = try order("a", "b", "c", "d", shuffle: true, seed: 3)
        o.advance(.next)
        let (order, position) = (o.shuffleOrder, o.shufflePosition)
        o.insertNext([])
        XCTAssertEqual(o.shuffleOrder, order)
        XCTAssertEqual(o.shufflePosition, position)
    }

    func testReshufflingStartsTheOrderAgainFromTheCurrentTrack() throws {
        var o = try order("a", "b", "c", "d", shuffle: true, seed: 3)
        o.advance(.next)
        o.advance(.next)
        o.replace(with: try tracks("w", "x", "y", "z"), startAt: 2)
        XCTAssertEqual(o.shufflePosition, 0)
        XCTAssertEqual(o.shuffleOrder.first, 2)
        o.advance(.next)
        o.setShuffle(true)
        XCTAssertEqual(o.shufflePosition, 0)
        assertSound(o, current: nil, "reshuffled")
    }

    func testRemovingTracksBeforeTheCurrentOneRenumbersTheCursor() throws {
        var o = try order("a", "b", "c", "d", startAt: 3)
        o.remove([0, 1])
        XCTAssertEqual(ids(o), ["c", "d"])
        XCTAssertEqual(o.currentIndex, 1)
        XCTAssertEqual(current(o), "d")
    }

    func testRemoveUpcomingDropsEverythingAfterTheCurrentTrackInPlayOrder() throws {
        var o = try order("a", "b", "c", "d")
        o.advance(.next)
        o.removeUpcoming()
        XCTAssertEqual(ids(o), ["a", "b"])
        XCTAssertEqual(current(o), "b")
    }

    func testRemoveUpcomingUnderShuffleKeepsWhatPlayedAndTheCurrentTrack() throws {
        for seed in UInt64(1)...6 {
            var o = try order("a", "b", "c", "d", "e", shuffle: true, seed: seed)
            o.advance(.next)
            o.advance(.next)
            let kept = Set(o.shuffleOrder.prefix(3).map { o.queue[$0].id })
            let name = current(o)
            o.removeUpcoming()
            XCTAssertEqual(Set(ids(o)), kept, "seed \(seed)")
            assertSound(o, current: name, "remove upcoming, seed \(seed)")
            XCTAssertTrue(o.isAtEnd)
        }
    }

    func testRemoveUpcomingWithNothingUpcomingIsANoOp() throws {
        var o = try order("a", "b", startAt: 1)
        o.removeUpcoming()
        XCTAssertEqual(ids(o), ["a", "b"])
    }

    func testMoveWithShuffleOffReordersTheQueueAndTheCurrentTrackStaysCurrent() throws {
        var o = try order("a", "b", "c", "d", startAt: 1)
        o.move(fromPlayPositions: [3], toPlayPosition: 0)
        XCTAssertEqual(ids(o), ["d", "a", "b", "c"])
        XCTAssertEqual(current(o), "b")
        XCTAssertEqual(o.currentIndex, 2)
    }

    func testMoveWithDuplicateTracksFollowsTheEntryNotTheId() throws {
        var o = try order("a", "a", "b", startAt: 1)
        o.move(fromPlayPositions: [2], toPlayPosition: 0)
        XCTAssertEqual(ids(o), ["b", "a", "a"])
        XCTAssertEqual(o.currentIndex, 2)
    }

    func testMoveUnderShuffleReordersOnlyTheShuffleOrder() throws {
        for seed in UInt64(1)...6 {
            var o = try order("a", "b", "c", "d", shuffle: true, seed: seed)
            o.advance(.next)
            let queueBefore = ids(o)
            let name = current(o)
            let last = o.shuffleOrder[3]
            o.move(fromPlayPositions: [3], toPlayPosition: 0)
            XCTAssertEqual(ids(o), queueBefore, "the queue itself does not move under shuffle")
            XCTAssertEqual(o.shuffleOrder[0], last)
            assertSound(o, current: name, "move, seed \(seed)")
        }
    }

    func testClearEmptiesTheQueueAndKeepsShuffleAndRepeat() throws {
        var o = try order("a", "b", "c", startAt: 2, shuffle: true)
        o.setRepeat(.one)
        o.clear()
        XCTAssertEqual(o.queue.count, 0)
        XCTAssertEqual(o.shuffleOrder, [])
        XCTAssertEqual(o.shufflePosition, 0)
        XCTAssertEqual(o.currentIndex, 0)
        XCTAssertTrue(o.isShuffle)
        XCTAssertEqual(o.repeatMode, .one)
        XCTAssertEqual(o.advance(.next), .stop)
    }

    func testReplaceClampsTheStartAndCanSwitchShuffle() throws {
        var o = try order("a", "b", "c", startAt: 9)
        XCTAssertEqual(o.currentIndex, 2)
        o.replace(with: try tracks("x", "y"), startAt: -3)
        XCTAssertEqual(o.currentIndex, 0)
        o.replace(with: try tracks("x", "y", "z"), startAt: 1, shuffle: true)
        XCTAssertTrue(o.isShuffle)
        assertSound(o, current: "y", "replace into shuffle")
        o.replace(with: try tracks("p", "q"))
        XCTAssertTrue(o.isShuffle, "nil leaves shuffle as it was")
        o.replace(with: try tracks("p", "q"), shuffle: false)
        XCTAssertFalse(o.isShuffle)
        XCTAssertEqual(o.shuffleOrder, [])
    }

    func testGoFollowsTheShuffleOrderAndIgnoresAnIndexOutOfBounds() throws {
        var o = try order("a", "b", "c", shuffle: true, seed: 2)
        let target = o.shuffleOrder[2]
        o.go(to: target)
        XCTAssertEqual(o.shufflePosition, 2)
        o.go(to: 7)
        XCTAssertEqual(o.currentIndex, target)
    }

    func testRefreshSwapsInAFullerCopyOfTheSameTrackOnly() throws {
        var o = try order("a", "b")
        let fuller = try Track.fixture("b", albumId: "al9")
        o.refresh(at: 1, with: fuller)
        XCTAssertEqual(o.queue[1].album?.id, "al9")
        o.refresh(at: 0, with: fuller)
        XCTAssertNil(o.queue[0].album?.id, "another track's slot is left alone")
        o.refresh(at: 5, with: fuller)
        XCTAssertEqual(ids(o), ["a", "b"])
    }

    func testIsAtEndFollowsPlayOrder() throws {
        var o = try order("a", "b", "c", shuffle: true, seed: 2)
        XCTAssertFalse(o.isAtEnd)
        o.go(to: o.shuffleOrder[2])
        XCTAssertTrue(o.isAtEnd)
    }
}
