import SwiftUI

// MARK: — AudiobooksLibraryView: continue listening
// The tab's lead: the book you are in as one large card (what is left, how far in, play), and the other books you
// are partway through in a rail under it. Hidden while filtering, grouping by series or searching.

extension AudiobooksLibraryView {

    /// The width of a tile in the rail under the lead card.
    private static let railTileWidth: CGFloat = 120

    @ViewBuilder
    var continueListeningSection: some View {
        if let book = vm.visibleContinueListening.first {
            let leadIsAudible = env.player.isAudible(bookId: book.id)
            VStack(alignment: .leading, spacing: 0) {
                KimaSectionHeader(title: "continue listening")
                KimaFeatureCard(
                    coverId: book.coverUrl,
                    title: book.title,
                    byline: book.author,
                    detail: "\(max(0, book.duration - book.currentTime).lengthLabel) left",
                    progress: (book.progressPct ?? 0) / 100,
                    isAudible: leadIsAudible,
                    onPlay: { resume(book) }
                ) {
                    CoverArtImage(coverId: book.coverUrl, size: 512, cornerRadius: 0, placeholderSymbol: "book")
                }
                .accessibilityHint(leadIsAudible ? "pauses the book" : "plays the book")
                .accessibilityIdentifier("lead-card")
                .padding(.horizontal, KimaSpacing.lg)
                .padding(.bottom, KimaSpacing.md)

                if vm.visibleContinueListening.count > 1 {
                    KimaRail(tileWidth: Self.railTileWidth) { width in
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

    /// The book's own session decides, not what is sounding: a loaded book, paused or playing, pauses or
    /// resumes in place (`openBook`, ADR 0001). Otherwise fetches the full book (tracks, chapters; a
    /// continue-listening item is only a summary) and plays it; a failed fetch says so.
    private func resume(_ item: AudiobookContinueItem) {
        Task { @MainActor in
            if await !env.player.openBook(id: item.id, client: env.client) {
                env.player.playerNotice = PlaybackController.bookOpenFailedNotice
            }
        }
    }
}
