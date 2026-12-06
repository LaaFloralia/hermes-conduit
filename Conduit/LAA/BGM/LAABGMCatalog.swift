#if LAA_BUILD
import Foundation

/// A verified, free, public internet-radio station for Lofi work-BGM.
/// Operator terms and stream checks are recorded in `docs/laa/BGM.md`.
struct LAABGMStation: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let broadcaster: String
    let streamURL: URL
}

enum LAABGMCatalog {
    /// Static catalog of free, public HTTPS direct radio streams verified on 2026-12-06.
    static let stations: [LAABGMStation] = [
        LAABGMStation(
            id: "fluxfm-chillhop",
            name: "FluxFM ChillHop",
            broadcaster: "FluxFM",
            streamURL: URL(string: "https://streams.fluxfm.de/Chillhop/mp3-128/streams.fluxfm.de/")!
        ),
        LAABGMStation(
            id: "fluxfm-electronic-chillout",
            name: "FluxFM Chillout",
            broadcaster: "FluxFM",
            streamURL: URL(string: "https://streams.fluxfm.de/klubradio/mp3-128/streams.fluxfm.de/")!
        ),
        LAABGMStation(
            id: "ilovemusic-chillhop",
            name: "I Love Chillhop",
            broadcaster: "I Love Music",
            streamURL: URL(string: "https://play.ilovemusic.de/ilm_ilovechillhop/mp3-192/")!
        ),
        LAABGMStation(
            id: "ilovemusic-chillout-beats",
            name: "I Love Chillout Beats",
            broadcaster: "I Love Music",
            streamURL: URL(string: "https://play.ilovemusic.de/ilm-ichillout_beats/mp3-192/")!
        ),
        LAABGMStation(
            id: "lautfm-lofi",
            name: "laut.fm Lofi",
            broadcaster: "laut.fm",
            streamURL: URL(string: "https://lofi.stream.laut.fm/lofi")!
        ),
        LAABGMStation(
            id: "lautfm-lofi-beats",
            name: "laut.fm Lofi Beats",
            broadcaster: "laut.fm",
            streamURL: URL(string: "https://lofi-beats.stream.laut.fm/lofi-beats")!
        ),
        LAABGMStation(
            id: "lautfm-lofi-radio",
            name: "laut.fm Lofi Radio",
            broadcaster: "laut.fm",
            streamURL: URL(string: "https://lofi-radio.stream.laut.fm/lofi-radio")!
        ),
    ]

    /// Picks a random station from `list` whose `id` is not in `excludedIDs`.
    static func randomStation(
        excluding excludedIDs: Set<String> = [],
        from list: [LAABGMStation] = stations,
        using pick: (Int) -> Int = { Int.random(in: 0..<$0) }
    ) -> LAABGMStation? {
        let candidates = list.filter { !excludedIDs.contains($0.id) }
        guard !candidates.isEmpty else { return nil }
        let raw = pick(candidates.count)
        let clamped = ((raw % candidates.count) + candidates.count) % candidates.count
        return candidates[clamped]
    }
}
#endif
