#if LAA_BUILD
import SwiftUI

/// Settings card for Haru full-duplex voice calls (verification lane, strict non-confidential guardrails).
/// Mounted under `LAAMacSettingsCard` in Settings › 接続.
struct LAAHaruCallSettingsRow: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var optIn = LAAHaruOptInStore.shared

    @State private var status: HaruRuntimeStatus?
    @State private var loading = false
    @State private var stopping = false
    @State private var feedback: String?
    @State private var showNoticeAlert = false

    private var isPromoted: Bool { status?.promoted == true }
    private var isOptedIn: Bool { optIn.effectiveEnabled(promoted: isPromoted) }
    private var canStopVM: Bool {
        guard let status else { return false }
        return status.originConnected || status.state == "ready" || status.state == "starting"
    }

    private var statusLabel: String {
        if loading && status == nil { return LAAHaruCopy.statusChecking }
        guard let status else { return LAAHaruCopy.statusUnavailable }
        if !status.enabled { return LAAHaruCopy.statusDisabled }
        switch status.state {
        case "ready": return LAAHaruCopy.statusReady
        case "starting": return LAAHaruCopy.statusStarting
        case "stopped", "expired": return LAAHaruCopy.statusStopped
        default: return LAAHaruCopy.statusUnavailable
        }
    }

    private var voiceSlotSummary: String {
        guard let slots = status?.voiceSlots, !slots.isEmpty else {
            return LAAHaruCopy.voiceSlotDefaultSummary
        }
        let customCount = slots.filter(\.isCustom).count
        if customCount == 0 {
            return LAAHaruCopy.voiceSlotDefaultSummary
        }
        return "\(LAAHaruCopy.voiceSlotDefaultSummary) + カスタム \(customCount)名"
    }

    var body: some View {
        LAAListSurface {
            VStack(alignment: .leading, spacing: LAASpacing.x3) {
                HStack(spacing: LAASpacing.x3) {
                    Image(systemName: "waveform.circle")
                        .foregroundStyle(LAAColor.link)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: LAAHaruCopy.settingsTitle)
                            .laaTextStyle(.body)
                            .foregroundStyle(LAAColor.text)
                        Text(verbatim: LAAHaruCopy.settingsSubtitle)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    Spacer()
                    Text(verbatim: statusLabel)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(status?.available == true ? LAAColor.link : LAAColor.secondaryText)
                        .accessibilityIdentifier("laa.settings.haru.status")
                }

                Toggle(isOn: Binding(
                    get: { isOptedIn },
                    set: { newValue in
                        if newValue && !optIn.hasAcknowledgedNotice {
                            showNoticeAlert = true
                        } else {
                            optIn.setExplicitChoice(newValue)
                            Task { await LAAStaffCallEngineStore.shared.refresh() }
                        }
                    }
                )) {
                    Text(verbatim: isPromoted ? "Haruを既定で使う" : "この端末でHaruを試す")
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                }
                .tint(LAAColor.link)
                .accessibilityIdentifier("laa.settings.haru.toggle")

                HStack(spacing: LAASpacing.x2) {
                    Text(verbatim: "参照音声")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                    Spacer()
                    Text(verbatim: voiceSlotSummary)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityIdentifier("laa.settings.haru.voices")
                }

                if let model = status?.model {
                    HStack(spacing: LAASpacing.x2) {
                        Text(verbatim: "モデル")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                        Spacer()
                        Text(verbatim: [model, status?.relayRegion].compactMap { $0 }.joined(separator: " · "))
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }

                if let feedback {
                    Text(verbatim: feedback)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                }

                HStack(spacing: LAASpacing.x4) {
                    Button {
                        Task { await refreshStatus() }
                    } label: {
                        Text(verbatim: "状態を更新")
                            .frame(minHeight: LAASpacing.minimumTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .disabled(loading || stopping)
                    .accessibilityIdentifier("laa.settings.haru.refresh")

                    if canStopVM {
                        Button(role: .destructive) {
                            Task { await stopRuntime() }
                        } label: {
                            Text(verbatim: stopping ? LAAHaruCopy.stoppingVM : LAAHaruCopy.stopVMButton)
                                .frame(minHeight: LAASpacing.minimumTouchTarget)
                                .contentShape(Rectangle())
                        }
                        .disabled(stopping)
                        .foregroundStyle(LAAColor.end)
                        .accessibilityIdentifier("laa.settings.haru.stop")
                    }
                }
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.link)
            }
            .padding(LAASpacing.x4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: bridge.revision) {
            guard bridge.status == .paired else { status = nil; return }
            await refreshStatus()
        }
        .alert(Text(verbatim: LAAHaruCopy.noticeTitle), isPresented: $showNoticeAlert) {
            Button {
                optIn.acknowledgeNotice()
                optIn.setExplicitChoice(true)
                Task { await LAAStaffCallEngineStore.shared.refresh() }
            } label: {
                Text(verbatim: LAAHaruCopy.noticeConfirm)
            }
            Button(role: .cancel) {
            } label: {
                Text(verbatim: LAACopy.cancel)
            }
        } message: {
            Text(verbatim: LAAHaruCopy.noticeBody)
        }
    }

    private func refreshStatus() async {
        guard bridge.status == .paired else { return }
        loading = true
        defer { loading = false }
        let client = HaruBridgeGrantClient(makeSession: { bridge })
        if let fresh = try? await client.status() {
            status = fresh
            feedback = nil
        }
        await LAAStaffCallEngineStore.shared.refresh()
    }

    private func stopRuntime() async {
        guard bridge.status == .paired else { return }
        stopping = true
        defer { stopping = false }
        let client = HaruBridgeGrantClient(makeSession: { bridge })
        do {
            let res = try await client.stopRuntime()
            feedback = res.stopped ? LAAHaruCopy.stoppedVM : "停止を確認できませんでした"
        } catch {
            feedback = "Haru VMの停止に失敗しました"
        }
        await refreshStatus()
    }
}
#endif
