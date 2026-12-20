#if LAA_BUILD
import Foundation
import OSLog
import Security

private let laaBridgeClientLog = Logger(subsystem: "com.laa.hortensia", category: "BridgeClient")

struct LAABridgeCredentials: Codable, Equatable {
    let baseURL: URL
    let deviceID: String
    let token: String
}

struct LAABridgeEndpoint {
    // Release builds embed the private pairing address; public builds have none.
    // In DEBUG the lab fixture always takes precedence over the bundle.
    static var defaultAddress: String {
        #if DEBUG
        if LAALabNetworkPolicy.current.isActive {
            return LAALabNetworkPolicy.current.bridgeAddress ?? "http://127.0.0.1:1"
        }
        #endif
        return bundledAddress(info: Bundle.main.infoDictionary)
    }

    static func bundledAddress(info: [String: Any]?) -> String {
        (info?["LAABridgeURL"] as? String) ?? ""
    }

    static func parse(_ text: String) throws -> URL {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(),
              !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/" else {
            throw LAABridgeError.invalidAddress
        }
        var allowed = scheme == "https" && host.hasSuffix(".ts.net")
        // A Debug build on the simulator or the Mac (the window shots of
        // scripts/laa/mac-screens.sh) may reach the local fixture.
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) {
            allowed = true
        }
        #endif
        guard allowed else { throw LAABridgeError.invalidAddress }
        parts.scheme = scheme
        parts.path = ""
        if parts.port == nil { parts.port = 8445 }
        guard let url = parts.url else { throw LAABridgeError.invalidAddress }
        #if DEBUG
        guard LAALabNetworkPolicy.current.allowsBridge(url) else { throw LAABridgeError.laneMismatch }
        #endif
        return url
    }
}

enum LAABridgeError: Error, Equatable {
    case invalidAddress, networkUnreachable, timeout, tlsFailed, invalidResponse, keychain
    #if DEBUG
    case laneMismatch
    #endif
    case revoked, unauthorized, forbidden, conflict, expired, rateLimited, unavailable
    case other(status: Int, code: String?)

    static func response(status: Int, code: String?) -> LAABridgeError {
        switch status {
        case 401: return code == "token_revoked" ? .revoked : .unauthorized
        case 403: return .forbidden
        case 409: return .conflict
        case 410: return .expired
        case 429: return .rateLimited
        case 503 where code == "paseo_unavailable": return .other(status: status, code: code)
        case 503: return .unavailable
        default: return .other(status: status, code: code)
        }
    }

    var isConnectionInterrupted: Bool {
        switch self {
        case .networkUnreachable, .timeout, .unavailable, .other(503, "paseo_unavailable"): true
        default: false
        }
    }

    var japaneseText: String {
        switch self {
        case .invalidAddress: return "接続先はTailscaleのHTTPSアドレスで入力してください。"
        case .networkUnreachable: return "Macに届きません。TailscaleとMacの接続を確認してください。"
        case .timeout: return "Macからの応答が時間切れになりました。しばらくしてから再試行してください。"
        case .tlsFailed: return "安全な接続を確認できません。接続先と証明書を確認してください。"
        case .invalidResponse: return "Macの応答形式が合いません。Macのアプリを更新して再試行してください。"
        #if DEBUG
        case .laneMismatch: return "検証レーンの接続先を確認できませんでした。"
        #endif
        case .keychain: return "接続情報を端末に保存または読み出しできませんでした。"
        case .revoked: return "この端末の接続は失効しています。新しいコードで接続してください。"
        case .unauthorized: return "認証できませんでした。コードの期限と入力を確認してください。"
        case .forbidden: return "この端末には必要な権限がありません。"
        case .conflict: return "操作が競合しました。状態を確認してください。"
        case .expired: return "取得位置の期限が切れました。もう一度読み込んでください。"
        case .rateLimited: return "試行が多すぎます。時間をおいてからお試しください。"
        case .unavailable: return "Mac側のサービスを利用できません。"
        case .other(503, "paseo_unavailable"): return "MacのWorkに接続できません。"
        case .other: return "Macが要求を受け付けませんでした。接続を確認して再試行してください。"
        }
    }
}

/// Generate once per logical write to prevent replay; use the relevant GET endpoint to check current state.
struct LAABridgeIdempotencyKey: Hashable {
    let value: String
    init() { value = UUID().uuidString.lowercased() }
    init?(restoring value: String) {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")
        guard (1...200).contains(value.utf8.count), value.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        self.value = value
    }
}

/// A decoded Bridge envelope and the HTTP metadata returned with it.
struct LAABridgeResponse<T: Decodable> {
    let data: T
    let requestId: String
    let status: Int
    let etag: String?
}

enum LAABridgeJSONValue: Decodable, Equatable {
    case null, bool(Bool), number(Decimal), string(String)
    case array([LAABridgeJSONValue]), object([String: LAABridgeJSONValue])

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let result = try? value.decode(Bool.self) { self = .bool(result) }
        else if let result = try? value.decode(Decimal.self) { self = .number(result) }
        else if let result = try? value.decode(String.self) { self = .string(result) }
        else if let result = try? value.decode([LAABridgeJSONValue].self) { self = .array(result) }
        else { self = .object(try value.decode([String: LAABridgeJSONValue].self)) }
    }

    fileprivate var currentETag: String? {
        guard case .object(let details) = self,
              case .object(let current)? = details["current"],
              case .string(let etag)? = current["etag"] else { return nil }
        return etag
    }

    func stringValue(forKey key: String) -> String? {
        guard case .object(let dict) = self, case .string(let value)? = dict[key] else { return nil }
        return value
    }

    func intValue(forKey key: String) -> Int? {
        guard case .object(let dict) = self, case .number(let value)? = dict[key] else { return nil }
        let number = NSDecimalNumber(decimal: value)
        guard number.doubleValue.isFinite else { return nil }
        let intVal = number.intValue
        guard Decimal(intVal) == value else { return nil }
        return intVal
    }

    var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let v): return v
        case .number(let v): return NSDecimalNumber(decimal: v)
        case .string(let v): return v
        case .array(let items): return items.map(\.foundationObject)
        case .object(let dict): return dict.mapValues(\.foundationObject)
        }
    }
}

/// HTTP failures retain the server's code and details for safe reconciliation.
struct LAABridgeHTTPError: Error, Equatable {
    let status: Int
    let code: String?
    let message: String?
    let retryable: Bool?
    let details: LAABridgeJSONValue?
    let requestId: String?
    let currentETag: String?

    var legacyError: LAABridgeError { .response(status: status, code: code) }
}

/// Preserves exact transport/decode classification for Work submission recovery
/// without altering `LAABridgeError`'s existing cases for other callers.
struct LAABridgeDetailedError: Error, Equatable {
    enum Kind: Equatable {
        case decodeMismatch(status: Int, requestId: String?, summary: String)
        case timeout(seconds: TimeInterval)
        case connectionLost(code: Int)
        case networkUnreachable(code: Int)
        case invalidHTTPResponse
    }
    let bridgeError: LAABridgeError
    let kind: Kind
}

private struct BridgeEnvelope<T: Decodable>: Decodable {
    let data: T
    let requestId: String
}
private struct BridgeErrorEnvelope: Decodable {
    struct Detail: Decodable {
        let code: String?
        let message: String?
        let retryable: Bool?
        let details: LAABridgeJSONValue?
    }
    let error: Detail
    let requestId: String?
}
struct LAABridgeEnrollment: Decodable {
    let deviceId: String
    let token: String
    let scopes: [String]
}

private final class LAANoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct LAABridgeClient {
    private let session: URLSession
    #if DEBUG
    private var labPolicy = LAALabNetworkPolicy.current

    init(labSession: URLSession, labPolicy: LAALabNetworkPolicy) {
        session = labSession
        self.labPolicy = labPolicy
    }
    #endif

    // Drive's bounded byte-range reader uses the same ephemeral, no-redirect session.
    var rangeSession: URLSession { session }

    init(session: URLSession? = nil) {
        if let session { self.session = session; return }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Leave room for long polls; each request supplies its own timeout.
        config.timeoutIntervalForRequest = 120
        self.session = URLSession(configuration: config, delegate: LAANoRedirects(), delegateQueue: nil)
    }

    #if DEBUG
    func prepareLabRequest(_ request: URLRequest) async throws -> URLRequest {
        let policy = labPolicy
        var request = request
        try policy.stampBridgeRequest(&request)
        guard policy.laneID != nil else { return request }
        // An older Bridge does not know the lane header. Check a safe GET
        // before sending credentials or the body, and check the actual reply too.
        guard let url = request.url,
              let health = URL(string: "/v1/health", relativeTo: url)?.absoluteURL else { throw LAABridgeError.laneMismatch }
        var probe = URLRequest(url: health, timeoutInterval: 5)
        try policy.stampBridgeRequest(&probe)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: probe)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            // Nothing answered: the request was not sent, and the caller sees
            // the same error an unreachable Mac gives outside a lane.
            throw LAABridgeError.networkUnreachable
        }
        defer { bytes.task.cancel() }
        try policy.verifyBridgeResponse(response)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LAABridgeError.laneMismatch }
        return request
    }
    #endif

    func transcribeWatchAudio(_ audio: Data, credentials: LAABridgeCredentials) async throws -> String {
        struct Body: Encodable { let pcm16: String; let sampleRate: Int; let language: String }
        struct Result: Decodable { let text: String }
        let body = try JSONEncoder().encode(Body(pcm16: audio.base64EncodedString(), sampleRate: 16_000, language: "ja"))
        let response: LAABridgeResponse<Result> = try await request(method: "POST", path: "/v1/voice/transcribe", jsonBody: body, credentials: credentials, timeout: 25)
        return response.data.text
    }

    func enroll(baseURL: URL, code: String, name: String) async throws -> LAABridgeEnrollment {
        let body = try JSONEncoder().encode(EnrollmentRequest(code: code, name: name, platform: Self.enrollmentPlatform))
        do {
            let result: LAABridgeResponse<LAABridgeEnrollment> = try await send(
                baseURL: baseURL, path: "/v1/devices/enroll", method: "POST", body: body)
            return result.data
        } catch let error as LAABridgeHTTPError { throw error.legacyError }
    }

    func get<T: Decodable>(_ path: String, credentials: LAABridgeCredentials) async throws -> T {
        do {
            let result: LAABridgeResponse<T> = try await request(method: "GET", path: path, credentials: credentials)
            return result.data
        } catch let error as LAABridgeHTTPError { throw error.legacyError }
    }

    /// Callers own the key and request bytes; this client never retries writes.
    func write<T: Decodable>(_ path: String, method: String, body: Data,
                             credentials: LAABridgeCredentials, key: LAABridgeIdempotencyKey) async throws -> T {
        do {
            let result: LAABridgeResponse<T> = try await request(method: method, path: path, jsonBody: body,
                                                                 credentials: credentials, idempotencyKey: key)
            return result.data
        } catch let error as LAABridgeHTTPError { throw error.legacyError }
    }

    /// The caller owns write keys and retries. For long-poll use a timeout of wait + 10 seconds.
    func request<T: Decodable>(method: String, path: String, jsonBody: Data? = nil,
                               credentials: LAABridgeCredentials, idempotencyKey: LAABridgeIdempotencyKey? = nil,
                               ifMatch: String? = nil, ifNoneMatch: String? = nil,
                               extraHeaders: [String: String] = [:],
                               timeout: TimeInterval? = nil) async throws -> LAABridgeResponse<T> {
        try await send(baseURL: credentials.baseURL, path: path, method: method, body: jsonBody,
                       token: credentials.token, key: idempotencyKey, ifMatch: ifMatch,
                       ifNoneMatch: ifNoneMatch, extraHeaders: extraHeaders, timeout: timeout, detailed: false)
    }

    /// Same wire request as `request(...)`, but surfaces `LAABridgeDetailedError`
    /// on decode mismatch / timeout / transport drop instead of collapsing them.
    func requestDetailed<T: Decodable>(method: String, path: String, jsonBody: Data? = nil,
                                       credentials: LAABridgeCredentials, idempotencyKey: LAABridgeIdempotencyKey? = nil,
                                       ifMatch: String? = nil, ifNoneMatch: String? = nil,
                                       timeout: TimeInterval? = nil) async throws -> LAABridgeResponse<T> {
        try await send(baseURL: credentials.baseURL, path: path, method: method, body: jsonBody,
                       token: credentials.token, key: idempotencyKey, ifMatch: ifMatch,
                       ifNoneMatch: ifNoneMatch, timeout: timeout, detailed: true)
    }

    /// Formats a non-PII diagnostic summary of a `DecodingError` (coding path +
    /// failure kind only; never logs response payload values or user text).
    static func describeDecodingError(_ error: Error) -> String {
        func formatPath(_ path: [CodingKey]) -> String {
            path.isEmpty ? "<root>" : path.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
        }
        guard let decoding = error as? DecodingError else {
            return String(describing: type(of: error))
        }
        switch decoding {
        case .keyNotFound(let key, let ctx):
            return "keyNotFound(\(formatPath(ctx.codingPath + [key])))"
        case .typeMismatch(let type, let ctx):
            return "typeMismatch(\(type)@\(formatPath(ctx.codingPath)))"
        case .valueNotFound(let type, let ctx):
            return "valueNotFound(\(type)@\(formatPath(ctx.codingPath)))"
        case .dataCorrupted(let ctx):
            return "dataCorrupted(\(formatPath(ctx.codingPath)))"
        @unknown default:
            return "decodingError"
        }
    }

    /// Mac Catalyst enrolls as a Mac; every other build keeps the value the
    /// Bridge has always received.
    static var enrollmentPlatform: String {
        #if targetEnvironment(macCatalyst)
        return "macos"
        #else
        return "ios"
        #endif
    }

    private struct EnrollmentRequest: Encodable { let code: String; let name: String; let platform: String }

    private func send<T: Decodable>(baseURL: URL, path: String, method: String = "GET",
                                     body: Data? = nil, token: String? = nil,
                                     key: LAABridgeIdempotencyKey? = nil, ifMatch: String? = nil, ifNoneMatch: String? = nil,
                                     extraHeaders: [String: String] = [:],
                                     timeout: TimeInterval? = nil, detailed: Bool = false) async throws -> LAABridgeResponse<T> {
        guard path.hasPrefix("/v1/"), !path.hasPrefix("//"),
              let url = URL(string: path, relativeTo: baseURL)?.absoluteURL,
              url.host == baseURL.host, url.scheme == baseURL.scheme, url.port == baseURL.port else {
            throw LAABridgeError.invalidAddress
        }
        let effectiveTimeout = timeout ?? 20
        var request = URLRequest(url: url)
        request.timeoutInterval = effectiveTimeout
        request.httpMethod = method
        for (header, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: header) }
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let key { request.setValue(key.value, forHTTPHeaderField: "Idempotency-Key") }
        if let ifMatch { request.setValue(ifMatch, forHTTPHeaderField: "If-Match") }
        if let ifNoneMatch { request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match") }
        let data: Data
        let response: URLResponse
        #if DEBUG
        request = try await prepareLabRequest(request)
        #endif
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
                 .clientCertificateRequired:
                throw LAABridgeError.tlsFailed
            case .cancelled:
                throw CancellationError()
            case .timedOut:
                laaBridgeClientLog.error("Bridge transport timeout: \(method, privacy: .public) \(path, privacy: .public) timeout=\(effectiveTimeout, privacy: .public)s")
                if detailed {
                    throw LAABridgeDetailedError(bridgeError: .timeout, kind: .timeout(seconds: effectiveTimeout))
                }
                throw LAABridgeError.timeout
            case .networkConnectionLost, .cannotLoadFromNetwork:
                laaBridgeClientLog.error("Bridge connection lost: \(method, privacy: .public) \(path, privacy: .public) code=\(error.code.rawValue, privacy: .public)")
                if detailed {
                    throw LAABridgeDetailedError(bridgeError: .networkUnreachable, kind: .connectionLost(code: error.code.rawValue))
                }
                throw LAABridgeError.networkUnreachable
            default:
                laaBridgeClientLog.error("Bridge transport error: \(method, privacy: .public) \(path, privacy: .public) code=\(error.code.rawValue, privacy: .public)")
                if detailed {
                    throw LAABridgeDetailedError(bridgeError: .networkUnreachable, kind: .networkUnreachable(code: error.code.rawValue))
                }
                throw LAABridgeError.networkUnreachable
            }
        } catch {
            laaBridgeClientLog.error("Bridge unexpected transport error: \(method, privacy: .public) \(path, privacy: .public) type=\(String(describing: type(of: error)), privacy: .public)")
            if detailed {
                throw LAABridgeDetailedError(bridgeError: .networkUnreachable, kind: .networkUnreachable(code: -1))
            }
            throw LAABridgeError.networkUnreachable
        }
        #if DEBUG
        try labPolicy.verifyBridgeResponse(response)
        #endif
        guard let http = response as? HTTPURLResponse else {
            if detailed {
                throw LAABridgeDetailedError(bridgeError: .invalidResponse, kind: .invalidHTTPResponse)
            }
            throw LAABridgeError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 304 {
                throw LAABridgeHTTPError(status: 304, code: nil, message: nil, retryable: nil, details: nil,
                                         requestId: http.value(forHTTPHeaderField: "X-Request-Id"),
                                         currentETag: http.value(forHTTPHeaderField: "ETag"))
            }
            let envelope: BridgeErrorEnvelope?
            do {
                envelope = try JSONDecoder().decode(BridgeErrorEnvelope.self, from: data)
            } catch {
                let summary = Self.describeDecodingError(error)
                laaBridgeClientLog.warning("Bridge error envelope decode failed: \(method, privacy: .public) \(path, privacy: .public) status=\(http.statusCode, privacy: .public) bytes=\(data.count, privacy: .public) detail=\(summary, privacy: .public)")
                envelope = nil
            }
            let details = envelope?.error.details
            let currentETag = http.value(forHTTPHeaderField: "ETag") ??
                ([412, 428].contains(http.statusCode) ? details?.currentETag : nil)
            throw LAABridgeHTTPError(status: http.statusCode, code: envelope?.error.code,
                                     message: envelope?.error.message, retryable: envelope?.error.retryable,
                                     details: details, requestId: envelope?.requestId ?? http.value(forHTTPHeaderField: "X-Request-Id"),
                                     currentETag: currentETag)
        }
        do {
            let envelope = try JSONDecoder().decode(BridgeEnvelope<T>.self, from: data)
            return LAABridgeResponse(data: envelope.data, requestId: envelope.requestId,
                                     status: http.statusCode, etag: http.value(forHTTPHeaderField: "ETag"))
        } catch {
            let summary = Self.describeDecodingError(error)
            let reqID = http.value(forHTTPHeaderField: "X-Request-Id")
            laaBridgeClientLog.error("Bridge response decode failed: \(method, privacy: .public) \(path, privacy: .public) status=\(http.statusCode, privacy: .public) target=\(String(describing: T.self), privacy: .public) reqId=\(reqID ?? "-", privacy: .public) detail=\(summary, privacy: .public)")
            if detailed {
                throw LAABridgeDetailedError(bridgeError: .invalidResponse,
                                             kind: .decodeMismatch(status: http.statusCode, requestId: reqID, summary: summary))
            }
            throw LAABridgeError.invalidResponse
        }
    }
}

struct LAABridgeKeychain {
    private let service: String
    /// The name from before D-35, read and mirrored while a rollback is possible.
    private let legacy: String?

    init() {
        service = Self.regularService()
        legacy = service == Self.currentService ? Self.legacyService : nil
    }

    #if DEBUG
    /// Tests name their own items, so a real pairing is never read or removed.
    init(testService: String, legacy: String?) { service = testService; self.legacy = legacy }
    #endif

    private static func regularService() -> String {
        #if DEBUG
        let policy = LAALabNetworkPolicy.current
        if policy.isActive {
            let env = ProcessInfo.processInfo.environment
            let suffix = [policy.laneID, env["LAA_LAB_KEYCHAIN_NAMESPACE"]].compactMap { $0 }
            // The simulator runner sets a fresh namespace per app under test;
            // relaunches of that app keep it. Never fall through to the regular service.
            return (["com.laa.hortensia.bridge.lab"] + suffix).joined(separator: ".")
        }
        #endif
        return Self.currentService
    }
    /// D-35 renamed the service. Until a later release removes the old item,
    /// both names hold the pairing: a build from before the rename (a rollback)
    /// reads and writes only the old one, so every save here is mirrored to it
    /// and a read takes the old item when it is missing here or was changed later.
    static let currentService = "com.laa.hortensia.bridge"
    static let legacyService = "com.laa.conduit.bridge"
    private let account = "device"
    private var query: [String: Any] { query(service: service) }
    private func query(service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    #if DEBUG && !targetEnvironment(simulator)
    nonisolated(unsafe) private static var labCredentials: LAABridgeCredentials?
    #endif

    #if DEBUG && targetEnvironment(simulator)
    /// Unsigned iOS Simulator runs (`CODE_SIGNING_ALLOWED=NO`, e.g. Grok Build Mac VM)
    /// lack a Keychain entitlement and return `errSecMissingEntitlement` (-34018).
    /// Under `-LAA_UI_TEST_ISOLATED_BRIDGE` on a non-production lab service, keep
    /// credentials in process memory only when the Keychain reports missing entitlement.
    /// Signed simulators and non-entitlement errors keep real Keychain behavior untouched.
    private static let isolatedSimCredentialsLock = NSLock()
    nonisolated(unsafe) private static var isolatedSimCredentialsByService: [String: LAABridgeCredentials] = [:]
    private var allowsIsolatedSimInMemoryFallback: Bool {
        ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE")
            && LAALabNetworkPolicy.current.isActive
            && Self.isLabKeychainService(service)
    }

    static func isLabKeychainService(_ service: String) -> Bool {
        service != currentService
            && service != legacyService
            && service.hasPrefix("com.laa.hortensia.bridge.lab.")
    }

    static func shouldFallbackToInMemoryForSimulator(status: OSStatus, allowsFallback: Bool, service: String) -> Bool {
        allowsFallback && status == errSecMissingEntitlement && isLabKeychainService(service)
    }

    private static func isolatedSimCredential(for service: String) -> LAABridgeCredentials? {
        isolatedSimCredentialsLock.withLock { isolatedSimCredentialsByService[service] }
    }

    private static func setIsolatedSimCredential(_ credentials: LAABridgeCredentials, for service: String) {
        isolatedSimCredentialsLock.withLock { isolatedSimCredentialsByService[service] = credentials }
    }
    #endif

    #if LAA_BUILD && DEBUG && targetEnvironment(simulator)
    /// Called only by the isolated app launch. Both namespaces must match;
    /// never touch the normal service, an unnamespaced lab service, or a lane.
    func acknowledgePerformanceCleanup() {
        let process = ProcessInfo.processInfo
        let env = process.environment
        guard process.arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE"),
              env["LAA_PERF_CLEAR_KEYCHAIN"] == "1",
              LAALabNetworkPolicy.current.laneID == nil,
              let namespace = env["LAA_PERF_KEYCHAIN_NAMESPACE"],
              UUID(uuidString: namespace)?.uuidString == namespace,
              env["LAA_LAB_KEYCHAIN_NAMESPACE"] == namespace,
              service == "com.laa.hortensia.bridge.lab." + namespace,
              let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let status = SecItemDelete(query as CFDictionary)
        let result = status == errSecSuccess ? "deleted" : status == errSecItemNotFound ? "absent" : "error \(status)"
        let receipt = cache.appendingPathComponent("laa-perf-cleanup-\(namespace).txt")
        try? Data(result.utf8).write(to: receipt, options: .atomic)
    }
    #endif

    func read() throws -> LAABridgeCredentials? {
        #if DEBUG && !targetEnvironment(simulator)
        if LAALabNetworkPolicy.current.isActive { return Self.labCredentials }
        #endif
        #if DEBUG && targetEnvironment(macCatalyst)
        if keepsIsolatedMacPairingInMemory { return Self.isolatedMacCredentials }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        if allowsIsolatedSimInMemoryFallback {
            let result = Self.itemStatus(query)
            if Self.shouldFallbackToInMemoryForSimulator(status: result.status, allowsFallback: true, service: service) {
                return Self.isolatedSimCredential(for: service)
            }
            if result.status == errSecItemNotFound { return nil }
            guard result.status == errSecSuccess, let found = result.item else { throw LAABridgeError.keychain }
            return try decode(found.data)
        }
        #endif
        let current = try Self.item(query)
        // Only the regular service has a predecessor; lab services never fall back.
        guard let legacy else { return try current.map { try decode($0.data) } }
        // A locked device throws above or here and never reads as "no pairing".
        // Once this service answers, a broken old item cannot hide a good pairing.
        let old: (data: Data, modified: Date?)?
        if current == nil { old = try Self.item(query(service: legacy)) }
        else { old = try? Self.item(query(service: legacy)) }
        guard let current else {
            guard let old else { return nil }
            let credentials = try decode(old.data)
            // Insert only: a pairing saved at this moment is never overwritten.
            if Self.insert(old.data, query) == errSecDuplicateItem, let saved = try Self.item(query) {
                return try decode(saved.data)
            }
            return credentials
        }
        // An older build paired again after a rollback: its item is the live one.
        // Nothing is written here; the next save puts both names in step.
        if let old, old.data != current.data, let then = current.modified, let later = old.modified,
           later > then, let credentials = try? decode(old.data) {
            return credentials
        }
        return try decode(current.data)
    }

    private func decode(_ data: Data) throws -> LAABridgeCredentials {
        guard let credentials = try? JSONDecoder().decode(LAABridgeCredentials.self, from: data),
              (try? LAABridgeEndpoint.parse(credentials.baseURL.absoluteString)) == credentials.baseURL else {
            throw LAABridgeError.keychain
        }
        return credentials
    }

    /// The stored bytes and when they last changed. Only "not found" is nil;
    /// every other status, a locked device included, throws.
    static func item(_ query: [String: Any]) throws -> (data: Data, modified: Date?)? {
        let result = itemStatus(query)
        if result.status == errSecItemNotFound { return nil }
        guard result.status == errSecSuccess, let found = result.item else { throw LAABridgeError.keychain }
        return found
    }

    private static func itemStatus(_ query: [String: Any]) -> (status: OSStatus, item: (data: Data, modified: Date?)?) {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecReturnAttributes as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        guard status == errSecSuccess, let found = result as? [String: Any],
              let data = found[kSecValueData as String] as? Data else {
            return (status, nil)
        }
        return (status, (data, found[kSecAttrModificationDate as String] as? Date))
    }

    /// Adds the item only when none exists; returns the status for the caller to judge.
    @discardableResult static func insert(_ data: Data, _ query: [String: Any]) -> OSStatus {
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil)
    }

    /// Same protection as the item always had; no access group, so the app's own.
    static func store(_ data: Data, _ query: [String: Any]) throws {
        guard storeStatus(data, query) == errSecSuccess else { throw LAABridgeError.keychain }
    }

    private static func storeStatus(_ data: Data, _ query: [String: Any]) -> OSStatus {
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            attrs.forEach { add[$0.key] = $0.value }
            status = SecItemAdd(add as CFDictionary, nil)
            // Another read copied it forward at the same moment.
            if status == errSecDuplicateItem { status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary) }
        }
        return status
    }

    #if DEBUG && targetEnvironment(macCatalyst)
    /// The Mac window shots run an ad-hoc signed Debug build, which has no
    /// Keychain entitlement; its isolated test pairing lives for the run only.
    nonisolated(unsafe) private static var isolatedMacCredentials: LAABridgeCredentials?
    private var keepsIsolatedMacPairingInMemory: Bool {
        ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE")
    }
    #endif

    func save(_ credentials: LAABridgeCredentials) throws {
        #if DEBUG && !targetEnvironment(simulator)
        if LAALabNetworkPolicy.current.isActive { Self.labCredentials = credentials; return }
        #endif
        #if DEBUG && targetEnvironment(macCatalyst)
        if keepsIsolatedMacPairingInMemory { Self.isolatedMacCredentials = credentials; return }
        #endif
        let data = try JSONEncoder().encode(credentials)
        #if DEBUG && targetEnvironment(simulator)
        if allowsIsolatedSimInMemoryFallback {
            let status = Self.storeStatus(data, query)
            if Self.shouldFallbackToInMemoryForSimulator(status: status, allowsFallback: true, service: service) {
                Self.setIsolatedSimCredential(credentials, for: service)
                return
            }
            guard status == errSecSuccess else { throw LAABridgeError.keychain }
            return
        }
        #endif
        try Self.store(data, query)
        if let legacy { try? Self.store(data, query(service: legacy)) }
    }
}
#endif
