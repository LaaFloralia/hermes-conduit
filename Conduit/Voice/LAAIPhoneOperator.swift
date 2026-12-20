#if LAA_BUILD
import Foundation
import UIKit

// On-device iPhone operator for live voice calls, modelled on PoKI's
// look/do loop (https://github.com/JosssphZhou/poki, AGPL-3.0; design and
// protocol only, no PoKI code is copied here). The phone talks only to a
// loopback WebDriverAgent runner on this iPhone (127.0.0.1:8100), never to
// the Mac or an outside host. Sensitive actions (passwords, authentication,
// payments, deletion, publishing, legal) are refused here and need the
// owner's own hands. (designs/iphone-operator.md)

enum LAAIPhoneOperatorSettings {
    static let defaultsKey = "laa.iphoneOperator.enabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }
}

enum LAAIPhoneOperatorPolicy {
    static let maxTextLength = 400
    static let maxSwipeDuration = 2.0
    static let maxMutatingActionsPerTurn = 5
    static let maxTurnAge: Duration = .seconds(60)
    static let allowedActions: Set<String> = ["look", "tap", "type", "swipe", "launch", "home"]
    static let mutatingActions: Set<String> = ["tap", "type", "swipe", "launch", "home"]

    private static let sensitiveTerms: [String] = [
        "password", "passcode", "passphrase", "one-time", "one time", "otp", "2fa", "cvv", "security code",
        "apple pay", "face id", "touch id", "sign out", "log out", "erase all", "reset",
        "パスワード", "暗証番号", "認証コード", "確認コード", "ワンタイム", "支払", "購入", "決済",
        "送金", "振込", "出金", "入金", "口座番号", "カード番号", "削除", "消去", "リセット",
        "公開", "投稿", "送信", "契約", "解約", "退会", "ログアウト", "サインアウト", "銀行",
    ]

    private static let sensitiveDialogTerms: [String] = [
        "apple pay", "face id", "touch id", "erase all",
        "削除しますか", "本当に削除", "購入の確認", "支払いの確認", "決済の確認",
    ]

    private static let sensitiveBundleParts: [String] = [
        "wallet", "passbook", "bank", "pay", "authenticator", "1password", "bitwarden", "keychain", "passcode",
        "passwords", "preferences", "settings", "apple.mobilephone", "mail", "mobilesms",
    ]

    static func sensitive(_ text: String) -> Bool {
        let lower = text.lowercased()
        return sensitiveTerms.contains { lower.contains($0) }
    }

    static func isContainer(_ element: LAAIPhoneOperatorElement) -> Bool {
        element.type == "XCUIElementTypeApplication" || element.type == "XCUIElementTypeWindow"
    }

    static func isSensitiveElement(_ element: LAAIPhoneOperatorElement) -> Bool {
        element.secure || sensitive(element.label) || (element.value.map(sensitive) ?? false)
    }

    static func hasSensitiveDialog(in elements: [LAAIPhoneOperatorElement]) -> Bool {
        let hasAlertOrSheet = elements.contains {
            let lowerType = $0.type.lowercased()
            return lowerType.contains("alert") || lowerType.contains("sheet")
        }
        for element in elements where !isContainer(element) {
            if hasAlertOrSheet && (sensitive(element.label) || (element.value.map(sensitive) ?? false)) {
                return true
            }
            let combined = "\(element.label) \(element.value ?? "")".lowercased()
            if sensitiveDialogTerms.contains(where: { combined.contains($0) }) {
                return true
            }
        }
        return false
    }

    static func checkActiveApp(_ bundleId: String?, mutating: Bool) throws {
        let trimmed = bundleId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            if mutating {
                throw LAAIPhoneOperatorError.refused("操作中のアプリを確認できないため、音声からは操作できません。")
            }
            return
        }
        if sensitive(trimmed) {
            throw LAAIPhoneOperatorError.refused("秘密情報・支払・認証・削除・公開にあたる操作は音声から実行できません。社長ご自身で操作してください。")
        }
        let lower = trimmed.lowercased()
        if sensitiveBundleParts.contains(where: { lower.contains($0) }) {
            throw LAAIPhoneOperatorError.refused("このアプリは音声から操作できません。")
        }
    }

    static func checkTapTarget(x: Double, y: Double, elements: [LAAIPhoneOperatorElement]) throws {
        if hasSensitiveDialog(in: elements) {
            throw LAAIPhoneOperatorError.refused("秘密情報・支払・認証・削除・公開にあたる画面では音声からタップできません。社長ご自身で操作してください。")
        }
        for element in elements where !isContainer(element) && element.contains(x: x, y: y) {
            if isSensitiveElement(element) {
                throw LAAIPhoneOperatorError.refused("秘密情報・支払・認証・削除・公開にあたる操作は音声から実行できません。社長ご自身で操作してください。")
            }
        }
    }

    static func check(action: String, text: String? = nil, label: String? = nil, bundleId: String? = nil) throws {
        guard allowedActions.contains(action) else {
            throw LAAIPhoneOperatorError.refused("この操作は音声からは実行できません。")
        }
        if let text, text.count > maxTextLength {
            throw LAAIPhoneOperatorError.refused("入力する文字が長すぎます。")
        }
        for candidate in [text, label, bundleId].compactMap({ $0 }) where sensitive(candidate) {
            throw LAAIPhoneOperatorError.refused("秘密情報・支払・認証・削除・公開にあたる操作は音声から実行できません。社長ご自身で操作してください。")
        }
        if let bundleId {
            let lower = bundleId.lowercased()
            if sensitiveBundleParts.contains(where: { lower.contains($0) }) {
                throw LAAIPhoneOperatorError.refused("このアプリは音声から操作できません。")
            }
        }
    }
}

enum LAAIPhoneOperatorError: LocalizedError {
    case disabled
    case refused(String)
    case notReachable
    case runner(String)
    case invalidArguments

    var errorDescription: String? {
        switch self {
        case .disabled: return AppLocalization.string("iPhone voice control is off in Settings.")
        case .refused(let message): return message
        case .notReachable: return AppLocalization.string("Cannot reach the iPhone's on-device runner. Run the connection check in Settings.")
        case .runner(let message): return String(format: AppLocalization.string("iPhone operation failed: %@"), message)
        case .invalidArguments: return AppLocalization.string("The operation is missing its parameters.")
        }
    }
}

struct LAAIPhoneOperatorAccessReport: Equatable {
    let reachable: Bool
    let ready: Bool
    let message: String
}

struct LAAIPhoneOperatorElement: Equatable {
    let type: String
    let label: String
    let value: String?
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let secure: Bool

    var center: (x: Double, y: Double) { (x + width / 2, y + height / 2) }

    func contains(x pointX: Double, y pointY: Double) -> Bool {
        guard width > 0, height > 0 else { return false }
        return pointX >= x && pointX <= x + width && pointY >= y && pointY <= y + height
    }
}

@MainActor
final class LAAIPhoneOperatorClient {
    static let shared = LAAIPhoneOperatorClient(baseURL: URL(string: "http://127.0.0.1:8100")!)!

    let baseURL: URL
    private let session: URLSession
    private var sessionId: String?

    /// Only a loopback WDA runner on this iPhone is accepted.
    init?(baseURL: URL, session: URLSession? = nil) {
        guard baseURL.scheme == "http", baseURL.host == "127.0.0.1", baseURL.port == 8100 else { return nil }
        self.baseURL = baseURL
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.httpCookieStorage = nil
            config.urlCache = nil
            self.session = URLSession(configuration: config)
        }
    }

    private func request(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 15
        if let body {
            guard JSONSerialization.isValidJSONObject(body) else {
                throw LAAIPhoneOperatorError.invalidArguments
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LAAIPhoneOperatorError.notReachable }
        guard (200..<300).contains(http.statusCode) else {
            throw LAAIPhoneOperatorError.runner("HTTP \(http.statusCode)")
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LAAIPhoneOperatorError.runner("応答を読み取れません")
        }
        if let value = object["value"] as? [String: Any], value["error"] is String {
            let message = String(describing: value["message"] ?? value["error"] ?? "unknown")
            throw LAAIPhoneOperatorError.runner(String(message.prefix(160)))
        }
        return object
    }

    func probe() async -> LAAIPhoneOperatorAccessReport {
        do {
            let status = try await request("GET", "/status")
            let value = status["value"] as? [String: Any] ?? [:]
            let ready = (value["ready"] as? Bool) ?? false
            return LAAIPhoneOperatorAccessReport(
                reachable: true, ready: ready,
                message: ready ? "接続できました。音声からiPhoneを操作できます。" : "ランナーは応答しましたが、準備ができていません。")
        } catch {
            return LAAIPhoneOperatorAccessReport(
                reachable: false, ready: false,
                message: "接続できません。PoKIと同じ構成のWebDriverAgentランナーをこのiPhoneで起動してください（127.0.0.1:8100）。")
        }
    }

    private func ensureSession() async throws -> String {
        if let sessionId { return sessionId }
        let response = try await request("POST", "/session", body: ["capabilities": [:]])
        let id = (response["sessionId"] as? String)
            ?? ((response["value"] as? [String: Any])?["sessionId"] as? String)
        guard let id, !id.isEmpty else { throw LAAIPhoneOperatorError.runner("セッションを作成できません") }
        sessionId = id
        return id
    }

    private func sessionPath(_ suffix: String) async throws -> String {
        "/session/\(try await ensureSession())\(suffix)"
    }

    func activeApp() async -> String? {
        guard let path = try? await sessionPath("/wda/activeAppInfo") else { return nil }
        guard let response = try? await request("GET", path) else { return nil }
        let value = response["value"] as? [String: Any] ?? [:]
        return (value["bundleId"] as? String) ?? (value["CFBundleIdentifier"] as? String)
    }

    func look() async throws -> (app: String?, elements: [LAAIPhoneOperatorElement]) {
        let path = try await sessionPath("/source")
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LAAIPhoneOperatorError.runner("画面を読み取れません")
        }
        let parser = LAAIPhoneSourceParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else { throw LAAIPhoneOperatorError.runner("画面の要素を解釈できません") }
        return (await activeApp(), Array(parser.elements.prefix(60)))
    }

    func tap(x: Double, y: Double) async throws {
        let path = try await sessionPath("/wda/tap")
        _ = try await request("POST", path, body: ["x": x, "y": y])
    }

    func type(text: String) async throws {
        let path = try await sessionPath("/wda/keys")
        _ = try await request("POST", path, body: ["value": text.map(String.init)])
    }

    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double, duration: Double) async throws {
        let path = try await sessionPath("/wda/dragfromtoforduration")
        _ = try await request("POST", path, body: [
            "fromX": fromX, "fromY": fromY, "toX": toX, "toY": toY,
            "duration": min(max(duration, 0.1), LAAIPhoneOperatorPolicy.maxSwipeDuration),
        ])
    }

    func launch(bundleId: String) async throws {
        let path = try await sessionPath("/wda/apps/launch")
        _ = try await request("POST", path, body: ["bundleId": bundleId])
    }

    func home() async throws {
        let path = try await sessionPath("/wda/homescreen")
        _ = try await request("POST", path, body: [:])
    }
}

private final class LAAIPhoneSourceParser: NSObject, XMLParserDelegate {
    var elements: [LAAIPhoneOperatorElement] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let type = attributes["type"] ?? elementName
        let label = attributes["label"] ?? attributes["name"] ?? ""
        let rawValue = attributes["value"] ?? ""
        let secure = type.localizedCaseInsensitiveContains("secure")
        guard !label.isEmpty || !rawValue.isEmpty else { return }
        let x = Double(attributes["x"] ?? "") ?? 0
        let y = Double(attributes["y"] ?? "") ?? 0
        let width = Double(attributes["width"] ?? "") ?? 0
        let height = Double(attributes["height"] ?? "") ?? 0
        elements.append(LAAIPhoneOperatorElement(
            type: type, label: String(label.prefix(120)),
            value: secure || rawValue.isEmpty ? nil : String(rawValue.prefix(120)),
            x: x, y: y, width: width, height: height, secure: secure))
    }
}

/// The live-call tool. The model looks at the screen and acts, but only on
/// the owner's spoken request in this call and only for safe actions.
@MainActor
enum LAAIPhoneOperatorTool {
    static let name = "operate_iphone"
    nonisolated static let key = "local"

    static var isDeviceSupported: Bool {
#if targetEnvironment(macCatalyst)
        false
#else
        UIDevice.current.userInterfaceIdiom == .phone
#endif
    }

    static let tool = VoiceHostTool(
        name: name,
        description: "Operate this iPhone's screen for the user by voice. look lists visible elements with x/y/width/height and labels. "
            + "tap taps x,y or an element label from look. type enters text into the focused field. swipe drags between two points. "
            + "launch opens an app by bundle id. home goes to the home screen. Only for what the user asked out loud in this call. "
            + "Passwords, authentication codes, payments, deletion, publishing, legal actions and app store purchases are refused; "
            + "tell the user to do those themselves.",
        parameters: [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["look", "tap", "type", "swipe", "launch", "home"]],
                "x": ["type": "number", "description": "tap: x coordinate from look."],
                "y": ["type": "number", "description": "tap: y coordinate from look."],
                "label": ["type": "string", "description": "tap: visible label or name from look instead of x/y."],
                "text": ["type": "string", "description": "type: text to enter."],
                "fromX": ["type": "number"], "fromY": ["type": "number"],
                "toX": ["type": "number"], "toY": ["type": "number"],
                "duration": ["type": "number", "description": "swipe: seconds (0.1 to 2)."],
                "bundleId": ["type": "string", "description": "launch: app bundle id."],
            ],
            "required": ["action"],
        ],
        key: key
    )

    private static let maxRetiredTurns = 64
    private static var activeTurnID: UUID?
    private static var activeTurnSeenAt: ContinuousClock.Instant?
    private static var mutatingActionsInTurn = 0
    private static var retiredTurnOrder: [UUID] = []
    private static var retiredTurnIDs: Set<UUID> = []

    static func resetTurnStateForTesting() {
        activeTurnID = nil
        activeTurnSeenAt = nil
        mutatingActionsInTurn = 0
        retiredTurnOrder = []
        retiredTurnIDs = []
    }

    private static func validateTurn(_ turnID: UUID, now: ContinuousClock.Instant) throws {
        if turnID != activeTurnID {
            if retiredTurnIDs.contains(turnID) {
                throw LAAIPhoneOperatorError.refused("古い音声指示では操作できません。もう一度指示してください。")
            }
            if let previous = activeTurnID {
                retiredTurnIDs.insert(previous)
                retiredTurnOrder.append(previous)
                if retiredTurnOrder.count > maxRetiredTurns {
                    let dropped = retiredTurnOrder.removeFirst()
                    retiredTurnIDs.remove(dropped)
                }
            }
            activeTurnID = turnID
            activeTurnSeenAt = now
            mutatingActionsInTurn = 0
        } else if let seenAt = activeTurnSeenAt, seenAt.duration(to: now) > LAAIPhoneOperatorPolicy.maxTurnAge {
            throw LAAIPhoneOperatorError.refused("音声指示の有効期限が切れました。もう一度指示してください。")
        }
    }

    private static func consumeMutatingAction(for turnID: UUID, now: ContinuousClock.Instant) throws {
        try validateTurn(turnID, now: now)
        guard mutatingActionsInTurn < LAAIPhoneOperatorPolicy.maxMutatingActionsPerTurn else {
            throw LAAIPhoneOperatorError.refused("1回の音声指示で実行できる操作の上限に達しました。必要ならもう一度指示してください。")
        }
        mutatingActionsInTurn += 1
    }

    static func run(_ arguments: [String: Any], client: LAAIPhoneOperatorClient? = nil,
                    enabled: Bool = LAAIPhoneOperatorSettings.isEnabled(),
                    isSupported: Bool? = nil,
                    now: ContinuousClock.Instant = .now,
                    lastUserTurn: () -> (id: UUID?, text: String)) async -> [String: String] {
        let client = client ?? .shared
        let isSupported = isSupported ?? isDeviceSupported
        guard enabled else { return ["error": LAAIPhoneOperatorError.disabled.localizedDescription] }
        guard isSupported else { return ["error": "この端末ではiPhoneの音声操作を使えません。"] }
        guard let action = arguments["action"] as? String, !action.isEmpty else {
            return ["error": LAAIPhoneOperatorError.invalidArguments.localizedDescription]
        }
        let userTurn = lastUserTurn()
        guard let turnID = userTurn.id,
              !userTurn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ["error": "音声で依頼された操作だけを実行できます。"]
        }
        do {
            try LAAIPhoneOperatorPolicy.check(
                action: action,
                text: arguments["text"] as? String,
                label: arguments["label"] as? String,
                bundleId: arguments["bundleId"] as? String)
            try validateTurn(turnID, now: now)
            if LAAIPhoneOperatorPolicy.mutatingActions.contains(action),
               mutatingActionsInTurn >= LAAIPhoneOperatorPolicy.maxMutatingActionsPerTurn {
                throw LAAIPhoneOperatorError.refused("1回の音声指示で実行できる操作の上限に達しました。必要ならもう一度指示してください。")
            }
            switch action {
            case "look":
                try LAAIPhoneOperatorPolicy.checkActiveApp(await client.activeApp(), mutating: false)
                let result = try await client.look()
                try LAAIPhoneOperatorPolicy.checkActiveApp(result.app, mutating: false)
                return ["result": encode(app: result.app, elements: result.elements)]
            case "tap":
                try LAAIPhoneOperatorPolicy.checkActiveApp(await client.activeApp(), mutating: true)
                if let label = arguments["label"] as? String, !label.isEmpty {
                    let screen = try await client.look()
                    try LAAIPhoneOperatorPolicy.checkActiveApp(screen.app, mutating: true)
                    if LAAIPhoneOperatorPolicy.hasSensitiveDialog(in: screen.elements) {
                        throw LAAIPhoneOperatorError.refused("秘密情報・支払・認証・削除・公開にあたる画面では音声からタップできません。社長ご自身で操作してください。")
                    }
                    let candidates = screen.elements.filter {
                        !LAAIPhoneOperatorPolicy.isContainer($0)
                            && ($0.label.localizedCaseInsensitiveContains(label) || $0.type == label)
                    }
                    if candidates.contains(where: { LAAIPhoneOperatorPolicy.isSensitiveElement($0) }) {
                        throw LAAIPhoneOperatorError.refused("秘密情報・支払・認証・削除・公開にあたる操作は音声から実行できません。社長ご自身で操作してください。")
                    }
                    guard let element = candidates.first else {
                        return ["error": "一致する要素が見つかりません。lookで画面を確認してください。"]
                    }
                    let center = element.center
                    try LAAIPhoneOperatorPolicy.checkTapTarget(x: center.x, y: center.y, elements: screen.elements)
                    try consumeMutatingAction(for: turnID, now: now)
                    try await client.tap(x: center.x, y: center.y)
                    return ["result": "「\(element.label)」をタップしました。"]
                }
                guard let x = number(arguments["x"]), let y = number(arguments["y"]),
                      x.isFinite, y.isFinite else {
                    return ["error": LAAIPhoneOperatorError.invalidArguments.localizedDescription]
                }
                let screen = try await client.look()
                try LAAIPhoneOperatorPolicy.checkActiveApp(screen.app, mutating: true)
                try LAAIPhoneOperatorPolicy.checkTapTarget(x: x, y: y, elements: screen.elements)
                try consumeMutatingAction(for: turnID, now: now)
                try await client.tap(x: x, y: y)
                return ["result": "タップしました。"]
            case "type":
                guard let text = arguments["text"] as? String, !text.isEmpty else {
                    return ["error": LAAIPhoneOperatorError.invalidArguments.localizedDescription]
                }
                try LAAIPhoneOperatorPolicy.checkActiveApp(await client.activeApp(), mutating: true)
                try consumeMutatingAction(for: turnID, now: now)
                try await client.type(text: text)
                return ["result": "入力しました。"]
            case "swipe":
                guard let fromX = number(arguments["fromX"]), let fromY = number(arguments["fromY"]),
                      let toX = number(arguments["toX"]), let toY = number(arguments["toY"]),
                      fromX.isFinite, fromY.isFinite, toX.isFinite, toY.isFinite else {
                    return ["error": LAAIPhoneOperatorError.invalidArguments.localizedDescription]
                }
                let duration = number(arguments["duration"]) ?? 0.3
                guard duration.isFinite else {
                    return ["error": LAAIPhoneOperatorError.invalidArguments.localizedDescription]
                }
                try LAAIPhoneOperatorPolicy.checkActiveApp(await client.activeApp(), mutating: true)
                try consumeMutatingAction(for: turnID, now: now)
                try await client.swipe(fromX: fromX, fromY: fromY, toX: toX, toY: toY, duration: duration)
                return ["result": "スワイプしました。"]
            case "launch":
                guard let bundleId = arguments["bundleId"] as? String, !bundleId.isEmpty else {
                    return ["error": LAAIPhoneOperatorError.invalidArguments.localizedDescription]
                }
                try consumeMutatingAction(for: turnID, now: now)
                try await client.launch(bundleId: bundleId)
                return ["result": "\(bundleId) を開きました。"]
            case "home":
                try consumeMutatingAction(for: turnID, now: now)
                try await client.home()
                return ["result": "ホーム画面に戻りました。"]
            default:
                return ["error": LAAIPhoneOperatorError.refused("この操作は音声からは実行できません。").localizedDescription]
            }
        } catch let error as LAAIPhoneOperatorError {
            return ["error": error.localizedDescription]
        } catch {
            return ["error": LAAIPhoneOperatorError.notReachable.localizedDescription]
        }
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    private static func encode(app: String?, elements: [LAAIPhoneOperatorElement]) -> String {
        let list: [[String: Any]] = elements
            .filter { !$0.secure }
            .map { element in
                var entry: [String: Any] = [
                    "type": element.type, "label": element.label,
                    "x": element.x, "y": element.y, "width": element.width, "height": element.height,
                ]
                if let value = element.value { entry["value"] = value }
                return entry
            }
        var payload: [String: Any] = ["elements": list]
        if let app { payload["app"] = app }
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
#endif
