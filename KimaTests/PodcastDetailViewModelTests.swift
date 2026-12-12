import XCTest
@testable import Kima

@MainActor
final class PodcastDetailViewModelTests: StubHostTestCase {
    override class var hostName: String { "podcast-detail.test" }

    private func podcastJSON(_ id: String) -> String {
        #"{"id":"\#(id)","title":"t","author":"a","autoDownloadEpisodes":false,"episodes":[]}"#
    }

    private func previewJSON(subscribedId: String? = nil) -> String {
        let sub = subscribedId.map { #","subscribedPodcastId":"\#($0)""# } ?? ""
        return #"{"title":"p","author":"a","isSubscribed":\#(subscribedId != nil)\#(sub)}"#
    }

    /// A server where the ids in `followed` are followed; the iTunes id "itunes-123" previews (and points at
    /// `redirect` when given).
    private func stub(redirect: String? = nil, followed: Set<String> = ["k1"], refreshFails: Bool = false) {
        let preview = previewJSON(subscribedId: redirect)
        let podcast = podcastJSON
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            let prefix = "/api/podcasts/"
            switch (req.httpMethod ?? "GET", path) {
            case ("POST", "/api/podcasts/subscribe"):
                return (200, Data(#"{"success":true,"podcast":{"id":"k1","title":"t"}}"#.utf8))
            case ("DELETE", "/api/podcasts/k1/unsubscribe"):
                return (200, Data(#"{"success":true}"#.utf8))
            case ("GET", "/api/podcasts/preview/itunes-123"):
                return (200, Data(preview.utf8))
            case ("GET", _) where path.hasSuffix("/refresh"):
                let body = #"{"success":true,"newEpisodesCount":0,"totalEpisodes":0}"#
                return refreshFails ? (500, Data()) : (200, Data(body.utf8))
            case ("GET", _) where path.hasPrefix(prefix) && followed.contains(String(path.dropFirst(prefix.count))):
                return (200, Data(podcast(String(path.dropFirst(prefix.count))).utf8))
            default:
                return (404, Data())
            }
        }
    }

    private func previewTitle(_ vm: PodcastDetailViewModel) -> String? {
        if case .loaded(.preview(let preview)) = vm.phase { return preview.title }
        return nil
    }

    // MARK: - The three states

    func testSubscribedShowLoadsAsSubscribed() async {
        stub()
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1")
        XCTAssertEqual(vm.activeId, "k1")
    }

    func testShowNotFollowedLoadsAsPreview() async {
        stub()
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        XCTAssertEqual(previewTitle(vm), "p")
        XCTAssertNil(vm.subscribedPodcast)
        XCTAssertEqual(vm.activeId, "itunes-123")
    }

    func testBothFetchesFailingShowsTheFixedMessage() async {
        stub(followed: [])
        let vm = PodcastDetailViewModel(id: "nope")
        await vm.load(client: client)
        XCTAssertEqual(vm.phase.failureText, "couldn't load podcast. check your connection.")
        XCTAssertNil(vm.subscribedPodcast)
    }

    func testAFailedPageLoadsAgainOnTheNextAppear() async {
        stub(followed: [])
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        XCTAssertNotNil(vm.phase.failureText)
        stub()
        await vm.loadIfNeeded(client: client)
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1")
    }

    // MARK: - Redirect from the preview

    func testPreviewOfAFollowedShowRedirectsToTheSubscribedPage() async {
        stub(redirect: "k1")
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1")
        XCTAssertEqual(vm.activeId, "k1")
        XCTAssertTrue(paths.contains("/api/podcasts/k1"))
    }

    func testAFailedRedirectShowsThePreview() async {
        stub(redirect: "gone")
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        XCTAssertEqual(previewTitle(vm), "p")
        XCTAssertEqual(vm.activeId, "itunes-123")
    }

    func testARedirectDoesNotPageTheOldestFirstList() async {
        UserDefaults.standard.set("oldest", forKey: "kima.podcast.sort.itunes-123")
        defer { UserDefaults.standard.removeObject(forKey: "kima.podcast.sort.itunes-123") }
        let preview = previewJSON(subscribedId: "k1")
        let detail = #"{"id":"k1","title":"t","author":"a","autoDownloadEpisodes":false,"episodeTotal":3,"episodes":[]}"#
        StubURLProtocol.handler = { req in
            switch req.url?.path ?? "" {
            case "/api/podcasts/preview/itunes-123": return (200, Data(preview.utf8))
            case "/api/podcasts/k1": return (200, Data(detail.utf8))
            default: return (404, Data())
            }
        }
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1")
        XCTAssertFalse(paths.contains("/api/podcasts/k1/episodes"), "the redirect paged the oldest-first list")
    }

    // MARK: - More like this

    func testASubscribedLoadAsksForSimilarShowsOfTheShow() async {
        stub()
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        await waitUntil(message: "similar shows were not asked for") { paths.contains("/api/podcasts/k1/similar") }
    }

    func testAPreviewAsksForSimilarShowsOfTheItunesId() async {
        stub()
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        await waitUntil(message: "similar shows were not asked for") {
            paths.contains("/api/podcasts/preview/itunes-123/similar")
        }
    }

    func testARedirectAsksForSimilarShowsOfTheKimaId() async {
        stub(redirect: "k1")
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        await waitUntil(message: "similar shows were not asked for") { paths.contains("/api/podcasts/k1/similar") }
        XCTAssertFalse(paths.contains("/api/podcasts/preview/itunes-123/similar"))
    }

    // MARK: - Subscribe and unsubscribe

    func testSubscribeFromPreviewMovesActionsToKimaId() async throws {
        stub()
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        _ = try await vm.subscribe(feedUrl: "https://feed.test", itunesId: "itunes-123", client: client)
        XCTAssertEqual(vm.activeId, "k1")
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1", "the subscribed page replaces the preview")
        try await vm.unsubscribe(client: client)
        let deletes = StubURLProtocol.requests.filter { $0.httpMethod == "DELETE" && $0.url?.host == host.host }
        XCTAssertEqual(deletes.map { $0.url?.path }, ["/api/podcasts/k1/unsubscribe"])
        XCTAssertFalse(paths.contains { $0.contains("itunes-123") && $0.hasSuffix("unsubscribe") })
    }

    func testSubscribeFromPreviewSeedsTheListAsksSimilarAndPagesTheOldestFirstList() async throws {
        UserDefaults.standard.set("oldest", forKey: "kima.podcast.sort.itunes-123")
        defer { UserDefaults.standard.removeObject(forKey: "kima.podcast.sort.itunes-123") }
        let ep = #"{"id":"e1","title":"e1","duration":1,"publishedAt":"2026-01-01T00:00:00.000Z"}"#
        let detail = #"{"id":"k1","title":"t","author":"a","autoDownloadEpisodes":false,"episodeTotal":3,"episodes":["# + ep + "]}"
        let page = #"{"episodes":["# + ep + #"],"total":3}"#
        let preview = previewJSON()
        StubURLProtocol.handler = { req in
            switch (req.httpMethod ?? "GET", req.url?.path ?? "") {
            case ("POST", "/api/podcasts/subscribe"):
                return (200, Data(#"{"success":true,"podcast":{"id":"k1","title":"t"}}"#.utf8))
            case ("GET", "/api/podcasts/preview/itunes-123"): return (200, Data(preview.utf8))
            case ("GET", "/api/podcasts/k1"): return (200, Data(detail.utf8))
            case ("GET", "/api/podcasts/k1/episodes"): return (200, Data(page.utf8))
            default: return (404, Data())
            }
        }
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        XCTAssertEqual(vm.allEpisodes.map(\.id), [], "a preview has no episode list")
        _ = try await vm.subscribe(feedUrl: "https://feed.test", itunesId: "itunes-123", client: client)
        XCTAssertEqual(vm.allEpisodes.map(\.id), ["e1"], "the subscribed page seeds the list")
        XCTAssertEqual(vm.episodeTotal, 3)
        XCTAssertTrue(paths.contains("/api/podcasts/k1/episodes"), "the oldest-first list was not paged")
        await waitUntil(message: "similar shows of the Kima id were not asked for") {
            paths.contains("/api/podcasts/k1/similar")
        }
    }

    // MARK: - Load if needed

    func testLoadIfNeededSkipsWhenLoaded() async {
        stub()
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        let n = paths.count
        await vm.loadIfNeeded(client: client)
        XCTAssertEqual(paths.count, n)
    }

    // MARK: - Pull to refresh

    func testRefreshReplacesTheContentAndAsksTheServerToCheckTheFeed() async {
        stub()
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        let toast = ToastCenter()
        await vm.refresh(client: client, toast: toast)
        XCTAssertTrue(paths.contains("/api/podcasts/k1/refresh"))
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1")
        XCTAssertNil(toast.current)
    }

    func testAFailedRefreshKeepsThePageAndToastsTheSameText() async {
        stub(refreshFails: true)
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        let toast = ToastCenter()
        await vm.refresh(client: client, toast: toast)
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1", "the page stays on its content")
        XCTAssertEqual(toast.current?.message, "couldn't refresh podcast")
        XCTAssertEqual(toast.current?.style, .error)
    }

    func testRefreshOfAPreviewDoesNothing() async {
        stub()
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        let n = paths.count
        await vm.refresh(client: client, toast: ToastCenter())
        XCTAssertEqual(paths.count, n)
        XCTAssertEqual(previewTitle(vm), "p")
    }

    func testRefreshReplacesTheEpisodeListWithTheFreshOne() async {
        func ep(_ id: String) -> String {
            #"{"id":"\#(id)","title":"\#(id)","duration":1,"publishedAt":"2026-01-01T00:00:00.000Z"}"#
        }
        func detail(_ episodes: [String]) -> Data {
            Data((#"{"id":"k1","title":"t","author":"a","autoDownloadEpisodes":false,"episodes":["#
                  + episodes.map(ep).joined(separator: ",") + "]}").utf8)
        }
        var refreshed = false
        StubURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            if path == "/api/podcasts/k1/refresh" {
                refreshed = true
                return (200, Data(#"{"success":true,"newEpisodesCount":1,"totalEpisodes":2}"#.utf8))
            }
            guard path == "/api/podcasts/k1" else { return (404, Data()) }
            return (200, detail(refreshed ? ["e1", "e2"] : ["e1"]))
        }
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        XCTAssertEqual(vm.allEpisodes.map(\.id), ["e1"])
        await vm.refresh(client: client, toast: ToastCenter())
        XCTAssertEqual(vm.allEpisodes.map(\.id), ["e1", "e2"])
        XCTAssertEqual(vm.subscribedPodcast?.episodes.map(\.id), ["e1", "e2"])
    }

    func testARefreshWhoseDetailFetchFailsKeepsTheListsAndToasts() async {
        var refreshed = false
        StubURLProtocol.handler = { req in
            switch req.url?.path ?? "" {
            case "/api/podcasts/k1/refresh":
                refreshed = true
                return (200, Data(#"{"success":true,"newEpisodesCount":1,"totalEpisodes":2}"#.utf8))
            case "/api/podcasts/k1":
                let body = #"{"id":"k1","title":"t","author":"a","autoDownloadEpisodes":false,"episodes":[{"id":"e1","title":"e1","duration":1,"publishedAt":"2026-01-01T00:00:00.000Z"}]}"#
                return refreshed ? (500, Data()) : (200, Data(body.utf8))
            default:
                return (404, Data())
            }
        }
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        let toast = ToastCenter()
        await vm.refresh(client: client, toast: toast)
        XCTAssertTrue(refreshed)
        XCTAssertEqual(vm.allEpisodes.map(\.id), ["e1"], "the lists are seeded only after both fetches land")
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1")
        XCTAssertEqual(toast.current?.message, "couldn't refresh podcast")
        XCTAssertEqual(toast.current?.style, .error)
    }

    func testRefreshAfterSubscribingAsksTheKimaIdNotTheItunesId() async throws {
        stub()
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        _ = try await vm.subscribe(feedUrl: "https://feed.test", itunesId: "itunes-123", client: client)
        await vm.refresh(client: client, toast: ToastCenter())
        XCTAssertTrue(paths.contains("/api/podcasts/k1/refresh"))
        XCTAssertFalse(paths.contains("/api/podcasts/itunes-123/refresh"))
    }

    func testRefreshPagesTheOldestFirstListAgain() async {
        UserDefaults.standard.set("oldest", forKey: "kima.podcast.sort.k2")
        defer { UserDefaults.standard.removeObject(forKey: "kima.podcast.sort.k2") }
        let detail = #"{"id":"k2","title":"t","author":"a","autoDownloadEpisodes":false,"episodeTotal":3,"episodes":[]}"#
        let page = #"{"episodes":[{"id":"e1","title":"e1","duration":1,"publishedAt":"2026-01-01T00:00:00.000Z"}],"total":3}"#
        StubURLProtocol.handler = { req in
            switch req.url?.path ?? "" {
            case "/api/podcasts/k2": return (200, Data(detail.utf8))
            case "/api/podcasts/k2/refresh": return (200, Data(#"{"success":true,"newEpisodesCount":0,"totalEpisodes":3}"#.utf8))
            case "/api/podcasts/k2/episodes": return (200, Data(page.utf8))
            default: return (404, Data())
            }
        }
        let vm = PodcastDetailViewModel(id: "k2")
        await vm.load(client: client)
        let before = paths.filter { $0 == "/api/podcasts/k2/episodes" }.count
        await vm.refresh(client: client, toast: ToastCenter())
        let after = paths.filter { $0 == "/api/podcasts/k2/episodes" }.count
        XCTAssertEqual(after, before + 1, "the refresh re-seeded the lists but did not page the oldest-first one again")
        XCTAssertEqual(vm.sortedEpisodes().map(\.id), ["e1"])
    }
}
