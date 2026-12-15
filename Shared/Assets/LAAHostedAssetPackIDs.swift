import Foundation

/// Apple-hosted Background Assets pack identifiers for the Hortensia app
/// bundle. Keep in sync with `scripts/laa/asset-packs/*.json` and with the
/// downloader extension allowlist. Apple asset pack identifiers must be
/// dot-free developer names (App Store Connect rejects dotted identifiers).
enum LAAHostedAssetPackID: String, CaseIterable, Sendable {
    /// Staff motion loops (docs/laa/assets/staff/**/*.mov), prefetched.
    case hortensiaStaffMotion = "HortensiaStaffMotion"
    /// On-demand Japanese voice-model assets (Qwen3-TTS / Whisper weights)
    /// once separated from the app and Bridge installers.
    case hortensiaVoiceJapanese = "HortensiaVoiceJapanese"
}
