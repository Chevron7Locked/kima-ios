import Foundation
import UIKit

// MARK: - Long-form session (GLOSSARY)
// The playback session when it holds an audiobook or a podcast episode. What an entry point says about a
// session is a `LongFormStart` value: what plays, how it shows, where it resumes, and the policy it runs under.
// `PlaybackController.beginLongForm` (+LongFormSession) does the one setup all three entry points share and
// makes the `LongFormSession`: the module that saves the session's progress and decides what plays after an
// episode. An audiobook's `BookSession` (its files and the one loaded) is a case of the controller's
// `playbackType`, unchanged.

/// What a long-form session may do. A sample (ADR 0002) is main playback with three exceptions, and they are
/// held here and nowhere else: every guard asks one of these three questions instead of testing for a sample.
enum LongFormPolicy: Equatable, Sendable {
    /// A real audiobook or a real episode: it saves its progress, is marked finished and plays what comes next.
    case standard
    /// The first-episode teaser of a not-followed show (its Apple id).
    case sample(itunesId: String)

    /// Exception 1: a sample saves no progress (so it runs no progress timer or resign observer either).
    var savesProgress: Bool { !isSample }

    /// Exception 2: a sample marks nothing finished when it ends.
    var marksFinished: Bool { !isSample }

    /// Exception 3: nothing plays after a sample (no next-episode lookup, no warm-up of one).
    var playsAfter: Bool { !isSample }

    private var isSample: Bool { sampleItunesId != nil }

    /// The Apple id a sample streams its snippet under; nil for a real item. Identity, not an exception.
    var sampleItunesId: String? {
        if case .sample(let itunesId) = self { return itunesId }
        return nil
    }
}

/// What differs between the entry points (`playAudiobook`, `playPodcastEpisode`, `playPodcastSample`): the rest of
/// the setup is `beginLongForm`'s. The next-episode advance continues a session and so does not make one.
struct LongFormStart {
    /// The audiobook (with its `BookSession`) or the episode and its list.
    let playbackType: LongFormPlaybackType
    /// The lock screen, mini player and CarPlay card.
    let meta: LongFormNowPlayingMeta
    /// Saves this session's progress and asks what plays next.
    let client: KimaAPIClient
    /// Seconds to start at: into the book, or into the episode.
    let resumeAt: Double
    var policy: LongFormPolicy = .standard
}

/// What the session reads of the player, taken fresh at each decision: the session holds no reference to the
/// controller or the engine (the seam is this value and `LongFormIntent`).
struct LongFormReading {
    var playbackType: LongFormPlaybackType
    /// Id of what is loaded (`currentItem?.id`): the book or the episode.
    var itemId: String?
    var status: EngineStatus
    var isPlaying: Bool
    /// A load is on its way: the engine's time still belongs to the previous file or episode.
    var isLoadPending: Bool
    /// The engine's time: seconds into the loaded file or episode.
    var currentTime: Double
    /// Which load the player is on (`PlaybackEngine.loadEpoch`); a change means something else was started.
    var loadEpoch: Int
}

/// What the session asks the controller to do; the controller carries it out.
enum LongFormIntent {
    /// Play `episode` of the show, within `queue`.
    case playEpisode(podcastId: String, episode: Episode, queue: [Episode], autoplay: Bool)
    /// Nothing more plays: pause where it is.
    case stop
}

// MARK: - The session

/// The module behind a long-form session's saving and its next-episode lookup. The clock and the server client are
/// passed in; events go in (`saveProgress` for a pause or a resign, `episodeEnded`, `bookFinished`, `seeked`,
/// `enteredItem`; the timer is its own); intents come out through `onIntent`. A save is the session's own effect
/// through its client, one at a time in order. A sample session (ADR 0002) saves nothing and plays nothing after it:
/// `policy` answers each.
@MainActor
final class LongFormSession {
    /// What tests replace: the clock behind the 15 s timer, the lookup's freshness and the late-answer window; how
    /// long an episode's end waits for the next episode's lookup; the notification center the resign observer
    /// listens on.
    struct Settings {
        var clock: StreamClock = .live
        var nextDeadline: Duration = .seconds(3)
        var notifications: NotificationCenter = .default
        static let live = Settings()
    }

    let policy: LongFormPolicy
    let client: KimaAPIClient
    let clock: StreamClock
    let nextDeadline: Duration
    let reading: @MainActor () -> LongFormReading?
    let onIntent: @MainActor (LongFormIntent) -> Void
    private let notifications: NotificationCenter

    /// Book-absolute (or episode-absolute) seconds of the last progress save, or where the item began. -1 before
    /// any item, so the very first save always fires (dedup threshold: 0.5 s). Also where a rebuild resumes.
    private(set) var lastSavedTime: Double = -1
    /// The audiobook or episode that just finished: its progress saves stop, so the pause at the end can't save it
    /// as unfinished. Cleared by a seek and by the session's end.
    /// Internal for the `+Next` extension: the controller doesn't write it.
    var finishedItemId: String?
    /// The server's answer for what plays after the episode playing, asked when it becomes ready. Internal for the
    /// `+Next` extension: the controller doesn't write it.
    var nextLookup: PodcastNextLookup?
    /// Set when the session ends: no save may go out after that.
    private var isStopped = false
    /// The last save sent: the next one waits for it. The controller hands it to the next session (`after`) so
    /// the order holds across sessions.
    private(set) var saveChain: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var resignToken: NSObjectProtocol?

    /// `after` is the save chain of the session before: this session's first save waits for its last.
    init(client: KimaAPIClient, policy: LongFormPolicy, settings: Settings = .live,
         after previousSaves: Task<Void, Never>? = nil,
         reading: @escaping @MainActor () -> LongFormReading?,
         onIntent: @escaping @MainActor (LongFormIntent) -> Void) {
        self.saveChain = previousSaves
        self.client = client
        self.policy = policy
        self.clock = settings.clock
        self.nextDeadline = settings.nextDeadline
        self.notifications = settings.notifications
        self.reading = reading
        self.onIntent = onIntent
    }

    // MARK: Lifetime

    /// Start the 15 s timer and the resign observer: only a session that saves progress runs them.
    func begin() {
        guard policy.savesProgress else { return }
        timerTask = Task { @MainActor [weak self, clock] in
            while !Task.isCancelled {
                do { try await clock.sleep(.seconds(15)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
        resignToken = notifications.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.saveProgress() }
        }
    }

    /// The session is over: no timer, no observer, and no progress save goes out after it (the controller drops the
    /// session, and the next-episode answers are held to the load they were asked for). Saves already sent still
    /// finish, and the next session's saves queue behind them (`after`).
    func stop() {
        isStopped = true
        timerTask?.cancel()
        timerTask = nil
        if let token = resignToken { notifications.removeObserver(token) }
        resignToken = nil
        finishedItemId = nil
        nextLookup = nil
    }

    // MARK: Events

    /// The timer: every 15 s while playing.
    private func tick() {
        guard reading()?.isPlaying == true else { return }
        saveProgress()
    }

    /// A new item (the first, or the next episode of the show) loads at `resumeAt`.
    func enteredItem(at resumeAt: Double) { lastSavedTime = resumeAt }

    /// The listener sought: in a finished book or episode that means listening again.
    func seeked() { finishedItemId = nil }

    /// The last audiobook file ended. The finished save goes after any save already on its way, and later saves of
    /// this book stop, so the pause the controller makes next can't save it as unfinished.
    func bookFinished(_ book: BookSession) {
        finishedItemId = book.bookId
        lastSavedTime = book.totalDuration
        let client = client
        enqueueSave(retrying: true) {
            try await client.saveAudiobookProgress(
                bookId: book.bookId, currentTime: book.totalDuration,
                duration: book.totalDuration, isFinished: true)
        }
    }

    /// Save the current position to the server (a pause, a resign, the timer). Skipped when |position − last save|
    /// is 0.5 s or less, while a load is in flight, and for a finished item.
    func saveProgress() {
        guard !isStopped, policy.savesProgress, let now = reading() else { return }
        // Mid-load engine time is 0; saving it would overwrite the real position.
        guard [.playing, .paused, .buffering, .blocked].contains(now.status) else { return }
        // A load is on its way: the engine's time still belongs to the previous file or episode.
        guard !now.isLoadPending else { return }
        // A finished book or episode stays finished until the user seeks in it again.
        guard finishedItemId == nil || finishedItemId != now.itemId else { return }

        let client = client
        switch now.playbackType {
        case .track:
            return  // music progress goes through PlaybackSyncCoordinator

        case .audiobook(let book):
            guard book.loadedFile != nil else { return }
            let bookTime = book.bookTime(engineTime: now.currentTime)
            guard claimSave(at: bookTime) else { return }
            enqueueSave {
                try await client.saveAudiobookProgress(
                    bookId: book.bookId, currentTime: bookTime, duration: book.totalDuration, isFinished: false)
            }

        case .podcastEpisode(let podcastId, let episode, _):
            let t = now.currentTime
            guard claimSave(at: t) else { return }
            enqueueSave {
                try await client.saveEpisodeProgress(
                    podcastId: podcastId, episodeId: episode.id,
                    currentTime: t, duration: episode.duration, isFinished: false)
            }
        }
    }

    /// Whether `position` is more than 0.5 s from the last save; when it is, it becomes the last save.
    private func claimSave(at position: Double) -> Bool {
        guard abs(position - lastSavedTime) > 0.5 else { return false }
        lastSavedTime = position
        return true
    }

    /// Send one progress save once every earlier one has finished, so an older position can't reach the server
    /// after a newer one (or after "finished").
    func enqueue(_ send: @escaping @Sendable () async -> Void) {
        let previous = saveChain
        saveChain = Task {
            await previous?.value
            await send()
        }
    }

    /// `enqueue` for a save to the server. A failed save is dropped, since the next tick carries a newer position;
    /// a `retrying` one (the finished mark, which nothing else ever sends again) is sent once more first.
    func enqueueSave(retrying: Bool = false, _ send: @escaping @Sendable () async throws -> Void) {
        enqueue {
            do { try await send() } catch {
                guard retrying else { return }
                _ = try? await send()
            }
        }
    }
}
