import SwiftUI

/// The body both Activity tabs share: a page's loading, failed and loaded-or-empty states, the first load on appear,
/// and one reload per tick of the tab's live-update counter (`reloadsOnTick`: debounced, a failed one keeps the
/// list). A tab passes only what differs: its page, tick, texts and list.
struct ActivityPhaseList<Element, Tick: Equatable, Empty: View, Rows: View>: View {
    let page: PageLoad<[Element]>
    let tick: Tick
    let loadingText: String
    let load: @MainActor () async -> Void
    @ViewBuilder let empty: () -> Empty
    @ViewBuilder let rows: ([Element]) -> Rows

    var body: some View {
        ZStack {
            switch page.phase {
            case .loading:
                KimaLoadingState(text: loadingText) { Task { await load() } }
            case .failed(let message):
                KimaErrorState(message: message) { Task { await load() } }
            case .loaded(let items):
                if items.isEmpty { empty() } else { rows(items) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await load() }
        .reloadsOnTick(tick) { await load() }
    }
}
