import XCTest
@testable import Kima

/// The album page's load: library first, the discovery album by release-group id when the library has none, and
/// the album kept on screen when a reload fails. Seam: `AlbumDetailViewModel` over `StubURLProtocol`.
@MainActor
final class AlbumDetailLoadTests: StubHostTestCase {
    override class var hostName: String { "album-load.test" }

    private static func albumJSON(_ id: String, title: String) -> Data {
        Data(#"{"id":"\#(id)","title":"\#(title)","owned":true}"#.utf8)
    }

    private func albumTitle(_ vm: AlbumDetailViewModel) -> String? {
        if case .loaded(let content) = vm.phase { return content.album.title }
        return nil
    }

    // MARK: - Load

    func testALibraryAlbumLoadsWithoutAskingDiscovery() async {
        StubURLProtocol.handler = { _ in (200, Self.albumJSON("a1", title: "Library")) }
        let vm = AlbumDetailViewModel()
        await vm.load(id: "a1", using: client)
        XCTAssertEqual(albumTitle(vm), "Library")
        XCTAssertEqual(paths, ["/api/library/albums/a1"])
    }

    func testAnAlbumNotInTheLibraryFallsBackToDiscoveryByReleaseGroupId() async {
        StubURLProtocol.handler = { req in
            req.url?.path == "/api/artists/album/rg-1"
                ? (200, Self.albumJSON("rg-1", title: "Discovery"))
                : (404, Data())
        }
        let vm = AlbumDetailViewModel()
        await vm.load(id: "rg-1", using: client)
        XCTAssertEqual(albumTitle(vm), "Discovery")
        XCTAssertEqual(paths, ["/api/library/albums/rg-1", "/api/artists/album/rg-1"])
    }

    func testBothSourcesFailingShowsTheDiscoveryErrorsMessage() async {
        StubURLProtocol.handler = { req in
            req.url?.path.hasPrefix("/api/artists/album/") == true ? (500, Data()) : (404, Data())
        }
        let vm = AlbumDetailViewModel()
        await vm.load(id: "a1", using: client)
        guard case .failed(let message) = vm.phase else { return XCTFail("phase was \(vm.phase)") }
        XCTAssertEqual(message, APIError.http(status: 500, body: nil).localizedDescription)
        XCTAssertTrue(vm.cachedSections.isEmpty)
        XCTAssertTrue(vm.cachedOwnedQueue.isEmpty)
    }

    func testALoadedAlbumBuildsItsTrackCaches() async {
        let json = #"""
        {"id":"a1","title":"T","owned":true,"tracks":[
          {"id":"t2","title":"two","duration":1,"trackNo":2,"discNumber":1},
          {"id":"t1","title":"one","duration":1,"trackNo":1,"discNumber":1}],
         "missingTracks":[{"title":"m","trackNumber":3}]}
        """#
        StubURLProtocol.handler = { _ in (200, Data(json.utf8)) }
        let vm = AlbumDetailViewModel()
        await vm.load(id: "a1", using: client)
        XCTAssertEqual(vm.cachedOwnedQueue.map(\.id), ["t1", "t2"])
        XCTAssertEqual(vm.cachedSections.map(\.id), [1])
        XCTAssertEqual(vm.cachedSections.first?.tracks.map(\.title), ["one", "two", "m"])
    }

    // MARK: - Reload

    private let libraryAlbumJSON = #"{"id":"a1","title":"Library","owned":true,"tracks":[{"id":"t1","title":"one","duration":1,"trackNo":1}]}"#

    func testAFailedPullToRefreshKeepsTheAlbumAndToastsTheNoun() async {
        let json = libraryAlbumJSON
        StubURLProtocol.handler = { _ in (200, Data(json.utf8)) }
        let vm = AlbumDetailViewModel()
        await vm.load(id: "a1", using: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        let toast = ToastCenter()
        await vm.refresh(id: "a1", using: client, toast: toast)
        XCTAssertEqual(albumTitle(vm), "Library")
        XCTAssertEqual(toast.current?.message, "couldn't refresh album")
        XCTAssertEqual(toast.current?.style, .error)
        XCTAssertEqual(vm.cachedOwnedQueue.map(\.id), ["t1"], "the track caches did not survive the failed reload")
        XCTAssertEqual(vm.cachedSections.first?.tracks.map(\.title), ["one"])
    }

    func testAFailedAutomaticReloadKeepsTheAlbum() async {
        let json = libraryAlbumJSON
        StubURLProtocol.handler = { _ in (200, Data(json.utf8)) }
        let vm = AlbumDetailViewModel()
        await vm.load(id: "a1", using: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        await vm.load(id: "a1", using: client)
        XCTAssertEqual(albumTitle(vm), "Library", "a failed revisit replaced the album")
        XCTAssertEqual(vm.cachedOwnedQueue.map(\.id), ["t1"])
    }

    func testAReloadOfADiscoveryAlbumRefreshesThroughDiscovery() async {
        StubURLProtocol.handler = { req in
            req.url?.path == "/api/artists/album/rg-1"
                ? (200, Self.albumJSON("rg-1", title: "Discovery v1"))
                : (404, Data())
        }
        let vm = AlbumDetailViewModel()
        let toast = ToastCenter()
        await vm.load(id: "rg-1", using: client)
        StubURLProtocol.handler = { req in
            req.url?.path == "/api/artists/album/rg-1"
                ? (200, Self.albumJSON("rg-1", title: "Discovery v2"))
                : (404, Data())
        }
        await vm.refresh(id: "rg-1", using: client, toast: toast)
        XCTAssertEqual(albumTitle(vm), "Discovery v2")
        XCTAssertNil(toast.current)
    }

    // MARK: - combinedTracks and discSections

    private func album(_ json: String) throws -> Album {
        try JSONDecoder().decode(Album.self, from: Data(json.utf8))
    }

    func testCombinedTracksInterleavesMissingTracksByNumber() throws {
        let album = try album(#"""
        {"id":"a","title":"T","tracks":[
          {"id":"t1","title":"one","duration":1,"trackNo":1},
          {"id":"t4","title":"four","duration":1,"trackNo":4}],
         "missingTracks":[{"title":"three","trackNumber":3},{"title":"two","trackNumber":2}]}
        """#)
        let combined = AlbumDetailViewModel.combinedTracks(album: album)
        XCTAssertEqual(combined.map(\.title), ["one", "two", "three", "four"])
        XCTAssertEqual(combined.map { $0.isMissing == true }, [false, true, true, false])
    }

    func testCombinedTracksPutsUnnumberedMissingTracksLastAndNumberedAfterTheOwnedTail() throws {
        let album = try album(#"""
        {"id":"a","title":"T","tracks":[{"id":"t1","title":"one","duration":1,"trackNo":1}],
         "missingTracks":[{"title":"loose","trackNumber":null},{"title":"nine","trackNumber":9}]}
        """#)
        let combined = AlbumDetailViewModel.combinedTracks(album: album)
        XCTAssertEqual(combined.map(\.title), ["one", "nine", "loose"])
    }

    func testCombinedMissingTracksAreSyntheticAndHaveNoDuration() throws {
        let album = try album(#"""
        {"id":"a","title":"T","missingTracks":[{"title":"m","trackNumber":2,"previewUrl":"https://p.test/x.mp3"}]}
        """#)
        let missing = try XCTUnwrap(AlbumDetailViewModel.combinedTracks(album: album).first)
        XCTAssertEqual(missing.id, "missing-2-0-m")
        XCTAssertEqual(missing.duration, 0)
        XCTAssertEqual(missing.isMissing, true)
        XCTAssertEqual(missing.previewUrl, "https://p.test/x.mp3")
    }

    func testCombinedTracksOfAnAlbumWithNothingIsEmpty() throws {
        XCTAssertTrue(AlbumDetailViewModel.combinedTracks(album: try album(#"{"id":"a","title":"T"}"#)).isEmpty)
    }

    func testDiscSectionsGroupByDiscInOrderAndKeepTheFirstSubtitle() throws {
        let album = try album(#"""
        {"id":"a","title":"T","tracks":[
          {"id":"b1","title":"b1","duration":1,"trackNo":1,"discNumber":2,"discSubtitle":"side b"},
          {"id":"a1","title":"a1","duration":1,"trackNo":1,"discNumber":1},
          {"id":"a2","title":"a2","duration":1,"trackNo":2},
          {"id":"b2","title":"b2","duration":1,"trackNo":2,"discNumber":2,"discSubtitle":"ignored"}]}
        """#)
        let sections = AlbumDetailViewModel.discSections(from: AlbumDetailViewModel.combinedTracks(album: album))
        XCTAssertEqual(sections.map(\.id), [1, 2])
        XCTAssertEqual(sections.map { $0.tracks.map(\.title) }, [["a1", "a2"], ["b1", "b2"]])
        XCTAssertEqual(sections.map(\.subtitle), [nil, "side b"])
    }

    func testDiscSectionsOfNoTracksIsEmpty() {
        XCTAssertTrue(AlbumDetailViewModel.discSections(from: []).isEmpty)
    }
}
