#if LAA_BUILD && DEBUG
import Foundation

/// `-LAA_BGM_FIXTURE`: the real player over five made-up tapes, with an engine that makes no sound and a
/// repository that fetches nothing. For UI tests and the launch film's screen recordings.
enum LAABGMFixture {
    static let launchArgument = "-LAA_BGM_FIXTURE"
    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains(launchArgument) }

    static let tracks: [LAABGMOfficialTrack] = [
        ("greenhouse", "Morning Greenhouse", 72, "Clear focus"), ("rain", "Rain on Glass", 78, "Quiet"),
        ("ajisai", "Ajisai Lane", 84, "Warm"), ("desk", "Night Desk", 68, "Late hours"), ("letters", "Letters Home", 80, "Gentle"),
    ].map { LAABGMOfficialTrack(id: "fixture-\($0.0)", title: $0.1, bpm: $0.2, mood: $0.3, durationSec: 40) }

    @MainActor static func player() -> LAABGMPlayer {
        LAABGMPlayer(officialTracks: tracks, engine: SilentEngine(), repository: Repository(), defaults: nil)
    }

    @MainActor private final class SilentEngine: LAABGMPlaybackEngine {
        var onEvent: ((LAABGMPlaybackEvent) -> Void)?
        func loadAndPlay(url: URL) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                self?.onEvent?(.playing)
            }
        }
        func pause() {}
        func stop() {}
    }

    @MainActor private final class Repository: LAABGMTrackRepository {
        private let nowhere = URL(fileURLWithPath: "/dev/null")
        func loadCachedManifest() -> [LAABGMOfficialTrack] { tracks }
        func fetchManifest(bridge: LAABridgeSession) async throws -> [LAABGMOfficialTrack] { tracks }
        func cachedFileURL(for track: LAABGMOfficialTrack) -> URL? { nowhere }
        func resolvePlayableFileURL(for track: LAABGMOfficialTrack, bridge: LAABridgeSession?) async throws -> URL { nowhere }
    }
}
#endif
