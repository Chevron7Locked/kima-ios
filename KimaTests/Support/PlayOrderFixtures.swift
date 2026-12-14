import XCTest
@testable import Kima

/// Ids in, fixture tracks or a play order out. An order shuffles from a seeded generator, so it has one exact answer.
extension XCTestCase {
    func tracks(_ ids: String...) throws -> [Track] { try tracks(ids) }
    func tracks(_ ids: [String]) throws -> [Track] { try ids.map { try Track.fixture($0) } }

    func order(_ ids: String..., startAt: Int = 0, shuffle: Bool = false, seed: UInt64 = 1) throws -> PlayOrder {
        var o = PlayOrder(generator: SeededGenerator(seed: seed))
        o.replace(with: try tracks(ids), startAt: startAt, shuffle: shuffle)
        return o
    }

    func ids(_ o: PlayOrder) -> [String] { o.queue.map(\.id) }
    func current(_ o: PlayOrder) -> String { o.queue[o.currentIndex].id }
    /// The tracks in the order they play.
    func playing(_ o: PlayOrder) -> [String] { o.playOrder.map { o.queue[$0].id } }
}
