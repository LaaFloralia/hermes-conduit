#if LAA_BUILD
import Foundation

/// Source family for Hortensia's Work BGM player.
enum LAABGMSource: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Mastered LAA official dopamine-focus instrumental tracks hosted via Bridge & cached locally.
    case official
    /// Free public HTTPS Lofi internet-radio streams (`docs/laa/BGM.md`).
    case lofiRadio

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .official: return String("LAA Official")
        case .lofiRadio: return String("Lofi Radio")
        }
    }
}

/// Repeat behavior for finite LAA official Work BGM tracks.
enum LAABGMLoopMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case loopOne
    case loopAll
    case shuffle

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .loopOne: return String("Loop One")
        case .loopAll: return String("Loop All")
        case .shuffle: return String("Shuffle")
        }
    }
}

/// Mastered LAA official focus track described by Bridge `/v1/bgm/manifest`.
struct LAABGMOfficialTrack: Identifiable, Equatable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let titleJa: String?
    let category: String?
    let style: String?
    let bpm: Int?
    let key: String?
    let mood: String?
    let useCase: String?
    let durationSec: Double?
    let recommendedPlaybackGainDb: Double
    let loopRecommended: Bool
    let loopSeamType: String?
    let contentType: String?
    let sizeBytes: Int?
    let sha256: String?
    let streamPath: String

    init(
        id: String,
        title: String,
        titleJa: String? = nil,
        category: String? = "work-bgm",
        style: String? = "dopamine-focus",
        bpm: Int? = nil,
        key: String? = nil,
        mood: String? = nil,
        useCase: String? = nil,
        durationSec: Double? = nil,
        recommendedPlaybackGainDb: Double = -2.0,
        loopRecommended: Bool = true,
        loopSeamType: String? = nil,
        contentType: String? = "audio/mp4",
        sizeBytes: Int? = nil,
        sha256: String? = nil,
        streamPath: String? = nil
    ) {
        self.id = id
        self.title = title
        self.titleJa = titleJa
        self.category = category
        self.style = style
        self.bpm = bpm
        self.key = key
        self.mood = mood
        self.useCase = useCase
        self.durationSec = durationSec
        self.recommendedPlaybackGainDb = recommendedPlaybackGainDb
        self.loopRecommended = loopRecommended
        self.loopSeamType = loopSeamType
        self.contentType = contentType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.streamPath = streamPath ?? "/v1/bgm/tracks/\(id)"
    }

    enum CodingKeys: String, CodingKey {
        case id, title, titleJa, category, style, bpm, key, mood, useCase
        case durationSec, recommendedPlaybackGainDb, loopRecommended, loopSeamType
        case contentType, sizeBytes, sha256, streamPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        titleJa = try c.decodeIfPresent(String.self, forKey: .titleJa)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        style = try c.decodeIfPresent(String.self, forKey: .style)
        bpm = try c.decodeIfPresent(Int.self, forKey: .bpm)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        mood = try c.decodeIfPresent(String.self, forKey: .mood)
        useCase = try c.decodeIfPresent(String.self, forKey: .useCase)
        durationSec = try c.decodeIfPresent(Double.self, forKey: .durationSec)
        recommendedPlaybackGainDb = try c.decodeIfPresent(Double.self, forKey: .recommendedPlaybackGainDb) ?? -2.0
        loopRecommended = try c.decodeIfPresent(Bool.self, forKey: .loopRecommended) ?? true
        loopSeamType = try c.decodeIfPresent(String.self, forKey: .loopSeamType)
        contentType = try c.decodeIfPresent(String.self, forKey: .contentType)
        sizeBytes = try c.decodeIfPresent(Int.self, forKey: .sizeBytes)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        streamPath = try c.decodeIfPresent(String.self, forKey: .streamPath) ?? "/v1/bgm/tracks/\(id)"
    }

    /// Formatted `m:ss` duration for settings metadata display.
    var formattedDuration: String? {
        guard let durationSec, durationSec.isFinite, durationSec > 0 else { return nil }
        let rounded = Int(durationSec.rounded())
        let minutes = rounded / 60
        let seconds = rounded % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// Compact technical metadata line (e.g. `120 BPM · 2:08`).
    var technicalBadgeText: String? {
        var parts: [String] = []
        if let bpm, bpm > 0 { parts.append("\(bpm) BPM") }
        if let formattedDuration { parts.append(formattedDuration) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Subtitle for Now Playing (e.g. `LAA Official · 朝の歩調`).
    var nowPlayingArtist: String {
        if let titleJa, !titleJa.isEmpty {
            return "LAA Official · \(titleJa)"
        }
        return "LAA Official"
    }
}

struct LAABGMManifestResponse: Codable, Equatable, Sendable {
    let schema: String?
    let generatedAtUtc: String?
    let tracks: [LAABGMOfficialTrack]
}

/// Perceptual volume + mastering gain trim calculation.
enum LAABGMVolumeMath {
    static let defaultUserVolume: Double = 0.75

    /// Combines user slider position (`0.0...1.0`) with track-level mastering trim
    /// (e.g. `-2.0 dB` for ~ -16 LUFS multi-hour listening comfort).
    static func effectiveGain(userVolume: Double, trackGainDb: Double = 0.0) -> Float {
        let clampedVolume = min(max(userVolume.isFinite ? userVolume : defaultUserVolume, 0.0), 1.0)
        guard clampedVolume > 0.0001 else { return 0.0 }
        let clampedDb = min(max(trackGainDb.isFinite ? trackGainDb : 0.0, -18.0), 0.0)
        let trimMultiplier = pow(10.0, clampedDb / 20.0)
        // Perceptual taper gives finer quiet-end control for background focus work.
        let perceptual = pow(clampedVolume, 1.6)
        return Float(min(max(perceptual * trimMultiplier, 0.0), 1.0))
    }
}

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

    /// Picks a random official track from `list` whose `id` is not in `excludedIDs`.
    static func randomOfficialTrack(
        excluding excludedIDs: Set<String> = [],
        from list: [LAABGMOfficialTrack],
        using pick: (Int) -> Int = { Int.random(in: 0..<$0) }
    ) -> LAABGMOfficialTrack? {
        let candidates = list.filter { !excludedIDs.contains($0.id) }
        guard !candidates.isEmpty else { return nil }
        let raw = pick(candidates.count)
        let clamped = ((raw % candidates.count) + candidates.count) % candidates.count
        return candidates[clamped]
    }
}
#endif
