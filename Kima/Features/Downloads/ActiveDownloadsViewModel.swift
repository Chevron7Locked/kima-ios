import Foundation
import Observation

// Refresh: SSE downloadTick drives updates; a 30-second poll is the safety net (startPolling).
// Task lifecycle: pollTask is cancelled in stopPolling(), called from the view's onDisappear.

@MainActor
@Observable
final class ActiveDownloadsViewModel {

    // MARK: - Published state

    private let activePage = PageLoad<[DownloadJob]>(noun: "downloads")
    private let failedPage = PageLoad<[FailedAlbum]>(noun: "failed downloads")

    var downloads: [DownloadJob] { activePage.value ?? [] }
    var failedAlbums: [FailedAlbum] { failedPage.value ?? [] }

    /// Nothing is shown and a list is loading: the page's spinner.
    var isLoading: Bool {
        guard downloads.isEmpty, failedAlbums.isEmpty else { return false }
        if case .loading = activePage.phase { return true }
        if case .loading = failedPage.phase { return true }
        return false
    }

    /// Nothing is shown and a list failed: its message, the active list's first. A list with rows shown keeps
    /// them when a reload fails, so a failure never replaces rows.
    var error: String? {
        guard downloads.isEmpty, failedAlbums.isEmpty else { return nil }
        if case .failed(let message) = activePage.phase { return message }
        if case .failed(let message) = failedPage.phase { return message }
        return nil
    }

    /// IDs of jobs whose cancel button was tapped; drives per-row spinner.
    var cancellingIds: Set<String> = []
    /// IDs of failed entries being dismissed.
    var dismissingIds: Set<String> = []

    // MARK: - Internals

    @ObservationIgnored
    private var pollTask: Task<Void, Never>?

    // MARK: - Polling lifecycle

    /// Begin a 30-second reconciliation poll. SSE `downloadTick` already refreshes on every server change, so the
    /// poll is only a safety net for gaps (missed SSE events, foreground resume).
    /// Call from `.task {}` so SwiftUI cancels it on disappear.
    func startPolling(client: KimaAPIClient) {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                await self?.fetch(client: client, showSpinner: false)
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - Load

    /// Initial load (shows the full-screen spinner on first fetch).
    func initialLoad(client: KimaAPIClient) async {
        await fetch(client: client, showSpinner: true)
    }

    private func fetch(client: KimaAPIClient, showSpinner: Bool) async {
        // Run both requests concurrently, but reconcile each list independently — a
        // failure in one must NOT discard the other's results.
        async let activeOutcome = activePage.load { try await client.getActiveDownloads() }
        async let failedOutcome = failedPage.load { try await client.getFailedDownloads() }
        _ = await (activeOutcome, failedOutcome)
    }

    // MARK: - Cancel actions

    /// DELETE /api/downloads/:id — cancels a single job, then re-reads the active list. A 200 is not
    /// proof the row is gone: when Lidarr still holds the album the server answers `deleted:false`,
    /// keeps the row, and drops it once Lidarr lets go (web parity: refetch after the delete).
    func cancelDownload(id: String, client: KimaAPIClient, toast: ToastCenter) async {
        guard !cancellingIds.contains(id) else { return }
        cancellingIds.insert(id)
        defer { cancellingIds.remove(id) }
        do {
            try await client.deleteDownload(id: id)
        } catch {
            toast.show("couldn't cancel the download", style: .error)
        }
        // Success or failure, the server decides: a held row stays, a failed cancel's state is uncertain.
        await fetch(client: client, showSpinner: false)
    }

    /// Cancels every active download in parallel, then re-reads the active list: a row Lidarr
    /// still holds stays, and comes off once Lidarr lets go.
    func cancelAll(client: KimaAPIClient, toast: ToastCenter) async {
        // Capture the exact set being cancelled up front so it can't drift if the poll
        // loop mutates `downloads` mid-operation.
        let ids = Set(downloads.map { $0.id })
        guard !ids.isEmpty else { return }
        cancellingIds.formUnion(ids)
        defer { cancellingIds.subtract(ids) }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for id in ids {
                    group.addTask { try await client.deleteDownload(id: id) }
                }
                try await group.waitForAll()
            }
        } catch {
            toast.show("couldn't cancel some downloads", style: .error)
        }
        // Success or partial failure, the server decides which rows remain.
        await fetch(client: client, showSpinner: false)
    }

    // MARK: - Dismiss failed

    /// DELETE /api/downloads/failed/:id — removes a failed-album notification.
    func dismissFailed(id: String, client: KimaAPIClient, toast: ToastCenter) async {
        guard !dismissingIds.contains(id) else { return }
        dismissingIds.insert(id)
        defer { dismissingIds.remove(id) }
        do {
            try await client.deleteFailedDownload(id: id)
            failedPage.edit { $0.removeAll { $0.id == id } }
        } catch {
            toast.show("couldn't remove it. try again.", style: .error)
        }
    }
}
