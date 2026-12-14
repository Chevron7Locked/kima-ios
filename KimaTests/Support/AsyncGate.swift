import Foundation

/// Lets an async step held in a test (a save in the chain, say) go when the test says so.
actor AsyncGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    /// Callers parked in `wait` now.
    var waiters: Int { waiting.count }
    nonisolated func open() { Task { await release() } }
    private func release() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
