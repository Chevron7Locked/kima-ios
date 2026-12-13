import SwiftUI

// MARK: — AudiobooksLibraryView: continue listening
// The tab's lead: the book you are in as one large card (what is left, how far in, play), and the other books you
// are partway through in a rail under it. Hidden while filtering, grouping by series or searching.

extension AudiobooksLibraryView {

    @ViewBuilder
    var continueListeningSection: some View {
        if let book = vm.visibleContinueListening.first {
            VStack(alignment: .leading, spacing: 0) {
                KimaSectionHeader(title: "continue listening")
                KimaFeatureCard(
                    coverId: book.coverUrl,
                    title: book.title,
                    byline: book.author,
                    detail: "\(max(0, book.duration - book.currentTime).lengthLabel) left",
                    progress: (book.progressPct ?? 0) / 100,
                    isAudible: env.player.isAudible(bookId: book.id),
                    onPlay: { resume(book) }
                ) {
                    CoverArtImage(coverId: book.coverUrl, size: 512, cornerRadius: 0, placeholderSymbol: "book")
                }
                .accessibilityHint(env.player.isAudible(bookId: book.id) ? "pauses the book" : "plays the book")
                .accessibilityIdentifier("lead-card")
                .padding(.horizontal, KimaSpacing.lg)
                .padding(.bottom, KimaSpacing.md)

                if vm.visibleContinueListening.count > 1 {
                    KimaRail(tileWidth: 120) { width in
                        ForEach(vm.visibleContinueListening.dropFirst()) { item in
                            AudiobookCardView(
                                bookId: item.id, coverId: item.coverUrl, title: item.title, author: item.author,
                                progressPct: item.progressPct, isFinished: item.isFinished,
                                onPlay: { resume(item) }
                            ) {
                                navPath.append(AudiobookNavDest.detail(id: item.id))
                            }
                            .frame(width: width)  // narrower than the main grid on compact width
                        }
                    }
                }
            }
            .padding(.bottom, KimaSpacing.lg)  // gap before the controls row
        }
    }

    /// Pauses the book when it is the one sounding. Otherwise fetches the full book (tracks, chapters; a
    /// continue-listening item is only a summary) and plays it.
    private func resume(_ item: AudiobookContinueItem) {
        if env.player.isAudible(bookId: item.id) {
            env.player.togglePlayPause()
            return
        }
        Task { @MainActor in
            guard let book = try? await env.client.getAudiobook(id: item.id) else { return }
            await env.player.playAudiobook(book, client: env.client)
        }
    }
}
