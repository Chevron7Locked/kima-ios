import Foundation
import Observation

/// What the activity sheet keeps between opens: the selected tab and the history and import lists, each loaded
/// through `PageLoad` (the loads and clears are in `ActivityStore+Loads.swift`). Lives on `AppEnvironment` because
/// the sheet's views are rebuilt every time it opens, so a list shown last time is still there to keep when a
/// reload fails.
///
/// Observation: the store's own observed property is `selectedTab`; each list is a page whose `phase` is observed,
/// so a load re-fires only the tab body that reads that page, and a tab switch re-fires only the sheet.
@MainActor
@Observable
final class ActivityStore {
    var selectedTab: ActivityTab = .notifications

    let historyPage = PageLoad<[DownloadHistoryItem]>(
        noun: "download history", failureMessage: { _ in "couldn't load download history" })
    let importsPage = PageLoad<[ImportJob]>(
        noun: "imports", failureMessage: { _ in "couldn't load imports" })

    /// `history` and `imports` start the lists already shown (a test); the app starts empty.
    init(history: [DownloadHistoryItem]? = nil, imports: [ImportJob]? = nil) {
        if let history { historyPage.show(history) }
        if let imports { importsPage.show(imports) }
    }

    /// The history shown, empty while loading or failed.
    var history: [DownloadHistoryItem] { historyPage.value ?? [] }
    /// The import jobs shown, empty while loading or failed.
    var imports: [ImportJob] { importsPage.value ?? [] }
}
