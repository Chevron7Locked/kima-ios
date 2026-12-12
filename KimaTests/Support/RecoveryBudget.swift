import Foundation
@testable import Kima

extension PlaybackController {
    /// Decides failures without carrying them out, so the module's counters stand where a run of real failures
    /// left them: the rebuild budget at this position spent (`maxAttempts` item errors), then `strikes` music
    /// strikes on top, one more item error each. Marks the load as having reached ready, so no gone check is
    /// asked. The next real failure (`handleFailed`) meets the policy past the budget.
    func spendTheRebuildBudget(strikes: Int = 0) {
        scriptedEngine.ready(announcing: false)
        for _ in 0..<(PlaybackRecovery.maxAttempts + strikes) { _ = recovery.decide(.itemError, recoverySituation) }
    }
}
