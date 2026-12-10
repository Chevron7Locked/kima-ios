import XCTest
@testable import Kima

/// The full import's confirm step (tickets 34, 35). Seam: `ImportViewModel.confirmImport` over a
/// stubbed client, driven from a preview the view model polled itself; requests are read off the
/// stub transport.
@MainActor
final class ImportViewModelConfirmTests: XCTestCase {
    override func setUp() { StubURLProtocol.reset() }
    override func tearDown() { StubURLProtocol.reset() }

    /// A view model sitting at `.previewReady`, its preview polled from the stub with `albums` as its
    /// `albumsToDownload`. `importReply` is what POST /spotify/import answers.
    private func readyModel(albums: String = "[]",
                            importReply: String = #"{"jobId":"j","status":"pending"}"#) async -> ImportViewModel {
        StubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/spotify/preview/start") { return (200, Data(#"{"jobId":"p1"}"#.utf8)) }
            if path.hasSuffix("/spotify/preview/p1") {
                return (200, Data(#"{"status":"completed","preview":{"playlist":{"id":"pl","name":"Mix"},"summary":{},"albumsToDownload":\#(albums)}}"#.utf8))
            }
            return (200, Data(importReply.utf8))
        }
        let vm = ImportViewModel()
        vm.urlText = "https://open.spotify.com/playlist/pl"
        vm.startPreview(using: .stubbed())
        await waitUntil(5, message: "preview never became ready") {
            if case .previewReady = vm.state { return true }
            return false
        }
        return vm
    }

    func testARefusedFullImportShowsTheReasonAndIsNotDone() async {
        let vm = await readyModel(importReply: #"{"jobId":"j","status":"failed","message":"Spotify could not be reached"}"#)
        await vm.confirmImport(using: .stubbed(), canAcquire: true)
        guard case .error(let message) = vm.state else { return XCTFail("expected the error state, got \(vm.state)") }
        XCTAssertEqual(message, "spotify could not be reached")
    }

    func testAQueuedFullImportIsDone() async {
        let vm = await readyModel()
        await vm.confirmImport(using: .stubbed(), canAcquire: true)
        guard case .done(let jobId) = vm.state else { return XCTFail("expected done, got \(vm.state)") }
        XCTAssertEqual(jobId, "j")
    }

    // MARK: - Albums no source can fetch (ticket 35)

    private func album(_ id: String, mbid: String? = nil, downloadable: Bool? = nil) -> String {
        let mbidField = mbid.map { #","albumMbid":"\#($0)""# } ?? ""
        let downloadableField = downloadable.map { #","downloadable":\#($0)"# } ?? ""
        return #"{"spotifyAlbumId":"\#(id)","albumName":"A \#(id)","artistName":"B"\#(mbidField)\#(downloadableField)}"#
    }

    private func sentIds() -> [String] {
        StubURLProtocol.posts(to: "/spotify/import").first?["albumMbidsToDownload"] as? [String] ?? []
    }

    func testAnAlbumWithNoDownloadableFieldIsDownloadable() async {
        let vm = await readyModel(albums: "[\(album("s1", mbid: "m1"))]")
        XCTAssertEqual(vm.previewResult?.albumsToDownload.first?.canDownload, true)
        await vm.confirmImport(using: .stubbed(), canAcquire: true)
        XCTAssertEqual(sentIds(), ["m1"])
    }

    func testAnAlbumNoSourceCanFetchIsNotSent() async {
        let vm = await readyModel(albums: "[\(album("s1", mbid: "m1")),\(album("s2", downloadable: false)),\(album("s3", downloadable: true))]")
        XCTAssertEqual(vm.previewResult?.albumsToDownload.map(\.canDownload), [true, false, true])
        await vm.confirmImport(using: .stubbed(), canAcquire: true)
        XCTAssertEqual(sentIds(), ["m1", "s3"])
    }

    func testTheNoteCountsOnlyAlbumsASourceCanFetch() async {
        let vm = await readyModel(albums: "[\(album("s1")),\(album("s2", downloadable: false)),\(album("s3", downloadable: false))]")
        XCTAssertEqual(vm.previewResult?.downloadNote,
                       "1 album will be downloaded; 2 can't be (no MusicBrainz id, needs Soulseek) — track progress in activity")
    }

    func testTheNoteWithEveryAlbumFetchableIsTheUnchangedLine() async {
        let vm = await readyModel(albums: "[\(album("s1")),\(album("s2"))]")
        XCTAssertEqual(vm.previewResult?.downloadNote, "2 albums will be downloaded — track progress in activity")
    }

    func testTheNoteWhenNoAlbumCanBeFetchedSaysSo() async {
        let vm = await readyModel(albums: "[\(album("s1", downloadable: false))]")
        XCTAssertEqual(vm.previewResult?.downloadNote, "1 album can't be downloaded (no MusicBrainz id, needs Soulseek)")
    }

    func testThereIsNoNoteWithNoAlbums() async {
        let vm = await readyModel()
        XCTAssertNil(vm.previewResult?.downloadNote)
    }
}
