import Foundation

/// The history and imports tabs' fetches and clears. The sections render the pages and forward taps here.
extension ActivityStore {
    /// Loads or reloads the download history. A failed reload keeps the list shown and says nothing, as the tab
    /// always did; a failed first load shows the tab's error line.
    func loadHistory(client: KimaAPIClient) async {
        await historyPage.load { try await client.getDownloadHistory() }
    }

    /// Loads or reloads the import jobs, with the same failure rules as `loadHistory`.
    func loadImports(client: KimaAPIClient) async {
        await importsPage.load { try await client.getUserImports() }
    }

    /// Removes one history row at once, then asks the server. When the server says no the row comes back at its
    /// old place with a toast, unless a reload put it back first (the list is read again after the await, so the
    /// rows are checked then, not trusted from before).
    func clearHistoryItem(id: String, client: KimaAPIClient, toast: ToastCenter) async {
        guard let idx = history.firstIndex(where: { $0.id == id }) else { return }
        var removed: DownloadHistoryItem?
        historyPage.edit { removed = $0.remove(at: idx) }
        let ok = (try? await client.clearDownloadHistoryItem(id: id)) ?? false
        if !ok, let removed {
            historyPage.edit { rows in
                if !rows.contains(where: { $0.id == removed.id }) { rows.insert(removed, at: min(idx, rows.count)) }
            }
            toast.show("couldn't remove it. try again.", style: .error)
        }
    }

    /// Empties the history at once, then asks the server. When the server says no every row comes back with a toast,
    /// unless a reload already filled the list again (it is fresher than what was captured).
    func clearAllHistory(client: KimaAPIClient, toast: ToastCenter) async {
        let previous = history
        historyPage.edit { $0 = [] }
        let ok = (try? await client.clearAllDownloadHistory()) ?? false
        if !ok {
            historyPage.edit { if $0.isEmpty { $0 = previous } }
            toast.show("couldn't clear history. try again.", style: .error)
        }
    }

    /// Cancels an import, then reads the list again whether or not the cancel went through. A cancel the server
    /// refuses or that never arrives says so with a toast; the import just keeps going.
    func cancelImport(id: String, client: KimaAPIClient, toast: ToastCenter) async {
        let ok = (try? await client.cancelImport(id: id)) ?? false
        if !ok { toast.show("couldn't cancel the import. try again.", style: .error) }
        await loadImports(client: client)
    }
}
