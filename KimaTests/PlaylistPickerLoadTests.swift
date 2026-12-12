import XCTest
@testable import Kima

/// Opening the picker: the playlist list, the resolve, the double-tap guard and a flow that
/// is replaced while it loads.
final class PlaylistPickerLoadTests: PlaylistPickerTestCase {

    private static let playlistsJSON = #"[{"id":"p1","name":"Chill"},{"id":"p2","name":"Loud"}]"#

    func testLoadFetchesThePlaylistsAndResolvesAnAlbumToItsTracksInOrder() async throws {
        StubURLProtocol.handler = { req in
            switch req.url?.path ?? "" {
            case "/api/playlists": return (200, Data(Self.playlistsJSON.utf8))
            case "/api/library/albums/a1":
                return (200, Data(#"{"id":"a1","title":"one","tracks":[{"id":"t1","title":"x","duration":1},{"id":"t2","title":"y","duration":1}]}"#.utf8))
            default: return (404, Data())
            }
        }
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.album(id: "a1"))
        XCTAssertTrue(model.isLoadingPlaylists)
        XCTAssertTrue(model.isResolving)

        await model.load()

        XCTAssertEqual(model.playlists.map(\.name), ["Chill", "Loud"])
        XCTAssertEqual(model.trackIds, ["t1", "t2"])
        XCTAssertFalse(model.isLoadingPlaylists)
        XCTAssertFalse(model.isResolving)
        XCTAssertFalse(model.loadFailed)
        XCTAssertFalse(model.resolveFailed)
    }

    func testAFailedPlaylistListDoesNotStopTheResolveAndRetryRecovers() async throws {
        var listAnswers = [(500, Data()), (200, Data(Self.playlistsJSON.utf8))]
        StubURLProtocol.handler = { _ in listAnswers.removeFirst() }
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.tracks(try tracks(2)))

        await model.load()
        XCTAssertTrue(model.loadFailed)
        XCTAssertFalse(model.isLoadingPlaylists)
        XCTAssertEqual(model.trackIds.count, 2, "the resolve still ran")

        await model.reloadPlaylists()
        XCTAssertFalse(model.loadFailed)
        XCTAssertEqual(model.playlists.map(\.id), ["p1", "p2"])
    }

    func testReloadShowsTheLoadingStateWhileItFetches() async throws {
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { _ in
            _ = gate.wait(timeout: .now() + 5)
            return (200, Data(Self.playlistsJSON.utf8))
        }
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.tracks([]))
        gate.signal()
        await model.load()

        let reloading = Task { await model.reloadPlaylists() }
        await waitUntil(message: "reload began") { model.isLoadingPlaylists }
        gate.signal()
        await reloading.value

        XCTAssertFalse(model.isLoadingPlaylists)
    }

    func testASecondTapWhileAddingDoesNothing() async throws {
        let model = await loadedModel(.tracks(try tracks(2)))
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { _ in
            _ = gate.wait(timeout: .now() + 5)
            return Self.batch(added: 2)
        }
        let first = Task { await model.add(to: Self.chill, toast: toast) }
        await waitUntil(message: "the first add reached the server") { StubURLProtocol.requests.count == 1 }
        XCTAssertTrue(model.isAdding)

        await model.add(to: PlaylistSummary.fixture(id: "p2", name: "Loud"), toast: toast)
        await model.createAndAdd(named: "Road trip", toast: toast)

        XCTAssertEqual(StubURLProtocol.requests.count, 1, "neither tap sent anything")
        XCTAssertNil(toast.current, "and neither said anything")
        gate.signal()
        await first.value
        XCTAssertEqual(batchPaths, ["/api/playlists/p1/items/batch"])
        XCTAssertFalse(model.isAdding)
    }

    func testAFlowReplacedWhileItLoadsDoesNotWriteIntoTheNewOne() async throws {
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { req in
            if req.url?.path == "/api/playlists" {
                _ = gate.wait(timeout: .now() + 5)
                return (200, Data(Self.playlistsJSON.utf8))
            }
            return (404, Data())
        }
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.album(id: "old"))
        let stale = Task { await model.load() }
        await waitUntil(message: "the old flow's list request reached the server") {
            StubURLProtocol.requests.count == 1
        }

        model.present(.tracks(try tracks(1)))
        gate.signal()
        await stale.value

        XCTAssertTrue(model.playlists.isEmpty)
        XCTAssertTrue(model.isLoadingPlaylists, "the new flow has not loaded yet")
        XCTAssertTrue(model.isResolving)
        XCTAssertEqual(StubURLProtocol.requests.count, 1, "the old flow stopped before resolving its album")
    }

    /// The old flow's album request is held at the server while a new source replaces it; the answer
    /// (`albumAnswer`) must not reach the new flow.
    private func replaceFlowWhileTheAlbumLoads(albumAnswer: (status: Int, body: Data)) async throws -> PlaylistPickerModel {
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { req in
            if req.url?.path.hasPrefix("/api/library/albums") == true {
                _ = gate.wait(timeout: .now() + 5)
                return albumAnswer
            }
            return (200, Data(Self.playlistsJSON.utf8))
        }
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.album(id: "old"))
        let stale = Task { await model.load() }
        await waitUntil(message: "the old flow's album request reached the server") {
            StubURLProtocol.requests.count == 2
        }

        model.present(.album(id: "new"))
        gate.signal()
        await stale.value
        return model
    }

    func testAnAlbumResolvedForAReplacedFlowIsDropped() async throws {
        let model = try await replaceFlowWhileTheAlbumLoads(albumAnswer: (200, Data(
            #"{"id":"old","title":"o","tracks":[{"id":"t1","title":"x","duration":1}]}"#.utf8)))

        XCTAssertTrue(model.trackIds.isEmpty)
        XCTAssertTrue(model.isResolving)
        XCTAssertEqual(model.statusLabel, "preparing tracks…")
    }

    func testAnAlbumThatFailedForAReplacedFlowIsNotHeldAgainstTheNewOne() async throws {
        let model = try await replaceFlowWhileTheAlbumLoads(albumAnswer: (500, Data()))

        XCTAssertFalse(model.resolveFailed)
        XCTAssertTrue(model.isResolving)
    }

    func testPresentingADifferentSourceClearsWhatTheLastOneLoaded() async throws {
        StubURLProtocol.handler = { _ in (200, Data(Self.playlistsJSON.utf8)) }
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.tracks(try tracks(2)))
        await model.load()

        model.present(.tracks(try tracks(3)))

        XCTAssertTrue(model.trackIds.isEmpty)
        XCTAssertTrue(model.playlists.isEmpty)
        XCTAssertTrue(model.isResolving)
        XCTAssertTrue(model.isLoadingPlaylists)
        XCTAssertEqual(model.statusLabel, "preparing tracks…")
    }

    func testPresentingTheSameSourceAgainKeepsTheOpenFlow() async throws {
        StubURLProtocol.handler = { _ in (200, Data(Self.playlistsJSON.utf8)) }
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.tracks(try tracks(2)))
        await model.load()

        model.present(.tracks(try tracks(2)))

        XCTAssertEqual(model.trackIds.count, 2)
        XCTAssertEqual(model.playlists.count, 2)
    }

    func testAnAddFinishingAfterTheSheetWasReplacedDoesNotCloseTheNewOneAndHoldsTheGuardUntilItEnds() async throws {
        let model = await loadedModel(.tracks(try tracks(2)))
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { _ in
            _ = gate.wait(timeout: .now() + 5)
            return Self.batch(added: 2)
        }
        let first = Task { await model.add(to: Self.chill, toast: toast) }
        await waitUntil(message: "the add reached the server") { StubURLProtocol.requests.count == 1 }

        model.present(.tracks([try Track.fixture("other")]))
        XCTAssertTrue(model.isAdding, "a new flow does not clear the guard of an add still running")
        gate.signal()
        await first.value

        XCTAssertNotNil(model.source, "the new sheet stays")
        XCTAssertFalse(model.isAdding)
        XCTAssertEqual(toast.current?.message, "added 2 tracks to Chill")
    }

    func testACreateThenAddSendsTheTracksItBeganWithWhenTheSheetIsReplacedMeanwhile() async throws {
        let model = await loadedModel(.tracks(try tracks(2)))
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { req in
            if req.url?.path.hasSuffix("/playlists") == true, req.httpMethod == "POST" {
                _ = gate.wait(timeout: .now() + 5)
                return (200, Data(#"{"id":"new1","name":"Road trip"}"#.utf8))
            }
            return Self.batch(added: 2)
        }
        let first = Task { await model.createAndAdd(named: "Road trip", toast: toast) }
        await waitUntil(message: "the create reached the server") { StubURLProtocol.requests.count == 1 }

        model.present(.tracks([try Track.fixture("other")]))
        gate.signal()
        await first.value

        XCTAssertEqual(batchedIds, [["t1", "t2"]], "not the replaced flow's empty list")
        XCTAssertNotNil(model.source, "the new sheet stays")
    }

    func testAnAddThatBeganForAnArtistSaysItsOwnFailedAlbumsAfterTheSheetIsReplaced() async throws {
        StubURLProtocol.handler = Self.artistWithOneFailedAlbum
        let model = await loadedModel(.artist(id: "ar1"))
        XCTAssertEqual(model.failedAlbums, 1)
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { _ in
            _ = gate.wait(timeout: .now() + 5)
            return Self.batch(added: 1)
        }
        let first = Task { await model.add(to: Self.chill, toast: toast) }
        await waitUntil(message: "the add reached the server") { StubURLProtocol.requests.count == 1 }

        model.present(.tracks([try Track.fixture("other")]))
        gate.signal()
        await first.value

        XCTAssertEqual(toast.current?.message, "added 1 track to Chill. couldn't load 1 album")
    }

    func testTheListIsBusyWhileTracksResolveAndWhileAnAddRuns() async throws {
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.tracks([try Track.fixture("t1")]))
        XCTAssertTrue(model.isBusy, "resolving")

        StubURLProtocol.handler = { _ in (404, Data()) }
        await model.load()
        XCTAssertFalse(model.isBusy)

        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { _ in
            _ = gate.wait(timeout: .now() + 5)
            return Self.batch(added: 1)
        }
        let adding = Task { await model.add(to: Self.chill, toast: toast) }
        await waitUntil(message: "the add began") { model.isAdding }
        XCTAssertTrue(model.isBusy, "adding")
        gate.signal()
        await adding.value
    }
}
