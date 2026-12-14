#if LAA_BUILD
import SwiftUI

enum LAAHaruSettingsState: Equatable {
    case checking
    case unavailable
    case disabled
    case stopped
    case starting
    case ready
    case cuCap

    static func resolve(
        status: HaruRuntimeStatus?,
        loading: Bool,
        startingRequest: Bool,
        cuCapReached: Bool
    ) -> LAAHaruSettingsState {
        if loading && status == nil { return .checking }
        guard let status else { return .unavailable }
        if !status.enabled { return .disabled }
        if status.state == "ready" { return .ready }
        if startingRequest || status.state == "starting" { return .starting }
        if cuCapReached || status.state == "cu_cap" || status.reason == "haru_cu_cap" || status.cuCapReached == true {
            return .cuCap
        }
        if status.state == "stopped" || status.state == "expired" { return .stopped }
        return .unavailable
    }

    var label: String {
        switch self {
        case .checking: return LAAHaruCopy.statusChecking
        case .unavailable: return LAAHaruCopy.statusUnavailable
        case .disabled: return LAAHaruCopy.statusDisabled
        case .stopped: return LAAHaruCopy.statusStopped
        case .starting: return LAAHaruCopy.statusStarting
        case .ready: return LAAHaruCopy.statusReady
        case .cuCap: return LAAHaruCopy.statusCuCap
        }
    }

    var canStart: Bool {
        switch self {
        case .stopped, .cuCap: return true
        case .checking, .unavailable, .disabled, .starting, .ready: return false
        }
    }

    var canStop: Bool {
        switch self {
        case .ready, .starting: return true
        case .checking, .unavailable, .disabled, .stopped, .cuCap: return false
        }
    }
}

/// Settings card for Haru full-duplex voice calls (strict non-confidential / no-recording guardrails).
/// Mounted under `LAAMacSettingsCard` in Settings › 接続.
struct LAAHaruCallSettingsRow: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var optIn = LAAHaruOptInStore.shared

    @State private var status: HaruRuntimeStatus?
    @State private var loading = false
    @State private var starting = false
    @State private var stopping = false
    @State private var cuCapReached = false
    @State private var feedback: String?
    @State private var showNoticeAlert = false

    private var isPromoted: Bool {
        status?.promoted ?? LAAStaffCallEngineStore.shared.config.haruPromoted
    }
    private var isOptedIn: Bool { optIn.effectiveEnabled(promoted: isPromoted) }
    private var settingsState: LAAHaruSettingsState {
        LAAHaruSettingsState.resolve(
            status: status,
            loading: loading,
            startingRequest: starting,
            cuCapReached: cuCapReached
        )
    }
    private var canStartVM: Bool { settingsState.canStart }
    private var canStopVM: Bool {
        settingsState.canStop || (status?.originConnected == true)
    }

    private var statusColor: Color {
        switch settingsState {
        case .ready: return LAAColor.link
        case .cuCap: return LAAColor.end
        case .checking, .unavailable, .disabled, .stopped, .starting: return LAAColor.secondaryText
        }
    }

    private var activeCallRouteSummary: String {
        LAAHaruCopy.activeCallRouteSummary(
            config: LAAStaffCallEngineStore.shared.config,
            haruStatus: status,
            optedIn: isOptedIn
        )
    }

    private var voiceSlotSummary: String {
        LAAHaruCopy.voiceSlotReadinessSummary(slots: status?.voiceSlots)
    }

    var body: some View {
        LAAListSurface {
            VStack(alignment: .leading, spacing: LAASpacing.x3) {
                HStack(spacing: LAASpacing.x3) {
                    Image(systemName: "waveform.circle")
                        .foregroundStyle(LAAColor.link)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: LAAHaruCopy.settingsTitle(promoted: isPromoted))
                            .laaTextStyle(.body)
                            .foregroundStyle(LAAColor.text)
                            .accessibilityIdentifier("laa.settings.haru.title")
                        Text(verbatim: LAAHaruCopy.settingsSubtitle(promoted: isPromoted))
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityIdentifier("laa.settings.haru.subtitle")
                    }
                    Spacer()
                    Text(verbatim: settingsState.label)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(statusColor)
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
                    Text(verbatim: LAAHaruCopy.toggleLabel(promoted: isPromoted))
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                }
                .toggleStyle(.laaLiquidGlass)
                .accessibilityIdentifier("laa.settings.haru.toggle")

                HStack(spacing: LAASpacing.x2) {
                    Text(verbatim: LAAHaruCopy.activeCallRouteRowLabel)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                    Spacer()
                    Text(verbatim: activeCallRouteSummary)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.text)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("laa.settings.call-route")
                }

                HStack(spacing: LAASpacing.x2) {
                    Text(verbatim: LAAHaruCopy.voiceSlotRowLabel)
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
                        Text(verbatim: LAAHaruCopy.modelRowLabel)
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
                        .foregroundStyle(settingsState == .cuCap ? LAAColor.end : LAAColor.secondaryText)
                        .accessibilityIdentifier("laa.settings.haru.feedback")
                }

                HStack(spacing: LAASpacing.x4) {
                    Button {
                        Task { await startRuntime() }
                    } label: {
                        Text(verbatim: starting || settingsState == .starting ? LAAHaruCopy.startingVM : LAAHaruCopy.startVMButton)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(minHeight: LAASpacing.minimumTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .disabled(!canStartVM || starting || stopping || loading)
                    .foregroundStyle(canStartVM && !starting && !stopping && !loading ? LAAColor.link : LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.settings.haru.start")

                    Button(role: .destructive) {
                        Task { await stopRuntime() }
                    } label: {
                        Text(verbatim: stopping ? LAAHaruCopy.stoppingVM : LAAHaruCopy.stopVMButton)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(minHeight: LAASpacing.minimumTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .disabled(!canStopVM || stopping || starting)
                    .foregroundStyle(canStopVM && !stopping && !starting ? LAAColor.end : LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.settings.haru.stop")

                    Spacer(minLength: 0)

                    Button {
                        Task { await refreshStatus() }
                    } label: {
                        Text(verbatim: LAAHaruCopy.refreshButton)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(minHeight: LAASpacing.minimumTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .disabled(loading || stopping || starting)
                    .foregroundStyle(LAAColor.link)
                    .accessibilityIdentifier("laa.settings.haru.refresh")
                }
                .laaTextStyle(.body)
            }
            .padding(LAASpacing.x4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: bridge.revision) {
            guard bridge.status == .paired else { status = nil; return }
            await refreshStatus()
        }
        .alert(Text(verbatim: LAAHaruCopy.noticeTitle(promoted: isPromoted)), isPresented: $showNoticeAlert) {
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
            Text(verbatim: LAAHaruCopy.noticeBody(promoted: isPromoted))
        }
    }

    private func refreshStatus(preserveFeedback: Bool = false) async {
        guard bridge.status == .paired else { return }
        loading = true
        defer { loading = false }
        let client = HaruBridgeGrantClient(makeSession: { bridge })
        if let fresh = try? await client.status() {
            status = fresh
            if fresh.state == "ready" || fresh.state == "starting" {
                cuCapReached = false
            } else if fresh.state == "cu_cap" || fresh.reason == "haru_cu_cap" || fresh.cuCapReached == true {
                cuCapReached = true
            }
            if !preserveFeedback {
                feedback = nil
            }
        }
        await LAAStaffCallEngineStore.shared.refresh()
    }

    private func startRuntime() async {
        guard bridge.status == .paired else { return }
        starting = true
        defer { starting = false }
        let client = HaruBridgeGrantClient(makeSession: { bridge })
        do {
            let res = try await client.requestStart()
            cuCapReached = false
            switch res.state {
            case "already_starting":
                feedback = LAAHaruCopy.alreadyStartingVM
            case "ready":
                feedback = LAAHaruCopy.alreadyReadyVM
            default:
                feedback = LAAHaruCopy.startedVM
            }
        } catch let httpError as LAABridgeHTTPError {
            if httpError.status == 429 || httpError.code == "haru_cu_cap" {
                cuCapReached = true
                feedback = LAAHaruCopy.startVMCuCap
            } else if httpError.code == "haru_disabled" {
                feedback = LAAHaruCopy.startVMDisabled
            } else {
                feedback = LAAHaruCopy.startVMFailed
            }
        } catch let bridgeError as LAABridgeError {
            switch bridgeError {
            case .rateLimited:
                cuCapReached = true
                feedback = LAAHaruCopy.startVMCuCap
            case .other(let statusCode, let code) where statusCode == 429 || code == "haru_cu_cap":
                cuCapReached = true
                feedback = LAAHaruCopy.startVMCuCap
            case .other(_, let code) where code == "haru_disabled":
                feedback = LAAHaruCopy.startVMDisabled
            default:
                feedback = LAAHaruCopy.startVMFailed
            }
        } catch {
            feedback = LAAHaruCopy.startVMFailed
        }
        await refreshStatus(preserveFeedback: true)
    }

    private func stopRuntime() async {
        guard bridge.status == .paired else { return }
        stopping = true
        defer { stopping = false }
        let client = HaruBridgeGrantClient(makeSession: { bridge })
        do {
            let res = try await client.stopRuntime()
            cuCapReached = false
            feedback = res.stopped ? LAAHaruCopy.stoppedVM : LAAHaruCopy.stopVMUnconfirmed
        } catch {
            feedback = LAAHaruCopy.stopVMFailed
        }
        await refreshStatus(preserveFeedback: true)
    }
}
#endif
