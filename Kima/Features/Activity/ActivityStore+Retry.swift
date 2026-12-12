import Foundation

extension ActivityStore {
    /// Retries a failed history row (web `HistoryTab.handleRetry`). The row goes only when the retry started. A retry
    /// that did not says why in the server's own sentence, and when it made a replacement job that failed, the
    /// history is fetched again so the replacement takes the failed row's place.
    func retry(id: String, client: KimaAPIClient, toast: ToastCenter) async {
        let reply: DownloadRetryReply?
        let message: String
        do {
            let answer = try await client.retryDownload(id: id)
            if answer.started, let notice = answer.nothingFetched {
                // Only "queued by another user" keeps the row: that download may still fail (web HistoryTab).
                if notice != .alreadyQueued { historyPage.edit { $0.removeAll { $0.id == id } } }
                toast.show(notice.message, style: .info)
                return
            }
            guard !answer.started else {
                historyPage.edit { $0.removeAll { $0.id == id } }
                toast.show("download restarted", style: .success)
                return
            }
            reply = answer
            message = Self.retryFailureMessage(answer)
        } catch {
            if case APIError.http(_, let body) = error { reply = DownloadRetryReply(failureBody: body) } else { reply = nil }
            message = AcquirePermission.failureMessage(error, fallback: Self.retryFailureMessage(reply))
        }
        toast.show(message, style: .error)
        if reply?.newJobId != nil, let fresh = try? await client.getDownloadHistory() {
            historyPage.show(fresh)
        }
    }

    /// The server's sentence, lowercased, or the plain fallback when the reply has none.
    private static func retryFailureMessage(_ reply: DownloadRetryReply?) -> String {
        let sentence = reply?.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return sentence.isEmpty ? "couldn't retry. try again." : sentence.lowercased()
    }
}
