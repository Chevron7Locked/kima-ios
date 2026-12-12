import XCTest
@testable import Kima

/// Base for the add-to-playlist flow tests (ticket 48): the flow lives on `PlaylistPickerModel`,
/// and every test runs it over `StubURLProtocol`, so nothing leaves the machine.
@MainActor
class PlaylistPickerTestCase: XCTestCase {
    var toast: ToastCenter!

    override func setUp() async throws {
        StubURLProtocol.reset()
        toast = ToastCenter()
    }

    override func tearDown() async throws { StubURLProtocol.reset() }

    func tracks(_ count: Int) throws -> [Track] { try (1...count).map { try Track.fixture("t\($0)") } }

    /// A model over the stub transport, presented with `source` and loaded (the playlist list
    /// answers 404, which the add tests never read). The request record is cleared afterwards, so
    /// a test sets its handler after this call and sees only the requests of the step it drives.
    func loadedModel(_ source: PlaylistAddSource) async -> PlaylistPickerModel {
        let model = PlaylistPickerModel(client: .stubbed())
        model.present(source)
        await model.load()
        StubURLProtocol.reset()
        return model
    }

    /// The batch endpoint's answer: the server's three counts.
    static func batch(added: Int, existing: Int = 0, invalid: Int = 0) -> (status: Int, body: Data) {
        (200, Data(#"{"added":\#(added),"skippedExisting":\#(existing),"skippedInvalid":\#(invalid),"items":[]}"#.utf8))
    }

    /// Server answers for artist "ar1": two albums, "a1" loads with one track ("t1"), "a2" fails.
    static let artistWithOneFailedAlbum: (URLRequest) -> (status: Int, body: Data) = { req in
        switch req.url?.path ?? "" {
        case "/api/library/artists/ar1":
            return (200, Data(#"""
            {"id":"ar1","name":"x","albums":[
              {"id":"a1","title":"one","owned":true,"year":2020},
              {"id":"a2","title":"two","owned":true,"year":2019}]}
            """#.utf8))
        case "/api/library/albums/a1":
            return (200, Data(#"{"id":"a1","title":"one","tracks":[{"id":"t1","title":"song","duration":1}]}"#.utf8))
        default:
            return (500, Data())
        }
    }

    static let chill = PlaylistSummary.fixture(id: "p1", name: "Chill")

    /// Ids posted to each batch request, in the order the requests arrived.
    var batchedIds: [[String]] {
        StubURLProtocol.posts(to: "/items/batch").map { $0["trackIds"] as? [String] ?? [] }
    }

    var batchPaths: [String] {
        StubURLProtocol.requests.compactMap { $0.url?.path }.filter { $0.hasSuffix("/items/batch") }
    }
}

extension PlaylistSummary {
    static func fixture(id: String, name: String) -> PlaylistSummary {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(PlaylistSummary.self, from: Data(#"{"id":"\#(id)","name":"\#(name)"}"#.utf8))
    }
}
