import XCTest
@testable import Kima

/// The podcast page's episode list: optimistic progress edits and the oldest-first paging.
@MainActor
final class PodcastDetailEpisodeTests: StubHostTestCase {
    override class var hostName: String { "podcast-episodes.test" }

    // MARK: - Episode progress

    private static let episodeJSON = #"{"id":"e1","title":"e1","duration":60,"publishedAt":"2026-01-01T00:00:00.000Z"}"#

    private func stubShowWithOneEpisode(progressStatus: Int = 200) {
        let detail = #"{"id":"k1","title":"t","author":"a","autoDownloadEpisodes":false,"episodes":["# + Self.episodeJSON + "]}"
        StubURLProtocol.handler = { req in
            if req.url?.path.hasSuffix("/progress") == true {
                return (progressStatus, Data(#"{"success":true}"#.utf8))
            }
            return req.url?.path == "/api/podcasts/k1" ? (200, Data(detail.utf8)) : (404, Data())
        }
    }

    private func shownProgress(_ vm: PodcastDetailViewModel) -> (page: Bool?, list: Bool?) {
        (vm.subscribedPodcast?.episodes.first?.progress?.isFinished, vm.allEpisodes.first?.progress?.isFinished)
    }

    func testMarkingCompleteShowsTheEpisodeFinishedOnThePageAndInTheList() async {
        stubShowWithOneEpisode()
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        await vm.markEpisodeComplete(episode: vm.allEpisodes[0], client: client)
        XCTAssertEqual(shownProgress(vm).page, true)
        XCTAssertEqual(shownProgress(vm).list, true)
    }

    func testAFailedMarkPutsTheEpisodeBackOnThePageAndInTheList() async {
        stubShowWithOneEpisode(progressStatus: 500)
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        await vm.markEpisodeComplete(episode: vm.allEpisodes[0], client: client)
        XCTAssertNil(shownProgress(vm).page)
        XCTAssertNil(shownProgress(vm).list)
    }

    func testDeletingProgressClearsItOnThePageAndInTheList() async {
        stubShowWithOneEpisode()
        let vm = PodcastDetailViewModel(id: "k1")
        await vm.load(client: client)
        await vm.markEpisodeComplete(episode: vm.allEpisodes[0], client: client)
        await vm.deleteEpisodeProgress(episode: vm.allEpisodes[0], client: client)
        XCTAssertNil(vm.subscribedPodcast?.episodes.first?.progress)
        XCTAssertNil(vm.allEpisodes.first?.progress)
    }

    // MARK: - Oldest-first paging

    func testOldestSortPagesFromTheServer() async {
        UserDefaults.standard.set("oldest", forKey: "kima.podcast.sort.k2")
        defer { UserDefaults.standard.removeObject(forKey: "kima.podcast.sort.k2") }
        func ep(_ id: String, _ date: String) -> String {
            #"{"id":"\#(id)","title":"\#(id)","duration":1,"publishedAt":"\#(date)"}"#
        }
        let detail = #"{"id":"k2","title":"t","author":"a","autoDownloadEpisodes":false,"episodeTotal":3,"episodes":["#
            + ep("e3", "2026-03-01T00:00:00.000Z") + "]}"
        let oldestPage = #"{"episodes":["# + ep("e1", "2026-01-01T00:00:00.000Z") + ","
            + ep("e2", "2026-02-01T00:00:00.000Z") + #"],"total":3}"#
        StubURLProtocol.handler = { req in
            switch req.url?.path ?? "" {
            case "/api/podcasts/k2": return (200, Data(detail.utf8))
            case "/api/podcasts/k2/episodes": return (200, Data(oldestPage.utf8))
            default: return (404, Data())
            }
        }
        let vm = PodcastDetailViewModel(id: "k2")
        await vm.load(client: client)
        XCTAssertNotNil(vm.subscribedPodcast, "expected subscribed")

        let pageRequest = StubURLProtocol.requests.first {
            $0.url?.host == host.host && $0.url?.path == "/api/podcasts/k2/episodes"
        }
        XCTAssertTrue(pageRequest?.url?.query?.contains("order=oldest") == true)
        XCTAssertEqual(vm.sortedEpisodes().map(\.id), ["e1", "e2"])
        XCTAssertTrue(vm.canLoadMore)

        vm.episodeSort = .newest
        XCTAssertEqual(vm.sortedEpisodes().map(\.id), ["e3"])
    }
}
