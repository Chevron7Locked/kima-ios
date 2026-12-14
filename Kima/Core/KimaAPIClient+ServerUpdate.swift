import Foundation

/// GET /whats-new/update-status: whether a newer server release exists. `enabled` false = the check is off.
struct ServerUpdateStatus: Decodable, Sendable {
    let enabled: Bool
    let current: String
    let latest: String?
    let hasUpdate: Bool
}

extension KimaAPIClient {
    /// Whether a newer server release exists (checked by the server once a day).
    func getServerUpdateStatus() async throws -> ServerUpdateStatus {
        try await get("/whats-new/update-status", authed: true)
    }
}
