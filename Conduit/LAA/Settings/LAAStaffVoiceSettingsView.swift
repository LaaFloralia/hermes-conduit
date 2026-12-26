#if LAA_BUILD
import SwiftUI

struct LAAStaffVoiceSettingsView: View {
    typealias Settings = LAAStaffVoiceSettings
    private let exchangeWithMac: @MainActor (LAABridgeSession, Settings.Change?) async throws -> Settings
    private let readEngineConfig: @MainActor (LAABridgeSession) async -> LAAStaffCallEngineConfig
    private let writeEngineMode: @MainActor (LAABridgeSession, LAAStaffCallEngineName) async throws -> LAAStaffCallEngineConfig

    init() {
        exchangeWithMac = { try await $0.staffVoice($1) }
        readEngineConfig = { _ in await LAAStaffCallEngineStore.shared.refresh(force: true) }
        writeEngineMode = { _, mode in try await LAAStaffCallEngineStore.shared.setMode(mode) }
    }

    #if DEBUG
    init(
        initial: Settings,
        initialEngine: LAAStaffCallEngineConfig = .fallback,
        fixture: @escaping @MainActor (Settings.Change?) async throws -> Settings,
        engineFixture: (@MainActor (LAAStaffCallEngineName?) async throws -> LAAStaffCallEngineConfig)? = nil
    ) {
        _snapshot = State(initialValue: initial)
        _engineConfig = State(initialValue: initialEngine)
        exchangeWithMac = { _, change in try await fixture(change) }
        readEngineConfig = { _ in
            if let engineFixture, let cfg = try? await engineFixture(nil) { return cfg }
            return initialEngine
        }
        writeEngineMode = { _, mode in
            if let engineFixture { return try await engineFixture(mode) }
            var next = initialEngine
            next.mode = mode
            return next
        }
    }
    #endif
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scene
    @State private var snapshot: Settings?
    @State private var engineConfig: LAAStaffCallEngineConfig = LAAStaffCallEngineStore.shared.config
    @State private var modeIssue: String?
    @State private var askOpenAI = false
    @State private var openAIAllowed = LiveVoiceProviderConsent.isGranted(.gptLive)
    @State private var issue: String?
    @State private var saving = false
    @State private var requestID = UUID()
    @State private var refresh = 0
    @AppStorage(LAAStaffGPTLiveVoice.defaultsKey) private var storedGPTLiveVoice = LAAStaffGPTLiveVoice.defaultVoice

    private var gptLiveVoice: String {
        LAAStaffGPTLiveVoice.resolved(storedGPTLiveVoice)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            HStack {
                Text(verbatim: "社員電話").laaTextStyle(.body)
                Spacer()
                if saving || (snapshot == nil && issue == nil) { ProgressView() }
                Button { refresh += 1 } label: {
                    Text(verbatim: "更新").frame(minHeight: LAASpacing.minimumTouchTarget)
                }
                .foregroundStyle(LAAColor.link)
                .disabled(saving)
                .accessibilityIdentifier("laa.staffVoice.refresh")
            }
            LAAStaffCallModeView(config: engineConfig, choose: saveMode)
            if engineConfig.mode == .gptLiveAPI {
                if openAIAllowed {
                    LiveVoiceConsentRow(mode: .gptLive)
                } else {
                    Button { askOpenAI = true } label: {
                        Text(verbatim: "OpenAIへの音声送信を確認")
                    }
                    .laaButton(.primary)
                    .accessibilityIdentifier("laa.staffCall.gpt.consent")
                }
            }
            if let modeIssue {
                Text(verbatim: modeIssue).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                    .accessibilityIdentifier("laa.staffCall.mode.issue")
            }
            LAAListDivider()
            Text(verbatim: "GPT Live 音声（サブスク）").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            ConduitMenuPicker(
                value: gptLiveVoice,
                choices: GPTLiveVoice.all.map { (id: $0.name, title: $0.label) },
                onSelect: { chosen in storedGPTLiveVoice = LAAStaffGPTLiveVoice.resolved(chosen) }
            ) {
                Text(verbatim: "GPT Live 音声").laaTextStyle(.body)
            }
            .accessibilityIdentifier("laa.staffCall.gpt.voice")
            Text(verbatim: "初期設定はJuniperです。変更は次のGPT Live通話から全社員に適用されます。")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            LAAListDivider()
            Text(verbatim: "Local Live 音声設定（ASR + TTS）").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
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
            Text(verbatim: engineConfig.mode == .gptLiveAPI
                 ? "ChatGPTサブスクの残量と1.2対応を確認して通話します。サブスクが利用できない時は従量課金のAPIへ自動切替しません。非公開固定チャンネルはLocal Liveのままです。"
                 : "Mac miniで認識・合成します。通話中の変更は次の通話から反映されます。")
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
                if !saving {
                    await exchange(nil)
                    let refreshed = await readEngineConfig(bridge)
                    if !Task.isCancelled { engineConfig = refreshed }
                }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            } while !Task.isCancelled
        }
        .sheet(isPresented: $askOpenAI) {
            LiveVoiceConsentSheet(mode: .gptLive) { allowed in
                if allowed, engineConfig.mode == .gptLiveAPI {
                    LiveVoiceProviderConsent.setGranted(true, for: .gptLive)
                }
                askOpenAI = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveVoiceProviderConsent.didChange)) { _ in
            openAIAllowed = LiveVoiceProviderConsent.isGranted(.gptLive)
        }
        .onDisappear { requestID = UUID() }
    }

    private func saveMode(_ target: LAAStaffCallEngineName) {
        guard !saving, target != engineConfig.mode else { return }
        saving = true
        let id = UUID()
        requestID = id
        let revision = bridge.revision
        Task { @MainActor in
            defer { if id == requestID { saving = false } }
            do {
                let updated = try await writeEngineMode(bridge, target)
                guard !Task.isCancelled, id == requestID, bridge.revision == revision else { return }
                engineConfig = updated
                LAAStaffCallEngineStore.shared.adopt(updated)
                if updated.mode == .gptLiveAPI, LiveVoiceProviderConsent.missing(.gptLive) != nil {
                    askOpenAI = true
                }
                modeIssue = nil
            } catch {
                guard !Task.isCancelled, id == requestID, bridge.revision == revision else { return }
                switch error as? LAABridgeError {
                case .conflict: modeIssue = "通話モードを変更できませんでした。Macの設定を確認してください。"
                case .unauthorized, .revoked, .forbidden: modeIssue = "接続と権限を確認してください。"
                default: modeIssue = "通話モードの切替を確認できません。更新して確認してください。"
                }
            }
        }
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

struct LAAStaffCallModeView: View {
    let config: LAAStaffCallEngineConfig
    let choose: (LAAStaffCallEngineName) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: "通話モード").laaTextStyle(.body)
            modeRow(
                mode: .localLive,
                title: "ASR + TTS（Local Live）",
                detail: nil,
                available: true
            )
            modeRow(
                mode: .gptLiveAPI,
                title: "GPT Live 1.2",
                detail: "ChatGPTサブスク専用",
                available: true
            )
        }
    }

    private func modeRow(mode: LAAStaffCallEngineName, title: String, detail: String?, available: Bool) -> some View {
        let selected = config.mode == mode
        return Button {
            guard available, !selected else { return }
            choose(mode)
        } label: {
            HStack(spacing: LAASpacing.x2) {
                Text(verbatim: title).laaTextStyle(.body)
                Spacer()
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(available ? LAAColor.secondaryText : LAAColor.attention)
                }
                if selected { Image(systemName: "checkmark") }
            }
            .foregroundStyle(available ? LAAColor.link : LAAColor.secondaryText)
            .frame(minHeight: LAASpacing.minimumTouchTarget).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("laa.staffCall.mode.\(mode.rawValue)")
    }
}
#endif
