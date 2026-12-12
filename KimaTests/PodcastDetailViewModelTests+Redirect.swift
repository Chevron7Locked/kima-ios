import XCTest
@testable import Kima

/// A preview that redirects to the followed show: what it lands on and how it pages.
extension PodcastDetailViewModelTests {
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

    func testARedirectPagesTheOldestFirstListAgainstTheKimaId() async {
        UserDefaults.standard.set("oldest", forKey: "kima.podcast.sort.itunes-123")
        defer { UserDefaults.standard.removeObject(forKey: "kima.podcast.sort.itunes-123") }
        let preview = previewJSON(subscribedId: "k1")
        let detail = #"{"id":"k1","title":"t","author":"a","autoDownloadEpisodes":false,"episodeTotal":3,"episodes":[]}"#
        let page = #"{"episodes":[{"id":"e1","title":"e1","duration":1,"publishedAt":"2026-01-01T00:00:00.000Z"}],"total":3}"#
        StubURLProtocol.handler = { req in
            switch req.url?.path ?? "" {
            case "/api/podcasts/preview/itunes-123": return (200, Data(preview.utf8))
            case "/api/podcasts/k1": return (200, Data(detail.utf8))
            case "/api/podcasts/k1/episodes": return (200, Data(page.utf8))
            default: return (404, Data())
            }
        }
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        XCTAssertEqual(vm.subscribedPodcast?.id, "k1")
        XCTAssertTrue(paths.contains("/api/podcasts/k1/episodes"), "the redirect did not page the oldest-first list")
        XCTAssertFalse(paths.contains("/api/podcasts/itunes-123/episodes"), "the paging asked the iTunes id")
        XCTAssertEqual(vm.sortedEpisodes().map(\.id), ["e1"], "the oldest-first first page is what shows")
    }

    func testAFailedRedirectDoesNotPageTheOldestFirstList() async {
        UserDefaults.standard.set("oldest", forKey: "kima.podcast.sort.itunes-123")
        defer { UserDefaults.standard.removeObject(forKey: "kima.podcast.sort.itunes-123") }
        stub(redirect: "gone")
        let vm = PodcastDetailViewModel(id: "itunes-123")
        await vm.load(client: client)
        XCTAssertEqual(previewTitle(vm), "p")
        XCTAssertFalse(paths.contains { $0.hasSuffix("/episodes") }, "a preview paged an episode list")
    }
}
