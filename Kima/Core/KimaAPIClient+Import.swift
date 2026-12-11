import Foundation

// Import-initiation methods for KimaAPIClient.
// Endpoints: POST/GET /api/spotify/preview/*, POST /api/spotify/import, POST /api/spotify/import/quick.
// GET /api/spotify/imports and POST /api/spotify/import/:id/cancel already live in
// KimaAPIClient+Notifications.swift — not duplicated here.

extension KimaAPIClient {

    // MARK: - Preview

    /// POST /api/spotify/preview/start — kick off an async preview for a playlist URL.
    /// Accepts Spotify, Deezer, YouTube, SoundCloud, Bandcamp, and Mixcloud URLs.
    /// Returns a jobId; poll via `getPreviewResult` until status != "pending".
    func startPreviewJob(url: String) async throws -> String {
        let body = PreviewStartBody(url: url)
        let r: PreviewStartResponse = try await postJSON("/spotify/preview/start", body: body, authed: true)
        return r.jobId
    }

    /// GET /api/spotify/preview/:jobId — poll for a completed preview result.
    /// Returns `{ status: "pending" }` while the background job is still running.
    /// Redis TTL is 2 hours; results older than that return nil → treat as error.
    func getPreviewResult(jobId: String) async throws -> PreviewJobResult {
        try await get("/spotify/preview/\(jobId)", authed: true)
    }

    // MARK: - Import

    /// POST /api/spotify/import — start a full import backed by a completed preview.
    ///
    /// `albumMbidsToDownload`: for each entry in `preview.fetchableAlbums` use
    /// `albumMbid ?? spotifyAlbumId`. Pass `previewJobId` so the server skips re-fetching.
    func startImport(
        spotifyPlaylistId: String,
        playlistName: String,
        albumMbidsToDownload: [String],
        previewJobId: String,
        url: String? = nil
    ) async throws -> StartImportResponse {
        let body = StartImportBody(
            spotifyPlaylistId: spotifyPlaylistId,
            url: url,
            playlistName: playlistName,
            albumMbidsToDownload: albumMbidsToDownload,
            previewJobId: previewJobId
        )
        return try await postJSON("/spotify/import", body: body, authed: true)
    }

    /// POST /api/spotify/import/quick — fire-and-forget import that skips the preview step.
    /// Returns the reply: the import jobId (progress surfaces in Activity via import:progress SSE), or a
    /// refusal the caller must check with `refusal` before following the job.
    func quickImport(url: String, playlistName: String? = nil) async throws -> StartImportResponse {
        let body = QuickImportBody(url: url, playlistName: playlistName)
        return try await postJSON("/spotify/import/quick", body: body, authed: true)
    }

}

// MARK: - Request bodies

private struct PreviewStartBody: Encodable { let url: String }
private struct PreviewStartResponse: Decodable { let jobId: String }

// Zod schema uses .optional() (not .nullish()), so nil optional fields must be *omitted*
// from the JSON body — null would fail validation. Custom encode(to:) uses encodeIfPresent.

private struct QuickImportBody: Encodable {
    let url: String
    let playlistName: String?

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encodeIfPresent(playlistName, forKey: .playlistName)
    }
    private enum CodingKeys: String, CodingKey { case url, playlistName }
}

private struct StartImportBody: Encodable {
    let spotifyPlaylistId: String
    let url: String?
    let playlistName: String
    let albumMbidsToDownload: [String]
    let previewJobId: String

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(spotifyPlaylistId, forKey: .spotifyPlaylistId)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encode(playlistName, forKey: .playlistName)
        try c.encode(albumMbidsToDownload, forKey: .albumMbidsToDownload)
        try c.encode(previewJobId, forKey: .previewJobId)
    }
    private enum CodingKeys: String, CodingKey {
        case spotifyPlaylistId, url, playlistName, albumMbidsToDownload, previewJobId
    }
}

// MARK: - Response models (internal — used by ImportViewModel / ImportView)

/// Reply from POST /api/spotify/import and /import/quick. `status == "failed"` means the server refused the
/// import before queueing it (and has told the notification tray); `message` says why. Older servers send only
/// `jobId`, so `status` may be absent.
struct StartImportResponse: Decodable {
    let jobId: String
    let status: String?
    let message: String?

    /// Why the server refused to start the import, or nil when it started (web `importRefusal`).
    var refusal: String? {
        status == "failed" ? (message ?? "the import could not be started.") : nil
    }
}

/// Outer envelope from GET /api/spotify/preview/:jobId.
struct PreviewJobResult: Decodable {
    let status: String          // "pending" | "completed" | "error"
    let preview: ImportPreview?
    let error: String?
    let userId: String?
}

/// Full preview result from the server's async preview job. `matchedTracks` (large per-track array) is omitted:
/// iOS only needs the summary counts and album list to build the import request.
// All four types decode defensively; `albumsToDownload` is decoded per element via FailableDecodable, so one
// messy row (missing artist, null field, deleted account) drops only that row instead of blanking the preview.
struct ImportPreview: Decodable {
    let playlist: PreviewPlaylist
    let summary: PreviewSummary
    let albumsToDownload: [AlbumToDownload]

    /// The albums a source can fetch: the ones the import asks for, and the ones the note counts.
    var fetchableAlbums: [AlbumToDownload] { albumsToDownload.filter(\.canDownload) }

    /// The songs a source can fetch: `tracksNeeded` summed over `fetchableAlbums` (web `songsToDownload`);
    /// `summary.downloadable` counts every song the library lacks, fetchable or not. A preview whose
    /// fetchable albums carry no `tracksNeeded` at all (no server sends that) falls back to
    /// `summary.downloadable`, so the count never reads 0 for a preview that has songs to fetch.
    var songsToDownload: Int {
        let counts = fetchableAlbums.compactMap(\.tracksNeededCount)
        if !fetchableAlbums.isEmpty, counts.isEmpty { return summary.downloadable }
        return counts.reduce(0, +)
    }

    /// The middle stat tile: the fetchable songs when the user may download ("to download"), else every
    /// song the library lacks ("not in library").
    func toDownloadCount(canAcquire: Bool) -> Int {
        canAcquire ? songsToDownload : summary.downloadable
    }

    /// The line under the stats: how many albums will be downloaded, and how many no source can fetch.
    /// Nil when the preview lists no albums.
    var downloadNote: String? {
        let n = fetchableAlbums.count
        let skipped = albumsToDownload.count - n
        func albums(_ count: Int) -> String { "\(count) album\(count == 1 ? "" : "s")" }
        let why = "no MusicBrainz id, needs Soulseek"
        switch (n, skipped) {
        case (0, 0): return nil
        case (_, 0): return "\(albums(n)) will be downloaded — track progress in activity"
        case (0, _): return "\(albums(skipped)) can't be downloaded (\(why))"
        default:     return "\(albums(n)) will be downloaded; \(skipped) can't be (\(why)) — track progress in activity"
        }
    }

    private enum K: String, CodingKey { case playlist, summary, albumsToDownload }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        playlist = try c.decode(PreviewPlaylist.self, forKey: .playlist)   // itself lenient — won't throw on bad fields
        summary  = try c.decode(PreviewSummary.self, forKey: .summary)
        albumsToDownload = ((try? c.decode([FailableDecodable<AlbumToDownload>].self, forKey: .albumsToDownload)) ?? []).compactMap(\.value)
    }
}

struct PreviewPlaylist: Decodable {
    let id: String
    let name: String
    let description: String?
    let owner: String
    let imageUrl: String?
    let trackCount: Int

    private enum K: String, CodingKey { case id, name, description, owner, imageUrl, trackCount }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id          = (try? c.decode(String.self, forKey: .id))    ?? ""
        name        = (try? c.decode(String.self, forKey: .name))  ?? "playlist"
        description =  try? c.decode(String.self, forKey: .description)
        owner       = (try? c.decode(String.self, forKey: .owner)) ?? ""
        imageUrl    =  try? c.decode(String.self, forKey: .imageUrl)
        trackCount  = (try? c.decode(Int.self, forKey: .trackCount)) ?? 0
    }
}

struct PreviewSummary: Decodable {
    let total: Int
    let inLibrary: Int
    let downloadable: Int
    let notFound: Int

    private enum K: String, CodingKey { case total, inLibrary, downloadable, notFound }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        total        = (try? c.decode(Int.self, forKey: .total))        ?? 0
        inLibrary    = (try? c.decode(Int.self, forKey: .inLibrary))    ?? 0
        downloadable = (try? c.decode(Int.self, forKey: .downloadable)) ?? 0
        notFound     = (try? c.decode(Int.self, forKey: .notFound))     ?? 0
    }
}

struct AlbumToDownload: Decodable {
    let spotifyAlbumId: String
    let albumName: String
    let artistName: String
    let albumMbid: String?
    /// How many songs of the album the library lacks: the length of the server's `tracksNeeded` array,
    /// which the app does not show. Nil when the server sent none.
    let tracksNeededCount: Int?
    /// False when no source can fetch the album (no MusicBrainz match and no Soulseek). Missing on older
    /// previews, which means downloadable.
    let downloadable: Bool?
    /// Web `canDownload`: an album with no `downloadable` mark is downloadable.
    var canDownload: Bool { downloadable != false }
    /// Identifier to send in `albumMbidsToDownload`. Prefers MusicBrainz MBID; falls back
    /// to Spotify album ID (the server accepts either via `.includes(a.albumMbid || a.spotifyAlbumId)`).
    var downloadId: String { albumMbid ?? spotifyAlbumId }

    private enum K: String, CodingKey { case spotifyAlbumId, albumName, artistName, albumMbid, downloadable, tracksNeeded }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        spotifyAlbumId = (try? c.decode(String.self, forKey: .spotifyAlbumId)) ?? ""
        albumName      = (try? c.decode(String.self, forKey: .albumName))      ?? "unknown album"
        artistName     = (try? c.decode(String.self, forKey: .artistName))     ?? "unknown artist"
        albumMbid      =  try? c.decode(String.self, forKey: .albumMbid)
        downloadable   =  try? c.decode(Bool.self, forKey: .downloadable)
        tracksNeededCount = (try? c.decode([TrackNeeded].self, forKey: .tracksNeeded))?.count
    }

    /// One `tracksNeeded` entry, counted and not read.
    private struct TrackNeeded: Decodable {}
}
