import XCTest
@testable import Kima

private struct StepError: LocalizedError {
    let name: String
    var errorDescription: String? { name }
}

private func step(_ value: String) -> PageLoad<String>.Fetch { { value } }
private func failing(_ name: String) -> PageLoad<String>.Fetch { { throw StepError(name: name) } }

/// The page-load module with stub fetch steps: first source, fallback sources, stale content and the failure message.
@MainActor
final class PageLoadTests: XCTestCase {

    private func page(failureMessage: @escaping (Error) -> String = { $0.localizedDescription }) -> PageLoad<String> {
        PageLoad<String>(noun: "thing", failureMessage: failureMessage)
    }

    private func loadedValue(_ page: PageLoad<String>) -> String? { page.value }

    // MARK: - Load

    func testFirstSourceSucceedsAndNoFallbackIsAsked() async {
        let page = page()
        var asked = false
        let outcome = await page.load(step("a"), fallbacks: [{ _ in asked = true; return { "fb" } }])
        XCTAssertEqual(outcome, .loaded)
        XCTAssertEqual(loadedValue(page), "a")
        XCTAssertFalse(asked, "a fallback was consulted although the first source answered")
    }

    func testFallbackLoadsWhenTheFirstSourceFails() async {
        let page = page()
        let outcome = await page.load(failing("first"), fallbacks: [{ _ in { "fb" } }])
        XCTAssertEqual(outcome, .loaded)
        XCTAssertEqual(loadedValue(page), "fb")
    }

    func testBothFailingShowsTheLastErrorsMessage() async {
        let page = page()
        let outcome = await page.load(failing("first"), fallbacks: [{ _ in failing("second") }])
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(page.phase.failureText, "second")
    }

    func testNoFallbackShowsTheFirstErrorsMessage() async {
        let page = page()
        let outcome = await page.load(failing("first"))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(page.phase.failureText, "first")
    }

    func testTheFailureMessageComesFromThePage() async {
        let page = page(failureMessage: { _ in "couldn't load thing" })
        await page.load(failing("first"))
        XCTAssertEqual(page.phase.failureText, "couldn't load thing")
    }

    func testAFallbackWhoseRuleSaysNilIsSkipped() async {
        let page = page()
        var rules: [String] = []
        let outcome = await page.load(failing("first"), fallbacks: [
            { _ in rules.append("skipped"); return nil },
            { _ in rules.append("used"); return { "fb" } },
        ])
        XCTAssertEqual(outcome, .loaded)
        XCTAssertEqual(loadedValue(page), "fb")
        XCTAssertEqual(rules, ["skipped", "used"])
    }

    func testEveryRuleSkippingFailsWithTheFirstError() async {
        let page = page()
        let outcome = await page.load(failing("first"), fallbacks: [{ _ in nil }, { _ in nil }])
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(page.phase.failureText, "first")
    }

    func testAFailingFallbackMovesOnToTheNextWithTheFirstError() async {
        let page = page()
        var seen: [String] = []
        let outcome = await page.load(failing("first"), fallbacks: [
            { error in seen.append(error.localizedDescription); return failing("retry") },
            { error in seen.append(error.localizedDescription); return { "third" } },
        ])
        XCTAssertEqual(outcome, .loaded)
        XCTAssertEqual(loadedValue(page), "third")
        XCTAssertEqual(seen, ["first", "first"], "a rule was handed a later error, not the first fetch's")
    }

    func testALoadWithNothingShownPassesThroughLoadingAndAFailedPageLoadsAgain() async {
        let page = page()
        await page.load(failing("first"))
        var phaseDuringFetch: LoadPhase<String>?
        await page.load { phaseDuringFetch = page.phase; return "a" }
        guard case .loading = phaseDuringFetch else { return XCTFail("a retry did not show loading: \(String(describing: phaseDuringFetch))") }
        XCTAssertEqual(loadedValue(page), "a")
    }

    // MARK: - Reload

    func testAReloadKeepsTheContentOnScreenWhileItFetches() async {
        let page = page()
        await page.load(step("old"))
        var shownDuring: String?
        await page.load { shownDuring = page.value; return "new" }
        XCTAssertEqual(shownDuring, "old")
        XCTAssertEqual(loadedValue(page), "new")
    }

    func testAFailedReloadKeepsTheContentAndToastsTheNoun() async {
        let page = page()
        let toast = ToastCenter()
        await page.load(step("old"))
        let outcome = await page.load(failing("boom"), toast: toast)
        XCTAssertEqual(outcome, .keptStale)
        XCTAssertEqual(loadedValue(page), "old")
        XCTAssertEqual(toast.current?.message, "couldn't refresh thing")
        XCTAssertEqual(toast.current?.style, .error)
    }

    func testAFailedReloadWithNoToastStaysQuiet() async {
        let page = page()
        await page.load(step("old"))
        let outcome = await page.load(failing("boom"))
        XCTAssertEqual(outcome, .keptStale)
        XCTAssertEqual(loadedValue(page), "old")
    }

    func testAFailedLoadWithNothingShownFailsAndDoesNotToast() async {
        let page = page()
        let toast = ToastCenter()
        let outcome = await page.load(failing("boom"), toast: toast)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(page.phase.failureText, "boom")
        XCTAssertNil(toast.current, "a first-load failure toasted; it shows the failed state instead")
    }

    func testAReloadWhoseFirstSourceFailsStillTriesTheFallback() async {
        let page = page()
        await page.load(step("old"))
        let outcome = await page.load(failing("first"), fallbacks: [{ _ in { "fb" } }])
        XCTAssertEqual(outcome, .loaded)
        XCTAssertEqual(loadedValue(page), "fb")
    }

    func testAReloadFailingEverywhereKeepsTheContentAndToasts() async {
        let page = page()
        let toast = ToastCenter()
        await page.load(step("old"))
        let outcome = await page.load(failing("first"), fallbacks: [{ _ in failing("second") }], toast: toast)
        XCTAssertEqual(outcome, .keptStale)
        XCTAssertEqual(loadedValue(page), "old")
        XCTAssertEqual(toast.current?.message, "couldn't refresh thing")
    }

    // MARK: - Cancellation

    func testACancelledLoadChangesNothingAndToastsNothing() async {
        let page = page()
        let toast = ToastCenter()
        var started = false
        let task = Task { @MainActor in
            await page.load({ started = true; try await Task.sleep(for: .seconds(30)); return "late" },
                            fallbacks: [{ _ in { "fb" } }], toast: toast)
        }
        await waitUntil(message: "the fetch began") { started }
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        guard case .loading = page.phase else { return XCTFail("a cancelled load left \(page.phase)") }
        XCTAssertNil(toast.current)
    }

    func testACancelDuringAFallbackStopsBeforeTheNextFallback() async {
        let page = page()
        let toast = ToastCenter()
        var started = false
        var laterAsked = false
        let task = Task { @MainActor in
            await page.load(failing("first"), fallbacks: [
                { _ in { started = true; try await Task.sleep(for: .seconds(30)); return "late" } },
                { _ in laterAsked = true; return { "later" } },
            ], toast: toast)
        }
        await waitUntil(message: "the fallback began") { started }
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertFalse(laterAsked, "a cancelled load went on to the next fallback")
        guard case .loading = page.phase else { return XCTFail("a cancelled load left \(page.phase)") }
        XCTAssertNil(toast.current)
    }

    func testACancelledReloadKeepsTheContentAndToastsNothing() async {
        let page = page()
        let toast = ToastCenter()
        await page.load(step("old"))
        var started = false
        let task = Task { @MainActor in
            await page.load({ started = true; try await Task.sleep(for: .seconds(30)); return "late" }, toast: toast)
        }
        await waitUntil(message: "the reload began") { started }
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(loadedValue(page), "old")
        XCTAssertNil(toast.current)
    }

    // MARK: - Edit

    func testEditChangesTheLoadedContentInPlace() async {
        let page = page()
        await page.load(step("old"))
        page.edit { $0 += "!" }
        XCTAssertEqual(loadedValue(page), "old!")
    }

    func testEditDoesNothingUntilLoaded() {
        let page = page()
        page.edit { $0 = "x" }
        guard case .loading = page.phase else { return XCTFail("edit moved a loading page to \(page.phase)") }
    }

    // MARK: - Starting loaded

    func testAPageStartedWithContentShowsItAndAFailedReloadKeepsIt() async {
        let page = PageLoad<String>(noun: "thing", loaded: "seed")
        XCTAssertEqual(loadedValue(page), "seed")
        let outcome = await page.load(failing("down"))
        XCTAssertEqual(outcome, .keptStale)
        XCTAssertEqual(loadedValue(page), "seed")
    }
}
