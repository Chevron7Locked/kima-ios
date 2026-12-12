import SwiftUI

/// The one rule for "reload this page when a live-update counter ticks" (`env.events.libraryTick`, `downloadTick`,
/// `importTick`, `discoverTick`). A page hands it the reload it already has; the rule owns when that reload runs.
///
/// - A tick waits `debounce`; a newer tick inside the wait restarts it, so a burst of ticks is one reload.
/// - A tick that lands while a reload runs starts no wait of its own: it asks for one more reload, run (with the
///   latest closure) as soon as the current one finishes, however many ticks arrive meanwhile.
/// - The reload closure is non-throwing, so one that fails never stops the next tick from reloading. Keeping the
///   content on screen when a reload fails is the page's part: `PageLoad.load` does it (a failed reload keeps the
///   content and stays silent without a toast). The rule never touches the page.
///
/// The page's own `.task` still does the first load; only the counter's changes come through here.
@MainActor
final class LiveReload {
    typealias Reload = @MainActor () async -> Void

    /// Long enough to fold the bursts the server sends (a download's progress, a scan's enrichment steps) into one
    /// reload, short enough that a lone tick shows its change at once.
    static let defaultDebounce: Duration = .milliseconds(400)

    private let debounce: Duration
    private let sleep: @MainActor (Duration) async -> Void

    private var worker: Task<Void, Never>?
    /// Bumped by every new wait: a reload loop that belongs to an older value (it was cancelled while it ran) starts no
    /// follow-up and leaves the newer run's `isRunning` alone.
    private var generation = 0
    private var isRunning = false
    private var rerun = false
    private var latest: Reload?

    /// `sleep` is injectable so a test crosses the debounce without wall-clock time; the default is the real
    /// cancellable sleep (a cancelled wait wakes at once and the guard after it ends the task).
    init(debounce: Duration = LiveReload.defaultDebounce,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.debounce = debounce
        self.sleep = sleep
    }

    /// The counter ticked: reload once the debounce has passed, or right after the running reload.
    func tick(_ reload: @escaping Reload) {
        latest = reload
        if isRunning {
            rerun = true
            return
        }
        generation += 1
        let mine = generation
        worker?.cancel()
        worker = Task { [weak self, debounce, sleep] in
            await sleep(debounce)
            guard !Task.isCancelled, let self else { return }
            await self.run(generation: mine)
        }
    }

    /// Drops a pending reload and stops a running one's follow-up (a view that must not reload while hidden).
    func cancel() {
        worker?.cancel()
        worker = nil
        isRunning = false
        rerun = false
    }

    /// Returns once the latest wait and its reloads are over. For tests, which cross the debounce by hand.
    func settled() async {
        await worker?.value
    }

    private func run(generation mine: Int) async {
        isRunning = true
        repeat {
            rerun = false
            await latest?()
        } while rerun && mine == generation
        guard mine == generation else { return }
        isRunning = false
    }
}

private struct ReloadsOnTick<Tick: Equatable>: ViewModifier {
    let tick: Tick
    let stopsWhenHidden: Bool
    let reload: LiveReload.Reload

    @State private var live = LiveReload()

    func body(content: Content) -> some View {
        content
            .onChange(of: tick) { _, _ in live.tick(reload) }
            .onDisappear { if stopsWhenHidden { live.cancel() } }
    }
}

extension View {
    /// Reloads when `tick` changes, by the `LiveReload` rule (debounced, coalesced). The page's own `.task` still
    /// does the first load. A pending reload survives the view going off screen unless `stopsWhenHidden`: a tab
    /// that stays alive underneath should still catch up.
    func reloadsOnTick<Tick: Equatable>(_ tick: Tick, stopsWhenHidden: Bool = false,
                                        reload: @escaping LiveReload.Reload) -> some View {
        modifier(ReloadsOnTick(tick: tick, stopsWhenHidden: stopsWhenHidden, reload: reload))
    }
}
