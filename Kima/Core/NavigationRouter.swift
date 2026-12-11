import Foundation

/// The compact-width tabs in tab-bar order. The raw value is what `-kima-tab` takes.
enum AppTab: Int, Hashable {
    case home, library, audiobooks, podcasts, more
}

/// Cross-tab navigation coordinator for notification deep-links. Held on AppEnvironment,
/// so any view can request navigation via `env.router`. Kept deliberately small: the deep-link
/// targets are the Library tab's routes (playlist/album/artist/discover) and the import sheet,
/// matching the web NotificationsTab getLink contract.
@MainActor
@Observable
final class NavigationRouter {
    /// Bound to AppShellView's TabView selection.
    var selectedTab: AppTab = .home
    /// One-shot "open the stats page" request (whats-new gate go-to-target →
    /// More tab, at the false-starts section).
    /// The More tab consumes it by presenting stats and clearing the flag.
    var statsRequest = false
    /// The hour-drill cell the stats clock asked to open. AppShellView presents it, not StatsView: a `.sheet`
    /// presented from inside a tab's NavigationStack publishes no accessibility elements, so the sheet and the
    /// page behind it vanish from the accessibility tree. Cleared when the sheet dismisses.
    var hourDrill: HourDrill?
    /// Requests the app-root vibe map. AppShellView presents it, not MoreView: a `.fullScreenCover` presented
    /// from inside a tab's NavigationStack publishes no accessibility elements, so VoiceOver gets nothing from
    /// the map. Same presentation-host defect as the hour drill sheet and the audit confirm.
    var showVibeMap = false
    /// Requests the quick issue-report sheet (More tab's "report a problem"). AppShellView presents it, for the
    /// same reason as the vibe map.
    var showIssueReporter = false
    /// Requests the import sheet (a notification's `/import/playlist`). AppShellView presents it, for the same
    /// reason as the issue reporter.
    var showImport = false
    /// A pending false-starts audit confirmation, presented by AppShellView
    /// (see StatsConfirm — dialogs from inside a tab publish no AX elements).
    var statsConfirm: StatsConfirm?
    /// Companion to statsRequest for the #false-starts anchor (whats-new gate
    /// only — a bare deep link opens stats at the top, web parity).
    var statsScrollToAudit = false

    /// A Library route awaiting consumption by LibraryView. Set by `open`, cleared by LibraryView
    /// once appended to its NavigationStack. (Per-tab typed paths can't share one route type, so
    /// we publish the tab-appropriate route and let that tab consume it.)
    var pendingLibraryRoute: LibraryRoute?

    /// Pushed-screen count per tab. Each tab root publishes its NavigationStack
    /// depth here (see `View.publishesNavDepth`). The floating activity bell is a ROOT-level
    /// affordance: it shows only when the active tab is at its root, so it never covers a pushed
    /// detail screen's native trailing toolbar (e.g. the album/artist edit button).
    var navDepthByTab: [AppTab: Int] = [:]

    /// True when the currently-selected tab is at its NavigationStack root (nothing pushed).
    var activeTabAtRoot: Bool { (navDepthByTab[selectedTab] ?? 0) == 0 }

    /// Resolve a notification to a destination (`NotificationDestination`, web `getLink` parity) and navigate.
    /// A notification with no destination does nothing.
    func open(_ notification: KimaNotification) {
        switch NotificationDestination(notification) {
        case .library(let route):
            selectedTab = .library          // hosts album/artist/playlist/discover
            pendingLibraryRoute = route
        case .importPlaylist:
            showImport = true               // the shell raises it once the activity sheet has gone (onDismiss)
        case nil:
            break
        }
    }
}
