import SwiftUI

// The album page's top: the cover edge to edge, the name over its fade, the action bar under it. The page lays the
// cover's colours behind everything (`kimaCoverRoom`). Action bar lives in AlbumActionBar.swift.

// MARK: - Hero view

struct AlbumHeroView: View {
    let album: Album
    let isOwned: Bool
    let vm: AlbumDetailViewModel
    let onTapArtist: (String) -> Void
    /// Opens the metadata editor from the action row's menu; nil for albums not in the library.
    var onEdit: (() -> Void)? = nil
    /// Top safe-area inset (status bar + nav bar), passed from AlbumDetailView. The cover runs to the true screen top
    /// (the ScrollView ignores the top safe area); the name never runs under the bars.
    var topSafeArea: CGFloat = 0

    @Environment(AppEnvironment.self) private var env
    @Environment(ToastCenter.self) private var toast

    @State private var showCoverViewer = false

    private var coverId: String? { Self.coverId(for: album) }

    /// The album's own cover if it has one, else the library's.
    static func coverId(for album: Album) -> String? { album.userCoverUrl ?? album.coverArt ?? album.coverUrl }

    var body: some View {
        KimaBleedHero(topInset: topSafeArea, onArtTap: { showCoverViewer = true }) {
            CoverArtImage(coverId: coverId, size: 1024, cornerRadius: 0, fillsContainer: true, heroPlaceholder: true)
        } info: {
            titleRow
            artistButton
            metadataText
            genreTag
        } actions: {
            AlbumActionBarView(album: album, isOwned: isOwned, vm: vm, onEdit: onEdit)
        }
        // Tap the cover → open it full-screen (owned bool; presenter dismisses via onClose).
        .fullScreenCover(isPresented: $showCoverViewer) {
            CoverImageViewer(
                coverId: coverId,
                size: 1024,
                title: album.effectiveTitle,
                subtitle: album.artist?.name,
                onClose: { showCoverViewer = false }
            )
            .appEnvironment(env, toast)
        }
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: KimaSpacing.sm) {
            KimaBleedHeroTitle(text: album.effectiveTitle)

            if album.hasUserOverrides == true {
                KimaTag(text: "edited", tone: .strong)
            }
        }
    }

    @ViewBuilder
    private var artistButton: some View {
        if let artist = album.artist {
            Button {
                if let id = artist.id { onTapArtist(id) }
            } label: {
                KimaBleedHeroByline(text: artist.name ?? "")
            }
            .buttonStyle(.plain)
            .disabled(artist.id == nil)
        }
    }

    private var metadataText: some View {
        KimaBleedHeroMeta(parts: metadataParts)
    }

    @ViewBuilder
    private var genreTag: some View {
        if let genre = album.userGenres?.first ?? album.genres?.first ?? album.genre {
            KimaTag(text: genre.lowercased())
                .padding(.top, KimaSpacing.xs)
        }
    }

    // True when the displayed title already holds the year ("Alive 2007"); the metadata line
    // then skips it, so the year shows once.
    private func titleContainsYear(_ year: Int) -> Bool {
        album.effectiveTitle.lowercased().contains(String(year))
    }

    private var metadataParts: [String] {
        var parts: [String] = []
        if let yr = album.displayYear ?? album.year, !titleContainsYear(yr) { parts.append(String(yr)) }
        if let n = album.trackCount ?? album.songCount {
            parts.append("\(n) song\(n == 1 ? "" : "s")")
        }
        if let dur = album.duration, dur > 0 { parts.append(dur.durationFormatted) }
        return parts
    }
}
