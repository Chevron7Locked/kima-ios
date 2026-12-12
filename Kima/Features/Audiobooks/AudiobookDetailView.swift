import SwiftUI

// MARK: - AudiobookDetailView

/// Audiobook detail: cover hero, action bar, chapters, about, series. Loads
/// `GET /api/audiobooks/:id` on appear. The page takes the cover's colours (violet until they land).
struct AudiobookDetailView: View {
    let id: String

    @Environment(AppEnvironment.self) private var env
    @State private var vm = AudiobookDetailViewModel()

    var body: some View {
        KimaPhaseScreen(phase: vm.phase, retry: { Task { await vm.load(id: id, client: env.client) } }) { book in
            bookScroll(book)
        }
        .task { await vm.load(id: id, client: env.client) }
    }

    // MARK: - Book scroll

    private func bookScroll(_ book: Audiobook) -> some View {
        // The cover runs to the top edge; the hero's name clears the bars by `topInset`.
        KimaTopInsetReader { topInset in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(book, topSafeInset: topInset)

                    AudiobookActionBar(book: book, vm: vm)
                        .padding(.horizontal, KimaSpacing.lg)

                    if !vm.displaySections.isEmpty {
                        LiveSectionList(
                            sections: vm.displaySections,
                            isLoaded: isThisBookLoaded(book),
                            isAudible: isThisBookAudible(book)
                        ) { section in
                            if isThisBookLoaded(book) {
                                env.player.seek(to: section.start)
                            } else {
                                Task { await env.player.playAudiobook(book, client: env.client, resumeAt: section.start) }
                            }
                        }
                    }

                    if let about = vm.aboutText {
                        AboutSection(text: about)
                    }

                    if let series = book.series {
                        SeriesBlock(series: series)
                    }

                    // Sparse-book fallback: a title with no chapters, description, or series
                    // would otherwise drop to a stark black void under the action bar. Give the
                    // page a closing beat — the catalog facts we do have, or a quiet note — so it
                    // always reads as finished rather than broken.
                    if vm.displaySections.isEmpty && vm.aboutText == nil && book.series == nil {
                        sparseFooter(book)
                    }

                    Spacer(minLength: KimaSpacing.lg)
                }
                .kimaReadableWidth()
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .kimaMiniPlayerClearance()
            // Let the cover reach the true top edge (under the notch); only .top so the
            // bottom mini-player / tab-bar insets stay intact.
            .ignoresSafeArea(.container, edges: .top)
            .kimaCoverRoom(coverId: book.coverUrl)
        }
    }

    // MARK: - Hero

    private func hero(_ book: Audiobook, topSafeInset: CGFloat) -> some View {
        KimaBleedHero(topInset: topSafeInset) {
            CoverArtImage(coverId: book.coverUrl, size: 1024, cornerRadius: 0, fillsContainer: true,
                          placeholderSymbol: "book")
        } info: {
            KimaBleedHeroTitle(text: book.title)
            KimaBleedHeroByline(text: book.author)
            if let narrator = book.narrator, !narrator.isEmpty {
                Text("narrated by \(narrator.lowercased())")
                    .font(KimaType.caption)
                    .foregroundStyle(KimaColor.textSecondary)
                    .lineLimit(2)
            }
            heroMetaLine(book)
        }
    }

    /// Length first so it never truncates, then year and genre.
    private func heroMetaLine(_ book: Audiobook) -> some View {
        KimaBleedHeroMeta(parts: [
            book.duration > 0 ? book.duration.lengthLabel : nil,
            book.publishedYear,
            book.genres?.first?.lowercased(),
        ].compactMap { $0 })
    }

    // MARK: - Sparse-book footer

    private struct DetailRow: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    /// Catalog facts NOT already surfaced in the hero meta line (which shows length · year ·
    /// genre). Only non-empty fields become rows, so a metadata-poor title yields none.
    private func detailRows(_ book: Audiobook) -> [DetailRow] {
        var rows: [DetailRow] = []
        if let publisher = book.publisher, !publisher.isEmpty { rows.append(.init(label: "publisher", value: publisher)) }
        if let genres = book.genres, !genres.isEmpty { rows.append(.init(label: "genre", value: genres.joined(separator: ", "))) }
        if let language = book.language, !language.isEmpty { rows.append(.init(label: "language", value: language.lowercased())) }
        // A single file isn't worth a row; multiple files (without chapter markers) is useful context.
        if let n = book.trackCount, n > 1 { rows.append(.init(label: "files", value: "\(n)")) }
        return rows
    }

    /// Non-apologetic teaching line for a chapterless title — explains *why* there's no list.
    private func sparseNote(_ book: Audiobook) -> String {
        book.duration > 0
            ? "no chapters (\(book.duration.lengthLabel) total)"
            : "no chapters."
    }

    @ViewBuilder
    private func sparseFooter(_ book: Audiobook) -> some View {
        let rows = detailRows(book)
        VStack(alignment: .leading, spacing: 0) {
            KimaSectionHeader(title: "details")

            if rows.isEmpty {
                Text(sparseNote(book))
                    .font(KimaType.body)
                    .foregroundStyle(KimaColor.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, KimaSpacing.lg)
            } else {
                VStack(alignment: .leading, spacing: KimaSpacing.sm) {
                    ForEach(rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: KimaSpacing.md) {
                            Text(row.label)
                                .font(KimaType.caption)
                                .foregroundStyle(KimaColor.textMuted)
                                .frame(width: 92, alignment: .leading)
                            Text(row.value)
                                .font(KimaType.body)
                                .foregroundStyle(KimaColor.textSecondary)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, KimaSpacing.lg)
            }
        }
    }

    // MARK: - Playback state (drives the chapter-list highlight)

    /// True when `book` is the one currently loaded in the player (playing or paused).
    private func isThisBookLoaded(_ book: Audiobook) -> Bool { env.player.isAudiobookLoaded(book.id) }

    /// Whether this book's sound is audible (ADR 0001) — the chapter list's waveform light.
    private func isThisBookAudible(_ book: Audiobook) -> Bool {
        env.player.isAudible(bookId: book.id)
    }
}

/// The chapter list with the current chapter marked. It reads the playback position itself, so the position's
/// once-a-second updates rebuild this list only, not the page around it.
private struct LiveSectionList: View {
    let sections: [AudiobookSection]
    /// This book is the one in the player.
    let isLoaded: Bool
    let isAudible: Bool
    let onSelect: (AudiobookSection) -> Void

    @Environment(AppEnvironment.self) private var env

    var body: some View {
        SectionListView(sections: sections, currentIndex: currentIndex, isAudible: isAudible, onSelect: onSelect)
    }

    /// Server (1-based) `index` of the chapter containing the playback position, or nil when this book isn't loaded.
    /// Sections are in book order (ascending `start`); the last one whose `start` has been reached is current.
    private var currentIndex: Int? {
        guard isLoaded else { return nil }
        let time = env.player.currentTime
        return sections.last { $0.start <= time }?.index
    }
}
