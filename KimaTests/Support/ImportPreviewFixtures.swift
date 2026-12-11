import Foundation

/// The server's import preview as JSON, for tests that decode an `ImportPreview` or serve one from a stub
/// (`ImportViewModelConfirmTests`, `ImportPreviewSongsToDownloadTests`).
enum ImportPreviewFixtures {
    /// One `albumsToDownload` entry. Optional fields are left out when nil; `tracks` is the number of
    /// `tracksNeeded` entries (nil leaves the key out, 0 sends an empty list).
    static func album(_ id: String, mbid: String? = nil, tracks: Int? = nil, downloadable: Bool? = nil) -> String {
        let mbidField = mbid.map { #","albumMbid":"\#($0)""# } ?? ""
        let downloadableField = downloadable.map { #","downloadable":\#($0)"# } ?? ""
        let tracksField = tracks.map { count in
            let entries = (0..<count).map { #"{"id":"t\#($0)","title":"T"}"# }.joined(separator: ",")
            return #","tracksNeeded":[\#(entries)]"#
        } ?? ""
        return #"{"spotifyAlbumId":"\#(id)","albumName":"A \#(id)","artistName":"B"\#(mbidField)\#(downloadableField)\#(tracksField)}"#
    }

    /// The preview object: playlist, a summary whose `downloadable` is `summaryDownloadable` (the key is left
    /// out when nil), and `albums` (entries from `album(_:...)`).
    static func preview(albums: [String] = [], summaryDownloadable: Int? = nil) -> String {
        let summary = summaryDownloadable.map { #"{"downloadable":\#($0)}"# } ?? "{}"
        return #"{"playlist":{"id":"pl","name":"Mix"},"summary":\#(summary),"albumsToDownload":[\#(albums.joined(separator: ","))]}"#
    }
}
