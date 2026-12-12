import XCTest
@testable import Kima

/// The Deezer browse playlist page's load: its own failure line, the playlist kept (and no toast) when a reload
/// fails. Seam: `BrowsePlaylistDetailViewModel` over `StubURLProtocol`.
@MainActor
final class BrowsePlaylistDetailLoadTests: StubHostTestCase {
    override class var hostName: String { "browse-playlist.test" }

    private static let playlistJSON = #"""
    {"id":"p1","title":"mix","trackCount":1,"tracks":[{"deezerId":"d1","title":"song","artist":"a"}]}
    """#

    func testALoadShowsThePlaylist() async {
        StubURLProtocol.handler = { _ in (200, Data(Self.playlistJSON.utf8)) }
        let vm = BrowsePlaylistDetailViewModel()
        let landed = await vm.load(id: "p1", using: client)
        XCTAssertTrue(landed)
        XCTAssertEqual(vm.phase.loadedValue?.title, "mix")
        XCTAssertEqual(paths, ["/api/browse/playlists/p1"])
    }

    func testAFailedFirstLoadShowsThePagesOwnLine() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = BrowsePlaylistDetailViewModel()
        let landed = await vm.load(id: "p1", using: client)
        XCTAssertFalse(landed)
        XCTAssertEqual(vm.phase.failureText, "couldn't load this playlist")
    }

    func testARetryAfterAFailedLoadShowsThePlaylist() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = BrowsePlaylistDetailViewModel()
        await vm.load(id: "p1", using: client)
        StubURLProtocol.handler = { _ in (200, Data(Self.playlistJSON.utf8)) }
        let landed = await vm.load(id: "p1", using: client)
        XCTAssertTrue(landed)
        XCTAssertEqual(vm.phase.loadedValue?.title, "mix")
    }

    func testAFailedReloadKeepsThePlaylistOnScreen() async {
        StubURLProtocol.handler = { _ in (200, Data(Self.playlistJSON.utf8)) }
        let vm = BrowsePlaylistDetailViewModel()
        await vm.load(id: "p1", using: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        let landed = await vm.load(id: "p1", using: client)
        XCTAssertFalse(landed)
        XCTAssertEqual(vm.phase.loadedValue?.title, "mix")
        XCTAssertNil(vm.phase.failureText)
    }
}
