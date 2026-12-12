import XCTest
@testable import Kima

/// A sleep the test releases by hand, so a debounce is crossed without waiting out wall-clock time. It ignores
/// cancellation on purpose: a cancelled wait that still wakes is what a real `Task.sleep` does once it throws.
@MainActor
private final class HeldSleep {
    private(set) var durations: [Duration] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var waitingCount: Int { waiting.count }

    func sleep(_ duration: Duration) async {
        durations.append(duration)
        await withCheckedContinuation { waiting.append($0) }
    }

    func releaseAll() {
        let held = waiting
        waiting = []
        held.forEach { $0.resume() }
    }
}

/// A reload that stays inside the module until the test lets it finish.
@MainActor
private final class HeldReload {
    private(set) var started = 0
    private var gate: CheckedContinuation<Void, Never>?

    var isHeld: Bool { gate != nil }

    func run() async {
        started += 1
        await withCheckedContinuation { gate = $0 }
    }

    func finish() {
        gate?.resume()
        gate = nil
    }
}

/// The reload rule: "reload this page when a live-update counter ticks". Seam: `LiveReload` with a fake tick (a
/// direct `tick` call) and a sleep the test releases; the page it reloads is a real `PageLoad`.
@MainActor
final class LiveReloadTests: XCTestCase {

    private var sleeper = HeldSleep()
    private var live: LiveReload!
    private var ran: [String] = []

    override func setUp() {
        super.setUp()
        sleeper = HeldSleep()
        live = LiveReload(sleep: { [sleeper] in await sleeper.sleep($0) })
        ran = []
    }

    override func tearDown() {
        live.cancel()
        sleeper.releaseAll()
        live = nil
        super.tearDown()
    }

    /// A tick whose wait is crossed and whose reload is running, held until the test finishes it.
    private func startHeldReload() async -> HeldReload {
        let held = HeldReload()
        live.tick { await held.run() }
        await waitUntil(message: "the tick registered no wait") { sleeper.waitingCount == 1 }
        sleeper.releaseAll()
        await waitUntil(message: "the reload never started") { held.isHeld }
        return held
    }

    /// Waits for the rule to finish, releasing every wait that registers meanwhile, so a broken rule that started an
    /// extra wait fails an assertion instead of hanging the run. A correct rule has none held by now. Gives up after
    /// 500 yields (a few ms): the assertions after it then report what is wrong.
    private func settle() async {
        var finished = false
        Task { await live.settled(); finished = true }
        for _ in 0..<500 where !finished {
            sleeper.releaseAll()
            await Task.yield()
        }
    }

    private func tick(_ name: String = "reload") {
        live.tick { [weak self] in self?.ran.append(name) }
    }

    // MARK: - Debounce

    func testATickReloadsOnceTheDebounceHasPassed() async {
        tick()
        await waitUntil(message: "the tick never began its wait") { sleeper.waitingCount == 1 }
        XCTAssertTrue(ran.isEmpty, "the reload ran before the debounce passed")
        XCTAssertEqual(sleeper.durations, [.milliseconds(400)])

        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(ran, ["reload"])
    }

    func testABurstOfTicksReloadsOnce() async {
        for _ in 0..<5 { tick() }
        await waitUntil(message: "five ticks should have begun five waits") { sleeper.waitingCount == 5 }

        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(ran.count, 1, "a burst inside the debounce must collapse to one reload")
    }

    func testANewTickRestartsTheWaitSoTheOlderOneNeverReloads() async {
        tick("old")
        await waitUntil { sleeper.waitingCount == 1 }
        tick("new")
        await waitUntil { sleeper.waitingCount == 2 }

        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(ran, ["new"])
    }

    func testTheDebounceIsInjectable() async {
        let quick = LiveReload(debounce: .milliseconds(7), sleep: { [sleeper] in await sleeper.sleep($0) })
        quick.tick {}
        await waitUntil { sleeper.waitingCount == 1 }
        XCTAssertEqual(sleeper.durations, [.milliseconds(7)])
        quick.cancel()
    }

    // MARK: - Coalescing

    func testTicksWhileAReloadRunsCoalesceIntoOneMoreWithTheLatestReload() async {
        let held = await startHeldReload()

        for name in ["a", "b", "c"] { tick(name) }
        for _ in 0..<5 { await Task.yield() }   // a wrongly started wait registers on the first yield

        held.finish()
        await settle()
        XCTAssertEqual(sleeper.durations.count, 1, "a tick during a reload must not start a new wait")
        XCTAssertEqual(held.started, 1)
        XCTAssertEqual(ran, ["c"], "three ticks during one reload coalesce into exactly one more, the latest")
    }

    func testNoTicksDuringAReloadMeansNoSecondReload() async {
        tick()
        await waitUntil { sleeper.waitingCount == 1 }
        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(ran, ["reload"])
    }

    func testATickAfterAReloadFinishedWaitsAndReloadsAgain() async {
        tick("first")
        await waitUntil { sleeper.waitingCount == 1 }
        sleeper.releaseAll()
        await settle()

        tick("second")
        await waitUntil(message: "the second tick never began a wait") { sleeper.durations.count == 2 }
        XCTAssertEqual(ran, ["first"], "the second reload skipped its debounce")
        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(ran, ["first", "second"])
    }

    // MARK: - Cancel

    func testCancelDropsAPendingReload() async {
        tick()
        await waitUntil { sleeper.waitingCount == 1 }
        live.cancel()
        sleeper.releaseAll()
        await settle()
        XCTAssertTrue(ran.isEmpty)
    }

    func testCancelStopsTheFollowUpOfARunningReload() async {
        let held = await startHeldReload()
        tick("late")

        live.cancel()
        held.finish()
        await settle()
        XCTAssertTrue(ran.isEmpty, "the follow-up ran after cancel")
    }

    /// A reload that was cancelled while it ran finishes late, after a newer run has started: it starts no follow-up
    /// of its own and leaves the newer run's state alone, so a tick during the newer run still coalesces.
    func testACancelledReloadFinishingLateLeavesTheNewerRunAlone() async {
        let old = HeldReload()
        let newer = HeldReload()
        live.tick { await old.run() }
        await waitUntil { sleeper.waitingCount == 1 }
        sleeper.releaseAll()
        await waitUntil(message: "the first reload never started") { old.isHeld }
        live.cancel()

        live.tick { await newer.run() }
        await waitUntil { sleeper.waitingCount == 1 }
        sleeper.releaseAll()
        await waitUntil(message: "the newer reload never started") { newer.isHeld }
        tick("during newer")

        old.finish()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(ran.isEmpty, "the cancelled reload ran the newer run's follow-up")
        tick("later")
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(sleeper.durations.count, 2, "the cancelled reload ended the newer run, so a tick began a new wait")

        newer.finish()
        await settle()
        XCTAssertEqual(ran, ["later"], "the newer run's ticks coalesce into one follow-up, the latest")
    }

    func testATickAfterCancelWhileAReloadRunsStartsAFreshWait() async {
        let held = await startHeldReload()
        live.cancel()

        tick("after")
        await waitUntil(message: "the tick after cancel began no wait of its own") { sleeper.waitingCount == 1 }
        held.finish()
        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(ran, ["after"])
    }

    func testATickAfterCancelStartsFresh() async {
        tick("before")
        await waitUntil { sleeper.waitingCount == 1 }
        live.cancel()
        tick("after")
        await waitUntil { sleeper.waitingCount == 2 }
        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(ran, ["after"])
    }

    // MARK: - Stale content

    func testAFailedReloadKeepsTheContentAndALaterTickReloadsAgain() async {
        struct Down: Error {}
        let page = PageLoad<String>(noun: "thing", loaded: "kept")

        live.tick { await page.load { throw Down() } }
        await waitUntil { sleeper.waitingCount == 1 }
        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(page.value, "kept", "a failed reload dropped the content")
        XCTAssertNil(page.phase.failureText)

        live.tick { await page.load { "fresh" } }
        await waitUntil { sleeper.waitingCount == 1 }
        sleeper.releaseAll()
        await settle()
        XCTAssertEqual(page.value, "fresh", "a tick after a failed reload did not reload")
    }
}
