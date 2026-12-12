import XCTest
@testable import Kima

/// At an episode's end the controller carries out what the session decides (ticket 50): play the server's next
/// episode, fall back to the list, stop. The decision itself (the deadline, the epoch rule, the lookup's freshness) is
/// LongFormSessionNextTests'; these prove the controller does what the intent says, and that a slow answer holds
/// up nothing. Time is a manual clock and the slow answer a gate: nothing here waits out a real delay.
@MainActor
final class PodcastNextEpisodeTests: XCTestCase {
    private let time = ManualClock()
    private var gate: ServerGate?

    override func tearDown() {
        gate?.open()   // a handler still blocked on the gate would hold its connection thread
        gate = nil
        StubURLProtocol.reset()
    }

    /// Playing e2 from a newest-first list [e3, e2, e1]: the list's next row is the OLDER e1. The server answers
    /// "/next" with `next`, once `gate` (when given) lets it.
    private func controller(next: (status: Int, body: String), gate: ServerGate? = nil) throws -> PlaybackController {
        self.gate = gate
        StubURLProtocol.handler = { req in
            if req.url?.path.hasSuffix("/episodes/e2/next") == true {
                gate?.wait()
                return (next.status, Data(next.body.utf8))
            }
            return (200, Data("{}".utf8))
        }
        let c = PlaybackController.scripted()
        let list = [try Episode.fixture("e3"), try Episode.fixture("e2"), try Episode.fixture("e1")]
        c.playbackType = .podcastEpisode(podcastId: "p", episode: list[1], queue: list)
        // One client for both paths, as production wires it: the /next ask and the fallback row's
        // ticket mint share one session, so a slow /next holds the mint behind it — which is what
        // keeps that row still loading (its load claim alive) when a late answer lands.
        let client = KimaAPIClient.stubbed()
        c.longFormSettings = .init(clock: time.clock, notifications: NotificationCenter())
        c.longFormSession = c.makeLongFormSession(client: client, policy: .standard)
        c.streamSource = StreamSource(server: c.server, client: client)
        c.scriptedEngine.show(EngineScene(status: .paused))
        return c
    }

    private func playing(_ c: PlaybackController) -> String? {
        if case .podcastEpisode(_, let episode, _) = c.playbackType { return episode.id }
        return nil
    }

    private static let nextIsE3 = NextAnswers.episode("e3")

    func testPlaysTheServersNextEpisode() async throws {
        let c = try controller(next: (200, Self.nextIsE3))
        c.handlePodcastEpisodeEnded(autoplay: false)
        await waitUntil(message: "the server's episode plays") { playing(c) == "e3" }
    }

    func testStopsAtTheEndOfTheShow() async throws {
        let c = try controller(next: (200, #"{"episode":null}"#))
        c.handlePodcastEpisodeEnded(autoplay: false)
        await waitUntil(message: "the lookup was asked") {
            StubURLProtocol.requests.contains { $0.url?.path.hasSuffix("/next") == true }
        }
        await c.longFormSession?.flushed()
        await waitUntil(0.3, message: "something else started", expectTimeout: true) { playing(c) != "e2" }
    }

    func testFallsBackToTheListWhenTheServerFails() async throws {
        let c = try controller(next: (500, "{}"))
        c.handlePodcastEpisodeEnded(autoplay: false)
        await waitUntil(message: "the list's next row plays") { playing(c) == "e1" }
    }

    func testDoesNotWaitForTheFinishedEpisodesSave() async throws {
        let c = try controller(next: (200, Self.nextIsE3))
        let hold = AsyncGate()
        c.longFormSession?.enqueue { await hold.wait() }   // a save still on its way
        c.handlePodcastEpisodeEnded(autoplay: false)
        await waitUntil(message: "the next episode waited on the finished episode's save") { playing(c) == "e3" }
        hold.open()
    }

    func testASlowAnswerPlaysTheListsNextRowAndALateOneMovesOn() async throws {
        let gate = ServerGate()
        let c = try controller(next: (200, Self.nextIsE3), gate: gate)
        c.handlePodcastEpisodeEnded(autoplay: false)
        await waitUntil(message: "the end is waiting on the answer") { time.sleepers(for: .seconds(3)) == 1 }
        XCTAssertEqual(playing(c), "e2")
        time.advance(by: .seconds(3))
        await waitUntil(message: "a slow answer must not hold up the next episode") { playing(c) == "e1" }
        gate.open()
        await waitUntil(message: "an answer landing just after moves to the server's episode") { playing(c) == "e3" }
    }

    func testTheEndUsesTheAnswerAskedWhenTheEpisodeWasReady() async throws {
        let c = try controller(next: (200, Self.nextIsE3))
        _ = await c.longFormSession?.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        StubURLProtocol.handler = { _ in (500, Data()) }   // offline by the time the episode ends
        c.handlePodcastEpisodeEnded(autoplay: false)
        await waitUntil(message: "the early answer plays") { playing(c) == "e3" }
    }

    func testWithNoSessionTheEndPausesWhereItIs() async throws {
        let c = try controller(next: (200, Self.nextIsE3))
        c.longFormSession = nil   // a debug-seeded item: nothing to decide what follows
        c.scriptedEngine.show(EngineScene(status: .playing, wantsPlayback: true))
        c.handlePodcastEpisodeEnded(autoplay: false)
        XCTAssertFalse(c.scriptedEngine.wantsPlayback, "the end did not pause")
        await waitUntil(0.3, message: "something started", expectTimeout: true) { playing(c) != "e2" }
    }

    /// The end's own autoplay (a paused listener's end stays paused; a playing one's carries on) reaches the engine's load.
    func testTheNextEpisodeLoadsWithTheAutoplayTheEndWasGiven() async throws {
        for autoplay in [false, true] {
            let c = try controller(next: (200, Self.nextIsE3))
            StubURLProtocol.handler = { req in
                let path = req.url?.path ?? ""
                if path.hasSuffix("/auth/stream-ticket") { return (200, Data(#"{"ticket":"t","expiresIn":3600}"#.utf8)) }
                if path.hasSuffix("/episodes/e2/next") { return (200, Data(Self.nextIsE3.utf8)) }
                return (200, Data("{}".utf8))
            }
            let epoch = c.scriptedEngine.loadEpoch
            c.handlePodcastEpisodeEnded(autoplay: autoplay)
            await waitUntil(message: "the next episode's load reached the engine: \(autoplay)") {
                playing(c) == "e3" && c.scriptedEngine.loadEpoch != epoch
            }
            XCTAssertEqual(c.scriptedEngine.wantsPlayback, autoplay, "autoplay \(autoplay)")
        }
    }

    func testWarmsTheEpisodeTheServerWillPlayNext() async throws {
        let c = try controller(next: (200, Self.nextIsE3))
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/auth/stream-ticket") { return (200, Data(#"{"ticket":"t","expiresIn":3600}"#.utf8)) }
            if path.hasSuffix("/episodes/e2/next") { return (200, Data(Self.nextIsE3.utf8)) }
            return (200, Data("{}".utf8))
        }
        c.prefetchNextStream()
        await waitUntil(message: "warmed the list's next row instead of the server's next episode") {
            c.scriptedEngine.preparedStreams.last?.path == "/api/podcasts/p/episodes/e3/stream"
        }
    }
}
