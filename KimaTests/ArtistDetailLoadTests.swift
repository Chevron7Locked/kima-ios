import XCTest
@testable import Kima

/// The artist page's load: library first, one retry of a 5xx, discovery by name (or id) when the library has no such
/// artist or kept failing, the artist kept on screen when a reload fails, and the error message on a failed load.
/// Seam: `ArtistDetailViewModel` over `StubURLProtocol`.
@MainActor
final class ArtistDetailLoadTests: XCTestCase {

    override func tearDown() { StubURLProtocol.reset() }

    private static let host = URL(string: "https://artist-load.test")!
    private var client: KimaAPIClient { .stubbed(baseURL: Self.host) }
    private var paths: [String] {
        StubURLProtocol.requests.filter { $0.url?.host == Self.host.host }.compactMap { $0.url?.path }
    }

    nonisolated private static func artistJSON(_ id: String, name: String) -> Data {
        Data(#"{"id":"\#(id)","name":"\#(name)"}"#.utf8)
    }

    private func artistName(_ vm: ArtistDetailViewModel) -> String? {
        if case .loaded(let artist) = vm.phase { return artist.name }
        return nil
    }

    private func failureMessage(_ vm: ArtistDetailViewModel) -> String? {
        if case .failed(let message) = vm.phase { return message }
        return nil
    }

    private func serve(library: [Int], libraryBody: Data = artistJSON("12", name: "Library"),
                       discoveryStatus: Int = 200, discoveryBody: Data = artistJSON("mb-1", name: "Discovery")) {
        var libraryCalls = 0
        StubURLProtocol.handler = { req in
            if req.url?.path.hasPrefix("/api/artists/discover/") == true { return (discoveryStatus, discoveryBody) }
            defer { libraryCalls += 1 }
            let status = libraryCalls < library.count ? library[libraryCalls] : library.last ?? 200
            return (status, status == 200 ? libraryBody : Data())
        }
    }

    // MARK: - Load

    func testALibraryArtistLoadsInOneRequest() async {
        serve(library: [200])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", using: client)
        XCTAssertEqual(artistName(vm), "Library")
        XCTAssertEqual(paths, ["/api/library/artists/12"])
    }

    func testAServerErrorIsRetriedOnceAndTheRetryIsUsed() async {
        serve(library: [503, 200])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", name: "ABBA", using: client)
        XCTAssertEqual(artistName(vm), "Library")
        XCTAssertEqual(paths, ["/api/library/artists/12", "/api/library/artists/12"],
                       "the 5xx was not retried, or discovery was asked although the retry answered")
    }

    func testAServerErrorThatKeepsFailingFallsBackToDiscoveryByName() async {
        serve(library: [500, 500])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", name: "ABBA", using: client)
        XCTAssertEqual(artistName(vm), "Discovery")
        XCTAssertEqual(paths, ["/api/library/artists/12", "/api/library/artists/12", "/api/artists/discover/ABBA"])
    }

    func testAServerErrorThatKeepsFailingWithNoNameFallsBackToDiscoveryById() async {
        serve(library: [500, 500])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", using: client)
        XCTAssertEqual(paths.last, "/api/artists/discover/12")
    }

    func testAnEmptyNameIsTreatedAsNoName() async {
        serve(library: [404])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", name: "", using: client)
        XCTAssertEqual(paths, ["/api/library/artists/12", "/api/artists/discover/12"])
    }

    func testAnArtistNotInTheLibraryFallsBackToDiscoveryByNameWithoutRetrying() async {
        serve(library: [404])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", name: "ABBA", using: client)
        XCTAssertEqual(artistName(vm), "Discovery")
        XCTAssertEqual(paths, ["/api/library/artists/12", "/api/artists/discover/ABBA"])
    }

    func testADiscoveryShapedIdFallsBackToDiscoveryOnAnyLibraryFailure() async {
        serve(library: [400])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "7e5c-aa", using: client)
        XCTAssertEqual(artistName(vm), "Discovery")
        XCTAssertEqual(paths, ["/api/library/artists/7e5c-aa", "/api/artists/discover/7e5c-aa"])
    }

    func testAnotherClientErrorOnALibraryIdFailsWithoutRetryOrDiscovery() async {
        serve(library: [403])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", name: "ABBA", using: client)
        XCTAssertEqual(paths, ["/api/library/artists/12"])
        XCTAssertEqual(failureMessage(vm), APIError.http(status: 403, body: nil).localizedDescription)
    }

    func testAFailedLoadShowsTheErrorMessageNotAGenericLine() async {
        serve(library: [404], discoveryStatus: 500)
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", name: "ABBA", using: client)
        XCTAssertEqual(failureMessage(vm), APIError.http(status: 500, body: nil).localizedDescription,
                       "the failed state should carry the last error's message")
    }

    // MARK: - Reload

    func testAFailedReloadKeepsTheArtistAndToastsTheNoun() async {
        serve(library: [200])
        let vm = ArtistDetailViewModel()
        let toast = ToastCenter()
        await vm.load(id: "12", using: client, toast: toast)
        serve(library: [403])
        await vm.load(id: "12", using: client, toast: toast)
        XCTAssertEqual(artistName(vm), "Library")
        XCTAssertEqual(toast.current?.message, "couldn't refresh artist")
    }

    func testAFailedReloadOnAServerErrorNeitherRetriesNorSwapsInADiscoveryArtist() async {
        serve(library: [200])
        let vm = ArtistDetailViewModel()
        await vm.load(id: "12", name: "Library", using: client)
        let before = paths.count
        serve(library: [500])
        await vm.load(id: "12", name: "Library", using: client, toast: ToastCenter())
        XCTAssertEqual(artistName(vm), "Library", "a failed re-entry replaced the library artist")
        XCTAssertEqual(paths.count - before, 1, "a reload retried or went to discovery: \(paths)")
    }
}
