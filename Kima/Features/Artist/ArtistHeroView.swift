import SwiftUI

/// Artist hero: the photo edge to edge, the name and facts over its fade, the action bar under it.
struct ArtistHeroView: View {
    let artist: Artist
    let source: ArtistSource
    let albums: [Album]
    let isLoadingAction: Bool
    let onPlayAll: () -> Void
    let onShuffle: () -> Void
    let onRadio: (() -> Void)?       // nil → button hidden (discovery artists)
    let onDownloadAll: () -> Void
    /// Opens the metadata editor from the action row's menu; nil for artists not in the library.
    var onEdit: (() -> Void)? = nil
    /// Top safe-area inset: the photo runs under the status bar; the name never does.
    var topSafeInset: CGFloat = 0

    @Environment(AppEnvironment.self) private var env
    @Environment(PlaybackController.self) private var player
    @Environment(ToastCenter.self) private var toast

    @State private var showCoverViewer = false
    @State private var confirmingDownload = false

    private var coverId: String? { Self.coverId(for: artist) }

    /// The artist's own photo if it has one, else the library's.
    static func coverId(for artist: Artist) -> String? { artist.userHeroUrl ?? artist.coverArt ?? artist.image }
    private var ownedAlbums: [Album] { albums.filter { $0.owned == true } }

    var body: some View {
        hero
            .task { await env.acquire.refresh(client: env.client) }
    }

    private var hero: some View {
        // The photo edge to edge, the name over its fade; the page lays the photo's colours behind it (kimaCoverRoom).
        KimaBleedHero(topInset: topSafeInset, onArtTap: { showCoverViewer = true }) {
            CoverArtImage(coverId: coverId, size: 1024, cornerRadius: 0, fillsContainer: true, heroPlaceholder: true)
        } info: {
            // The name is the screen's one hero name.
            HStack(alignment: .firstTextBaseline, spacing: KimaSpacing.sm) {
                KimaBleedHeroTitle(text: artist.effectiveName)
                if artist.hasUserOverrides == true {
                    KimaTag(text: "edited", tone: .strong)
                }
            }
            KimaBleedHeroMeta(parts: metadataParts)
        } actions: {
            actionBar
        }
        .padding(.bottom, KimaSpacing.md)
        // Tap the photo → open it full-screen (owned bool; presenter dismisses via onClose).
        .fullScreenCover(isPresented: $showCoverViewer) {
            CoverImageViewer(
                coverId: coverId,
                size: 1024,
                title: artist.effectiveName,
                subtitle: "artist",
                onClose: { showCoverViewer = false }
            )
            .appEnvironment(env, toast)
        }
    }

    /// Listeners · album count · owned count.
    private var metadataParts: [String] {
        var parts: [String] = []
        if let listeners = artist.listeners, listeners > 0 {
            parts.append(listeners.abbreviatedCount + " listeners")
        }
        if !albums.isEmpty {
            parts.append("\(albums.count) album\(albums.count == 1 ? "" : "s")")
            if !ownedAlbums.isEmpty { parts.append("\(ownedAlbums.count) owned") }
        }
        return parts
    }

    // MARK: - Action bar

    private var actionBar: some View {
        HStack(spacing: KimaSpacing.md) {
            let hasOwned = !ownedAlbums.isEmpty

            // Play / Pause — the view's one amber control, a flat disc. The glyph keys on
            // audible; the tap hands this page's membership rule and its play-all action to the
            // controller's one dispatch (ADR 0001): resume/pause while this artist holds the
            // player, fetch a fresh queue only when it doesn't.
            KimaHeroPlayButton(isAudible: artistIsAudible, label: "play all") {
                player.handleHeroTap(owns: isThisArtist, start: onPlayAll)
            }
            .disabled(!hasOwned && source == .library)
            .opacity((!hasOwned && source == .library) ? 0.4 : 1)

            // Shuffle and radio: quiet labeled pills, so the amber play stays the one loud control.
            if hasOwned {
                KimaActionPill(title: "shuffle", systemImage: "shuffle", action: onShuffle)
            }

            // Radio — library artists only
            if let onRadio {
                KimaActionPill(title: "radio", systemImage: "dot.radiowaves.left.and.right", action: onRadio)
            }

            // Play all / shuffle / radio fetch the artist's tracks first.
            if isLoadingAction {
                ProgressView().tint(KimaColor.brand)
            }

            Spacer(minLength: 0)

            moreMenu
        }
        // On the whole row rather than the menu, so the iPad popover has a stable anchor.
        .confirmationDialog(downloadTitle(count: availableCount), isPresented: $confirmingDownload,
                            titleVisibility: .visible) {
            Button(availableCount > 0 ? "download \(albumCount(availableCount))" : "download all",
                   action: onDownloadAll)
            Button("cancel", role: .cancel) {}
        } message: {
            Text("your server downloads every album by \(artist.effectiveName.lowercased()) you don't have yet.")
        }
    }

    /// Albums by this artist not in the library yet.
    private var availableCount: Int { albums.filter { $0.owned != true }.count }

    /// Download all and edit: rare actions, one tap away. Download all asks first.
    @ViewBuilder
    private var moreMenu: some View {
        // Download All — discovery artists or when there are available albums
        let showDownload = env.acquire.canAcquire && (source == .discovery || availableCount > 0)
        if showDownload || onEdit != nil {
            KimaMoreMenu(label: "artist actions") {
                if showDownload {
                    Button("download all", systemImage: "arrow.down.circle") { confirmingDownload = true }
                }
                if let onEdit {
                    Button("edit details", systemImage: "pencil", action: onEdit)
                }
            }
        }
    }

    private func albumCount(_ n: Int) -> String { "\(n) album\(n == 1 ? "" : "s")" }

    private func downloadTitle(count: Int) -> String {
        count > 0 ? "download \(albumCount(count))?" : "download all albums?"
    }

    /// The page's own membership rule, handed to the controller for both questions: this
    /// artist's tracks — id first, name as fallback (some lists credit only the name).
    private func isThisArtist(_ track: Track) -> Bool {
        track.artist?.id == artist.id || track.artist?.name == artist.name
    }

    /// Whether this artist's sound is what plays — the light (ADR 0001).
    private var artistIsAudible: Bool { player.isAudible(where: isThisArtist) }
}
