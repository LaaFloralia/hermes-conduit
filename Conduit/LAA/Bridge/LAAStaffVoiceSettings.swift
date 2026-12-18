#if LAA_BUILD
import Foundation

/// A fresh observation, not a device preference or a staff LLM setting.
struct LAAStaffVoiceSettings: Decodable, Equatable {
    enum Engine: String, Codable, Identifiable {
        case irodori, qwen3, whisper, haas
        var id: String { rawValue }
        /// Official model names are invariant, including case and version number.
        var modelName: String {
            switch self {
            case .irodori: "Irodori-TTS"
            case .qwen3: "Qwen3-TTS"
            case .whisper: "Whisper"
            case .haas: "Haas"
            }
        }
    }
    struct Capability: Decodable, Equatable, Identifiable {
        let id: Engine
        let available: Bool
        let reason: String?
    }
    struct Channel: Decodable, Equatable {
        enum State: String, Decodable { case active, pending, standby, overridden, fallback, unavailable }
        let saved: Engine
        let effective, next, runtime, active: Engine?
        let state: State
        let verified, fallback, override: Bool
        let reason: String?
        let capabilities: [Capability]

        // wp2 can infer the requested engine from config while idle. Only
        // call-pinned TTS or worker-verified STT is runtime evidence.
        var observed: Engine? {
            switch saved {
            case .irodori, .qwen3: active
            case .haas, .whisper: verified ? runtime : nil
            }
        }
        var usable: Bool {
            !fallback && !override && state != .unavailable && next == saved
                && capabilities.contains { $0.id == saved && $0.available }
        }

        func summary(ready: Bool, inCall: Bool) -> String {
            var lines = ["保存：\(saved.modelName)"]
            if let observed, inCall || ready {
                lines.append("\(inCall ? "通話中" : "稼働")：\(observed.modelName)")
            } else {
                if let effective { lines.append("実効設定：\(effective.modelName)") }
                lines.append(inCall || ready ? "稼働未確認" : "待機中・稼働未確認")
            }
            if state == .pending || next != effective {
                lines.append("次回：\(next?.modelName ?? "利用不可")")
            }
            if state == .unavailable || next == nil { lines.append("利用不可") }
            if fallback { lines.append("代替エンジンを使用") }
            if override { lines.append("Macの環境設定が優先されます") }
            if let reason { lines.append(Self.explanation(reason)) }
            return lines.joined(separator: " · ")
        }

        static func explanation(_ code: String?) -> String {
            switch code {
            case "model_not_installed": "モデル未導入"
            case "runtime_missing", "binary_missing", "speech_binary_missing": "音声処理ソフト未導入"
            case "default_reference_missing", "no_approved_staff_voices": "参照音声なし"
            case "stt_inference_failed": "直前の認識に失敗"
            case "startup_timeout", "worker_timeout": "応答がタイムアウトしました"
            case "unsupported_sample_rate": "音声形式に非対応"
            case "env_override_active": "Macの設定と競合"
            case "service_unreachable": "音声サービスに接続できません"
            default: "音声処理を利用できません"
            }
        }
    }
    let revision: String
    let activeCall, ready, warning: Bool
    let missing: [String]
    let tts, stt: Channel

    func canStart(_ staff: LAAStaff) -> Bool {
        !warning && !missing.contains(staff.rawValue) && tts.usable && stt.usable
    }

    struct Change: Encodable, Equatable {
        let revision: String
        let tts, stt: Engine?
    }
}

@MainActor
extension LAABridgeSession {
    func staffVoice(_ change: LAAStaffVoiceSettings.Change? = nil) async throws -> LAAStaffVoiceSettings {
        do {
            let response: LAABridgeResponse<LAAStaffVoiceSettings> = try await request(
                method: change == nil ? "GET" : "PATCH", path: "/v1/calls/voice-settings",
                jsonBody: try change.map { try JSONEncoder().encode($0) }, timeout: 7)
            return response.data
        } catch let error as LAABridgeHTTPError {
            throw error.legacyError
        }
    }
}
#endif
