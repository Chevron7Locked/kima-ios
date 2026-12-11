import Foundation

/// Where tapping an alert goes in the app. Mirrors the web tray's `getLink` (NotificationsTab.tsx): the
/// server's `metadata.href` first, then the playlist, album and artist ids. The web follows any path; the app
/// follows the ones it has a screen for, and an href it cannot open falls through to the ids, then to no link.
enum NotificationDestination: Equatable {
    /// A screen pushed in the Library tab's stack (the shared `LibraryRoute` seam).
    case library(LibraryRoute)
    /// The import sheet, raised at the shell.
    case importPlaylist

    init?(_ notification: KimaNotification) {
        guard let meta = notification.metadata else { return nil }
        if let href = meta.href, let destination = NotificationDestination(href: href) {
            self = destination
        } else if let id = meta.playlistId {
            self = .library(.playlistDetail(id: id))
        } else if let id = meta.albumId {
            self = .library(.album(id: id))
        } else if let id = meta.artistId {
            self = .library(.artist(id: id))
        } else {
            return nil
        }
    }

    /// A web path the server sends (`/discover`, `/playlist/<id>`, `/playlists`, `/import/playlist`) or the web's
    /// own `/album/<id>` and `/artist/<id>`. The fragment and query are dropped; an id is percent-decoded, as the
    /// web encodes it. Anything else, the server's `/settings/...` notices included, is nil.
    init?(href: String) {
        guard href.hasPrefix("/"), !href.hasPrefix("//") else { return nil }
        let path = href.prefix { $0 != "#" && $0 != "?" }
        let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch segments {
        case ["discover"]:
            self = .library(.discover)
        case ["playlists"]:
            self = .library(.playlists)
        case ["import", "playlist"]:
            self = .importPlaylist
        case let pair where pair.count == 2 && !pair[1].isEmpty:
            let (kind, rawId) = (pair[0], pair[1])
            guard let id = rawId.removingPercentEncoding, !id.isEmpty else { return nil }
            switch kind {
            case "playlist": self = .library(.playlistDetail(id: id))
            case "album":    self = .library(.album(id: id))
            case "artist":   self = .library(.artist(id: id))
            default:         return nil
            }
        default:
            return nil
        }
    }
}
