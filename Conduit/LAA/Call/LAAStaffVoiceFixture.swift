#if LAA_BUILD && DEBUG
import SwiftUI

/// Isolated fixture: the real settings view with an in-memory, active call.
struct LAAStaffVoiceFixture: View {
    typealias Settings = LAAStaffVoiceSettings
    @StateObject private var bridge = LAABridgeSession(statusForTesting: .unpaired)
    @State private var tts = Settings.Engine.qwen3
    @State private var stt = Settings.Engine.whisper

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                LAASectionHeader("Employee Calls")
                LAAStaffVoiceSettingsView(initial: Self.sample(tts: tts, stt: stt), fixture: exchange)
            }
            .padding(LAASpacing.x4)
        }
        .environmentObject(bridge)
        .background(LAAColors.paper)
    }

    private func exchange(_ patch: Settings.Change?) async throws -> Settings {
        if let engine = patch?.tts { tts = engine }
        if let engine = patch?.stt { stt = engine }
        return Self.sample(tts: tts, stt: stt)
    }

    static func sample(tts: Settings.Engine, stt: Settings.Engine) -> Settings {
        func channel(_ saved: Settings.Engine, _ options: [Settings.Engine]) -> Settings.Channel {
            let active = options[0]
            return .init(saved: saved, effective: active, next: saved, runtime: active, active: active,
                         state: saved == active ? .active : .pending, verified: active == .whisper,
                         fallback: false, override: false, reason: nil,
                         capabilities: options.map { .init(id: $0, available: true, reason: nil) })
        }
        return .init(revision: "v1:empty", activeCall: true, ready: true, warning: false, missing: ["cto"],
                     tts: channel(tts, [.qwen3, .irodori]), stt: channel(stt, [.whisper, .haas]))
    }
}
#endif
