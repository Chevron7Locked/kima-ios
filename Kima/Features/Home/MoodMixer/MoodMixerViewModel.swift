import Foundation
import Observation

extension MoodType {
    /// Same names as the server's mix names ("Upbeat Mix", "Calm Mix").
    var label: String {
        switch self {
        case .happy:      "upbeat"
        case .party:      "energetic"
        case .chill:      "calm"
        case .sad:        "melancholic"
        case .aggressive: "intense"
        }
    }
}

/// What the mood mixer sheet loads and does: the preset counts through `PageLoad`, and a tap on a mood (fetch the
/// mix, play it, save what played, reload Home's rail, say so). The sheet renders this and forwards taps.
///
/// The presets have no error screen: a failed load toasts once and the tiles stay, disabled, as the sheet always did.
///
/// Observation: `phase` (through `presets` and `isLoading`) and `generating` are the observed properties; both
/// re-fire only `MoodMixerView`, which draws every tile from them.
@MainActor
@Observable
final class MoodMixerViewModel {
    private let page = PageLoad<[MoodBucketPreset]>(noun: "moods")

    /// The mood whose mix is being made, nil when none is: one at a time.
    private(set) var generating: MoodType?

    var isLoading: Bool { if case .loading = page.phase { true } else { false } }
    var presets: [MoodBucketPreset] { page.value ?? [] }

    /// Library tracks not yet sorted into moods (the same number on every preset).
    var pendingTracks: Int { presets.first?.pendingTracks ?? 0 }

    func trackCount(for mood: MoodType) -> Int {
        presets.first { $0.id == mood.rawValue }?.trackCount ?? 0
    }

    func loadPresets(client: KimaAPIClient, toast: ToastCenter) async {
        let outcome = await page.load { try await client.getMoodBucketPresets() }
        if outcome == .failed { toast.show("couldn't load moods", style: .error) }
    }

    /// Makes and plays one mood's mix. Answers whether the sheet should close: yes once the mix is playing, no when
    /// there was nothing to play, the request failed, or another mix is already being made.
    func generateMix(_ mood: MoodType, client: KimaAPIClient, player: PlaybackController, toast: ToastCenter,
                     onMixesReload: () async -> Void) async -> Bool {
        guard generating == nil else { return false }
        generating = mood
        defer { generating = nil }
        do {
            let mix = try await client.getMoodBucketMix(mood: mood)
            let tracks = (mix.tracks ?? []).map { $0.asTrack() }
            guard !tracks.isEmpty else {
                toast.show("not enough tracks for this mood", style: .error)
                return false
            }

            player.play(tracks: tracks, startAt: 0)

            // Save what is playing as the user's mood mix. Best-effort: playback already runs.
            try? await client.saveMoodBucketMix(mood: mood, trackIds: tracks.map(\.id))

            toast.show("playing \(mood.label) mix (\(tracks.count) \(tracks.count == 1 ? "track" : "tracks"))", style: .success)
            await onMixesReload()
            return true
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            toast.show(msg, style: .error)
            return false
        }
    }
}
