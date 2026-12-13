import SwiftUI

// MARK: - AudiobookActionBar

/// Action bar for AudiobookDetailView, the same row as the other detail pages: the amber play/pause disc,
/// mark as finished / listen again beside it, a "•••" menu holding reset progress, and the live progress bar
/// underneath. Reset and mark as finished each toast with an undo. Reads player state from the environment,
/// so it stays live without view model coupling.
struct AudiobookActionBar: View {
    let book: Audiobook
    /// VM ref — @Observable class, body auto-tracks relevant reads.
    let vm: AudiobookDetailViewModel

    @Environment(AppEnvironment.self) private var env
    @Environment(ToastCenter.self) private var toast

    // MARK: Derived state

    /// This book holds the playback session — progress readout and resume dispatch (ADR 0001).
    private var isThisBookLoaded: Bool { env.player.isAudiobookLoaded(book.id) }

    /// This book's sound is audible — display and the pause/resume toggle both key on this,
    /// so the glyph always matches what the tap will do (ADR 0001).
    private var isThisBookAudible: Bool { env.player.isAudible(bookId: book.id) }

    private var storedProgress: AudiobookProgress? { book.progress }
    private var isInProgress: Bool {
        (storedProgress?.progress ?? 0) > 0 && !(storedProgress?.isFinished ?? false)
    }
    private var isFinished: Bool { storedProgress?.isFinished ?? false }

    /// Live fraction (0–1) when this book is in the player; falls back to stored value.
    private var progressFraction: Double {
        if isThisBookLoaded {
            let d = env.player.duration
            return d > 0 ? env.player.currentTime / d : 0
        }
        return vm.storedProgressFraction
    }

    private var currentDisplayTime: Double {
        isThisBookLoaded ? env.player.currentTime : (storedProgress?.currentTime ?? 0)
    }


    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: KimaSpacing.lg) {
            HStack(spacing: KimaSpacing.md) {
                playButton
                secondaryActions
            }
            if isInProgress || isThisBookLoaded { progressStack }
        }
    }

    // MARK: Play / Pause

    private var playButton: some View {
        KimaHeroPlayButton(isAudible: isThisBookAudible, label: playLabel) {
            // The tap hands the book question and its play action to the controller's one
            // dispatch (ADR 0001): resume/pause while this book holds the player, start from
            // its saved place only when it doesn't.
            env.player.handleHeroTap(bookId: book.id) {
                Task { await env.player.playAudiobook(book, client: env.client) }
            }
        }
    }

    private var playLabel: String {
        if isThisBookAudible { return "pause" }
        return isInProgress ? "resume" : "play"
    }

    // MARK: Progress bar + timestamps

    private var progressStack: some View {
        VStack(spacing: KimaSpacing.xs) {
            KimaProgressBar(fraction: progressFraction, height: 4)
            HStack {
                Text(currentDisplayTime.durationFormatted)
                    .font(KimaType.caption.monospacedDigit())
                    .foregroundStyle(KimaColor.textMuted)
                Spacer()
                Text(book.duration.lengthLabel)
                    .font(KimaType.caption.monospacedDigit())
                    .foregroundStyle(KimaColor.textMuted)
            }
        }
    }

    // MARK: Reset / Mark Done / Listen Again

    @ViewBuilder
    private var secondaryActions: some View {
        // Reading isResettingProgress + isMarkingComplete here registers them with SwiftUI
        // observation so the disabled state updates when in-flight tasks complete.
        let busy = vm.isResettingProgress || vm.isMarkingComplete
        Group {
            if isFinished {
                // "Listen Again" — resets progress so user can restart
                KimaActionPill(title: "listen again", systemImage: "arrow.counterclockwise",
                               isLoading: vm.isResettingProgress) { reset(done: "ready to listen again") }
            } else {
                KimaActionPill(title: "mark as finished", systemImage: "checkmark.circle",
                               isLoading: vm.isMarkingComplete) { markFinished() }
            }

            Spacer(minLength: 0)

            // Reset sits in a menu at the row's far end, never one tap from resume.
            if isInProgress {
                KimaMoreMenu(label: "more book actions", isWorking: vm.isResettingProgress) {
                    Button("reset progress", systemImage: "arrow.counterclockwise", role: .destructive) {
                        reset(done: "progress reset")
                    }
                }
            }
        }
        .disabled(busy)
    }

    private func reset(done message: String) {
        Task {
            do {
                let previous = try await vm.resetProgress(client: env.client)
                toast.show(message, style: .success, action: undo(previous))
            } catch {
                toast.show(error.localizedDescription, style: .error)
            }
        }
    }

    private func markFinished() {
        Task {
            do {
                let previous = try await vm.markComplete(client: env.client)
                toast.show("marked as finished", style: .success, action: undo(previous))
            } catch {
                toast.show(error.localizedDescription, style: .error)
            }
        }
    }

    /// The toast's undo: puts back the progress the action replaced.
    private func undo(_ previous: AudiobookProgress?) -> ToastAction {
        ToastAction(label: "undo") { [vm, env, toast] in
            Task {
                do {
                    try await vm.restoreProgress(previous, client: env.client)
                    toast.show("progress put back", style: .success)
                } catch {
                    toast.show("couldn't put your progress back", style: .error)
                }
            }
        }
    }
}

// MARK: - SeriesBlock

/// Series name + sequence number block at the bottom of the detail view; opens the series page.
struct SeriesBlock: View {
    let series: AudiobookSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            KimaSectionHeader(title: "series")
            NavigationLink {
                AudiobookSeriesView(name: series.name)
            } label: {
                HStack(spacing: KimaSpacing.md) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 20))
                        .foregroundStyle(KimaColor.textMuted)
                    VStack(alignment: .leading, spacing: KimaSpacing.xs) {
                        Text(series.name.lowercased())
                            .font(KimaType.headline)
                            .foregroundStyle(KimaColor.textPrimary)
                        Text("book \(series.sequence)")
                            .font(KimaType.caption)
                            .foregroundStyle(KimaColor.textMuted)
                    }
                    Spacer(minLength: KimaSpacing.sm)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KimaColor.textMuted)
                }
                .padding(.horizontal, KimaSpacing.lg)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("open the series \(series.name)")
        }
    }
}
