import XCTest

extension XCTestCase {
    /// Poll `condition` every 10 ms until it turns true or `timeout` seconds pass, for loops that can't be awaited
    /// directly. A wait that runs out fails the test at the caller's line; `expectTimeout: true` inverts that for a
    /// wait whose timeout is the point. `message` says what didn't happen. Each tick checks before the deadline, so a
    /// shorter `timeout` can't force a red at idle; reproduce a load-only flake as `stubRoundtripTimeout` does.
    @MainActor
    func waitUntil(
        _ timeout: TimeInterval = 2, message: String = "", expectTimeout: Bool = false,
        file: StaticString = #filePath, line: UInt = #line,
        _ condition: () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        var met = await condition()
        while !met, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
            met = await condition()
        }
        if met == expectTimeout {
            let why = expectTimeout ? "the condition turned true within \(timeout) s" : "timed out after \(timeout) s"
            XCTFail("waitUntil: \(why)" + (message.isEmpty ? "" : " — \(message)"), file: file, line: line)
        }
    }
}
