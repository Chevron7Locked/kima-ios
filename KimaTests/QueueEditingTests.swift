import XCTest
@testable import Kima

@MainActor
final class QueueEditingTests: XCTestCase {

    private func controller() -> PlaybackController {
        PlaybackController(server: KimaServer(baseURL: URL(string: "http://test.local")!), engine: PlaybackEngine())
    }

    private func shuffled() throws -> PlaybackController {
        // the play order's own tests pin the exact order; here the controller only has to forward
        let c = PlaybackController.silent(orderSeed: 7)
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b"), try Track.fixture("c"), try Track.fixture("d")], shuffle: true)
        c.seedCursor(at: c.order.playOrder[1])
        return c
    }

    func testClearUpcomingUnderShuffle() throws {
        let c = try shuffled()
        let playedSoFar = Set(c.order.playOrder.prefix(2).map { c.queue[$0].id })
        let current = c.queue[c.currentIndex].id
        c.clearUpcoming()
        XCTAssertEqual(Set(c.queue.map(\.id)), playedSoFar)
        XCTAssertEqual(c.queue[c.currentIndex].id, current)
        XCTAssertEqual(c.order.shuffleOrder.sorted(), [0, 1])
        XCTAssertEqual(c.order.shufflePosition, 1)
    }

    func testMoveWithDuplicateIdsKeepsCurrentEntry() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("a"), try Track.fixture("b")], startAt: 1)
        c.moveInQueue(fromPlayPositions: [2], toPlayPosition: 0)
        XCTAssertEqual(c.queue.map(\.id), ["b", "a", "a"])
        XCTAssertEqual(c.currentIndex, 2)
    }
}
