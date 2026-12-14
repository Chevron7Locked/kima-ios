import Foundation
import XCTest
@testable import Kima

/// A scan server for `StubURLProtocol`: answers the start (`POST /library/scan`) and the status read
/// (`GET /library/scan/status/:id`) from closures given the call's 1-based number, and counts both.
/// The closures run on the URL loading thread and may block it (a read held in flight).
final class ScanServer: @unchecked Sendable {
    typealias Answer = (status: Int, body: String)

    static let jobId = "7"
    static func running(_ progress: Double) -> Answer { (200, #"{"status":"active","progress":\#(progress)}"#) }
    static let completed: Answer = (200, #"{"status":"completed","progress":100}"#)
    static let failed: Answer = (200, #"{"status":"failed","progress":40}"#)
    static let notFound: Answer = (404, #"{"error":"Job not found"}"#)
    static let serverError: Answer = (500, "{}")
    static let unavailable: Answer = (503, "{}")

    private let lock = NSLock()
    private var startCount = 0
    private var readCount = 0
    private var handling = 0
    var onStart: (Int) -> Answer = { _ in (200, #"{"jobId":"7"}"#) }
    var onRead: (Int) -> Answer = { _ in ScanServer.running(10) }

    var starts: Int { lock.withLock { startCount } }
    var reads: Int { lock.withLock { readCount } }
    /// Requests whose answer is still being made: a closure that blocks keeps one here until it returns.
    var inFlight: Int { lock.withLock { handling } }

    /// Routes every request of the test to this server.
    func serve() {
        StubURLProtocol.handler = { [self] in answer($0) }
    }

    func answer(_ request: URLRequest) -> (status: Int, body: Data) {
        let path = request.url?.path ?? ""
        let (number, answer): (Int, (Int) -> Answer) = lock.withLock {
            handling += 1
            if path.contains("/library/scan/status/") { readCount += 1; return (readCount, onRead) }
            startCount += 1
            return (startCount, onStart)
        }
        defer { lock.withLock { handling -= 1 } }
        let result = answer(number)
        return (result.status, Data(result.body.utf8))
    }
}

/// The scan job's waits, injected: records each wait the job asked for and returns after a
/// millisecond, so a 10 s interval costs nothing and the test reads what the job asked for.
/// `holdAt` freezes the job inside its nth wait (and every later one) until it is set to nil
/// (or past the wait the job is in): the job parks, it does not poll, and a cancel frees it.
@MainActor
final class RecordedSleeps {
    private(set) var requested: [Duration] = []
    var holdAt: Int? { didSet { release() } }
    private var parked: [CheckedContinuation<Void, Never>] = []

    private var isHeld: Bool {
        guard let holdAt else { return false }
        return requested.count >= holdAt
    }

    func sleep(_ duration: Duration) async {
        requested.append(duration)
        while isHeld, !Task.isCancelled { await park() }
        try? await Task.sleep(for: .milliseconds(1))
    }

    /// Waits until `holdAt` changes or the waiting task is cancelled; the caller checks again.
    private func park() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { parked.append(continuation) }
            }
        } onCancel: {
            Task { @MainActor in self.release() }
        }
    }

    private func release() {
        let waiting = parked
        parked = []
        waiting.forEach { $0.resume() }
    }

    /// A job over these waits.
    func job(startRetryInterval: Duration? = nil) -> ScanJob {
        ScanJob(startRetryInterval: startRetryInterval, sleep: { [self] in await sleep($0) })
    }
}

/// The shared posture of the scan job suites: a scan server answering every request, the recorded
/// waits, and every job a test made cancelled afterwards, before the stub record is reset, so a read
/// still in flight cannot land in the next test.
@MainActor
class ScanJobTestCase: XCTestCase {
    let server = ScanServer()
    let sleeps = RecordedSleeps()
    let poll = Duration.seconds(2)
    let slow = Duration.seconds(10)
    /// How long a negative wait ("the job never reads again") watches. The recorded waits are 1 ms, so
    /// a read the job would make lands within a few milliseconds; 0.2 s is a long quiet beside that.
    let quiet: TimeInterval = 0.2
    private var made: [ScanJob] = []

    override func setUp() {
        StubURLProtocol.reset()
        server.serve()
    }

    override func tearDown() async throws {
        made.forEach { $0.cancel() }
        made = []
        // a request already past cancel lands first: nothing is still being answered when the record resets
        await waitUntil(message: "a scan request was still being answered") { server.inFlight == 0 }
        StubURLProtocol.reset()
    }

    /// A job over the recorded waits, cancelled when the test ends.
    func makeJob(startRetryInterval: Duration? = nil) -> ScanJob {
        let job = sleeps.job(startRetryInterval: startRetryInterval)
        made.append(job)
        return job
    }

    /// A job started against a server that never answers a read, held once it has read unreachable.
    func startUnreachableJob() async -> ScanJob {
        server.onRead = { _ in ScanServer.serverError }
        sleeps.holdAt = 6
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the scan never read unreachable") { job.state == .unreachable }
        return job
    }

    /// A job started against a server that answers its first read with a finished scan.
    func startCompletedJob() async -> ScanJob {
        server.onRead = { _ in ScanServer.completed }
        let job = makeJob()
        job.start(client: .stubbed())
        await waitUntil(message: "the scan never completed") { job.state == .completed }
        return job
    }

    func event(job: String?, progress: Double, finished: Bool = false, failed: Bool = false) -> SSEManager.ScanEvent {
        SSEManager.ScanEvent(jobId: job, progress: progress, finished: finished, failed: failed)
    }
}

extension XCTestCase {
    /// Waits until the job's task has gone idle inside wait number `count`.
    @MainActor
    func waitForSleeps(_ sleeps: RecordedSleeps, _ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil(message: "the job never reached wait \(count)", file: file, line: line) {
            sleeps.requested.count >= count
        }
    }
}
