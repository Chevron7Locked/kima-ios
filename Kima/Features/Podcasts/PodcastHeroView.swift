import SwiftUI

// MARK: - PodcastHeroView
//
// Hero shared by subscribed (Podcast) and preview (PodcastPreview) modes; it takes raw display data so neither needs
// its own hero struct. The cover runs edge to edge; the page takes its colours (`kimaCoverRoom`).

struct PodcastHeroView: View {
    let coverUrl: String?
    let title: String
    let author: String
    let genres: [String]?
    let episodeCount: Int?
    /// Top safe-area inset: the cover runs under the status bar; the name never does.
    var topSafeInset: CGFloat = 0

    var body: some View {
        KimaBleedHero(topInset: topSafeInset) {
            CoverArtImage(coverId: coverUrl, size: 1024, cornerRadius: 0, fillsContainer: true, placeholderSymbol: "mic")
        } info: {
            KimaBleedHeroTitle(text: title)
            KimaBleedHeroByline(text: author)
            metaLine
        }
    }

    /// Up to two genres, then the episode count.
    private var metaLine: some View {
        var parts: [String] = []
        if let genres, !genres.isEmpty { parts.append(genres.prefix(2).joined(separator: ", ").lowercased()) }
        if let episodeCount { parts.append("\(episodeCount) episode\(episodeCount == 1 ? "" : "s")") }
        return KimaBleedHeroMeta(parts: parts)
    }
}
