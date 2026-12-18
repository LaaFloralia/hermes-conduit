#if LAA_BUILD
import SwiftUI

struct LAAStaffVoiceSettingsView: View {
    typealias Settings = LAAStaffVoiceSettings
    private let exchangeWithMac: @MainActor (LAABridgeSession, Settings.Change?) async throws -> Settings

    init() {
        exchangeWithMac = { try await $0.staffVoice($1) }
    }

    #if DEBUG
    init(initial: Settings, fixture: @escaping @MainActor (Settings.Change?) async throws -> Settings) {
        _snapshot = State(initialValue: initial)
        exchangeWithMac = { _, change in try await fixture(change) }
    }
    #endif
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scene
    @State private var snapshot: Settings?
    @State private var issue: String?
    @State private var saving = false
    @State private var requestID = UUID()
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            HStack {
                Text(verbatim: "社員電話 · Local Live").laaTextStyle(.body)
                Spacer()
                if saving || (snapshot == nil && issue == nil) { ProgressView() }
                Button { refresh += 1 } label: {
                    Text(verbatim: "更新").frame(minHeight: LAASpacing.minimumTouchTarget)
                }
                .foregroundStyle(LAAColor.link)
                .disabled(saving)
                .accessibilityIdentifier("laa.staffVoice.refresh")
            }
            if let issue {
                Text(verbatim: issue).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                    .accessibilityIdentifier("laa.staffVoice.issue")
            }
            if let snapshot {
                LAAStaffVoiceChannelView(settings: snapshot, synthesis: true, choose: save)
                LAAListDivider()
                LAAStaffVoiceChannelView(settings: snapshot, synthesis: false, choose: save)
                if snapshot.warning {
                    Text(verbatim: "Macの音声設定を確認してください。")
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                }
                if !snapshot.missing.isEmpty {
                    let names = snapshot.missing.compactMap { LAAStaff(rawValue: $0)?.name }
                    Text(verbatim: "参照音声なし：" + names.joined(separator: "、"))
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                        .accessibilityIdentifier("laa.staffVoice.missing")
                }
            }
            Text(verbatim: "Mac miniで認識・合成します。通話中の変更は次の通話から反映されます。")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
        }
        .foregroundStyle(LAAColor.text)
        .padding(LAASpacing.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
        .disabled(saving)
        .task(id: "\(bridge.revision)-\(scene == .active)-\(refresh)") {
            guard !Task.isCancelled else { return }
            requestID = UUID()
            saving = false
            guard scene == .active else { snapshot = nil; return }
            snapshot = nil
            repeat {
                if !saving { await exchange(nil) }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            } while !Task.isCancelled
        }
        .onDisappear { requestID = UUID() }
    }

    private func save(_ change: Settings.Change) {
        guard !saving, change.revision == snapshot?.revision else { return }
        saving = true
        let id = UUID()
        requestID = id
        Task {
            guard id == requestID, scene == .active else { return }
            await exchange(change)
        }
    }

    @MainActor
    private func exchange(_ change: Settings.Change?) async {
        let id = UUID()
        requestID = id
        let revision = bridge.revision
        defer { if id == requestID { saving = false } }
        do {
            let value = try await exchangeWithMac(bridge, change)
            guard !Task.isCancelled, id == requestID, bridge.revision == revision else { return }
            snapshot = value
            issue = nil
        } catch {
            guard !Task.isCancelled, id == requestID, bridge.revision == revision else { return }
            snapshot = nil
            switch error as? LAABridgeError {
            case .conflict: issue = "Macの設定と競合しました。更新して選び直してください。"
            case .other(422, _): issue = "選んだモデルは利用できません。更新して導入状況を確認してください。"
            case .other(404, _): issue = "このMacは社員電話の音声設定に対応していません。"
            case .unauthorized, .revoked, .forbidden: issue = "接続と音声設定の権限を確認してください。"
            default: issue = change == nil ? "Macの音声設定を確認できません。" : "保存結果は未確認です。更新して確認してください。"
            }
        }
    }
}

struct LAAStaffVoiceChannelView: View {
    let settings: LAAStaffVoiceSettings
    let synthesis: Bool
    let choose: (LAAStaffVoiceSettings.Change) -> Void

    var body: some View {
        let channel = synthesis ? settings.tts : settings.stt
        let axis = synthesis ? "tts" : "stt"
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: synthesis ? "音声合成（TTS）" : "音声認識（STT）").laaTextStyle(.body)
            ForEach(channel.capabilities) { option in
                Button {
                    guard option.id != channel.saved || channel.fallback else { return }
                    choose(.init(revision: settings.revision, tts: synthesis ? option.id : nil, stt: synthesis ? nil : option.id))
                } label: {
                    HStack(spacing: LAASpacing.x2) {
                        Text(verbatim: option.id.modelName).laaTextStyle(.body)
                        Spacer()
                        if !option.available {
                            Text(verbatim: LAAStaffVoiceSettings.Channel.explanation(option.reason))
                                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                        }
                        if option.id == channel.saved { Image(systemName: "checkmark") }
                    }
                    .foregroundStyle(option.available ? LAAColor.link : LAAColor.secondaryText)
                    .frame(minHeight: LAASpacing.minimumTouchTarget).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!option.available)
                .accessibilityAddTraits(option.id == channel.saved ? .isSelected : [])
                .accessibilityIdentifier("laa.staffVoice.\(axis).\(option.id.rawValue)")
            }
            Text(verbatim: channel.summary(ready: settings.ready, inCall: settings.activeCall))
                .laaTextStyle(.secondary).foregroundStyle(channel.usable ? LAAColor.secondaryText : LAAColor.attention)
                .accessibilityIdentifier("laa.staffVoice.\(axis).state")
        }
    }
}
#endif
