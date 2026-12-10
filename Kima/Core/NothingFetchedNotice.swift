import Foundation

/// Why a Soulseek download or a history retry answered 200 and fetched nothing: the file is already in the library, or
/// another person's download is already fetching it. Port of web `lib/soulseekNotices.ts` `noticeNothingFetched`
/// (ticket 36); `alreadyInLibrary` wins when a reply carries both.
enum NothingFetchedNotice: Equatable {
    case alreadyInLibrary
    case alreadyQueued

    /// The notice a reply's two flags call for, or nil when the download started.
    init?(alreadyInLibrary: Bool?, alreadyQueued: Bool?) {
        if alreadyInLibrary == true {
            self = .alreadyInLibrary
        } else if alreadyQueued == true {
            self = .alreadyQueued
        } else {
            return nil
        }
    }

    var message: String {
        switch self {
        case .alreadyInLibrary: "already in your library"
        case .alreadyQueued: "already queued by another user"
        }
    }
}

/// A reply that can say nothing was fetched: the two flags the server sets (Soulseek download, history retry).
protocol NothingFetchedReply {
    var alreadyInLibrary: Bool? { get }
    var alreadyQueued: Bool? { get }
}

extension NothingFetchedReply {
    /// Set when the download fetched nothing because the file is already there or already being fetched.
    var nothingFetched: NothingFetchedNotice? {
        NothingFetchedNotice(alreadyInLibrary: alreadyInLibrary, alreadyQueued: alreadyQueued)
    }
}
