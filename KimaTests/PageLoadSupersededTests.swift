import XCTest
@testable import Kima

/// The page-load module when loads overlap: the latest load wins, and an older one that lands or fails late is
/// dropped. Fetches are `HeldFetch`es the test answers in the order it wants.
@MainActor
final class PageLoadSupersededTests: XCTestCase {

    private func page() -> PageLoad<String> { PageLoad<String>(noun: "thing") }

    /// Starts `page.load(held.fetch)` on a task and waits until the fetch is suspended.
    private func start(_ page: PageLoad<String>, _ held: HeldFetch, fallbacks: [PageLoad<String>.Fallback] = [],
                       toast: ToastCenter? = nil) async -> Task<PageLoad<String>.Outcome, Never> {
        let task = Task { @MainActor in await page.load(held.fetch, fallbacks: fallbacks, toast: toast) }
        await waitUntil(message: "the fetch began") { held.started }
        return task
    }

    // MARK: - An older load that lands or fails after a newer one

    func testAnOlderLoadThatLandsAfterANewerOneIsDroppedAndSaysSo() async {
        let page = page()
        let older = HeldFetch(), newer = HeldFetch()
        let olderTask = await start(page, older)
        let newerTask = await start(page, newer)
        newer.succeed("new")
        let newerOutcome = await newerTask.value
        older.succeed("old")
        let olderOutcome = await olderTask.value
        XCTAssertEqual(newerOutcome, .loaded)
        XCTAssertEqual(olderOutcome, .superseded)
        XCTAssertEqual(page.value, "new", "an older load overwrote the newer one")
    }

    /// The older load fails after the newer one loaded; `seeded` decides whether it began with content shown (so a
    /// failure would toast "couldn't refresh") or with nothing (so a failure would replace the page with `.failed`).
    private func olderFailsAfterNewerLoaded(seeded: Bool) async {
        let page = page()
        let toast = ToastCenter()
        if seeded { await page.load(step("seed")) }
        let older = HeldFetch(), newer = HeldFetch()
        let olderTask = await start(page, older, toast: toast)
        let newerTask = await start(page, newer, toast: toast)
        newer.succeed("new")
        await newerTask.value
        older.fail("late failure")
        let olderOutcome = await olderTask.value
        XCTAssertEqual(olderOutcome, .superseded)
        XCTAssertEqual(page.value, "new", "a stale failure replaced fresh content")
        XCTAssertNil(toast.current, "a superseded load toasted")
    }

    func testAnOlderLoadThatFailsAfterANewerOneLoadedShowsNoFailure() async {
        await olderFailsAfterNewerLoaded(seeded: false)
    }

    func testAnOlderReloadThatFailsAfterANewerOneLoadedToastsNothing() async {
        await olderFailsAfterNewerLoaded(seeded: true)
    }

    func testAnOlderLoadThatLandsWhileANewerOneIsStillRunningIsDroppedAndTheNewerFailureShows() async {
        let page = page()
        let older = HeldFetch(), newer = HeldFetch()
        let olderTask = await start(page, older)
        let newerTask = await start(page, newer)
        older.succeed("old")
        let olderOutcome = await olderTask.value
        XCTAssertEqual(olderOutcome, .superseded, "the older load landed before the newer one finished")
        XCTAssertNil(page.value, "an older load showed content while a newer one was still running")
        newer.fail("boom")
        let newerOutcome = await newerTask.value
        XCTAssertEqual(newerOutcome, .failed, "nothing was shown, so the newer load's own rule: failed")
        XCTAssertEqual(page.phase.failureText, "boom")
    }

    /// The ticket's rule for a newer load that fails is today's (kept stale, toast), here with the older one still
    /// out. The sequential case, the older already loaded, is `PageLoadTests.testAFailedReloadKeepsTheContentAndToastsTheNoun`.
    func testANewerReloadThatFailsKeepsWhatWasShownAndToastsWhileAnOlderOneIsStillOut() async {
        let page = page()
        let toast = ToastCenter()
        await page.load(step("seed"))
        let older = HeldFetch(), newer = HeldFetch()
        let olderTask = await start(page, older)
        let newerTask = await start(page, newer, toast: toast)
        newer.fail("boom")
        let newerOutcome = await newerTask.value
        older.succeed("old")
        let olderOutcome = await olderTask.value
        XCTAssertEqual(newerOutcome, .keptStale)
        XCTAssertEqual(olderOutcome, .superseded)
        XCTAssertEqual(page.value, "seed", "the dropped older load changed what the failed reload kept")
        XCTAssertEqual(toast.current?.message, "couldn't refresh thing")
    }

    /// A view restart cancels the older load and starts the newer: the older answers `.superseded`, not `.cancelled`.
    func testALoadThatIsBothCancelledAndSupersededAnswersSuperseded() async {
        let page = page()
        let older = HeldFetch(), newer = HeldFetch()
        let olderTask = await start(page, older)
        olderTask.cancel()
        let newerTask = await start(page, newer)
        older.fail("cancelled")
        let outcome = await olderTask.value
        XCTAssertEqual(outcome, .superseded)
        newer.succeed("new")
        await newerTask.value
        XCTAssertEqual(page.value, "new")
    }

    // MARK: - Fallbacks of a superseded load

    func testASupersededLoadAsksNoFallback() async {
        let page = page()
        let older = HeldFetch(), newer = HeldFetch()
        var asked = false
        let olderTask = await start(page, older, fallbacks: [{ _ in asked = true; return { "fb" } }])
        let newerTask = await start(page, newer)
        older.fail("first")
        let outcome = await olderTask.value
        XCTAssertEqual(outcome, .superseded)
        XCTAssertFalse(asked, "a superseded load went on to a fallback source")
        newer.succeed("new")
        await newerTask.value
    }

    /// An older load whose first fetch failed and is waiting in `fallback`, with a newer load started and waiting.
    private func olderInItsFallbackWithANewerLoadStarted(
        _ page: PageLoad<String>, fallbacks: [PageLoad<String>.Fallback], waitingIn fallback: HeldFetch,
        toast: ToastCenter? = nil
    ) async -> (older: Task<PageLoad<String>.Outcome, Never>, newer: HeldFetch, newerTask: Task<PageLoad<String>.Outcome, Never>) {
        let first = HeldFetch(), newer = HeldFetch()
        let older = await start(page, first, fallbacks: fallbacks, toast: toast)
        first.fail("first")
        await waitUntil(message: "the fallback began") { fallback.started }
        let newerTask = await start(page, newer)
        return (older, newer, newerTask)
    }

    func testASupersededLoadDoesNotLandThroughAFallbackEither() async {
        let page = page()
        let fallback = HeldFetch()
        let run = await olderInItsFallbackWithANewerLoadStarted(page, fallbacks: [{ _ in fallback.fetch }],
                                                                waitingIn: fallback)
        run.newer.succeed("new")
        await run.newerTask.value
        fallback.succeed("fb")
        let outcome = await run.older.value
        XCTAssertEqual(outcome, .superseded)
        XCTAssertEqual(page.value, "new")
    }

    /// Seeded, so a failure that got through would toast: the toast assertion can fail.
    func testASupersededLoadWhoseFallbackFailsLateShowsNoFailureAndNoToast() async {
        let page = page()
        let toast = ToastCenter()
        await page.load(step("seed"))
        let fallback = HeldFetch()
        let run = await olderInItsFallbackWithANewerLoadStarted(page, fallbacks: [{ _ in fallback.fetch }],
                                                                waitingIn: fallback, toast: toast)
        run.newer.succeed("new")
        await run.newerTask.value
        fallback.fail("second")
        let outcome = await run.older.value
        XCTAssertEqual(outcome, .superseded)
        XCTAssertEqual(page.value, "new", "a stale failure replaced fresh content")
        XCTAssertNil(toast.current, "a superseded load toasted")
    }

    func testASupersededFallbackFailureDoesNotGoOnToTheNextFallback() async {
        let page = page()
        let fallback = HeldFetch()
        var laterAsked = false
        let run = await olderInItsFallbackWithANewerLoadStarted(page, fallbacks: [
            { _ in fallback.fetch },
            { _ in laterAsked = true; return { "later" } },
        ], waitingIn: fallback)
        fallback.fail("second")
        let outcome = await run.older.value
        XCTAssertEqual(outcome, .superseded)
        XCTAssertFalse(laterAsked, "a superseded load went on to the next fallback")
        run.newer.succeed("new")
        await run.newerTask.value
    }

    // MARK: - Show and edit during a load

    func testShowDuringALoadSupersedesItBecauseALocalWriteIsTheNewestTruth() async {
        let page = page()
        let held = HeldFetch()
        let task = await start(page, held)
        page.show("shown")
        held.succeed("late")
        let outcome = await task.value
        XCTAssertEqual(outcome, .superseded)
        XCTAssertEqual(page.value, "shown", "a load that began before the local write overwrote it")
    }

    func testEditDuringALoadDoesNotSupersedeIt() async {
        let page = page()
        await page.load(step("old"))
        let held = HeldFetch()
        let task = await start(page, held)
        page.edit { $0 += "!" }
        held.succeed("fresh")
        let outcome = await task.value
        XCTAssertEqual(outcome, .loaded, "an optimistic edit is replaced by the server read, as before")
        XCTAssertEqual(page.value, "fresh")
    }
}
