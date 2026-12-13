import SwiftUI

// Disc-grouped track list with owned + missing tracks interleaved, play counts, preview tap.

// MARK: - Track list

struct AlbumTrackListView: View {
    let album: Album
    let isOwned: Bool
    let vm: AlbumDetailViewModel
    /// Optional callback invoked when the user chooses "Edit Metadata" from a track's context menu.
    /// Nil → context menu item is omitted. Only passed for owned-album tracks.
    var onEditTrack: ((Track) -> Void)? = nil

    @Environment(AppEnvironment.self) private var env
    @Environment(PlaybackController.self) private var player
    @Environment(ToastCenter.self) private var toast

    // Read from ViewModel caches rather than recomputing on every body render.
    // They are built with the album in the load's fetch step (`AlbumPage`) — once per load, not per frame.
    private var sections: [AlbumDetailViewModel.DiscSection] { vm.cachedSections }
    // Flat owned queue — used to determine startIndex when tapping a track.
    private var ownedQueue: [Track] { vm.cachedOwnedQueue }

    var body: some View {
        let multiDisc = sections.count > 1
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections) { section in
                if multiDisc {
                    AlbumDiscHeader(discNumber: section.id, subtitle: section.subtitle)
                }
                ForEach(Array(section.tracks.enumerated()), id: \.element.id) { idx, track in
                    trackRow(track: track, indexInSection: idx)
                        .padding(.horizontal, KimaSpacing.lg)
                    // Hairline between rows, inset to the gutter; none after the last row.
                    if idx < section.tracks.count - 1 {
                        KimaHairline()
                            .padding(.horizontal, KimaSpacing.lg)
                    }
                }
            }
        }
    }

    // MARK: - Row builder

    @ViewBuilder
    private func trackRow(track: Track, indexInSection: Int) -> some View {
        let isMissing = track.isMissing ?? false
        // Preview applies to missing tracks, or all tracks when the album is unowned (the rule
        // lives in the row-tap dispatch, `RowTapRule.album`).
        let rule = RowTapRule.album(isMissing: isMissing, albumIsOwned: isOwned)
        let needsPreview = rule.previews
        let displayNo = track.displayTrackNo ?? track.trackNumber ?? track.trackNo ?? (indexInSection + 1)
        let nowPlaying: RowDisplayState = isMissing ? .none : player.displayState(of: track.id)
        let isPreviewing = vm.preview.previewingId == track.id

        AlbumTrackRow(
            track: track,
            trackNumber: displayNo,
            isMissing: isMissing,
            needsPreview: needsPreview,
            nowPlaying: nowPlaying,
            isPreviewing: isPreviewing
        ) {
            player.handleRowTap(rule, trackId: track.id, play: {
                let start = ownedQueue.firstIndex(where: { $0.id == track.id }) ?? 0
                if !ownedQueue.isEmpty {
                    player.play(tracks: ownedQueue, startAt: start, shuffle: false)
                }
            }, preview: {
                Task {
                    await vm.preview.toggle(id: track.id, mainPlayer: player) {
                        // A missing/unowned row has no raw link to fall back on: no answer, no clip.
                        await env.stream.previewURL(artistName: album.artist?.name ?? "",
                                                    trackTitle: track.effectiveTitle).url
                    }
                }
            })
        }
        .contextMenu {
            // Owned, real (non-missing) tracks only — discovery/missing rows have no library
            // track id and cannot be queued or added to a playlist.
            if !needsPreview {
                TrackQueueMenuItems(track: track, player: player, playlistPicker: env.playlistPicker, toast: toast)
            }
            if !isMissing, let onEditTrack {
                Button {
                    onEditTrack(track)
                } label: {
                    Label("edit metadata", systemImage: "pencil")
                }
            }
        }
    }
}

// MARK: - Disc header

private struct AlbumDiscHeader: View {
    let discNumber: Int
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: KimaSpacing.xs) {
            Text(subtitle.map { "disc \(discNumber): \($0)" } ?? "disc \(discNumber)")
                .font(KimaType.meta)
                .foregroundStyle(KimaColor.textMuted)
                .tracking(0.1)
                .padding(.top, KimaSpacing.lg)
                .padding(.bottom, KimaSpacing.xs)
            KimaHairline()
        }
        .padding(.horizontal, KimaSpacing.lg)
    }
}

// MARK: - Track row

private struct AlbumTrackRow: View {
    let track: Track
    let trackNumber: Int
    let isMissing: Bool
    let needsPreview: Bool
    let nowPlaying: RowDisplayState
    let isPreviewing: Bool

    @Environment(AppEnvironment.self) private var env
    /// On a cover's page the playing row takes the cover's colour, not the mood accent.
    @Environment(\.kimaRoom) private var room
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            TrackRow(number: "\(trackNumber)", title: track.effectiveTitle,
                     subtitle: isMissing ? nil : track.artist?.name,
                     duration: (!isMissing || track.duration > 0) ? track.duration.durationFormatted : nil,
                     nowPlaying: nowPlaying,
                     highlight: room?.ink ?? env.accent.color, isMissing: isMissing) {
                if let count = track.playCount ?? track.userPlayCount, count > 0, !isMissing {
                    KimaTag(text: "\(count)")
                }
                if needsPreview { previewBadge }
            }
        }
        .buttonStyle(.kimaRow)
        .accessibilityIdentifier(isMissing ? "album-track-missing" : "album-track")
        .modifier(TrackDragModifier(track: track, enabled: !needsPreview))
    }

    private var previewBadge: some View {
        PreviewBadge(isActive: isPreviewing, activeColor: env.accent.color)
    }
}
