import AVFoundation
import XCTest
@testable import Kima

/// The shared setup for the long-form session tests (ticket 49): a controller whose stream host takes a connection and
/// never answers (`HangingHost`), so a load stays pending, `pendingSeek` stays visible and recovery never starts; the
/// three entry points behind one `start`, and the fixtures they take. The host is local on purpose: a pending load to
/// an unroutable address blocked the main thread in the asset's dealloc for minutes under stress, and a host that
/// fails at once sends the engine into its recovery ladder.
@MainActor
class LongFormSessionTestCase: XCTestCase {
    /// The three ways a long-form session starts.
    enum Entry: CaseIterable { case audiobook, episode, sample }

    /// How long a test waits to see that something did not happen. A real wait, so kept short; the events it rules
    /// out (a save, a lookup) go out within a few runs of the main actor once they are going to.
    let absenceWindow: TimeInterval = 0.3

    private var host: HangingHost?
    private var controllers: [PlaybackController] = []

    override func tearDown() async throws {
        for c in controllers {
            c.stopLongForm()   // its progress timer and resign observer
            c.engine.clear()
        }
        controllers = []
        host?.stop()
        host = nil
        StubURLProtocol.reset()
    }

    /// Tickets are minted; `nextBody` (when given) is what the server answers to "what plays after this episode".
    func controller(orderSeed: UInt64? = nil, nextBody: String? = nil) throws -> PlaybackController {
        let hanging = try host ?? HangingHost()
        host = hanging
        let c = PlaybackController.silentLoading(baseURL: hanging.baseURL, orderSeed: orderSeed)
        answer(nextBody: nextBody)
        controllers.append(c)
        return c
    }

    func answer(nextBody: String?) {
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/auth/stream-ticket") { return (200, Data(#"{"ticket":"t","expiresIn":14400}"#.utf8)) }
            if path.hasSuffix("/next"), let nextBody { return (200, Data(nextBody.utf8)) }
            return (200, Data("{}".utf8))
        }
    }

    /// Start `entry` on `c`: the book "b1" (author "a"), the episode "e1" of the show "show" in the list [e1, e2], or the
    /// sample of show 100, and wait for its load to reach the engine. `progress` is where a book or an episode left off
    /// (a sample ignores it); `resumeAt` is the caller's own position for a book.
    func start(_ entry: Entry, on c: PlaybackController, client: KimaAPIClient = .stubbed(),
               progress: Double? = nil, resumeAt: Double? = nil) async throws {
        switch entry {
        case .audiobook:
            let book = try JSONDecoder().decode(Audiobook.self, from: Data(
                #"{"id":"b1","title":"book","author":"a","duration":600,"coverUrl":"cv"\#(progressJSONMember(progress))}"#.utf8))
            await c.playAudiobook(book, client: client, resumeAt: resumeAt)
        case .episode:
            let show = try JSONDecoder().decode(Podcast.self, from: Data(
                #"{"id":"p","title":"show","author":"a","coverUrl":"cv","autoDownloadEpisodes":false,"episodes":[]}"#.utf8))
            let episode = try Episode.fixture("e1", progress: progress)
            c.playPodcastEpisode(episode, podcast: show, queue: [episode, try .fixture("e2")], client: client)
        case .sample:
            let preview = try PodcastPreview.fixture()
            let snippet = PodcastSnippet(title: "First", publishedAt: "2020-01-01T00:00:00Z", duration: 1200)
            c.playPodcastSample(snippet, of: preview, itunesId: "100", client: client)
        }
        // The ticket is minted and the load has reached the engine: what ends or saves next belongs to this item.
        await waitUntil(message: "the load reached the engine") { !c.engine.snapshot.isLoadPending }
    }

    /// The answer to "what plays after e1": e2, which left off at `progress` seconds.
    static func nextIsE2(progress: Double) -> String {
        #"""
        {"podcast":{"id":"p","title":"Show","coverUrl":null},
         "episode":{"id":"e2","title":"e2","duration":900,"publishedAt":"2026-01-02T00:00:00Z","coverUrl":null,
                    "progress":{"currentTime":\#(progress),"progress":8,"isFinished":false,"lastPlayedAt":"2026-01-04T00:00:00Z"}}}
        """#
    }

    /// The id of the episode the controller plays, if it plays one.
    func playingId(_ c: PlaybackController) -> String? {
        if case .podcastEpisode(_, let episode, _) = c.playbackType { return episode.id }
        return nil
    }

    /// The path the engine was asked to load.
    func loadedPath(_ c: PlaybackController) -> String? {
        (c.engine.player.currentItem?.asset as? AVURLAsset)?.url.path
    }

    /// The paths asked of the server so far.
    var requestedPaths: [String] { StubURLProtocol.requests.compactMap { $0.url?.path } }
}
