import Foundation
@testable import Kima

/// Virtual time for the long-form session's clock seam (`StreamClock`): `sleep` parks until `advance` reaches its
/// wake-up point, so a test steps through 15 seconds or a deadline without waiting any of it out. A cancelled sleep
/// throws, as the real one does. `sleepers(for:)` says how many sleeps of that length are parked, so a test waits
/// for the code under test to be asleep (`waitUntil`) before it advances, instead of guessing with a real delay.
final class ManualClock: @unchecked Sendable {
    private struct Sleeper {
        let wake: TimeInterval
        let duration: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var elapsed: TimeInterval = 0
    private var nextId = 0
    private var sleepers: [Int: Sleeper] = [:]
    private let origin = Date(timeIntervalSince1970: 1_763_100_000)   // a fixed instant; schedules are relative

    var clock: StreamClock {
        StreamClock(now: { [self] in origin.addingTimeInterval(lock.withLock { elapsed }) },
                    sleep: { [self] in try await sleep($0) })
    }

    /// Parked sleeps of exactly `duration`.
    func sleepers(for duration: Duration) -> Int {
        lock.withLock { sleepers.values.filter { $0.duration == duration }.count }
    }

    /// Move time forward; every sleep whose wake-up point is reached returns.
    func advance(by duration: Duration) {
        let due: [Sleeper] = lock.withLock {
            elapsed += Self.seconds(duration)
            let reached = sleepers.filter { $0.value.wake <= elapsed }
            reached.keys.forEach { sleepers[$0] = nil }
            return Array(reached.values)
        }
        due.forEach { $0.continuation.resume() }
    }

    private func sleep(_ duration: Duration) async throws {
        let id = lock.withLock { () -> Int in nextId += 1; return nextId }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else {
                    sleepers[id] = Sleeper(wake: elapsed + Self.seconds(duration), duration: duration,
                                           continuation: continuation)
                    lock.unlock()
                }
            }
        } onCancel: {
            let parked = lock.withLock { sleepers.removeValue(forKey: id) }
            parked?.continuation.resume(throwing: CancellationError())
        }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
