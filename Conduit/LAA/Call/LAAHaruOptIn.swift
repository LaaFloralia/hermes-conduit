#if LAA_BUILD
import Foundation

/// Migration only. A restored preference must not confer consent or start a runtime.
final class LAAHaruOptInStore {
    static let shared = LAAHaruOptInStore()
    static let optInKey = "laa.haru.optInChoice"
    static let noticeAckKey = "laa.haru.nonConfidentialNoticeAck"

    init(defaults: UserDefaults = .standard) { Self.purge(defaults) }

    static func purge(_ defaults: UserDefaults) {
        for key in [optInKey, noticeAckKey] where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
    }
}

enum LAACallRouteCopy {
    static let callRouteLocalLive = "Local Live（Mac mini）"
    static let callRouteLocalLiveIsolated = "Local Live（Mac mini・ローカル固定）"
    static let callRouteGeminiLive = "Gemini Live"
    static let callRouteGPTLiveAPI = "GPT Live 1.2（ChatGPTサブスク）"
    static let callRouteClassic = "標準音声"
}
#endif
