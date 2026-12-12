import Foundation
import Observation

// MARK: - Stats page state
// One request and one period for the whole page, so every figure is comparable. Old figures stay on screen while
// a new period loads. A failed period switch keeps them and reconciles the control to the loaded period at render;
// it never writes `period` from the failure path, which would refire the load.
//
// Observation: the page's `phase` (read through `phase` and `data`), `failed`, `reloading` and `period` are the
// observed properties. They re-fire `StatsView` (and `StatsPeriodPicker` through its parameters), which re-renders
// with every load anyway; nothing hot reads them.

@Observable
@MainActor
final class StatsViewModel {
    private let client: KimaAPIClient
    private let page = PageLoad<StatsResponse>(noun: "stats", failureMessage: { _ in "couldn't load stats" })

    /// A first load is `.loading`, then `.loaded` or `.failed` with the page's line; once loaded it stays loaded.
    var phase: LoadPhase<StatsResponse> { page.phase }
    var data: StatsResponse? { page.value }
    /// The last load failed: with figures shown, a period switch that did not land (they stay, and `shownPeriod`
    /// says which period they are); with none, the first load that failed.
    private(set) var failed = false
    private(set) var reloading = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    var period: StatsPeriod = .all { didSet { if period != oldValue { load() } } }

    /// The period whose FIGURES are on screen: after a failed switch, the old
    /// one — the control follows this, not the tap.
    var shownPeriod: StatsPeriod {
        guard failed, let p = data?.period, let shown = StatsPeriod(rawValue: p) else { return period }
        return shown
    }

    init(client: KimaAPIClient) {
        self.client = client
    }

    func load() {
        loadTask?.cancel()
        loadTask = Task { await fetch() }
    }

    func retry() {
        failed = false
        load()
    }

    private func fetch() async {
        // The old figures stay visible; only a first load shows the skeleton.
        if data != nil { reloading = true }
        let requested = period
        let outcome = await page.load { [client] in
            let figures = try await client.getStats(period: requested)
            // A superseded load must not land: a newer switch has cancelled this task.
            try Task.checkCancellation()
            return figures
        }
        switch outcome {
        case .loaded: failed = false
        case .keptStale, .failed: failed = true
        case .cancelled, .superseded: return
        }
        reloading = false
    }
}
