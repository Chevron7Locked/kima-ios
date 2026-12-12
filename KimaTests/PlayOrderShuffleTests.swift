import XCTest
@testable import Kima

/// The controller under shuffle: a gone track and a station's top-up each leave the next track to the play order,
/// with nothing played twice and nothing skipped. Seeded, so every order is exact. The order's own arithmetic is
/// PlayOrderTests' and PlayOrderEditingTests'.
@MainActor
final class PlayOrderShuffleTests: XCTestCase {
    override func tearDown() { StubURLProtocol.reset() }

    /// Let each track end in turn until the queue runs out; the ids that were current, in play order.
    private func playToTheEnd(_ c: PlaybackController) -> [String] {
        var played = [current(c.order)]
        while !c.order.isAtEnd {
            c.handleEnded()
            played.append(current(c.order))
        }
        return played
    }

    // MARK: The generator

    /// Two seeds, so a controller that ignored its generator (a system one) would pass by luck about once in 14,000.
    func testTheControllersGeneratorReachesTheShuffle() throws {
        for seed in [UInt64(9), 10] {
            let c = PlaybackController.scripted(orderSeed: seed)
            c.seedQueue(try tracks("a", "b", "c", "d", "e", "f"), shuffle: true)
            let alone = try order("a", "b", "c", "d", "e", "f", shuffle: true, seed: seed)
            XCTAssertEqual(c.order.shuffleOrder, alone.shuffleOrder, "the controller shuffles with the generator it was built with, seed \(seed)")
        }
    }

    // MARK: A gone track

    func testAGoneTrackUnderShuffleHandsOverToTheNextInPlayOrderAndNothingPlaysTwiceOrIsSkipped() throws {
        for seed in UInt64(1)...5 {
            let c = PlaybackController.scriptedLoading(orderSeed: seed)
            c.seedQueue(try tracks("a", "b", "c", "d", "e", "f"), shuffle: true)
            let before = playing(c.order)
            c.handleEnded()
            c.handleEnded()
            XCTAssertEqual(current(c.order), before[2], "seed \(seed)")

            c.skipGoneTrack()

            XCTAssertEqual(current(c.order), before[3], "the gone track hands over to what the play order has next, seed \(seed)")
            XCTAssertEqual(playing(c.order), before.filter { $0 != before[2] }, "nothing else moved, seed \(seed)")
            XCTAssertEqual(playToTheEnd(c), Array(before[3...]), "the rest plays once each, in order, seed \(seed)")
        }
    }

    func testAGoneTrackAtTheEndOfAShuffleWithRepeatAllWrapsToTheFirstInPlayOrder() throws {
        let c = PlaybackController.scriptedLoading(orderSeed: 2)
        c.seedQueue(try tracks("a", "b", "c", "d"), shuffle: true)
        c.seedRepeat(.all)
        let before = playing(c.order)
        c.seedCursor(at: c.order.playOrder[3])
        XCTAssertEqual(current(c.order), before[3])

        c.skipGoneTrack()

        XCTAssertEqual(current(c.order), before[0])
        XCTAssertEqual(c.order.shufflePosition, 0)
        XCTAssertEqual(playing(c.order), Array(before.dropLast()))
    }

    // MARK: A station's top-up

    func testAStationTopUpUnderShuffleJoinsAtTheEndAndWhatPlayedDoesNotComeBack() async throws {
        let c = PlaybackController.scriptedLoading(orderSeed: 4)
        c.toggleShuffle()   // the listener's setting, which a station that is not in order keeps
        c.playStation(try tracks("a", "b", "c"), serverOrdered: false) { try self.tracks("d", "e", "f") }
        let played = playing(c.order)
        c.handleEnded()
        c.handleEnded()   // the last song starts: the station asks for its next batch
        XCTAssertEqual(current(c.order), played[2])
        await waitUntil(message: "the batch never landed") { c.queue.count == 6 }

        XCTAssertEqual(Array(playing(c.order).prefix(3)), played, "what already played keeps its place")
        XCTAssertEqual(Set(playing(c.order).suffix(3)), ["d", "e", "f"], "the batch joins at the end")
        XCTAssertEqual(current(c.order), played[2], "the song playing is untouched")
        guard case .go(let next) = c.order.step(.next) else { return XCTFail("nothing after the last song") }
        XCTAssertTrue(["d", "e", "f"].contains(c.queue[next].id), "next is a new song, not one that played")
        let rest = playToTheEnd(c)
        XCTAssertEqual(rest.count, 4, "the song playing, then the three new ones, each once")
        XCTAssertEqual(rest.first, played[2])
        XCTAssertEqual(Set(rest.dropFirst()), ["d", "e", "f"])
    }
}
