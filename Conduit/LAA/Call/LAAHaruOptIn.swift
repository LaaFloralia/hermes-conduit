#if LAA_BUILD
import Combine
import Foundation

enum LAAHaruBackend: Equatable {
    case modal
    case colab
    case unknown

    init(rawValue: String?) {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            self = .colab
            return
        }
        switch trimmed {
        case "modal": self = .modal
        case "colab": self = .colab
        default: self = .unknown
        }
    }

    var routeLabel: String {
        switch self {
        case .modal: return "Modal HARU"
        case .colab: return "Colab HARU"
        case .unknown: return "HARU"
        }
    }
}

enum LAAHaruCopy {
    static func settingsTitle(promoted: Bool) -> String {
        promoted ? "Haru通話" : "Haru通話（検証用）"
    }

    static func settingsSubtitle(promoted: Bool) -> String {
        promoted ? "低遅延の音声通話（機密NG・記録なし）" : "低遅延の検証用音声通話（機密NG・記録なし）"
    }

    static func toggleLabel(promoted: Bool) -> String {
        promoted ? "Haruを既定で使う" : "この端末でHaruを試す"
    }

    static func activeBanner(promoted: Bool) -> String {
        promoted ? "Haru（機密NG・記録なし）" : "Haru・検証用（機密NG・記録なし）"
    }

    @MainActor
    static var activeBanner: String {
        activeBanner(promoted: LAAStaffCallEngineStore.shared.config.haruPromoted)
    }

    static func noticeTitle(promoted: Bool) -> String {
        promoted ? "Haru音声通話" : "Haru音声通話（検証用）"
    }

    static func noticeBody(promoted: Bool) -> String {
        if promoted {
            return "Haruは一時的なGPUランタイム上で動く低遅延の音声通話です。機密情報・個人情報・Docの内容は話さないでください。会話の記録は保存されず、AI社員の記憶やツールも使えません。接続できない時は自動で通常の通話に切り替わります。"
        }
        return "Haruは一時的なGPUランタイム上で動く検証用の音声通話です。機密情報・個人情報・Docの内容は話さないでください。会話の記録は保存されず、AI社員の記憶やツールも使えません。接続できない時は自動で通常の通話に切り替わります。"
    }

    static let settingsTitle = settingsTitle(promoted: false)
    static let settingsSubtitle = settingsSubtitle(promoted: false)
    static let noticeTitle = noticeTitle(promoted: false)
    static let noticeBody = noticeBody(promoted: false)

    static let fallbackBanner = "Haruに接続できないため通常の通話に切り替えました"
    static let busyBanner = "別のHaru通話が進行中のため通常の通話に切り替えました"
    static let voiceSlotUnavailableBanner = "AI社員の参照音声が使えないため通常の通話に切り替えました"
    static let noticeConfirm = "理解して有効にする"

    static let startVMButton = "Haruを起動"
    static let startingVM = "起動中…"
    static let startedVM = "Haruの起動を開始しました"
    static let alreadyStartingVM = "Haruはすでに起動中です"
    static let alreadyReadyVM = "Haruはすでに接続可能です"
    static let startVMFailed = "Haruの起動に失敗しました"
    static let startVMCuCap = "CU上限のため起動できません"
    static let startVMDisabled = "Mac側でHaruが無効のため起動できません"

    static let stopVMButton = "Haruを停止"
    static let stoppingVM = "停止中…"
    static let stoppedVM = "Haru VMを停止しました"
    static let stopVMUnconfirmed = "停止を確認できませんでした"
    static let stopVMFailed = "Haru VMの停止に失敗しました"

    static let refreshButton = "状態を更新"
    static let activeCallRouteRowLabel = "現在の通話経路"
    static let voiceSlotRowLabel = "参照音声"
    static let modelRowLabel = "モデル"

    static func callRouteHaru(backend: String?) -> String {
        LAAHaruBackend(rawValue: backend).routeLabel
    }

    static func priorityRunningRouteLabel(backend: String?) -> String {
        "\(callRouteHaru(backend: backend))（優先稼働中）"
    }

    static func resolvedHaruBackend(
        config: LAAStaffCallEngineConfig,
        haruStatus: HaruRuntimeStatus?
    ) -> String? {
        if let statusBackend = haruStatus?.backend?.trimmingCharacters(in: .whitespacesAndNewlines),
           !statusBackend.isEmpty {
            return statusBackend
        }
        if let configBackend = config.haruBackend?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configBackend.isEmpty {
            return configBackend
        }
        return nil
    }

    @MainActor
    static var callRouteHaru: String {
        callRouteHaru(backend: LAAStaffCallEngineStore.shared.config.haruBackend)
    }

    static let callRouteLocalLive = "Local Live（Mac mini）"
    static let callRouteLocalLiveIsolated = "Local Live（Mac mini・ローカル固定）"
    static let callRouteGeminiLive = "Gemini Live"
    static let callRouteClassic = "標準音声"

    static let statusReady = "接続可能"
    static let statusStarting = "起動中"
    static let statusStopped = "停止中"
    static let statusCuCap = "CU上限"
    static let statusDisabled = "Mac側で無効"
    static let statusChecking = "確認中"
    static let statusUnavailable = "未接続"
    static let voiceSlotDefaultSummary = "合成音声（既定）"

    static let defaultExpectedStaffSlotCount = LAAStaff.allCases.filter(\.supportsCalls).count

    static func activeCallRouteSummary(
        config: LAAStaffCallEngineConfig,
        haruStatus: HaruRuntimeStatus?,
        optedIn: Bool
    ) -> String {
        let haruReady = haruStatus?.available == true && haruStatus?.state == "ready"
        let haruConfiguredOn = (haruStatus?.enabled == true) || config.haruSwitch != nil
        let resolvedBackend = resolvedHaruBackend(config: config, haruStatus: haruStatus)
        let fallback = config.candidates.first
        let haruAheadOfFallback: Bool = {
            guard let haruIdx = config.order.firstIndex(of: .haruLive) else { return false }
            guard let fallback else { return true }
            let fbName: LAAStaffCallEngineName = (fallback == .geminiLive) ? .geminiLive : .localLive
            guard let fbIdx = config.order.firstIndex(of: fbName) else { return true }
            return haruIdx < fbIdx
        }()
        if optedIn && (haruReady || config.isEnabled(.haruLive)) && haruAheadOfFallback {
            return priorityRunningRouteLabel(backend: resolvedBackend)
        }
        switch fallback {
        case .localLive:
            guard haruConfiguredOn else { return callRouteLocalLive }
            if !optedIn { return "Local Live（Mac mini・HARUオフ）" }
            let state = haruStatus?.state ?? config.haruRuntimeState
            if state == "starting" { return "Local Live（Mac mini・HARU起動中）" }
            if state == "cu_cap" || haruStatus?.cuCapReached == true || haruStatus?.reason == "haru_cu_cap" {
                return "Local Live（Mac mini・HARU CU上限）"
            }
            if haruStatus?.enabled == false || config.haruSwitch?.code == "switched_off" {
                return callRouteLocalLive
            }
            return "Local Live（Mac mini・HARU停止中）"
        case .geminiLive:
            return callRouteGeminiLive
        case .qwenLive, .gptLive, .grokLive, .none:
            if optedIn && (haruReady || config.isEnabled(.haruLive)) {
                return priorityRunningRouteLabel(backend: resolvedBackend)
            }
            return "通話の接続先なし"
        }
    }

    static func voiceSlotReadinessSummary(slots: [HaruVoiceSlotInfo]?) -> String {
        guard let slots, !slots.isEmpty else {
            return "0/\(defaultExpectedStaffSlotCount)"
        }
        let staffSlots = slots.filter { $0.staff != "default" }
        let total = staffSlots.isEmpty ? defaultExpectedStaffSlotCount : staffSlots.count
        let readyCount = staffSlots.filter { $0.isCustom && $0.ready }.count
        return "\(readyCount)/\(total)"
    }
}

/// Device-side Haru opt-in state (tri-state: unset / on / off), one-time non-confidential
/// notice acknowledgement, and in-memory cooldowns after fallback failures or auto-start.
@MainActor
final class LAAHaruOptInStore: ObservableObject {
    static let shared = LAAHaruOptInStore()
    static let optInKey = "laa.haru.optInChoice"
    static let noticeAckKey = "laa.haru.nonConfidentialNoticeAck"
    static let defaultCooldown: Duration = .seconds(300)
    static let defaultAutoStartCooldown: Duration = .seconds(300)

    /// Tri-state user override: `nil` follows the Mac's `promoted` flag (OFF until promoted);
    /// `true` opts in for verification; `false` forces standard phone path even if promoted.
    @Published private(set) var explicitChoice: Bool?
    @Published private(set) var hasAcknowledgedNotice: Bool

    private let defaults: UserDefaults
    private var cooldownUntil: ContinuousClock.Instant?
    private var autoStartCooldownUntil: ContinuousClock.Instant?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        switch defaults.string(forKey: Self.optInKey) {
        case "on": explicitChoice = true
        case "off": explicitChoice = false
        default: explicitChoice = nil
        }
        hasAcknowledgedNotice = defaults.bool(forKey: Self.noticeAckKey)
    }

    /// Whether this device should attempt Haru when Mac reports `enabled == true`.
    func effectiveEnabled(promoted: Bool) -> Bool {
        if let explicitChoice { return explicitChoice }
        return promoted
    }

    func setExplicitChoice(_ choice: Bool?) {
        explicitChoice = choice
        switch choice {
        case .some(true):
            defaults.set("on", forKey: Self.optInKey)
            clearCooldown()
        case .some(false):
            defaults.set("off", forKey: Self.optInKey)
        case .none:
            defaults.removeObject(forKey: Self.optInKey)
        }
    }

    func acknowledgeNotice() {
        hasAcknowledgedNotice = true
        defaults.set(true, forKey: Self.noticeAckKey)
    }

    var isCoolingDown: Bool {
        guard let until = cooldownUntil else { return false }
        if ContinuousClock.now < until { return true }
        cooldownUntil = nil
        return false
    }

    var isAutoStartCoolingDown: Bool {
        if isCoolingDown { return true }
        guard let until = autoStartCooldownUntil else { return false }
        if ContinuousClock.now < until { return true }
        autoStartCooldownUntil = nil
        return false
    }

    func recordFailureCooldown(duration: Duration = defaultCooldown) {
        cooldownUntil = ContinuousClock.now + duration
    }

    func recordAutoStartCooldown(duration: Duration = defaultAutoStartCooldown) {
        autoStartCooldownUntil = ContinuousClock.now + duration
    }

    func clearCooldown() {
        cooldownUntil = nil
        autoStartCooldownUntil = nil
    }
}
#endif
