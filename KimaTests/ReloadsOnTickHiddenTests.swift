import SwiftUI
import XCTest
@testable import Kima

/// What `reloadsOnTick` does with a tick that is waiting out its debounce when the page is covered by a pushed
/// screen: the page stays alive underneath, so the reload either still runs or, with `stopsWhenHidden`, is dropped.
/// Hosted in a real window because `onDisappear` only fires for a view that was on screen.
@MainActor
final class ReloadsOnTickHiddenTests: XCTestCase {
    @Observable
    @MainActor
    final class Page {
        var tick = 0
        var pushed = false
        var reloads = 0
    }

    struct Harness: View {
        let page: Page
        let stopsWhenHidden: Bool

        var body: some View {
            NavigationStack {
                Text("page")
                    .reloadsOnTick(page.tick, stopsWhenHidden: stopsWhenHidden) { page.reloads += 1 }
                    .navigationDestination(isPresented: Binding(get: { page.pushed }, set: { page.pushed = $0 })) {
                        Text("pushed")
                    }
            }
        }
    }

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    /// Shows the page, ticks it, then covers it before the debounce passes.
    private func tickThenCover(stopsWhenHidden: Bool) async -> Page {
        let page = Page()
        let host = UIHostingController(rootView: Harness(page: page, stopsWhenHidden: stopsWhenHidden))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        await Task.yield()
        page.tick += 1
        page.pushed = true
        return page
    }

    func testAPageThatKeepsReloadingWhenHiddenReloadsAfterBeingCovered() async {
        let page = await tickThenCover(stopsWhenHidden: false)
        await waitUntil(message: "the tick's reload never ran") { page.reloads == 1 }
    }

    func testAPageThatStopsWhenHiddenDropsTheReloadWaitingWhenItIsCovered() async {
        let page = await tickThenCover(stopsWhenHidden: true)
        // Longer than the debounce, so a reload that was going to run has run by the time this gives up.
        await waitUntil(1.5, message: "a covered page reloaded", expectTimeout: true) { page.reloads > 0 }
    }
}
