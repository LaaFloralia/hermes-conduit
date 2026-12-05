#if LAA_BUILD
import Combine
import Foundation

enum LAAHaruCopy {
    static let settingsTitle = "Haru通話（検証用）"
    static let settingsSubtitle = "低遅延の検証用音声通話（機密NG・記録なし）"
    static let activeBanner = "Haru・検証用（機密NG・記録なし）"
    static let fallbackBanner = "Haruに接続できないため通常の通話に切り替えました"
    static let busyBanner = "別のHaru通話が進行中のため通常の通話に切り替えました"
    static let noticeTitle = "Haru音声通話（検証用）"
    static let noticeBody = "Haruは一時的なGPUランタイム上で動く検証用の音声通話です。機密情報・個人情報・Brainの内容は話さないでください。会話の記録は保存されず、社員の記憶やツールも使えません。接続できない時は自動で通常の通話に切り替わります。"
    static let noticeConfirm = "理解して有効にする"
    static let stopVMButton = "Haru VMを停止"
    static let stoppingVM = "停止中…"
    static let stoppedVM = "Haru VMを停止しました"
    static let statusReady = "接続可能"
    static let statusStarting = "起動中"
    static let statusStopped = "停止中"
    static let statusDisabled = "Mac側で無効"
    static let statusChecking = "確認中"
    static let statusUnavailable = "未接続"
    static let voiceSlotDefaultSummary = "合成音声（既定）"
}

/// Device-side Haru opt-in state (tri-state: unset / on / off), one-time non-confidential
/// notice acknowledgement, and an in-memory cooldown after fallback failures.
@MainActor
final class LAAHaruOptInStore: ObservableObject {
    static let shared = LAAHaruOptInStore()
    static let optInKey = "laa.haru.optInChoice"
    static let noticeAckKey = "laa.haru.nonConfidentialNoticeAck"
    static let defaultCooldown: Duration = .seconds(300)

    /// Tri-state user override: `nil` follows the Mac's `promoted` flag (OFF until promoted);
    /// `true` opts in for verification; `false` forces standard phone path even if promoted.
    @Published private(set) var explicitChoice: Bool?
    @Published private(set) var hasAcknowledgedNotice: Bool

    private let defaults: UserDefaults
    private var cooldownUntil: ContinuousClock.Instant?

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

    func recordFailureCooldown(duration: Duration = defaultCooldown) {
        cooldownUntil = ContinuousClock.now + duration
    }

    func clearCooldown() {
        cooldownUntil = nil
    }
}
#endif
