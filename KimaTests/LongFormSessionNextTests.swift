import XCTest
@testable import Kima

/// What plays after a podcast episode (ticket 50), through the long-form session's seam: a manual clock for the
/// deadline and the late-answer window, a gate that holds the server's answer, and the intents the session gives.
/// No test waits out a real delay: each waits for the session to be asleep, then moves time.
/// The rig and the server stub are in LongFormNextTestCase.
@MainActor
final class LongFormSessionNextTests: LongFormNextTestCase {

    private func autoplays(_ r: LongFormSessionRig) -> [Bool] {
        r.intents.compactMap { if case .playEpisode(_, _, _, let autoplay) = $0 { return autoplay } else { return nil } }
    }

    private func queues(_ r: LongFormSessionRig) -> [[String]] {
        r.intents.compactMap { if case .playEpisode(_, _, let queue, _) = $0 { return queue.map(\.id) } else { return nil } }
    }

    /// An absence the session must keep for as long as a test is willing to look.
    private func assertNothingMorePlays(_ r: LongFormSessionRig, after count: Int, _ message: String,
                                        file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil(0.3, message: message, expectTimeout: true, file: file, line: line) { r.played.count > count }
    }

    /// An episode that has ended, its answer held at the gate and the session asleep on its deadline.
    private func endWaitingOnAnAnswer(answer: String = NextAnswers.episode("e3")) async throws
        -> (LongFormSessionRig, ServerGate, Task<Void, Never>) {
        let gate = ServerGate()
        serve(next: answer, gate: gate)
        let r = try rig()
        let chosen = r.session.episodeEnded(autoplay: false)
        await waitUntil(message: "the end is waiting on the answer") { r.time.sleepers(for: .seconds(3)) == 1 }
        return (r, gate, chosen)
    }

    /// The same, with the deadline passed: the list's next row (e1) has played and the answer is still held.
    private func endPastTheDeadline(answer: String = NextAnswers.episode("e3")) async throws
        -> (LongFormSessionRig, ServerGate) {
        let (r, gate, chosen) = try await endWaitingOnAnAnswer(answer: answer)
        r.time.advance(by: .seconds(3))
        await chosen.value
        return (r, gate)
    }

    // MARK: Before the deadline

    func testPlaysTheServersNextEpisode() async throws {
        serve()
        let r = try rig()
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e3"])
        XCTAssertEqual(autoplays(r), [false])
        XCTAssertEqual(queues(r), [["e3", "e2", "e1"]], "an episode already in the list is not added again")
    }

    func testAutoplayIsPassedThrough() async throws {
        serve()
        let r = try rig()
        await r.session.episodeEnded(autoplay: true).value
        XCTAssertEqual(autoplays(r), [true])
    }

    func testAnEpisodeTheListLacksIsAddedToIt() async throws {
        serve(next: NextAnswers.episode("e9"))
        let r = try rig()
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e9"])
        XCTAssertEqual(queues(r), [["e3", "e2", "e1", "e9"]])
    }

    func testStopsAtTheEndOfTheShow() async throws {
        serve(next: NextAnswers.endOfShow)
        let r = try rig()
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, [])
        XCTAssertEqual(r.stops, 1)
    }

    func testAnAnswerNamingTheEpisodeThatEndedIsTheEndOfTheShow() async throws {
        serve(next: NextAnswers.episode("e2"))
        let r = try rig()
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, [])
        XCTAssertEqual(r.stops, 1)
    }

    func testFallsBackToTheListsNextRowWhenTheServerFails() async throws {
        serve(next: "{}", status: 500)
        let r = try rig()
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e1"])
        XCTAssertEqual(r.stops, 0)
    }

    func testAFailureAtTheEndOfTheListFetchesTheNextServerPage() async throws {
        let list = [try Episode.fixture("e3"), try Episode.fixture("e2")]
        serve(next: "{}", status: 500, page: """
        {"episodes":[{"id":"e1","title":"e1","duration":900,"publishedAt":"2026-01-01T00:00:00Z"}],"total":3}
        """)
        let r = try rig(queue: list)
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e1"])
        XCTAssertEqual(queues(r), [["e3", "e2", "e1"]], "the page joins the list it plays from")
        let fetched = StubURLProtocol.requests.compactMap { $0.url }.filter { $0.path.hasSuffix("/podcasts/p/episodes") }
        XCTAssertEqual(fetched.first?.query?.contains("offset=2"), true)
    }

    func testAFailureAtTheEndOfTheListAndOfThePagesStops() async throws {
        let list = [try Episode.fixture("e3"), try Episode.fixture("e2")]
        serve(next: "{}", status: 500)
        let r = try rig(queue: list)
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, [])
        XCTAssertEqual(r.stops, 1)
    }

    // MARK: The finished save

    func testTheEndedEpisodeIsSavedFinished() async throws {
        serve()
        let r = try rig()
        await r.session.episodeEnded(autoplay: false).value
        await r.flushSaves()
        XCTAssertEqual(r.saves.map(\.path), ["/api/podcasts/p/episodes/e2/progress"])
        XCTAssertEqual(r.saves.first?.body["isFinished"] as? Bool, true)
        XCTAssertEqual(r.saves.first?.body["currentTime"] as? Double, 1800)
    }

    func testTheNextEpisodeDoesNotWaitForASaveOnItsWay() async throws {
        serve()
        let r = try rig()
        let hold = AsyncGate()
        r.session.enqueue { await hold.wait() }
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e3"], "the next episode waited on a save")
        hold.open()
    }

    // MARK: The deadline

    func testASlowAnswerPlaysTheListsNextRowAndALateOneMovesToTheServersEpisode() async throws {
        let gate = ServerGate()
        serve(gate: gate)
        let r = try rig()
        let chosen = r.session.episodeEnded(autoplay: false)
        await waitUntil(message: "the end is waiting on the answer") { r.time.sleepers(for: .seconds(3)) == 1 }
        XCTAssertEqual(r.played, [], "played before the deadline, with no answer")

        r.time.advance(by: .seconds(3))
        await chosen.value
        XCTAssertEqual(r.played, ["e1"], "a slow answer must not hold up the next episode")

        gate.open()
        await waitUntil(message: "the late answer moved to the server's episode") { r.played == ["e1", "e3"] }
        XCTAssertEqual(queues(r).last, ["e3", "e2", "e1"], "the late answer plays within the list the fallback played from")
    }

    func testTheDeadlineIsTheSessionsNotAFixedThree() async throws {
        let gate = ServerGate()
        serve(gate: gate)
        let r = try LongFormSessionRig(nextDeadline: .seconds(7))
        rigs.append(r)
        let chosen = r.session.episodeEnded(autoplay: false)
        await waitUntil(message: "asleep for the deadline") { r.time.sleepers(for: .seconds(7)) == 1 }
        r.time.advance(by: .seconds(6))
        await assertNothingMorePlays(r, after: 0, "the deadline passed early")
        r.time.advance(by: .seconds(1))
        await chosen.value
        XCTAssertEqual(r.played, ["e1"])
    }

    func testAnAnswerAfterTwentySecondsIsIgnored() async throws {
        let (r, gate) = try await endPastTheDeadline()
        r.time.advance(by: .seconds(20))
        gate.open()
        await assertNothingMorePlays(r, after: 1, "a late answer after 20 s moved playback")
        XCTAssertEqual(r.played, ["e1"])
    }

    func testALateAnswerIsIgnoredOnceSomethingElseHasStarted() async throws {
        let (r, gate) = try await endPastTheDeadline()
        try r.startOther("x")
        gate.open()
        await assertNothingMorePlays(r, after: 1, "a late answer replaced what the listener started")
    }

    func testALateAnswerIsIgnoredAfterAnotherLoad() async throws {
        let (r, gate) = try await endPastTheDeadline()
        r.reading.loadEpoch += 1   // the fallback row was loaded again: not the load the answer was for
        gate.open()
        await assertNothingMorePlays(r, after: 1, "a late answer followed a load that was not the fallback's")
    }

    func testALateAnswerIsIgnoredWhenAnotherEpisodeIsPlayingOnTheSameLoad() async throws {
        let (r, gate) = try await endPastTheDeadline()
        let other = try Episode.fixture("x")
        r.reading.playbackType = .podcastEpisode(podcastId: "p", episode: other, queue: [other])   // the load is the same
        r.reading.itemId = "x"
        gate.open()
        await assertNothingMorePlays(r, after: 1, "a late answer moved playback off another episode")
        XCTAssertEqual(r.played, ["e1"])
    }

    func testALateAnswerNamingTheFallbackChangesNothing() async throws {
        let (r, gate) = try await endPastTheDeadline(answer: NextAnswers.episode("e1"))
        gate.open()
        await assertNothingMorePlays(r, after: 1, "the episode already playing was started again")
    }

    // MARK: A stale answer

    func testAnAnswerForAnEpisodeThatIsNoLongerPlayingIsIgnored() async throws {
        let (r, gate, chosen) = try await endWaitingOnAnAnswer()
        try r.startOther("x")
        gate.open()
        await chosen.value
        XCTAssertEqual(r.played, [], "the answer for e2 played over what the listener started")
        XCTAssertEqual(r.stops, 0)
    }

    func testAnAnswerAfterAnotherLoadOfTheSameEpisodeIsIgnored() async throws {
        let (r, gate, chosen) = try await endWaitingOnAnAnswer()
        r.reading.loadEpoch += 1   // e2 started over from the top
        gate.open()
        await chosen.value
        XCTAssertEqual(r.played, [], "the epoch rule: an answer belongs to the load the episode ended on")
    }

    func testAnAnswerAfterASeekIsIgnored() async throws {
        let (r, gate, chosen) = try await endWaitingOnAnAnswer()
        r.session.seeked()   // the listener sought back into the finished episode
        gate.open()
        await chosen.value
        XCTAssertEqual(r.played, [])
    }

    func testAnAnswerAfterTheSessionEndedIsIgnored() async throws {
        let (r, gate, chosen) = try await endWaitingOnAnAnswer()
        r.session.stop()
        gate.open()
        await chosen.value
        XCTAssertEqual(r.played, [])
        XCTAssertEqual(r.stops, 0)
    }

    // MARK: A sample

    func testASampleSavesNothingAndPlaysNothingAfter() async throws {
        serve()
        let r = try rig(.sample(itunesId: "1"))
        await r.session.episodeEnded(autoplay: false).value
        await r.flushSaves()
        XCTAssertEqual(r.played, [])
        XCTAssertEqual(r.stops, 1)
        XCTAssertTrue(r.saves.isEmpty, "a sample marked itself finished")
        XCTAssertTrue(r.nextAsks.isEmpty, "a sample asked what plays after it")
        XCTAssertNil(r.session.finishedItemId)
    }
}
