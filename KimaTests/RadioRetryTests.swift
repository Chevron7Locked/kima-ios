import XCTest
@testable import Kima

/// What each Radio section's try-again button reloads: its own list and nothing else, and for moods the analysis
/// progress line as well.
@MainActor
final class RadioRetryTests: StubHostTestCase {
    override class var hostName: String { "radio-retry.test" }

    private let moods = "/api/library/radio/stations"
    private let genres = "/api/library/genres"
    private let decades = "/api/library/decades"
    private let progress = "/api/enrichment/progress"

    private func stubAllLoading() {
        StubURLProtocol.handler = { req in
            switch req.url?.path ?? "" {
            case "/api/library/radio/stations": return (200, Data(#"{"stations":[]}"#.utf8))
            case "/api/library/genres": return (200, Data(#"{"genres":[]}"#.utf8))
            case "/api/library/decades": return (200, Data(#"{"decades":[]}"#.utf8))
            case "/api/enrichment/progress":
                return (200, Data(#"{"moods":{"total":10,"completed":4,"progress":40}}"#.utf8))
            default: return (404, Data())
            }
        }
    }

    func testAMoodRetryReloadsTheMoodsAndTheirProgress() async {
        stubAllLoading()
        let vm = RadioViewModel()
        await vm.loadMoods(using: client)
        XCTAssertTrue(vm.moodsPhase.isLoaded)
        XCTAssertEqual(vm.moodAnalysisPercent, 40)
        vm.moodAnalysisPercent = nil
        StubURLProtocol.reset()
        stubAllLoading()

        await vm.loadMoods(using: client)

        XCTAssertEqual(Set(paths), [moods, progress])
        XCTAssertEqual(vm.moodAnalysisPercent, 40, "the retry left the progress line as it was")
    }

    func testAGenreRetryReloadsOnlyGenres() async {
        stubAllLoading()
        let vm = RadioViewModel()
        await vm.loadGenres(using: client)
        XCTAssertEqual(paths, [genres])
        XCTAssertTrue(vm.genresPhase.isLoaded)
    }

    func testADecadeRetryReloadsOnlyDecades() async {
        stubAllLoading()
        let vm = RadioViewModel()
        await vm.loadDecades(using: client)
        XCTAssertEqual(paths, [decades])
        XCTAssertTrue(vm.decadesPhase.isLoaded)
    }
}
