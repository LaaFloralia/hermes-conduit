#if LAA_BUILD
// swiftc -D LAA_BUILD Conduit/LAA/Call/LAACallFailure.swift scripts/laa/test-call-recovery.swift -o /tmp/test-call-recovery && /tmp/test-call-recovery
import Foundation

@main struct CallRecoveryFixture {
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func main() {
        checkCauses()
        checkClassifier()
        checkPolicy()
        print("Call recovery: all \(LAACallFailureCause.allCases.count) causes, pure classifier branches, and 35 s recovery policy checks passed")
    }

    private static func checkCauses() {
        let expected: [(LAACallFailureCause, String, Bool, Bool)] = [
            (.serviceStarting, "音声サービスの起動が間に合いませんでした", true, true),
            (.macUnreachable, "Macに接続できません", true, true),
            (.offline, "ネットワークに接続できません", true, true),
            (.authRejected, "端末の再接続が必要です", true, false),
            (.microphoneDenied, "マイクの使用を許可してください", false, false),
            (.consentNeeded, "音声の送信を許可してください", false, false),
            (.busy, "別の通話を終了してください", true, false),
            (.noEngine, "通話の接続先がありません", false, false),
            (.missingVoice, "この社員の参照音声を利用できません", false, false),
            (.speechSettings, "社員電話の音声設定とモデルの導入状況を確認してください", false, false),
            (.quotaExhausted, "OpenAI APIの残高不足または利用上限に達しています。OpenAI側の残高・上限を確認するか、社員電話の設定でLocal Liveに切り替えてください", false, false),
            (.rateLimited, "OpenAI APIのレート制限に達しています。少し待ってから再試行するか、社員電話の設定でLocal Liveに切り替えてください", false, false),
            (.unknown, "音声に接続できませんでした", true, true),
        ]

        expect(LAACallFailureCause.allCases.count == expected.count,
               "Expected \(expected.count) causes, got \(LAACallFailureCause.allCases.count)")

        for (cause, message, retryable, isTransient) in expected {
            expect(cause.message == message,
                   "\(cause).message was '\(cause.message)', expected '\(message)'")
            expect(cause.retryable == retryable,
                   "\(cause).retryable was \(cause.retryable), expected \(retryable)")
            expect(cause.isTransient == isTransient,
                   "\(cause).isTransient was \(cause.isTransient), expected \(isTransient)")
        }
    }

    private static func checkClassifier() {
        expect(LAACallFailureCause.classify(LAACallFailureInput(noEngine: true)) == .noEngine, "noEngine")
        expect(LAACallFailureCause.classify(LAACallFailureInput(pluginMissing: true)) == .noEngine, "pluginMissing -> noEngine")
        expect(LAACallFailureCause.classify(LAACallFailureInput(consentNeeded: true)) == .consentNeeded, "consentNeeded")
        expect(LAACallFailureCause.classify(LAACallFailureInput(microphoneDenied: true)) == .microphoneDenied, "microphoneDenied")
        expect(LAACallFailureCause.classify(LAACallFailureInput(isBusy: true)) == .busy, "isBusy")
        expect(LAACallFailureCause.classify(LAACallFailureInput(isAppConnected: false)) == .macUnreachable, "disconnected app")
        expect(LAACallFailureCause.classify(LAACallFailureInput(isLocalLiveStatusUnavailable: true, detail: "raw internal traceback")) == .serviceStarting,
               "local live status unavailable -> serviceStarting")
        expect(!LAACallFailureCause.classify(LAACallFailureInput(isLocalLiveStatusUnavailable: true, detail: "raw internal traceback")).message.contains("traceback"),
               "raw server text never leaks")

        // HTTP status codes
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 401)) == .authRejected, "HTTP 401")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 402)) == .quotaExhausted, "HTTP 402")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 403)) == .authRejected, "HTTP 403")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 409)) == .busy, "HTTP 409")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 429)) == .quotaExhausted, "HTTP 429 default")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 429, detail: "rate_limit_exceeded")) == .rateLimited, "HTTP 429 rate_limit_exceeded")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 429, detail: "insufficient_quota")) == .quotaExhausted, "HTTP 429 insufficient_quota")
        expect(LAACallFailureCause.classify(LAACallFailureInput(errorCodeString: "gpt_live_api_quota")) == .quotaExhausted, "code gpt_live_api_quota")
        expect(LAACallFailureCause.classify(LAACallFailureInput(errorCodeString: "billing_hard_limit_reached")) == .quotaExhausted, "code billing_hard_limit_reached")
        expect(LAACallFailureCause.classify(LAACallFailureInput(errorCodeString: "gpt_live_api_rate_limited")) == .rateLimited, "code gpt_live_api_rate_limited")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 502, detail: "OpenAIの利用上限または残高不足です（HTTP 429）。")) == .quotaExhausted, "legacy 502 wrapping 429")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 502)) == .serviceStarting, "HTTP 502")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 503)) == .serviceStarting, "HTTP 503")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 504)) == .serviceStarting, "HTTP 504")
        expect(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 0)) == .macUnreachable, "HTTP 0")

        // URLError codes
        expect(LAACallFailureCause.classify(error: URLError(.notConnectedToInternet)) == .offline, "URLError offline")
        expect(LAACallFailureCause.classify(error: URLError(.networkConnectionLost)) == .offline, "URLError connection lost")
        expect(LAACallFailureCause.classify(error: URLError(.cannotConnectToHost)) == .macUnreachable, "URLError cannotConnectToHost")
        expect(LAACallFailureCause.classify(error: URLError(.timedOut)) == .macUnreachable, "URLError timedOut")
        expect(LAACallFailureCause.classify(error: URLError(.userAuthenticationRequired)) == .authRejected, "URLError auth")

        // Unsupported legacy server messages never become owner-facing copy.
        let legacy = LAACallFailureCause.classify(LAACallFailureInput(detail: "haru_connection_lost"))
        expect(legacy == .unknown && !legacy.message.contains("haru"), "retired route")

        // Detail-string classification for controller .failed(String)
        expect(LAACallFailureCause.classify(LAACallFailureInput(detail: "Conduit needs the microphone for voice.")) == .microphoneDenied, "mic detail")
        expect(LAACallFailureCause.classify(LAACallFailureInput(detail: "Gemini Live sends your voice to Google.")) == .consentNeeded, "consent detail")
        expect(LAACallFailureCause.classify(LAACallFailureInput(detail: "Dashboard sign-in has expired.")) == .authRejected, "auth detail")
        expect(LAACallFailureCause.classify(LAACallFailureInput(detail: "Couldn't connect to your speech server.")) == .serviceStarting, "speech server detail")
        expect(LAACallFailureCause.classify(LAACallFailureInput(detail: "Conduit couldn't reach your Hermes dashboard.")) == .macUnreachable, "mac unreachable detail")
        expect(LAACallFailureCause.classify(LAACallFailureInput(detail: "unclassified raw error")) == .unknown, "unknown fallback")
    }

    private static func checkPolicy() {
        let policy = LAACallRecoveryPolicy.default
        expect(policy.startupBudget == 35, "startupBudget == 35")
        expect(policy.pollInterval == 1.5, "pollInterval == 1.5")
        expect(policy.autoRestartLimit == 1, "autoRestartLimit == 1")
        expect(policy.connectingNote == "音声サービスを起動しています…", "connectingNote")

        let transientCauses: [LAACallFailureCause] = [.serviceStarting, .macUnreachable, .offline, .unknown]
        let nonTransientCauses: [LAACallFailureCause] = [.authRejected, .microphoneDenied, .consentNeeded, .busy, .noEngine, .quotaExhausted, .rateLimited]

        for cause in transientCauses {
            for elapsed in [0.0, 20.0, 34.9] {
                expect(policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: 0) == .wait,
                       "\(cause) wait at \(elapsed)s (0 restarts)")
                expect(policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: 1) == .wait,
                       "\(cause) wait at \(elapsed)s (during 1st restart)")
                expect(policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: 0, afterControllerFailure: true) == .restart,
                       "\(cause) restart at \(elapsed)s (0 restarts)")
                expect(policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: 1, afterControllerFailure: true) == .fail,
                       "\(cause) fail after restart budget spent at \(elapsed)s")
            }

            // At 35.0 and 35.1 s: startup budget exhausted -> always fail
            for elapsed in [35.0, 35.1] {
                expect(policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: 0) == .fail,
                       "\(cause) wait fails at \(elapsed)s")
                expect(policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: 0, afterControllerFailure: true) == .fail,
                       "\(cause) restart fails at \(elapsed)s")
            }
        }

        for cause in nonTransientCauses {
            for elapsed in [0.0, 20.0, 34.9, 35.1] {
                expect(policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: 0) == .fail,
                       "non-transient \(cause) wait fails at \(elapsed)s")
                expect(policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: 0, afterControllerFailure: true) == .fail,
                       "non-transient \(cause) restart fails at \(elapsed)s")
            }
        }
    }
}
#endif
