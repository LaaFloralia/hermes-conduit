import Foundation

/// Apple-hosted Background Assets pack identifiers for the Hortensia app
/// bundle. Keep in sync with `scripts/laa/asset-packs/*.json` and with the
/// downloader extension allowlist.
enum LAAHostedAssetPackID: String, CaseIterable, Sendable {
    /// Staff motion loops (docs/laa/assets/staff/**/*.mov), prefetched.
    case hortensiaStaffMotion = "com.laa-inc.laa.assets.hortensia-staff-motion"
    /// On-demand Japanese voice-model assets (Qwen3-TTS / Whisper weights)
    /// once separated from the app and Bridge installers.
    case hortensiaVoiceJapanese = "com.laa-inc.laa.assets.hortensia-voice-ja"
}
