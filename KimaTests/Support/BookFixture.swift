@testable import Kima

extension BookSession {
    /// One hundred seconds in a single file, that file loaded: the smallest audiobook a test can play.
    static func singleFile(bookId: String = "b") -> BookSession {
        BookSession(bookId: bookId, totalDuration: 100, files: [
            AudiobookTrack(index: 1, startOffset: 0, duration: 100)], loadedFileIndex: 1)
    }
}
