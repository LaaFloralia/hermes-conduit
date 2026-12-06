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
    case unknown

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
        case .unknown: return "音声に接続できませんでした"
        }
    }

    var retryable: Bool {
        switch self {
        case .microphoneDenied, .consentNeeded, .noEngine:
            return false
        case .serviceStarting, .macUnreachable, .offline, .authRejected, .busy, .unknown:
            return true
        }
    }

    var isTransient: Bool {
        switch self {
        case .serviceStarting, .macUnreachable, .offline, .unknown:
            return true
        case .authRejected, .microphoneDenied, .consentNeeded, .busy, .noEngine:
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
    var haruFailureCode: String? = nil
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
        haruFailureCode: String? = nil,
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
        self.haruFailureCode = haruFailureCode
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

        if let haru = input.haruFailureCode?.trimmingCharacters(in: .whitespacesAndNewlines), !haru.isEmpty {
            switch haru {
            case "haru_busy": return .busy
            case "haru_auth_rejected": return .authRejected
            case "haru_handshake_timeout", "haru_unavailable": return .serviceStarting
            case "haru_connection_lost", "haru_session_expired", "haru_bad_grant", "haru_voice_slot_unavailable":
                return .unknown
            default:
                break
            }
        }

        if let status = input.httpStatus {
            switch status {
            case 401, 403: return .authRejected
            case 409: return .busy
            case 408, 500, 502, 503, 504: return .serviceStarting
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
            if lowered.contains("別の通話") || lowered.contains("another voice conversation")
                || lowered.contains("haru_busy") {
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
