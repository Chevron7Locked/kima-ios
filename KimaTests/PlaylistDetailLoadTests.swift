import XCTest
@testable import Kima

/// The playlist page's load: the page's own failure line, the list kept on screen when a reload fails, and an
/// optimistic edit that a failed save puts right by reloading. Seam: `PlaylistDetailViewModel` over `StubURLProtocol`.
@MainActor
final class PlaylistDetailLoadTests: XCTestCase {

    override func tearDown() { StubURLProtocol.reset() }

    private static let host = URL(string: "https://playlist-load.test")!
    private var client: KimaAPIClient { .stubbed(baseURL: Self.host) }

    private static func playlistJSON(name: String, tracks: [String]) -> Data {
        let items = tracks.map {
            #"{"id":"i\#($0)","track":{"id":"t\#($0)","title":"t","duration":1,"album":{"coverArt":"c\#($0)"}}}"#
        }.joined(separator: ",")
        return Data(#"{"id":"p","name":"\#(name)","items":[\#(items)]}"#.utf8)
    }

    func testALoadShowsThePlaylistAndItsCovers() async {
        StubURLProtocol.handler = { _ in (200, Self.playlistJSON(name: "mix", tracks: ["1", "2"])) }
        let vm = PlaylistDetailViewModel()
        let landed = await vm.load(id: "p", using: client)
        XCTAssertTrue(landed)
        XCTAssertEqual(vm.playlist?.name, "mix")
        XCTAssertEqual(vm.coverIds, ["c1", "c2"])
    }

    func testAFailedLoadShowsThePagesOwnLine() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = PlaylistDetailViewModel()
        let landed = await vm.load(id: "p", using: client)
        XCTAssertFalse(landed)
        guard case .failed(let message) = vm.phase else { return XCTFail("phase was \(vm.phase)") }
        XCTAssertEqual(message, "couldn't load playlist")
    }

    func testAFailedPullToRefreshKeepsTheListAndItsCoversAndToastsTheNoun() async {
        StubURLProtocol.handler = { _ in (200, Self.playlistJSON(name: "mix", tracks: ["1", "2"])) }
        let vm = PlaylistDetailViewModel()
        await vm.load(id: "p", using: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        let toast = ToastCenter()
        let landed = await vm.refresh(id: "p", using: client, toast: toast)
        XCTAssertFalse(landed)
        XCTAssertEqual(vm.playlist?.items?.count, 2)
        XCTAssertEqual(vm.coverIds, ["c1", "c2"])
        XCTAssertEqual(toast.current?.message, "couldn't refresh playlist")
        XCTAssertEqual(toast.current?.style, .error)
    }

    func testAFailedAutomaticReloadKeepsTheListAndItsCovers() async {
        StubURLProtocol.handler = { _ in (200, Self.playlistJSON(name: "mix", tracks: ["1", "2"])) }
        let vm = PlaylistDetailViewModel()
        await vm.load(id: "p", using: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        let landed = await vm.load(id: "p", using: client)
        XCTAssertFalse(landed)
        XCTAssertEqual(vm.playlist?.items?.count, 2, "a failed revisit replaced the list")
        XCTAssertEqual(vm.coverIds, ["c1", "c2"])
    }

    func testAFailedRemoveRestoresTheListByReloadingAndSaysSo() async {
        StubURLProtocol.handler = { req in
            req.httpMethod == "DELETE" ? (500, Data()) : (200, Self.playlistJSON(name: "mix", tracks: ["1", "2"]))
        }
        let vm = PlaylistDetailViewModel()
        let toast = ToastCenter()
        await vm.load(id: "p", using: client)
        await vm.removeTrack(trackId: "t1", playlistId: "p", using: client, toast: toast)
        XCTAssertEqual(vm.playlist?.items?.map(\.id), ["i1", "i2"], "the optimistic removal was not undone")
        XCTAssertEqual(toast.current?.message, "couldn't remove that song",
                       "the reload that undoes it must not replace the remove failure with a refresh toast")
    }

    func testAFailedReverseWithTheReloadAlsoFailingPutsTheOldOrderBack() async {
        StubURLProtocol.handler = { _ in (200, Self.playlistJSON(name: "mix", tracks: ["1", "2"])) }
        let vm = PlaylistDetailViewModel()
        let toast = ToastCenter()
        await vm.load(id: "p", using: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        await vm.toggleReverse(playlistId: "p", using: client, toast: toast)
        XCTAssertEqual(vm.playlist?.items?.map(\.id), ["i1", "i2"], "the optimistic flip was not undone")
        XCTAssertNotEqual(vm.playlist?.reverseOrder, true)
        XCTAssertEqual(vm.coverIds, ["c1", "c2"])
        XCTAssertEqual(toast.current?.message, "couldn't change the playlist order")
    }

    func testARemoveEditsTheListInPlaceAndItsCoversAndCount() async {
        StubURLProtocol.handler = { req in
            req.httpMethod == "DELETE" ? (200, Data("{}".utf8)) : (200, Self.playlistJSON(name: "mix", tracks: ["1", "2"]))
        }
        let vm = PlaylistDetailViewModel()
        await vm.load(id: "p", using: client)
        await vm.removeTrack(trackId: "t1", playlistId: "p", using: client, toast: ToastCenter())
        XCTAssertEqual(vm.playlist?.items?.map(\.id), ["i2"])
        XCTAssertEqual(vm.playlist?.trackCount, 1)
        XCTAssertEqual(vm.coverIds, ["c2"])
    }
}
