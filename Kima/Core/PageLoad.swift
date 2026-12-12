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
    }

    private(set) var phase: LoadPhase<Value> = .loading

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
        phase = .loaded(value)
    }

    /// Loads or reloads. `toast` receives the "couldn't refresh" notice when a reload fails with content shown;
    /// leave it nil when the caller reports the failure itself.
    @discardableResult
    func load(_ fetch: Fetch, fallbacks: [Fallback] = [], toast: ToastCenter? = nil) async -> Outcome {
        let hadContent = phase.isLoaded
        if !hadContent { phase = .loading }

        let firstError: Error
        do {
            phase = .loaded(try await fetch())
            return .loaded
        } catch {
            firstError = error
        }
        if Task.isCancelled { return .cancelled }

        var lastError = firstError
        for fallback in fallbacks {
            guard let step = fallback(firstError) else { continue }
            do {
                phase = .loaded(try await step())
                return .loaded
            } catch {
                lastError = error
                if Task.isCancelled { return .cancelled }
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
