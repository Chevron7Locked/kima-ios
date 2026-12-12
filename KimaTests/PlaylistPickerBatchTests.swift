import XCTest
@testable import Kima

/// Sending the tracks: 500-track batches in order, a chunk that fails partway, create-then-add.
final class PlaylistPickerBatchTests: PlaylistPickerTestCase {

    func testTwelveHundredAndOneTracksGoInThreeBatchesInOrderAndTheTotalsAreSummed() async throws {
        let model = await loadedModel(.tracks(try tracks(1201)))
        let counts = [(added: 400, existing: 50, invalid: 50), (added: 450, existing: 25, invalid: 25),
                      (added: 200, existing: 1, invalid: 0)]
        var answered = 0
        StubURLProtocol.handler = { _ in
            defer { answered += 1 }
            return Self.batch(added: counts[answered].added, existing: counts[answered].existing,
                              invalid: counts[answered].invalid)
        }

        await model.add(to: Self.chill, toast: toast)

        XCTAssertEqual(batchedIds.map(\.count), [500, 500, 201])
        XCTAssertEqual(batchedIds.flatMap { $0 }, (1...1201).map { "t\($0)" }, "order kept across the chunk boundaries")
        XCTAssertEqual(toast.current?.message, "added 1050 tracks to Chill (76 already there, 75 invalid)")
        XCTAssertEqual(toast.current?.style, .success)
    }

    func testAnExactMultipleOfFiveHundredSendsNoEmptyBatch() async throws {
        let model = await loadedModel(.tracks(try tracks(1000)))
        StubURLProtocol.handler = { _ in Self.batch(added: 500) }

        await model.add(to: Self.chill, toast: toast)

        XCTAssertEqual(batchedIds.map(\.count), [500, 500])
    }

    // The behaviour as it stood in the sheet, pinned first (ticket 48): a chunk that throws stops the
    // loop, and the chunks before it were already sent (and stay added on the server). The user sees the same error as for
    // any failed add, the sheet stays open to retry, and the model is free for another tap.
    func testAChunkThatFailsPartwayStopsTheLoopKeepsTheSheetOpenAndSaysSo() async throws {
        let model = await loadedModel(.tracks(try tracks(1201)))
        var answered = 0
        StubURLProtocol.handler = { _ in
            answered += 1
            return answered == 2 ? (500, Data()) : Self.batch(added: 500)
        }

        await model.add(to: Self.chill, toast: toast)

        XCTAssertEqual(batchedIds.map(\.count), [500, 500], "the third chunk is never sent")
        XCTAssertEqual(toast.current?.message, "couldn't add to Chill")
        XCTAssertEqual(toast.current?.style, .error)
        XCTAssertNotNil(model.source, "the sheet stays open so the user can retry")
        XCTAssertFalse(model.isAdding)
    }

    func testAFailedAddCanBeRetriedOnTheSameTracks() async throws {
        let model = await loadedModel(.tracks(try tracks(2)))
        var fail = true
        StubURLProtocol.handler = { _ in fail ? (500, Data()) : Self.batch(added: 2) }
        await model.add(to: Self.chill, toast: toast)
        fail = false

        await model.add(to: Self.chill, toast: toast)

        XCTAssertEqual(toast.current?.message, "added 2 tracks to Chill")
        XCTAssertNil(model.source, "a finished add closes the sheet")
    }

    func testCreateThenAddMakesOnePlaylistAndSendsTheTracksToItsId() async throws {
        let model = await loadedModel(.tracks(try tracks(3)))
        StubURLProtocol.handler = { req in
            if req.url?.path.hasSuffix("/playlists") == true, req.httpMethod == "POST" {
                return (200, Data(#"{"id":"new1","name":"Road trip"}"#.utf8))
            }
            return Self.batch(added: 3)
        }

        await model.createAndAdd(named: "  Road trip \n", toast: toast)

        let created = StubURLProtocol.posts(to: "/playlists")
        XCTAssertEqual(created.count, 1)
        XCTAssertEqual(created.first?["name"] as? String, "Road trip", "the name is trimmed")
        XCTAssertEqual(batchPaths, ["/api/playlists/new1/items/batch"])
        XCTAssertEqual(batchedIds, [["t1", "t2", "t3"]])
        XCTAssertEqual(toast.current?.message, "added 3 tracks to Road trip", "named for what the server created")
        XCTAssertNil(model.source)
    }

    func testCreateThatFailsAddsNothingAndKeepsTheSheetOpen() async throws {
        let model = await loadedModel(.tracks(try tracks(3)))
        StubURLProtocol.handler = { _ in (500, Data()) }

        await model.createAndAdd(named: "Road trip", toast: toast)

        XCTAssertTrue(batchedIds.isEmpty)
        XCTAssertEqual(toast.current?.message, "couldn't create playlist")
        XCTAssertEqual(toast.current?.style, .error)
        XCTAssertNotNil(model.source)
        XCTAssertFalse(model.isAdding)
    }

    // Pinned as it was: the playlist exists once the create lands, and a failing add after it is
    // reported with the create's message. The playlist stays on the server, empty.
    func testAnAddThatFailsAfterTheCreateSaysCouldntCreateAndKeepsTheSheetOpen() async throws {
        let model = await loadedModel(.tracks(try tracks(3)))
        StubURLProtocol.handler = { req in
            req.url?.path.hasSuffix("/items/batch") == true
                ? (500, Data()) : (200, Data(#"{"id":"new1","name":"Road trip"}"#.utf8))
        }

        await model.createAndAdd(named: "Road trip", toast: toast)

        XCTAssertEqual(StubURLProtocol.posts(to: "/playlists").count, 1)
        XCTAssertEqual(toast.current?.message, "couldn't create playlist")
        XCTAssertNotNil(model.source)
        XCTAssertFalse(model.isAdding)
    }

    func testABlankNameSendsNothingAndSaysSo() async throws {
        let model = await loadedModel(.tracks(try tracks(3)))

        await model.createAndAdd(named: " \n ", toast: toast)

        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
        XCTAssertEqual(toast.current?.message, "playlist name can't be empty")
        XCTAssertEqual(toast.current?.style, .error)
    }
}
