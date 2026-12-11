import XCTest
@testable import Kima

/// A notification's tap, mapped onto app destinations the way the web tray's `getLink` does (ticket 38): `href`
/// first, then the playlist, album and artist ids. Paths the app has no screen for open nothing.
@MainActor
final class NotificationDestinationTests: XCTestCase {

    private func note(_ json: String) throws -> KimaNotification {
        let body = """
        {"id":"n1","type":"error","title":"t","message":null,"metadata":\(json),"read":false,"cleared":false,
         "createdAt":"2026-12-11T12:00:00Z"}
        """
        return try JSONDecoder().decode(KimaNotification.self, from: Data(body.utf8))
    }

    // MARK: - Decode

    func testMetadataKeepsTheHref() throws {
        XCTAssertEqual(try note(#"{"href":"/discover"}"#).metadata?.href, "/discover")
    }

    func testMetadataWithoutAnHrefStillDecodes() throws {
        let n = try note(#"{"playlistId":"p1","totalTracks":12}"#)
        XCTAssertNil(n.metadata?.href)
        XCTAssertEqual(n.metadata?.playlistId, "p1")
    }

    // MARK: - Every path the server sends

    func testDiscoverOpensDiscover() {
        XCTAssertEqual(NotificationDestination(href: "/discover"), .library(.discover))
    }

    func testAPlaylistPathOpensThatPlaylist() {
        XCTAssertEqual(NotificationDestination(href: "/playlist/cm123"), .library(.playlistDetail(id: "cm123")))
    }

    func testThePlaylistsPathOpensThePlaylistList() {
        XCTAssertEqual(NotificationDestination(href: "/playlists"), .library(.playlists))
    }

    func testTheImportPathOpensTheImportSheet() {
        XCTAssertEqual(NotificationDestination(href: "/import/playlist"), .importPlaylist)
    }

    func testAlbumAndArtistPathsOpenThem() {
        XCTAssertEqual(NotificationDestination(href: "/album/a1"), .library(.album(id: "a1")))
        XCTAssertEqual(NotificationDestination(href: "/artist/r1"), .library(.artist(id: "r1")))
    }

    func testServerSettingsPathsHaveNoAppScreen() {
        XCTAssertNil(NotificationDestination(href: "/settings/sources#lidarr"))
        XCTAssertNil(NotificationDestination(href: "/settings/library#enrichment-failures"))
    }

    // MARK: - Path shape

    func testAFragmentOrQueryDoesNotChangeTheDestination() {
        XCTAssertEqual(NotificationDestination(href: "/discover#top"), .library(.discover))
        XCTAssertEqual(NotificationDestination(href: "/playlist/p1?x=1"), .library(.playlistDetail(id: "p1")))
    }

    func testAnIdIsPercentDecodedLikeWebEncodesIt() {
        XCTAssertEqual(NotificationDestination(href: "/playlist/a%2Fb"), .library(.playlistDetail(id: "a/b")))
    }

    func testMalformedPathsOpenNothing() {
        for href in ["", "/", "discover", "/playlist", "/playlist/", "/playlist/a/b", "/discover/extra",
                     "//evil.example/discover", "https://example.com/discover", "/Discover", "/import"] {
            XCTAssertNil(NotificationDestination(href: href), href)
        }
    }

    // MARK: - From a notification

    func testAnHrefWinsOverTheIds() throws {
        let n = try note(#"{"href":"/discover","playlistId":"p1"}"#)
        XCTAssertEqual(NotificationDestination(n), .library(.discover))
    }

    func testAnUnmappedHrefFallsBackToTheIds() throws {
        let n = try note(#"{"href":"/settings/sources#lidarr","albumId":"a1"}"#)
        XCTAssertEqual(NotificationDestination(n), .library(.album(id: "a1")))
    }

    func testTheIdsKeepTheirOrder() throws {
        let all = try note(#"{"artistId":"r1","albumId":"a1","playlistId":"p1"}"#)
        XCTAssertEqual(NotificationDestination(all), .library(.playlistDetail(id: "p1")))
        let two = try note(#"{"artistId":"r1","albumId":"a1"}"#)
        XCTAssertEqual(NotificationDestination(two), .library(.album(id: "a1")))
    }

    func testNothingToOpenIsNil() throws {
        XCTAssertNil(NotificationDestination(try note(#"{"href":"/settings/sources#lidarr"}"#)))
        XCTAssertNil(NotificationDestination(try note(#"{"totalTracks":3}"#)))
        XCTAssertNil(NotificationDestination(try note("null")))
    }

    // MARK: - The router applies it

    func testOpeningALibraryDestinationSelectsLibraryAndQueuesTheRoute() throws {
        let router = NavigationRouter()
        router.selectedTab = .home
        router.open(try note(#"{"href":"/discover"}"#))
        XCTAssertEqual(router.selectedTab, .library)
        XCTAssertEqual(router.pendingLibraryRoute, .discover)
        XCTAssertFalse(router.showImport)
    }

    /// The shell calls `open` from the activity sheet's onDismiss, so raising the flag here is safe.
    func testOpeningTheImportPathRaisesTheImportSheet() throws {
        let router = NavigationRouter()
        router.selectedTab = .more
        router.open(try note(#"{"href":"/import/playlist"}"#))
        XCTAssertTrue(router.showImport)
        XCTAssertEqual(router.selectedTab, .more)
        XCTAssertNil(router.pendingLibraryRoute)
    }

    func testAnUnmappedNotificationLeavesTheRouterAlone() throws {
        let router = NavigationRouter()
        router.selectedTab = .podcasts
        router.open(try note(#"{"href":"/settings/library#enrichment-failures"}"#))
        XCTAssertFalse(router.showImport)
        XCTAssertNil(router.pendingLibraryRoute)
        XCTAssertEqual(router.selectedTab, .podcasts)
    }
}
