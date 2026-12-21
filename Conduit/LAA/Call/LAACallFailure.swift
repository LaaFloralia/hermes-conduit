#if LAA_BUILD
import Foundation

/// Classified cause for an in-app employee call failure.
/// Fixed owner-facing Japanese copy only; raw server/transport strings never reach the screen.
enum LAACallFailureCause: String, CaseIterable, Equatable, Sendable {
    case serviceStarting
    case macUnreachable
    case offline
    case authRejected
    case microphoneDenied
    case consentNeeded
    case busy
    case noEngine
    case missingVoice
    case speechSettings
    case quotaExhausted
    case rateLimited
    case unknown

    /// Bridge/OpenAI reason codes that mean the API balance or limit is spent.
    static let quotaReasonCodes: Set<String> = [
        "gpt_live_api_quota",
        "insufficient_quota",
        "billing_hard_limit_reached",
        "billing_not_active",
        "credit_balance_too_low",
        "quota_exceeded",
        "account_deactivated",
        "organization_suspended",
    ]

    /// Bridge/OpenAI reason codes that mean a temporary rate limit.
    static let rateLimitReasonCodes: Set<String> = [
        "gpt_live_api_rate_limited",
        "rate_limit_exceeded",
        "slow_down",
    ]

    var message: String { Self.fixedCopy(for: self) }

    /// LAA-only fixed Japanese copy (no upstream string catalog keys; standalone Foundation-only).
    private static func fixedCopy(for cause: LAACallFailureCause) -> String {
        switch cause {
        case .serviceStarting: return "音声サービスの起動が間に合いませんでした"
        case .macUnreachable: return "Macに接続できません"
        case .offline: return "ネットワークに接続できません"
        case .authRejected: return "端末の再接続が必要です"
        case .microphoneDenied: return "マイクの使用を許可してください"
        case .consentNeeded: return "音声の送信を許可してください"
        case .busy: return "別の通話を終了してください"
        case .noEngine: return "通話の接続先がありません"
        case .missingVoice: return "この社員の参照音声を利用できません"
        case .speechSettings: return "社員電話の音声設定とモデルの導入状況を確認してください"
        case .quotaExhausted: return "OpenAI APIの残高不足または利用上限に達しています。OpenAI側の残高・上限を確認するか、社員電話の設定でLocal Liveに切り替えてください"
        case .rateLimited: return "OpenAI APIのレート制限に達しています。少し待ってから再試行するか、社員電話の設定でLocal Liveに切り替えてください"
        case .unknown: return "音声に接続できませんでした"
        }
    }

    var retryable: Bool {
        switch self {
        case .microphoneDenied, .consentNeeded, .noEngine, .missingVoice, .speechSettings, .quotaExhausted:
            return false
        case .serviceStarting, .macUnreachable, .offline, .authRejected, .busy, .rateLimited, .unknown:
            return true
        }
    }

    var isTransient: Bool {
        switch self {
        case .serviceStarting, .macUnreachable, .offline, .unknown:
            return true
        case .authRejected, .microphoneDenied, .consentNeeded, .busy, .noEngine, .missingVoice, .speechSettings, .quotaExhausted, .rateLimited:
            return false
        }
    }
}

/// Plain Foundation inputs for pure failure classification (standalone-compilable).
struct LAACallFailureInput: Equatable, Sendable {
    var isAppConnected: Bool = true
    var isBusy: Bool = false
    var noEngine: Bool = false
    var consentNeeded: Bool = false
    var microphoneDenied: Bool = false
    var pluginMissing: Bool = false
    var isLocalLiveStatusUnavailable: Bool = false
    var httpStatus: Int? = nil
    var errorDomain: String? = nil
    var errorCode: Int? = nil
    var errorCodeString: String? = nil
    var detail: String? = nil
    var isTimeout: Bool = false

    init(
        isAppConnected: Bool = true,
        isBusy: Bool = false,
        noEngine: Bool = false,
        consentNeeded: Bool = false,
        microphoneDenied: Bool = false,
        pluginMissing: Bool = false,
        isLocalLiveStatusUnavailable: Bool = false,
        httpStatus: Int? = nil,
        errorDomain: String? = nil,
        errorCode: Int? = nil,
        errorCodeString: String? = nil,
        detail: String? = nil,
        isTimeout: Bool = false
    ) {
        self.isAppConnected = isAppConnected
        self.isBusy = isBusy
        self.noEngine = noEngine
        self.consentNeeded = consentNeeded
        self.microphoneDenied = microphoneDenied
        self.pluginMissing = pluginMissing
        self.isLocalLiveStatusUnavailable = isLocalLiveStatusUnavailable
        self.httpStatus = httpStatus
        self.errorDomain = errorDomain
        self.errorCode = errorCode
        self.errorCodeString = errorCodeString
        self.detail = detail
        self.isTimeout = isTimeout
    }
}

extension LAACallFailureCause {
    /// Pure classifier from plain inputs. Never returns raw text.
    static func classify(_ input: LAACallFailureInput) -> LAACallFailureCause {
        if input.noEngine || input.pluginMissing { return .noEngine }
        if input.consentNeeded { return .consentNeeded }
        if input.microphoneDenied { return .microphoneDenied }
        if input.isBusy { return .busy }

        let normalizedCode = (input.errorCodeString ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if !normalizedCode.isEmpty {
            if quotaReasonCodes.contains(normalizedCode) { return .quotaExhausted }
            if rateLimitReasonCodes.contains(normalizedCode) { return .rateLimited }
        }

        if let status = input.httpStatus {
            let loweredDetail = (input.detail ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            switch status {
            case 401, 403: return .authRejected
            case 409: return .busy
            case 402: return .quotaExhausted
            case 429:
                let hasRateMarker = loweredDetail.contains("rate_limit_exceeded")
                    || loweredDetail.contains("slow_down")
                    || loweredDetail.contains("rate limit")
                    || loweredDetail.contains("レート制限")
                let hasQuotaMarker = loweredDetail.contains("insufficient_quota")
                    || loweredDetail.contains("billing_hard_limit_reached")
                    || loweredDetail.contains("billing_not_active")
                    || loweredDetail.contains("credit_balance_too_low")
                    || loweredDetail.contains("quota_exceeded")
                    || loweredDetail.contains("account_deactivated")
                    || loweredDetail.contains("organization_suspended")
                    || loweredDetail.contains("残高不足")
                    || loweredDetail.contains("利用上限")
                    || loweredDetail.contains("billing")
                    || loweredDetail.contains("quota")
                if hasRateMarker && !hasQuotaMarker { return .rateLimited }
                return .quotaExhausted
            case 408, 500, 502, 503, 504:
                // An older Bridge may wrap a 429 in a 5xx; keep the quota or
                // rate-limit classification when the detail carries it.
                if let cause = quotaOrRateCause(in: loweredDetail) { return cause }
                return .serviceStarting
            case 0: return .macUnreachable
            default: break
            }
        }

        if input.errorDomain == NSURLErrorDomain, let code = input.errorCode {
            switch code {
            case URLError.notConnectedToInternet.rawValue,
                 URLError.dataNotAllowed.rawValue,
                 URLError.internationalRoamingOff.rawValue,
                 URLError.networkConnectionLost.rawValue:
                return .offline
            case URLError.userAuthenticationRequired.rawValue:
                return .authRejected
            case URLError.cannotConnectToHost.rawValue,
                 URLError.cannotFindHost.rawValue,
                 URLError.dnsLookupFailed.rawValue,
                 URLError.timedOut.rawValue,
                 URLError.cannotLoadFromNetwork.rawValue:
                return .macUnreachable
            default:
                break
            }
        }

        if !input.isAppConnected { return .macUnreachable }

        let lowered = (input.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if !lowered.isEmpty {
            if lowered.contains("microphone") || lowered.contains("マイク") {
                return .microphoneDenied
            }
            if lowered.contains("sends your voice") || lowered.contains("音声の送信") {
                return .consentNeeded
            }
            if lowered.contains("通話の接続先がありません")
                || lowered.contains("notifier plugin")
                || lowered.contains("conduit plugin")
                || lowered.contains("プラグイン") {
                return .noEngine
            }
            if lowered.contains("sign-in") || lowered.contains("sign in")
                || lowered.contains("unauthorized") || lowered.contains("revoked")
                || lowered.contains("認証") || lowered.contains("端末の再接続")
                || lowered.contains("http 401") || lowered.contains("http 403") {
                return .authRejected
            }
            if lowered.contains("別の通話") || lowered.contains("another voice conversation") {
                return .busy
            }
            if lowered.contains("not connected to the internet")
                || lowered.contains("appear to be offline")
                || lowered.contains("オフライン")
                || lowered.contains("ネットワークに接続できません") {
                return .offline
            }
        }

        if input.isLocalLiveStatusUnavailable {
            return .serviceStarting
        }

        if !lowered.isEmpty {
            if lowered.contains("couldn't reach")
                || lowered.contains("could not reach")
                || lowered.contains("connect to hermes")
                || lowered.contains("still connecting")
                || lowered.contains("macに接続")
                || lowered.contains("dashboard is running") {
                return .macUnreachable
            }
            // Quota/rate-limit markers are checked before the 502/503/504
            // service-starting block so an older Bridge wrapping a 429 in 502
            // still classifies as quota/rate limit.
            if let cause = quotaOrRateCause(in: lowered) { return cause }
            if lowered.contains("speech server")
                || lowered.contains("local live")
                || lowered.contains("音声サービス")
                || lowered.contains("音声サーバー")
                || lowered.contains("starting")
                || lowered.contains("warming")
                || lowered.contains("timed out")
                || lowered.contains("timeout")
                || lowered.contains("502")
                || lowered.contains("503")
                || lowered.contains("504")
                || lowered.contains("connection refused") {
                return .serviceStarting
            }
        }

        if input.isTimeout { return .serviceStarting }

        return .unknown
    }

    /// Quota/rate-limit markers in an already-lowercased detail string.
    private static func quotaOrRateCause(in lowered: String) -> LAACallFailureCause? {
        guard !lowered.isEmpty else { return nil }
        if quotaReasonCodes.contains(where: { lowered.contains($0) })
            || lowered.contains("残高不足")
            || lowered.contains("利用上限") {
            return .quotaExhausted
        }
        if rateLimitReasonCodes.contains(where: { lowered.contains($0) })
            || lowered.contains("rate limit")
            || lowered.contains("レート制限") {
            return .rateLimited
        }
        if lowered.contains("http 429") {
            return .quotaExhausted
        }
        return nil
    }

    static func classify(error: Error, isAppConnected: Bool = true) -> LAACallFailureCause {
        let nsError = error as NSError
        return classify(LAACallFailureInput(
            isAppConnected: isAppConnected,
            errorDomain: nsError.domain,
            errorCode: nsError.code,
            detail: error.localizedDescription
        ))
    }
}

enum LAACallRecoveryAction: Equatable, Sendable {
    case wait
    case restart
    case fail
}

struct LAACallRecoveryPolicy: Equatable, Sendable {
    static let `default` = LAACallRecoveryPolicy()
    static let defaultStartupBudget: TimeInterval = 35
    static let defaultPollInterval: TimeInterval = 1.5
    static let defaultAutoRestartLimit = 1
    static let defaultConnectingNote = "音声サービスを起動しています…"

    var startupBudget: TimeInterval = Self.defaultStartupBudget
    var pollInterval: TimeInterval = Self.defaultPollInterval
    var autoRestartLimit: Int = Self.defaultAutoRestartLimit
    var connectingNote: String = Self.defaultConnectingNote

    init(
        startupBudget: TimeInterval = Self.defaultStartupBudget,
        pollInterval: TimeInterval = Self.defaultPollInterval,
        autoRestartLimit: Int = Self.defaultAutoRestartLimit,
        connectingNote: String = Self.defaultConnectingNote
    ) {
        self.startupBudget = startupBudget
        self.pollInterval = pollInterval
        self.autoRestartLimit = autoRestartLimit
        self.connectingNote = connectingNote
    }

    /// Decides the next recovery step for a readiness poll (`afterControllerFailure == false`)
    /// or after a live controller transitions to `.failed` (`afterControllerFailure == true`).
    func next(
        elapsed: TimeInterval,
        cause: LAACallFailureCause,
        autoRestartsUsed: Int,
        afterControllerFailure: Bool = false
    ) -> LAACallRecoveryAction {
        guard cause.isTransient else { return .fail }
        guard elapsed < startupBudget else { return .fail }
        if afterControllerFailure {
            return autoRestartsUsed < autoRestartLimit ? .restart : .fail
        }
        return autoRestartsUsed <= autoRestartLimit ? .wait : .fail
    }
}
#endif
