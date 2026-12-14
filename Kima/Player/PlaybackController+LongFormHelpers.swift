import AVFoundation
import UIKit

// MARK: - Long-form helpers
//
// Session building and stream loaders for long-form playback.

extension PlaybackController {

    /// What the player says when an audiobook's full detail cannot be fetched.
    static let bookOpenFailedNotice = "couldn't open this audiobook. check your connection and try again."

    // MARK: - BookSession builder

    func makeBookSession(audiobook: Audiobook, client: KimaAPIClient) async -> BookSession? {
        // Case 1: tracks already embedded in the response.
        if let tracks = audiobook.tracks, !tracks.isEmpty {
            return BookSession(
                bookId: audiobook.id,
                totalDuration: audiobook.duration,
                files: tracks.sorted { $0.startOffset < $1.startOffset }
            )
        }
        // Case 2: synthesize single-file session.
        if audiobook.trackCount == nil || audiobook.trackCount == 0 || audiobook.trackCount == 1 {
            let synth = AudiobookTrack(index: 1, startOffset: 0, duration: audiobook.duration)
            return BookSession(bookId: audiobook.id, totalDuration: audiobook.duration, files: [synth])
        }
        // Case 3: fetch full detail to get tracks.
        do {
            let full = try await client.getAudiobook(id: audiobook.id)
            if let tracks = full.tracks, !tracks.isEmpty {
                return BookSession(
                    bookId: full.id,
                    totalDuration: full.duration,
                    files: tracks.sorted { $0.startOffset < $1.startOffset }
                )
            }
            // Fallback single-file after fetch.
            let synth = AudiobookTrack(index: 1, startOffset: 0, duration: full.duration)
            return BookSession(bookId: full.id, totalDuration: full.duration, files: [synth])
        } catch {
            playerNotice = Self.bookOpenFailedNotice
            return nil
        }
    }

    // MARK: - The audiobook's loaded file

    /// Run `change` on the playing audiobook's session and return its value with the session after
    /// it. Nil when no audiobook is playing. The loaded file is the session's one mutable state, so
    /// `playbackType` is written back only when it moved: a seek within the file leaves the observed
    /// value alone, while a file change re-notifies every reader. Each player view, the regular
    /// now-playing bar, the podcast rows, `IssueReportSheet` and `CarPlayHome` re-evaluate a cheap
    /// body, and `CarPlayNowPlaying` re-runs its idempotent `configure`, once per file change, as
    /// they do on every podcast episode change.
    func updateBook<Value>(_ change: (inout BookSession) -> Value) -> (value: Value, session: BookSession)? {
        guard case .audiobook(var session) = playbackType else { return nil }
        let before = session.loadedFileIndex
        let value = change(&session)
        if session.loadedFileIndex != before { playbackType = .audiobook(session) }
        return (value, session)
    }

    /// Stream `file` of `session`'s book: the one shape of every audiobook file load. `seekTo` is
    /// read when the load is issued (see `loadStream`); nil starts at the file's top.
    func loadBookFile(_ file: AudiobookTrack, of session: BookSession, autoplay: Bool,
                      seekTo: @escaping @MainActor () -> Double?) {
        loadStream(autoplay: autoplay, seekTo: seekTo) { source in
            await source.playableURL(bookId: session.bookId, index: file.index)
        }
    }

    // MARK: - Loaders

    /// Load the playing audiobook at `bookTime()`. The file is chosen from `bookTime()` at the call.
    /// When that is the file already loaded, `bookTime()` is read again when the load is issued, so a
    /// skip within the file made during the ticket fetch is where it starts (a skip to another file
    /// claims its own load).
    /// When the file changes, the start is fixed at the call: `recoveryPoint` reads the engine's time
    /// against the loaded file, and the engine's time still belongs to the old one.
    func loadBookPosition(bookTime: @escaping @MainActor () -> Double, autoplay: Bool) {
        // The session's loaded file moves here, before the async hop: the file in flight is the loaded one.
        guard let (target, session) = updateBook({ $0.markLoaded(at: bookTime()) }) else { return }
        let file = target.file
        let seekTo: @MainActor () -> Double? = target.isSameFile
            ? { session.fileTime(bookTime: bookTime(), in: file) }
            : { target.fileTime }
        loadBookFile(file, of: session, autoplay: autoplay, seekTo: seekTo)
    }

    /// `seekTo` is read when the load is issued (see `loadStream`).
    func loadPodcastEpisode(
        podcastId: String, episode: Episode, seekTo: @escaping @MainActor () -> Double?, autoplay: Bool
    ) {
        let sampleItunesId = longFormSession?.policy.sampleItunesId  // read before the async hop: a sample streams its snippet
        loadStream(autoplay: autoplay, seekTo: seekTo) { source in
            if let sampleItunesId {
                return await source.playableURL(sampleItunesId: sampleItunesId)
            }
            return await source.playableURL(podcastId: podcastId, episodeId: episode.id)
        }
    }

    /// The last file ended: the session saves the book finished (after any save already on its way, and no later
    /// save of it goes out), and the pause here can't save it as unfinished.
    func finishAudiobook(session: BookSession) {
        longFormSession?.bookFinished(session)
        engine.pause()
    }
}
