import SwiftUI

// MARK: - AudiobookSeriesView

/// Series detail: hero (first book's cover, series name, author, total length), the amber play disc for the
/// first unfinished book with that book named beside it, and the ordered book list. Loads
/// `GET /api/audiobooks/series/:name`. A row opens the book's page; its play badge plays it.
struct AudiobookSeriesView: View {
    let name: String

    @Environment(AppEnvironment.self) private var env

    @State private var books:        [Audiobook]      = []
    @State private var isLoading  = false
    @State private var errorMessage: String?           = nil

    // MARK: Derived

    private var firstBook: Audiobook?  { books.first }
    private var totalDuration: Double  { books.reduce(0) { $0 + $1.duration } }
    private var sharedAuthor: String   { firstBook?.author ?? "" }
    /// Genre tags for the hero meta line. Sourced from the first book —
    /// series entries share genres in practice, and the hero only has room for a couple.
    private var sharedGenres: [String]  { Array((firstBook?.genres ?? []).prefix(2)) }
    /// The book "continue series" plays: the first one not finished.
    private var nextBook: Audiobook?    { books.first { $0.progress?.isFinished != true } }
    private var seriesStarted: Bool     { books.contains { ($0.progress?.progress ?? 0) > 0 || $0.progress?.isFinished == true } }

    // MARK: Body

    var body: some View {
        ZStack {
            KimaScreenGround()
            mainContent
        }
        // System back button in a transparent bar, like the other hero detail screens.
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadBooks() }
    }

    // MARK: - Content branch

    @ViewBuilder
    private var mainContent: some View {
        if isLoading && books.isEmpty {
            KimaLoadingState()
        } else if let err = errorMessage {
            errorView(err)
        } else {
            KimaTopInsetReader { topInset in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        seriesHero(topSafeInset: topInset)
                        continueButton
                        booksSection
                        Spacer(minLength: KimaSpacing.lg)
                    }
                    .kimaReadableWidth()
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
                .kimaMiniPlayerClearance()
                .ignoresSafeArea(.container, edges: .top)
                .kimaCoverRoom(coverId: firstBook?.coverUrl)
            }
        }
    }

    // MARK: - Hero

    private func seriesHero(topSafeInset: CGFloat) -> some View {
        KimaBleedHero(topInset: topSafeInset) {
            CoverArtImage(coverId: firstBook?.coverUrl, size: 1024, cornerRadius: 0, fillsContainer: true,
                          placeholderSymbol: "books.vertical")
        } info: {
            KimaBleedHeroTitle(text: name)

            if !sharedAuthor.isEmpty {
                KimaBleedHeroByline(text: sharedAuthor)
            }

            KimaBleedHeroMeta(parts: [
                "\(books.count) book\(books.count == 1 ? "" : "s")",
                totalDuration > 0 ? totalDuration.lengthLabel : nil,
                sharedGenres.isEmpty ? nil : sharedGenres.joined(separator: ", ").lowercased(),
            ].compactMap { $0 })
        }
    }

    // MARK: - Continue series

    /// The page's one amber control, the same disc as the other detail pages, with the book it plays named
    /// beside it.
    @ViewBuilder
    private var continueButton: some View {
        if let next = nextBook {
            let verb = seriesStarted ? "continue series" : "play series"
            let isAudible = env.player.isAudible(bookId: next.id)
            HStack(spacing: KimaSpacing.md) {
                // VoiceOver says what a tap does now: "pause" while the book plays, like the glyph.
                KimaHeroPlayButton(isAudible: isAudible,
                                   label: isAudible ? "pause" : "\(verb): \(next.title)") { playOrToggle(next) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verb)
                        .font(KimaType.headline)
                        .foregroundStyle(KimaColor.textPrimary)
                    Text(next.title.lowercased())
                        .font(KimaType.caption)
                        .foregroundStyle(KimaColor.textMuted)
                        .lineLimit(1)
                }
                // The disc already speaks both lines.
                .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, KimaSpacing.lg)
            .padding(.bottom, KimaSpacing.md)
        }
    }

    /// Plays `book` from its saved place, or pauses / resumes it when it is already loaded —
    /// the controller's one dispatch decides which (ADR 0001).
    private func playOrToggle(_ book: Audiobook) {
        env.player.handleHeroTap(bookId: book.id) {
            Task { await env.player.playAudiobook(book, client: env.client) }
        }
    }

    // MARK: - Books section

    private var booksSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            KimaSectionHeader(title: "books")
            ForEach(Array(books.enumerated()), id: \.element.id) { idx, book in
                SeriesBookRow(book: book, sequenceNumber: idx + 1) { playOrToggle(book) }
                KimaHairline()
                    .padding(.horizontal, KimaSpacing.lg)
            }
        }
    }

    // MARK: - Fetch

    private func loadBooks() async {
        guard !isLoading else { return }
        isLoading    = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            books = try await env.client.getAudiobooksBySeries(seriesName: name)
        } catch {
            guard !Task.isCancelled, books.isEmpty else { return }
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Error view

    private func errorView(_ message: String) -> some View {
        KimaErrorState(message: message) { Task { await loadBooks() } }
    }
}
