import Foundation
import Observation

/// View model for the changelog page: the loaded changelog and the page's one load.
@MainActor
@Observable
final class ChangelogViewModel {

    private let page = PageLoad<WhatsNewChangelog>(noun: "changelog",
                                                   failureMessage: { _ in "couldn't load the changelog" })
    var phase: LoadPhase<WhatsNewChangelog> { page.phase }

    /// Loads or reloads the changelog. A reload (a re-visit or a pull) that fails keeps what is shown and says nothing
    /// (no `toast`).
    func load(client: KimaAPIClient) async {
        await page.load { try await client.getChangelog() }
    }
}
