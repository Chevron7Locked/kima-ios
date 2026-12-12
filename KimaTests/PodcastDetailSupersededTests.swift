import XCTest
@testable import Kima

/// A podcast load that a newer one supersedes leaves the page's lists, `activeId` and similar shows to the newer
/// load. The older load's request is parked at its transport (`HeldURLProtocol`) while the newer one runs to the
/// end, then released, so the older answer lands last.
@MainActor
final class PodcastDetailSupersededTests: StubHostTestCase {
    override class var hostName: String { "podcast-superseded.test" }

    private let oldHost = URL(string: "https://podcast-superseded-old.test")!
    /// The older load's client: its transport parks the request to `HeldURLProtocol.heldPath` until released.
    private var oldClient: KimaAPIClient { .held(baseURL: oldHost) }
    /// The paths the older client asked for, in order, parked or answered.
    private var oldPaths: [String] {
        StubURLProtocol.requests.filter { $0.url?.host == oldHost.host }.compactMap { $0.url?.path }
    }

    private typealias Answer = (status: Int, body: Data)

    override func tearDown() {
        HeldURLProtocol.reset()
        super.tearDown()
    }

    private func episode(_ id: String) -> String {
        #"{"id":"\#(id)","title":"\#(id)","duration":1,"publishedAt":"2026-01-01T00:00:00.000Z"}"#
    }

    private func detail(_ id: String, episodes: [String], total: Int) -> Data {
        let list = episodes.map(episode).joined(separator: ",")
        let head = #"{"id":"\#(id)","title":"t","author":"a","autoDownloadEpisodes":false"#
        return Data(#"\#(head),"episodeTotal":\#(total),"episodes":[\#(list)]}"#.utf8)
    }

    private func page(_ ids: [String], total: Int) -> Data {
        Data(#"{"episodes":[\#(ids.map(episode).joined(separator: ","))],"total":\#(total)}"#.utf8)
    }

    /// The old host answers `old` and every other host `new`; a path an answer closure returns nil for is a 404.
    /// The older client's request to `held` waits for `HeldURLProtocol.releaseHeld()` and then gets `heldBody`.
    private func serve(held: String, heldBody: Data, old: @escaping (String) -> Answer?,
                       new: @escaping (String) -> Answer?) {
        HeldURLProtocol.heldPath = held
        let oldName = oldHost.host
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if req.url?.host == oldName { return path == held ? (200, heldBody) : (old(path) ?? (404, Data())) }
            return new(path) ?? (404, Data())
        }
    }

    /// Starts `older` and waits until its held request is parked at the transport.
    private func startHeld(_ heldPath: String, _ older: @escaping @MainActor () async -> Void) async -> Task<Void, Never> {
        let task = Task { @MainActor in await older() }
        await waitUntil(message: "the older load's request reached the server") { self.oldPaths.contains(heldPath) }
        return task
    }

    private func ids(_ episodes: [Episode]) -> [String] { episodes.map(\.id) }

    // MARK: - Tests

    func testAnOlderRedirectThatLandsLastLeavesTheNewerLoadsListsAndActiveId() async {
        UserDefaults.standard.set("oldest", forKey: "kima.podcast.sort.itunes-123")
        defer { UserDefaults.standard.removeObject(forKey: "kima.podcast.sort.itunes-123") }
        let preview = Data(#"{"title":"p","author":"a","isSubscribed":true,"subscribedPodcastId":"k1"}"#.utf8)
        serve(held: "/api/podcasts/k1", heldBody: detail("k1", episodes: ["o1", "o2"], total: 2),
              old: { $0 == "/api/podcasts/preview/itunes-123" ? (200, preview) : nil },
              new: { path in
                  switch path {
                  case "/api/podcasts/itunes-123": return (200, self.detail("itunes-123", episodes: ["n1"], total: 3))
                  case "/api/podcasts/itunes-123/episodes": return (200, self.page(["n0"], total: 3))
                  default: return nil
                  }
              })
        let vm = PodcastDetailViewModel(id: "itunes-123")
        let older = await startHeld("/api/podcasts/k1") { [oldClient] in await vm.load(client: oldClient) }
        await vm.load(client: client)
        XCTAssertEqual(ids(vm.oldestEpisodes), ["n0"], "precondition: the newer load paged the oldest list")

        HeldURLProtocol.releaseHeld()
        await older.value
        XCTAssertEqual(vm.subscribedPodcast?.id, "itunes-123")
        XCTAssertEqual(vm.activeId, "itunes-123", "the older redirect moved the paging id")
        XCTAssertEqual(ids(vm.allEpisodes), ["n1"], "the older load reseeded the newest-first list")
        XCTAssertEqual(ids(vm.oldestEpisodes), ["n0"], "the older load cleared the oldest-first list")
    }

    func testAnOlderDirectLoadThatLandsLastLeavesTheNewerLoadsListsAndFetchesNoSimilarShows() async {
        UserDefaults.standard.set("oldest", forKey: "kima.podcast.sort.k1")
        defer { UserDefaults.standard.removeObject(forKey: "kima.podcast.sort.k1") }
        serve(held: "/api/podcasts/k1", heldBody: detail("k1", episodes: ["o1", "o2"], total: 2),
              old: { _ in nil },
              new: { path in
                  switch path {
                  case "/api/podcasts/k1": return (200, self.detail("k1", episodes: ["n1"], total: 3))
                  case "/api/podcasts/k1/episodes": return (200, self.page(["n0"], total: 3))
                  default: return nil
                  }
              })
        let vm = PodcastDetailViewModel(id: "k1")
        let older = await startHeld("/api/podcasts/k1") { [oldClient] in await vm.load(client: oldClient) }
        await vm.load(client: client)

        HeldURLProtocol.releaseHeld()
        await older.value
        XCTAssertEqual(ids(vm.allEpisodes), ["n1"])
        XCTAssertEqual(ids(vm.oldestEpisodes), ["n0"])
        XCTAssertEqual(vm.episodeTotal, 3)
        await waitUntil(0.3, message: "the older load asked for similar shows", expectTimeout: true) {
            self.oldPaths.contains("/api/podcasts/k1/similar")
        }
    }

    func testARefreshThatALoadSupersededLeavesTheLoadsLists() async {
        let toast = ToastCenter()
        let vm = PodcastDetailViewModel(id: "k1")
        let first = detail("k1", episodes: ["f1"], total: 1)
        StubURLProtocol.handler = { _ in (200, first) }
        await vm.load(client: client)
        XCTAssertEqual(ids(vm.allEpisodes), ["f1"])

        let ok = Data(#"{"success":true,"newEpisodesCount":0,"totalEpisodes":2}"#.utf8)
        serve(held: "/api/podcasts/k1", heldBody: detail("k1", episodes: ["o1", "o2"], total: 2),
              old: { $0 == "/api/podcasts/k1/refresh" ? (200, ok) : nil },
              new: { $0 == "/api/podcasts/k1" ? (200, self.detail("k1", episodes: ["n1"], total: 1)) : nil })
        let older = await startHeld("/api/podcasts/k1") { [oldClient] in await vm.refresh(client: oldClient, toast: toast) }
        await vm.load(client: client)
        XCTAssertEqual(ids(vm.allEpisodes), ["n1"], "precondition: the newer load landed")

        HeldURLProtocol.releaseHeld()
        await older.value
        XCTAssertEqual(ids(vm.allEpisodes), ["n1"], "the older refresh reseeded the list")
        XCTAssertNil(toast.current)
    }
}
