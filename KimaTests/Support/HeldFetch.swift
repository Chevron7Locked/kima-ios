import XCTest
@testable import Kima

struct StepError: LocalizedError {
    let name: String
    var errorDescription: String? { name }
}

/// A `PageLoad` fetch step that answers at once with `value`.
func step(_ value: String) -> PageLoad<String>.Fetch { { value } }
/// A `PageLoad` fetch step that throws a `StepError` named `name`.
func failing(_ name: String) -> PageLoad<String>.Fetch { { throw StepError(name: name) } }

/// A `PageLoad` fetch the test answers itself: the load suspends in `fetch` until `succeed` or `fail`, so two
/// loads can be made to land in either order. `started` turns true once the load is waiting. Answering when no
/// fetch is waiting fails the test, so a misordered test cannot pass by doing nothing.
@MainActor
final class HeldFetch {
    private(set) var started = false
    private var waiting: CheckedContinuation<String, Error>?

    var fetch: PageLoad<String>.Fetch {
        { [self] in
            try await withCheckedThrowingContinuation { cont in
                waiting = cont
                started = true
            }
        }
    }

    func succeed(_ value: String, file: StaticString = #filePath, line: UInt = #line) {
        answer(.success(value), file: file, line: line)
    }

    func fail(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        answer(.failure(StepError(name: name)), file: file, line: line)
    }

    private func answer(_ result: Result<String, Error>, file: StaticString, line: UInt) {
        guard let waiting else { return XCTFail("no fetch is waiting to be answered", file: file, line: line) }
        self.waiting = nil
        waiting.resume(with: result)
    }
}
