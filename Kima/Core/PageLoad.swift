import Foundation
import Observation

/// The one module that loads a page: a first fetch, optional fallbacks, the content kept when a reload fails, and
/// the failed-load message. A reload that fails with content shown keeps it and toasts "couldn't refresh <noun>".
/// Only the latest `load` writes `phase` (older ones answer `.superseded`; `show` supersedes, `edit` does not), so
/// a fetch step must not write page state itself.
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
        /// A newer `load` (or a `show`) began first: its result was dropped and `phase` is untouched. Not `.cancelled`:
        /// a superseded task is usually not cancelled (a view is awaiting it); when both hold, `.superseded` wins. A
        /// caller that must not read a dropped result as a failure returns on it.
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
