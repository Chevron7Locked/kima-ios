import SwiftUI
import UIKit

// MARK: - PlayerTransportControls

/// All playback controls below the seek bar: transport row (Shuffle, Previous, Play/Pause,
/// Next, Repeat), skip row (30 s back/forward), and a secondary cluster (SleepTimer, Lyrics,
/// Vibe in a triangle; a flat row when vibe embeddings are unavailable). Active shuffle/repeat
/// use amber, an intentional divergence from the web's purple.
struct PlayerTransportControls: View {

    @Environment(PlaybackController.self) private var player
    @Environment(AppEnvironment.self) private var env

    @Binding var showLyrics: Bool
    let sleepTimer: SleepTimerModel

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            transportRow

            // ±30s skip is a long-form (audiobook/podcast) control — for music, prev/next +
            // the scrubber cover it. Restored contextually for long-form; hidden for music.
            secondaryCluster
                .padding(.top, KimaSpacing.lg)
        }
    }

    // MARK: - Transport row

    private var transportRow: some View {
        HStack(alignment: .center, spacing: 0) {
            // for audiobooks, shuffle + next/prev are disabled.
            if player.currentItem.isAudiobook {
                audiobookTransportRow
            } else {
                musicTransportRow
            }
        }
    }

    /// Music transport: Shuffle · Prev · Play · Next · Repeat
    private var musicTransportRow: some View {
        HStack(alignment: .center, spacing: 0) {
            // Shuffle — amber when active
            Button { player.toggleShuffle() } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(player.isShuffle ? env.accent.color : KimaColor.textMuted)
                    .opacity(player.queuePlaysInOrder ? 0.35 : 1)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(player.queuePlaysInOrder)
            .accessibilityLabel(player.isVibeQueue ? "a vibe queue plays in order"
                                : player.queuePlaysInOrder ? "this station plays in order"
                                : (player.isShuffle ? "shuffle on" : "shuffle off"))

            // Previous — greyed out at the top of a non-repeating queue, where the app
            // has nowhere to go back to. Un-greys 3 s in, when it means "restart this track".
            transportSkipButton(systemName: "backward.fill",
                                enabled: player.canGoPrevious,
                                label: "previous", action: player.previous)

            // Play / Pause
            playPauseButton

            // Next — greyed out on the last track of a non-repeating queue, where the app
            // has nowhere to go forward to. Any repeat mode gives it a wrap, so it lights up.
            transportSkipButton(systemName: "forward.fill",
                                enabled: player.canGoNext,
                                label: "next", action: player.next)

            // Repeat
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode.systemImage)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(
                        player.repeatMode == .off ? KimaColor.textMuted : env.accent.color
                    )
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("repeat: \(player.repeatMode.rawValue)")
        }
    }

    /// The transport's prev/next hunk, spelled once: a 26pt glyph across a 48pt column,
    /// greyed by `enabled` (the gating prose lives at each call site).
    private func transportSkipButton(systemName: String, enabled: Bool, label: String,
                                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(KimaColor.textPrimary)
                .kimaDisabled()
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    /// Audiobook transport: [spacer] · Play/Pause · [spacer]
    /// Shuffle and next/previous are disabled for audiobooks.
    private var audiobookTransportRow: some View {
        HStack(alignment: .center, spacing: 0) {
            Spacer()
            playPauseButton
            Spacer()
        }
    }

    private var playPauseButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            player.togglePlayPause()
        } label: {
            playPauseCircle.frame(width: 72, height: 72)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(displayValue.accessibilityLabel)
        .accessibilityValue(displayValue.accessibilityValue)
    }

    // MARK: - Play/Pause circle

    /// The one derived display value the mini bar shares (ADR 0001): this circle renders it and
    /// reads no engine mirror directly.
    private var displayValue: PlaybackController.TransportDisplayState { player.transportDisplayState }

    @ViewBuilder
    private var playPauseCircle: some View {
        ZStack {
            // The mini player's tinted-glass disc, scaled up with a little more of the song's colour.
            // A fetch: a spinner in a faint ring, unmistakably not the playing state.
            NowPlayingDisc(tint: playButtonTint, wash: displayValue == .waiting ? 0.10 : 0.30)

            if let image = displayValue.systemImage {
                Image(systemName: image)
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(KimaColor.textPrimary)
                    .offset(x: displayValue.opticalNudgeWeight * 2)  // optical nudge × this disc's 28pt glyph scale
            } else {
                ProgressView().controlSize(.large).tint(KimaColor.textPrimary)
            }
        }
    }

    private var playButtonTint: Color {
        if displayValue == .retry { return KimaColor.danger }
        return env.accent.color.opacity(displayValue == .waiting ? 0.35 : 1.0)
    }

    // MARK: - Secondary cluster (labeled "setlist" row)

    /// Below-transport secondary controls. Adapts per content type:
    /// - **Music**: Vibe · Lyrics · Sleep (existing "setlist" cluster).
    /// - **Long-form** (audiobook / podcast): ±30 s skip · Speed · Sleep.
    ///   Shuffle and next/prev are already removed from the transport row for audiobooks.
    @ViewBuilder
    private var secondaryCluster: some View {
        let isLongForm = player.currentItem.isLongForm

        VStack(spacing: KimaSpacing.md) {
            // A faint hairline under the transport, on the column's gutter like every other rule.
            KimaHairline()

            // The tool labels sit in four equal columns under fixed-size icons; past the first accessibility size
            // they truncate to "sle…", so they stop growing there.
            Group {
                if isLongForm {
                    longFormSecondaryCluster
                } else {
                    musicSecondaryCluster
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    /// Music secondary: Vibe · Lyrics · Sleep
    private var musicSecondaryCluster: some View {
        let vibeAvailable = player.vibeEmbeddingsAvailable == true
        let hasTrack = player.currentTrack != nil

        return HStack(spacing: 0) {
            if vibeAvailable && hasTrack {
                PlayerSecondaryButton(
                    icon: "waveform", label: "vibe",
                    active: player.isVibeQueue, loading: player.isVibeLoading
                ) {
                    Task { await player.toggleVibeMode(client: env.client) }
                }
            }
            if hasTrack {
                PlayerSecondaryButton(
                    icon: "music.microphone", label: "lyrics",
                    active: showLyrics
                ) {
                    withAnimation(.easeInOut(duration: 0.20)) { showLyrics.toggle() }
                }
            }
            SleepTimerButton(model: sleepTimer)
                .frame(maxWidth: .infinity)

            AirPlayRoutePicker()
        }
    }

    /// Long-form secondary: back 30 s · forward 30 s · speed · sleep
    private var longFormSecondaryCluster: some View {
        // Four equal columns, the same rhythm as the music row.
        HStack(spacing: 0) {
            LongFormSkipButton(seconds: -30)
            LongFormSkipButton(seconds: 30)

            // Speed picker — amber tint when not 1×
            SpeedPickerButton()
                .frame(maxWidth: .infinity)

            SleepTimerButton(model: sleepTimer)
                .frame(maxWidth: .infinity)
        }
    }
}
