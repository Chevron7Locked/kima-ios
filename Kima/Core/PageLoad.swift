import Foundation
import Observation

/// The one module that loads a page: a first fetch, optional fallback sources, the content kept when a reload
/// fails, and the message a failed first load shows. A page supplies only its fetch steps and its fallback rules.
///
/// - A load with nothing shown moves to `.loading`, then `.loaded`, or `.failed` with the page's message.
/// - A reload with content shown never leaves `.loaded`: a failed reload keeps what is shown and toasts
///   "couldn't refresh <noun>", the same on every page, when the page passes a toast; a page that passes none
///   stays silent.
/// - Each fallback is handed the first fetch's error and answers the step to try next, or nil when its rule does
///   not apply. A step that throws moves on to the next fallback; when none is left the last error is the failure.
///   Fallbacks run for a load and a reload alike; a page that must not fall back on a reload passes none then.
///
/// - The latest load wins. Each `load` takes a generation when it starts and only the latest may write `phase`
///   or toast; an older load that lands (or fails) after a newer one began is dropped and answers `.superseded`,
///   and a superseded load asks no further fallback. A fetch step must not write page state itself: the guard
///   runs after the step returns, so a step's own side effects run for a superseded load too. `show` supersedes a
///   load in flight (a local write is the newest truth, deliberately, even a retry's list); `edit` does not (it
///   patches the content a read will replace anyway, as it always has).
///
/// Observation: `phase` is the one observed property, so every write (a load, a failure, an `edit`, a `show`) re-fires every
/// reader of `phase` and of what a page derives from it (`value`). Those readers are the page's own view body and
/// `KimaPhaseScreen`, which re-render with the page anyway; none sits on a hot path.
@MainActor
@Observable
final class PageLoad<Value: Sendable> {
    typealias Fetch = () async throws -> Value
    /// A fallback source's rule: the step to try after the first fetch failed with this error, or nil to skip it.
    typealias Fallback = (Error) -> Fetch?

    enum Outcome: Equatable {
        case loaded
        /// A reload failed with content shown: the content stays.
        case keptStale
        /// A load failed with nothing shown: `phase` is `.failed`.
        case failed
        /// The task was cancelled mid-load: `phase` is untouched.
        case cancelled
        /// A newer `load` (or a `show`) began before this one finished: its result was dropped and `phase` is
        /// untouched. A case of its own, not `.cancelled`: a caller can tell "my task was cancelled" from "a newer
        /// load answers for this page", and a superseded task is usually not cancelled at all (it is the one a view
        /// is awaiting). When both hold, `.superseded` wins. A caller that must not read a dropped result as a
        /// failure returns on it, as StatsViewModel does; one that acts on `.loaded` alone does nothing for it.
        case superseded
    }

    private(set) var phase: LoadPhase<Value> = .loading

    /// Bumped by every `load` and `show`; a load holding an older value has been superseded.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let noun: String
    @ObservationIgnored private let failureMessage: (Error) -> String

    /// `noun` names the page in "couldn't refresh <noun>". `failureMessage` is what a failed load shows; the
    /// default is the error's own description. `loaded` starts the page with content already shown (a DEBUG
    /// fixture); production pages start empty.
    init(noun: String, failureMessage: @escaping (Error) -> String = { $0.localizedDescription },
         loaded: Value? = nil) {
        self.noun = noun
        self.failureMessage = failureMessage
        if let loaded { phase = .loaded(loaded) }
    }

    /// The loaded content, nil while loading or failed.
    var value: Value? {
        if case .loaded(let value) = phase { return value }
        return nil
    }

    /// Applies a local edit (an optimistic change) to the loaded content. Does nothing unless loaded.
    func edit(_ change: (inout Value) -> Void) {
        guard var current = value else { return }
        change(&current)
        phase = .loaded(current)
    }

    /// Shows `value` as the loaded content, whatever the phase was: a local write for a page whose own action
    /// fetched the content (a retry's fresh list) or a fixture. A fetch the page runs goes through `load`.
    func show(_ value: Value) {
        generation += 1
        phase = .loaded(value)
    }

    /// Loads or reloads. `toast` receives the "couldn't refresh" notice when a reload fails with content shown;
    /// leave it nil when the caller reports the failure itself.
    @discardableResult
    func load(_ fetch: Fetch, fallbacks: [Fallback] = [], toast: ToastCenter? = nil) async -> Outcome {
        generation += 1
        let ticket = generation
        let hadContent = phase.isLoaded
        if !hadContent { phase = .loading }

        // The two ways a step's answer reaches `phase`, for the first fetch and every fallback alike. Superseded is
        // checked before cancelled: a view restart cancels the older load and starts the newer, and the older then
        // answers `.superseded`.
        func land(_ value: Value) -> Outcome {
            guard ticket == generation else { return .superseded }
            phase = .loaded(value)
            return .loaded
        }
        func interrupted() -> Outcome? {
            if ticket != generation { return .superseded }
            return Task.isCancelled ? .cancelled : nil
        }

        let firstError: Error
        do {
            return land(try await fetch())
        } catch {
            firstError = error
        }
        if let stop = interrupted() { return stop }

        var lastError = firstError
        for fallback in fallbacks {
            guard let step = fallback(firstError) else { continue }
            do {
                return land(try await step())
            } catch {
                lastError = error
                if let stop = interrupted() { return stop }
            }
        }

        if hadContent {
            toast?.show("couldn't refresh \(noun)", style: .error)
            return .keptStale
        }
        phase = .failed(failureMessage(lastError))
        return .failed
    }
}
