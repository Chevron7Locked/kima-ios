import XCTest
@testable import Kima

/// The import preview's "to download" tile (ticket 41): the songs a source can fetch, not every song
/// the library lacks. Seam: `ImportPreview` decoded from the server's JSON.
final class ImportPreviewSongsToDownloadTests: XCTestCase {
    private typealias Fixture = ImportPreviewFixtures

    private func preview(albums: [String], summaryDownloadable: Int = 7) throws -> ImportPreview {
        let json = Fixture.preview(albums: albums, summaryDownloadable: summaryDownloadable)
        return try JSONDecoder().decode(ImportPreview.self, from: Data(json.utf8))
    }

    func testSongsToDownloadSkipsAlbumsNoSourceCanFetch() throws {
        let p = try preview(albums: [Fixture.album("s1", tracks: 3, downloadable: false), Fixture.album("s2", tracks: 2)])
        XCTAssertEqual(p.songsToDownload, 2)
    }

    func testAlbumsWithNoDownloadableMarkAllCountTowardTheSum() throws {
        let p = try preview(albums: [Fixture.album("s1", tracks: 3), Fixture.album("s2", tracks: 2), Fixture.album("s3", tracks: 1, downloadable: true)])
        XCTAssertEqual(p.songsToDownload, 6)
    }

    func testNoTracksNeededKeysFallBackToTheSummaryCount() throws {
        let p = try preview(albums: [Fixture.album("s1", tracks: nil), Fixture.album("s2", tracks: nil)], summaryDownloadable: 9)
        XCTAssertEqual(p.songsToDownload, 9)
    }

    func testAnAlbumWithAnEmptyTracksNeededListCountsZeroWithoutTheFallback() throws {
        let p = try preview(albums: [Fixture.album("s1", tracks: 0), Fixture.album("s2", tracks: 2)], summaryDownloadable: 9)
        XCTAssertEqual(p.songsToDownload, 2)
    }

    func testWhenNoAlbumCanBeFetchedNoSongsAre() throws {
        let p = try preview(albums: [Fixture.album("s1", tracks: 3, downloadable: false)], summaryDownloadable: 3)
        XCTAssertEqual(p.songsToDownload, 0)
    }

    func testTheTileShowsFetchableSongsWhenTheUserMayDownload() throws {
        let p = try preview(albums: [Fixture.album("s1", tracks: 3, downloadable: false), Fixture.album("s2", tracks: 2)], summaryDownloadable: 5)
        XCTAssertEqual(p.toDownloadCount(canAcquire: true), 2)
    }

    func testTheTileShowsEverySongTheLibraryLacksWhenTheUserMayNot() throws {
        let p = try preview(albums: [Fixture.album("s1", tracks: 3, downloadable: false), Fixture.album("s2", tracks: 2)], summaryDownloadable: 5)
        XCTAssertEqual(p.toDownloadCount(canAcquire: false), 5)
    }
}
