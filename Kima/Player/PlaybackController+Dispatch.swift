import Foundation

// MARK: - PlaybackController tap dispatch
//
// The one place a content hero's tap is decided. A page hands over its membership rule (which
// tracks are its own) and the tap; whether that means resume, pause or start fresh is decided
// here — identity dispatches, never appearance (ADR 0001). Pages keep no branch of their own:
// a future change to this rule lands in this file.
//
// The membership questions dispatch consumes — one per kind: `ownsSession(forTrackIds:)`,
// `ownsSession(where:)`, `ownsPodcastSession(_:)`, `isAudiobookLoaded(_:)`. A new membership
// question greps this list first and joins it, so the family keeps one version of each.

extension PlaybackController {

    /// The hero-tap dispatch for pages whose membership is a track-id set (album, playlist,
    /// discover): owned → `togglePlayPause()` (audible pauses, paused resumes at position);
    /// otherwise the given tracks start fresh.
    func handleHeroTap(trackIds: Set<String>, tracks: [Track], shuffle: Bool? = nil) {
        dispatchHeroTap(owned: ownsSession(forTrackIds: trackIds)) {
            play(tracks: tracks, startAt: 0, shuffle: shuffle)
        }
    }

    /// The hero-tap dispatch for pages whose membership is their own rule over a track (artist):
    /// the page hands over the predicate and its start action; holding the session decides
    /// resume-vs-start-over, evaluated against session identity, never appearance (ADR 0001).
    func handleHeroTap(owns isIn: (Track) -> Bool, start: () -> Void) {
        dispatchHeroTap(owned: ownsSession(where: isIn), start: start)
    }

    /// The hero-tap dispatch for the podcast detail hero: the show question (`ownsPodcastSession`
    /// — which show holds the episode session) decides resume-vs-play-latest; the page keeps the
    /// play-latest action, never the decision.
    func handleHeroTap(podcastId: String, start: () -> Void) {
        dispatchHeroTap(owned: ownsPodcastSession(podcastId), start: start)
    }

    /// The hero-tap dispatch for the audiobook heroes (detail, series): the book question
    /// (`isAudiobookLoaded` — which book holds the session) decides resume-vs-start; the page
    /// keeps its play-book action, never the decision.
    func handleHeroTap(bookId: String, start: () -> Void) {
        dispatchHeroTap(owned: isAudiobookLoaded(bookId), start: start)
    }

    /// The audiobook pages' hero tap (detail, series), whole: the book question decides, and
    /// starting fresh plays `book` from its saved place.
    func handleHeroTap(book: Audiobook, client: KimaAPIClient) {
        handleHeroTap(bookId: book.id) {
            Task { await playAudiobook(book, client: client) }
        }
    }

    /// The awaited form of the book question, for pages whose start action must fetch before it
    /// can play (CarPlay's book rows re-fetch detail so `progress` is populated): the same one
    /// decision through the same core. When the controller chooses start, the awaited action
    /// runs after dispatch returns; an owned tap never reaches it — a surface that cannot wipe
    /// your position by re-fetching what it already holds (the double-tap guard).
    func handleHeroTap(bookId: String, start: () async -> Void) async {
        var startsFresh = false
        dispatchHeroTap(owned: isAudiobookLoaded(bookId)) { startsFresh = true }
        if startsFresh { await start() }
    }

    /// A book's tap when the caller holds only its id (the continue-listening card, CarPlay's rows):
    /// the awaited form above with the fetch as its start action, so the loaded book is never
    /// fetched again. Not owned → fetches full detail first (`playAudiobook` needs the fetched
    /// `progress` to resume at the saved place) then plays from `resumeAt` or that place. When the
    /// book cannot be fetched the player sets `bookOpenFailedNotice` itself, so every opener shows
    /// the same message; the Bool is for a caller with its own surface (CarPlay's alert).
    func openBook(id: String, client: KimaAPIClient, resumeAt: Double? = nil) async -> Bool {
        var loadFailed = false
        await handleHeroTap(bookId: id) {
            guard let book = try? await client.getAudiobook(id: id) else {
                loadFailed = true
                playerNotice = Self.bookOpenFailedNotice
                return
            }
            await playAudiobook(book, client: client, resumeAt: resumeAt)
        }
        return !loadFailed
    }

    /// The one decision every hero form funnels through: holding the session → the transport's
    /// own precedence (`togglePlayPause()` — audible pauses, paused resumes at position);
    /// otherwise the page's action starts fresh. A future change to this rule lands here alone.
    private func dispatchHeroTap(owned: Bool, start: () -> Void) {
        if owned {
            togglePlayPause()
        } else {
            start()
        }
    }
}

// MARK: - Row tap
//
// The one place a track row's tap is decided, beside the hero dispatch and in its style: a page
// hands over its ownership rule and its actions, never a branch. Identity decides what a tap
// does (`ownsSession`); what the row shows stays the audible question (`displayState(of:)`,
// ADR 0001). Row wrapping (drag, context menu, identifiers) stays per page.
//
// The rules differ because the data each page holds differs, so they are kept, named here, not
// merged: an album row knows its album's ownership and whether the track is missing; an artist
// row has only the track's album reference; a browse row has only a preview link.

/// What a tap on a track row does.
enum RowTapAction: Equatable {
    /// Start the page's queue from this row.
    case play
    /// Play this row's 30-second clip outside main playback.
    case preview
    /// This row holds the session: pause or resume it (`togglePlayPause()`).
    case toggleCurrent
    /// Nothing: the row is not a control.
    case inert
}

/// One page's answer to "what does a tap on this row do". The cases are the pages' ownership
/// rules; `action(isCurrent:)` is the decision, `previews` is what a row shows for it.
enum RowTapRule {
    /// Album: a missing track, or any track of an album not in the library, previews (web
    /// `app/album/[id]/page.tsx`). An owned track plays the album's queue, current or not.
    case album(isMissing: Bool, albumIsOwned: Bool)
    /// Artist (popular tracks): the server's placeholder is an album titled "Unknown Album";
    /// a track with no album, no album id or no album title is unowned too (web's rule).
    /// An owned track plays the artist's queue, current or not.
    case artist(album: TrackAlbumRef?)
    /// Browse playlist: a Deezer track is not in the library, so it can only preview, and only
    /// when the payload carries a `previewUrl` (the row is otherwise not a control).
    case browse(previewUrl: String?)
    /// Discover: every pick is a library track; the current one toggles, any other plays.
    case discover

    /// "Unknown Album" is the server-generated placeholder (title-case): a DATA comparison,
    /// not display copy; do not lowercase it.
    static let unknownAlbumTitle = "Unknown Album"

    func action(isCurrent: Bool) -> RowTapAction {
        switch self {
        case .album(let isMissing, let albumIsOwned):
            return isMissing || !albumIsOwned ? .preview : .play
        case .artist(let album):
            return Self.isUnowned(album) ? .preview : .play
        case .browse(let previewUrl):
            return previewUrl == nil ? .inert : .preview
        case .discover:
            return isCurrent ? .toggleCurrent : .play
        }
    }

    /// A tap on this row plays a clip: what the page's preview badge, subtitle, drag gate, button
    /// look and context menu read. Ownership, never audibility (it takes no `isCurrent`).
    var previews: Bool { action(isCurrent: false) == .preview }

    private static func isUnowned(_ album: TrackAlbumRef?) -> Bool {
        album?.id == nil || album?.title == nil || album?.title == unknownAlbumTitle
    }
}

extension PlaybackController {

    /// The row-tap dispatch: the page's rule plus the track's identity decide, the page keeps
    /// the actions. A page passes only the actions its rule can reach (browse never plays, a
    /// library page never previews). Current is evaluated at the tap, against session identity.
    func handleRowTap(_ rule: RowTapRule, trackId: String,
                      play: () -> Void = {}, preview: () -> Void = {}) {
        switch rule.action(isCurrent: ownsSession(forTrackIds: [trackId])) {
        case .play: play()
        case .preview: preview()
        case .toggleCurrent: togglePlayPause()
        case .inert: break
        }
    }
}
