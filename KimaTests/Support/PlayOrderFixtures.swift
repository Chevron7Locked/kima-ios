import XCTest
@testable import Kima

/// Shared builders for the play order's pure tests (PlayOrderTests, PlayOrderEditingTests): ids in, a play order
/// out, shuffled from a seeded generator so an order has one exact answer.
extension XCTestCase {
    func tracks(_ ids: String...) throws -> [Track] { try ids.map { try Track.fixture($0) } }

    func order(_ ids: String..., startAt: Int = 0, shuffle: Bool = false, seed: UInt64 = 1) throws -> PlayOrder {
        var o = PlayOrder(generator: SeededGenerator(seed: seed))
        o.replace(with: try ids.map { try Track.fixture($0) }, startAt: startAt, shuffle: shuffle)
        return o
    }

    func ids(_ o: PlayOrder) -> [String] { o.queue.map(\.id) }
    func current(_ o: PlayOrder) -> String { o.queue[o.currentIndex].id }
    /// The tracks in the order they play.
    func playing(_ o: PlayOrder) -> [String] { o.playOrder.map { o.queue[$0].id } }
}
