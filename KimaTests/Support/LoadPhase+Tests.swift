@testable import Kima

/// What a page-load test reads off a `LoadPhase`: the failure message when failed, the content when loaded.
extension LoadPhase {
    var failureText: String? {
        if case .failed(let message) = self { return message }
        return nil
    }

    var loadedValue: T? {
        if case .loaded(let value) = self { return value }
        return nil
    }
}
