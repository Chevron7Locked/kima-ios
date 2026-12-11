import Foundation
import Observation

/// One library scan as the server runs it, followed from start to end (GLOSSARY: scan job). It owns
/// the rules web keeps in `useScanStatus`, for every screen that shows a scan:
/// - starting the scan, and retrying the start while the server is not answering (`startRetryInterval`);
/// - polling the status every `pollInterval`;
/// - the end states: completed, failed, and a 404 (the scan has ended: `LibraryScanStatus.ended`);
/// - *unreachable*: after `failedReadsBeforeUnreachable` failed reads in a row the outcome is unknown,
///   so the job says so and keeps reading every `unreachableInterval` with no cap; a later answer is
///   taken as the status. A read that began before the job changed (a new start, a cancel, a live event
///   that ended it) is dropped, because each of those cancels the task that made it: it can never count
///   as a failure of the new one.
/// Live scan events (`apply`) move the state at once, where a screen has a live connection to feed them;
/// with none, polling alone ends the job. The client is the one the screen hands in.
@MainActor
@Observable
final class ScanJob {
    enum State: Equatable {
        case idle
        /// The start request is in flight.
        case starting
        /// The start failed because the server is not answering; it is asked again.
        case waitingToStart
        case running(progress: Double)
        case completed
        /// The server reported the scan failed.
        case failed
        /// The server refused the start (or the screen does not retry it): no scan began.
        case startFailed
        /// Too many reads in a row failed: the scan may be running or done. Not an outcome.
        case unreachable
    }

    static let failedReadsBeforeUnreachable = 6

    private(set) var state: State = .idle
    private var task: Task<Void, Never>?
    /// The job being followed; events for another job are ignored while it is set.
    private var jobId: String?
    private var failedReads = 0
    private let pollInterval: Duration
    private let unreachableInterval: Duration
    /// Nil: a failed start is final (More's row). Set: a start that failed for a reason worth
    /// retrying is asked again after this long (the first-run screen).
    private let startRetryInterval: Duration?
    private let sleep: @MainActor (Duration) async -> Void

    init(pollInterval: Duration = .seconds(2),
         unreachableInterval: Duration = .seconds(10),
         startRetryInterval: Duration? = nil,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.pollInterval = pollInterval
        self.unreachableInterval = unreachableInterval
        self.startRetryInterval = startRetryInterval
        self.sleep = sleep
    }

    /// A scan that has not ended and is not lost: what a screen calls "syncing". Unreachable is not.
    var isRunning: Bool {
        switch state {
        case .starting, .waitingToStart, .running: return true
        default: return false
        }
    }

    /// Starts a scan and follows it. Does nothing while one is running; from unreachable it starts anew.
    func start(client: KimaAPIClient) {
        guard !isRunning else { return }
        task?.cancel()
        changeJob()
        state = .starting
        let sleep = self.sleep
        // Holds the job weakly between polls so a closed screen is not kept alive by its own scan
        // (the start's retry loop holds it, up to one retry wait, until `cancel()`).
        task = Task { [weak self] in
            guard let jobId = await self?.begin(client) else { return }
            while !Task.isCancelled {
                guard let interval = await self?.poll(client, jobId) else { return }
                await sleep(interval)
            }
        }
    }

    /// Applies a live scan event. A finished scan ends the polling too.
    func apply(_ event: SSEManager.ScanEvent) {
        if let jobId, let eventJob = event.jobId, eventJob != jobId { return }
        if event.finished {
            end(event.failed ? .failed : .completed)
        } else if state != .starting, state != .waitingToStart {
            state = .running(progress: event.progress)
        }
    }

    /// Stops following (the scan itself keeps running on the server). Called when the screen goes away.
    func cancel() {
        task?.cancel()
        task = nil
        changeJob()
        switch state {
        case .starting, .waitingToStart, .running, .unreachable: state = .idle
        default: break
        }
    }

    // MARK: - Following

    /// Starts the scan, retrying while the server is not answering. The job id, or nil when it is over.
    private func begin(_ client: KimaAPIClient) async -> String? {
        while true {
            let started: Result<String, Error>
            do { started = .success(try await client.libraryScan().jobId) } catch { started = .failure(error) }
            guard isCurrent else { return nil }
            switch started {
            case .success(let id):
                jobId = id
                state = .running(progress: 0)
                return id
            case .failure(let error):
                guard let retry = startRetryInterval, Self.worthRetrying(error) else {
                    state = .startFailed
                    return nil
                }
                state = .waitingToStart
                await sleep(retry)
                guard isCurrent else { return nil }
            }
        }
    }

    /// One status read, applied. The wait before the next read, or nil when polling is over.
    private func poll(_ client: KimaAPIClient, _ jobId: String) async -> Duration? {
        let read: Result<LibraryScanStatus, Error>
        do { read = .success(try await client.libraryScanStatus(jobId: jobId)) } catch { read = .failure(error) }
        guard isCurrent else { return nil }
        switch read {
        case .success(let status):
            failedReads = 0
            switch status.status {
            case "completed": end(.completed); return nil
            case "failed": end(.failed); return nil
            default: state = .running(progress: status.progress ?? 0)
            }
        case .failure:
            failedReads += 1
            if failedReads >= Self.failedReadsBeforeUnreachable { state = .unreachable }
        }
        return state == .unreachable ? unreachableInterval : pollInterval
    }

    private func end(_ outcome: State) {
        task?.cancel()
        task = nil
        changeJob()
        state = outcome
    }

    /// A new start, a cancel or an end: the job being followed is no longer the one counted.
    private func changeJob() {
        jobId = nil
        failedReads = 0
    }

    /// False once the job changed: every change cancels the task that was following the old job, so a
    /// step of that task that finishes late finds itself cancelled and is dropped.
    private var isCurrent: Bool { !Task.isCancelled }

    /// Web `worthRetrying`: no answer (no status), or one the server may not give again. A refusal it
    /// will give again (any other 4xx) is final.
    private static func worthRetrying(_ error: Error) -> Bool {
        guard let api = error as? APIError else { return true }
        switch api {
        case .network, .decoding: return true
        case .http(let status, _): return status >= 500 || status == 408 || status == 429
        default: return false
        }
    }
}
