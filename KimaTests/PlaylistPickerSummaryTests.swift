import XCTest
@testable import Kima

/// What the user is told: the status line over the list and the toast after an add.
final class PlaylistPickerSummaryTests: PlaylistPickerTestCase {

    /// Adds two tracks to Chill with the server answering `answer`, and returns the toast.
    private func toastAfterAdding(_ answer: (status: Int, body: Data)) async throws -> KimaToastData? {
        let model = await loadedModel(.tracks(try tracks(2)))
        StubURLProtocol.handler = { _ in answer }
        await model.add(to: Self.chill, toast: toast)
        return toast.current
    }

    func testAllAddedIsASuccessWithNoParenthesis() async throws {
        let shown = try await toastAfterAdding(Self.batch(added: 12))
        XCTAssertEqual(shown?.message, "added 12 tracks to Chill")
        XCTAssertEqual(shown?.style, .success)
    }

    func testOneTrackIsSingular() async throws {
        let shown = try await toastAfterAdding(Self.batch(added: 1))
        XCTAssertEqual(shown?.message, "added 1 track to Chill")
    }

    func testSomeAlreadyThereSaysHowMany() async throws {
        let shown = try await toastAfterAdding(Self.batch(added: 12, existing: 1))
        XCTAssertEqual(shown?.message, "added 12 tracks to Chill (1 already there)")
        XCTAssertEqual(shown?.style, .success)
    }

    func testSomeInvalidSaysHowMany() async throws {
        let shown = try await toastAfterAdding(Self.batch(added: 12, invalid: 2))
        XCTAssertEqual(shown?.message, "added 12 tracks to Chill (2 invalid)")
    }

    func testAlreadyThereAndInvalidAreListedTogether() async throws {
        let shown = try await toastAfterAdding(Self.batch(added: 5, existing: 3, invalid: 2))
        XCTAssertEqual(shown?.message, "added 5 tracks to Chill (3 already there, 2 invalid)")
    }

    func testNoneAddedIsInfoNotSuccessAndStillClosesTheSheet() async throws {
        let model = await loadedModel(.tracks(try tracks(3)))
        StubURLProtocol.handler = { _ in Self.batch(added: 0, existing: 3) }

        await model.add(to: Self.chill, toast: toast)

        XCTAssertEqual(toast.current?.message, "added 0 tracks to Chill (3 already there)")
        XCTAssertEqual(toast.current?.style, .info)
        XCTAssertNil(model.source)
    }

    func testAlbumsThatFailedToLoadAreSaidAfterTheCounts() async throws {
        StubURLProtocol.handler = Self.artistWithOneFailedAlbum
        let model = await loadedModel(.artist(id: "ar1"))
        StubURLProtocol.handler = { _ in Self.batch(added: 1, existing: 0) }

        await model.add(to: Self.chill, toast: toast)

        XCTAssertEqual(toast.current?.message, "added 1 track to Chill. couldn't load 1 album")
        XCTAssertEqual(batchedIds, [["t1"]])
    }

    func testNothingToAddSendsNothingAndSaysSoForBothPaths() async throws {
        let model = await loadedModel(.tracks([]))
        StubURLProtocol.handler = { _ in Self.batch(added: 1) }

        await model.add(to: Self.chill, toast: toast)
        XCTAssertEqual(toast.current?.message, "no tracks to add")
        XCTAssertEqual(toast.current?.style, .error)

        toast.show("cleared")
        await model.createAndAdd(named: "Road trip", toast: toast)
        XCTAssertEqual(toast.current?.message, "no tracks to add")
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
        XCTAssertNotNil(model.source)
    }

    // MARK: - The status line

    func testStatusLineFollowsTheResolve() async throws {
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.tracks(try tracks(2)))
        XCTAssertEqual(model.statusLabel, "preparing tracks…")
        await model.load()
        XCTAssertEqual(model.statusLabel, "2 tracks selected")
        XCTAssertEqual(model.countLabel, "2 tracks")

        model.present(.tracks(try tracks(1)))
        await model.load()
        XCTAssertEqual(model.statusLabel, "1 track selected")

        model.present(.tracks([]))
        await model.load()
        XCTAssertEqual(model.statusLabel, "no tracks to add")
    }

    func testStatusLineSaysWhenTheTracksCouldNotBeLoaded() async {
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(.album(id: "gone"))
        await model.load()
        XCTAssertEqual(model.statusLabel, "couldn't load tracks to add")
    }
}
