#if LAA_BUILD
import Foundation

/// The engines an employee call can run on, as the Mac names them
/// (the Bridge's `GET /v1/calls/engine`).
enum LAAStaffCallEngineName: String, Codable, CaseIterable {
    /// Gemini Live over WebSocket. The key stays on the Hermes host, which
    /// mints a single-use token per connection (GeminiLiveTokenClient).
    case geminiLive = "gemini_live"
    /// The host's speech server hears and speaks; the turn runs in the
    /// employee's own Hermes chat. No external voice model.
    case localLive = "local_live"
    /// GPT Live 1.2 over WebRTC. Keep the existing API-enabled wire setting.
    /// Select a compatible subscription only before dialing; never rebill a failed exchange.
    case gptLiveAPI = "gpt_live_api"

    var voiceCallEngine: VoiceCallEngine? {
        switch self {
        case .geminiLive: return .geminiLive
        case .localLive: return .localLive
        case .gptLiveAPI: return .gptLive
        }
    }
}

enum LAAStaffCallSurface: Equatable {
    case phone
    case watch
}

/// The Mac's choice of engine for employee calls. Switching engines updates
/// the Mac's `staff-call-engine.json` through `PUT /v1/calls/engine`.
struct LAAStaffCallEngineConfig: Codable, Equatable {
    struct Switch: Codable, Equatable {
        var enabled: Bool
        /// Why it is off (`waiting_for_contract`, `key_reference_missing`,
        /// `switched_off`, `runtime_unavailable`); nil while it is on.
        var code: String?
        var reason: String?
        var reasonJa: String?
        var model: String?
        var voice: String?
        var dailyCalls: Int?

        init(enabled: Bool, code: String? = nil, reason: String? = nil, reasonJa: String? = nil,
             model: String? = nil, voice: String? = nil, dailyCalls: Int? = nil) {
            self.enabled = enabled
            self.code = code
            self.reason = reason
            self.reasonJa = reasonJa
            self.model = model
            self.voice = voice
            self.dailyCalls = dailyCalls
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Anything but a clear `true` reads as off.
            enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
            code = (try? container.decodeIfPresent(String.self, forKey: .code)) ?? nil
            reason = (try? container.decodeIfPresent(String.self, forKey: .reason)) ?? nil
            reasonJa = (try? container.decodeIfPresent(String.self, forKey: .reasonJa)) ?? nil
            model = (try? container.decodeIfPresent(String.self, forKey: .model)) ?? nil
            voice = (try? container.decodeIfPresent(String.self, forKey: .voice)) ?? nil
            dailyCalls = (try? container.decodeIfPresent(Int.self, forKey: .dailyCalls)) ?? nil
        }
    }

    /// Selected staff phone mode (`local_live` default ASR+TTS, or `gpt_live_api`).
    var mode: LAAStaffCallEngineName
    /// The engines in the order a call tries them when in `local_live` mode.
    var order: [LAAStaffCallEngineName]
    var engines: [String: Switch]

    init(order: [LAAStaffCallEngineName], engines: [String: Switch], mode: LAAStaffCallEngineName = .localLive) {
        self.mode = mode == .gptLiveAPI ? .gptLiveAPI : .localLive
        self.order = order
        self.engines = engines.filter { LAAStaffCallEngineName(rawValue: $0.key) != nil }
    }

    /// A name this build does not know drops only itself; a missing or
    /// malformed switch reads as off.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawMode = (try? container.decodeIfPresent(String.self, forKey: .mode)) ?? nil
        let decodedMode: LAAStaffCallEngineName = rawMode == LAAStaffCallEngineName.gptLiveAPI.rawValue ? .gptLiveAPI : .localLive
        let names = (try? container.decodeIfPresent([String].self, forKey: .order)) ?? nil
        let switches = try? container.nestedContainer(keyedBy: EngineKey.self, forKey: .engines)
        let decoded = LAAStaffCallEngineName.allCases.compactMap { name -> (String, Switch)? in
            guard let key = EngineKey(stringValue: name.rawValue),
                  let value = try? switches?.decode(Switch.self, forKey: key) else { return nil }
            return (name.rawValue, value)
        }
        var order = (names ?? []).compactMap(LAAStaffCallEngineName.init(rawValue:))
        if order.isEmpty && names?.contains("haru_live") == true { order = [.localLive, .geminiLive] }
        self.init(order: order, engines: Dictionary(uniqueKeysWithValues: decoded), mode: decodedMode)
    }

    private struct EngineKey: CodingKey {
        let stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { return nil }
    }

    /// Before the Mac has answered once: Local Live, which needs nothing
    /// outside the Mac; Gemini Live waits for the contract and the key.
    static let fallback = LAAStaffCallEngineConfig(
        order: [.localLive, .geminiLive],
        engines: [
            LAAStaffCallEngineName.localLive.rawValue: Switch(enabled: true),
            LAAStaffCallEngineName.geminiLive.rawValue: Switch(
                enabled: false, code: "waiting_for_contract",
                reason: "waiting for the Google AI Ultra contract / Gemini API key",
                reasonJa: "Google AI Ultraの契約とGemini APIキーを待っています"),
        ])

    func isEnabled(_ name: LAAStaffCallEngineName) -> Bool { engines[name.rawValue]?.enabled == true }

    /// Standard voice engines switched on, in the order a call tries them.
    /// Selecting `gpt_live_api` routes strictly to GPT Live (API) with no fallback.
    var candidates: [VoiceCallEngine] {
        if mode == .gptLiveAPI {
            return isEnabled(.gptLiveAPI) ? [.gptLive] : []
        }
        return order.filter { $0 != .gptLiveAPI && isEnabled($0) }.compactMap(\.voiceCallEngine)
    }

    /// Configured GPT Live API model name reported by the Mac (defaults to `gpt-live-1.2`).
    var gptLiveAPIModel: String {
        engines[LAAStaffCallEngineName.gptLiveAPI.rawValue]?.model ?? "gpt-live-1.2"
    }

    /// Why an engine is off, in the owner's words; nil while it is on.
    func offReason(_ name: LAAStaffCallEngineName) -> String? {
        guard let state = engines[name.rawValue], !state.enabled else { return nil }
        return state.reasonJa ?? state.reason
    }
}

/// Reads the Mac's choice and keeps the last answer, so a call started
/// offline from the Bridge still knows the engine.
@MainActor
final class LAAStaffCallEngineStore {
    static let shared = LAAStaffCallEngineStore()
    static let path = "/v1/calls/engine"
    static let defaultsKey = "laa.staffCall.engineConfig"
    /// How long a call's start waits for the Mac before it goes on with the
    /// last answer: the call must not hang on a Bridge that is away.
    static let refreshWait: Duration = .seconds(2)
    /// Short TTL for non-forced UI/prefetch reads of `/v1/calls/engine`.
    static let refreshTTL: TimeInterval = 30

    private(set) var config: LAAStaffCallEngineConfig
    /// True only when the most recent `refresh()` got a live answer from the Mac.
    private(set) var lastRefreshSucceeded = false
    private let defaults: UserDefaults
    private let now: () -> Date
    private var lastRefreshedAt: Date?
    private var inFlightRefresh: (id: UUID, task: Task<LAAStaffCallEngineConfig, Never>)?
    /// One read from the Bridge. Replaced in tests.
    var read: @MainActor () async throws -> LAAStaffCallEngineConfig {
        didSet {
            lastRefreshedAt = nil
        }
    }
    /// One usage read from the Bridge (`/v1/usage`). Replaced in tests.
    var readUsage: @MainActor () async throws -> LAAUsagePage = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { throw CancellationError() }
        return try await LAABridgeSession().read("/v1/usage")
    }
    /// One mode update on the Bridge (`PUT /v1/calls/engine`). Replaced in tests.
    var writeMode: @MainActor (LAAStaffCallEngineName) async throws -> LAAStaffCallEngineConfig = { mode in
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { throw CancellationError() }
        let body = try JSONEncoder().encode(["mode": mode.rawValue])
        let response: LAABridgeResponse<LAAStaffCallEngineConfig> = try await LAABridgeSession().request(
            method: "PUT", path: LAAStaffCallEngineStore.path, jsonBody: body, timeout: 7)
        return response.data
    }

    @discardableResult
    func setMode(_ mode: LAAStaffCallEngineName) async throws -> LAAStaffCallEngineConfig {
        let updated = try await writeMode(mode)
        lastRefreshSucceeded = true
        lastRefreshedAt = now()
        adopt(updated)
        return config
    }
    struct Prewarm: Encodable, Equatable {
        let profile: String
        let voiceSlot: String
        let callId: UUID
    }

    var sendLocalPrewarm: @MainActor (Prewarm) async throws -> Void = { hint in
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let _: LAABridgeResponse<[String: Bool]> = try await LAABridgeSession().request(
            method: "POST", path: "/v1/calls/local/prewarm", jsonBody: JSONEncoder().encode(hint), timeout: 1)
    }

    /// The config read has already finished. No second reachability check,
    /// retries or await on the CallKit path. The hint confers no readiness.
    func prewarmLocalSpeech(_ plan: LAAEmployeeCallPlan) -> Task<Void, Never>? {
        guard lastRefreshSucceeded, let slot = plan.localPrewarmSlot else { return nil }
        let hint = Prewarm(profile: "laa-" + slot, voiceSlot: slot, callId: plan.id)
        LiveCallTrace.shared.mark(.prewarmFired)
        return Task { @MainActor [sendLocalPrewarm] in
            guard !Task.isCancelled else { return }
            try? await sendLocalPrewarm(hint)
        }
    }

    /// Off in tests and fixtures, whose answers must not outlive them.
    var persists = true

    /// A legacy Bridge has no settings endpoint. Keep its working status +
    /// per-slot checks. Never query the shared Bridge for an isolated call.
    func speechSnapshot(for staff: LAAStaff) async throws -> LAAStaffVoiceSettings? {
        guard staff != .monetUncensored, lastRefreshSucceeded, persists,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return nil }
        do { return try await LAABridgeSession().staffVoice() }
        catch LAABridgeError.other(404, _) { return nil }
    }

    init(
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        read: (@MainActor () async throws -> LAAStaffCallEngineConfig)? = nil
    ) {
        self.defaults = defaults
        self.now = now
        self.read = read ?? {
            // A unit test never asks the real Bridge: it sets `read`.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { throw CancellationError() }
            return try await LAABridgeSession().read(LAAStaffCallEngineStore.path)
        }
        LAAHaruOptInStore.purge(defaults)
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: data), !saved.order.isEmpty {
            config = saved
            if String(decoding: data, as: UTF8.self).contains("haru_live"), let clean = try? JSONEncoder().encode(saved) {
                defaults.set(clean, forKey: Self.defaultsKey)
            }
        } else {
            config = .fallback
        }
    }

    /// The engine a plan made without asking the Mac uses (a widget launch,
    /// the voice picker): the first one switched on in the last answer.
    var engine: VoiceCallEngine { config.candidates.first ?? .localLive }

    /// Asks the Mac with TTL caching and single-flight deduplication.
    /// A failure, an older Bridge (404), a timeout or an answer naming no engine
    /// keeps the last config and does not populate the TTL cache.
    @discardableResult
    func refresh(force: Bool = false) async -> LAAStaffCallEngineConfig {
        if !force,
           lastRefreshSucceeded,
           let fetchedAt = lastRefreshedAt,
           now().timeIntervalSince(fetchedAt) < Self.refreshTTL {
            return config
        }
        if let existing = inFlightRefresh {
            return await existing.task.value
        }
        let read = self.read
        let runID = UUID()
        let task = Task<LAAStaffCallEngineConfig, Never> { @MainActor [weak self] in
            guard let self else { return .fallback }
            let reading = Task { @MainActor in try? await read() }
            let timeout = Task { @MainActor in
                try? await Task.sleep(for: Self.refreshWait)
                reading.cancel()
            }
            let fresh = await reading.value
            timeout.cancel()
            if let fresh, !fresh.order.isEmpty {
                self.lastRefreshSucceeded = true
                self.lastRefreshedAt = self.now()
                self.adopt(fresh)
            } else {
                self.lastRefreshSucceeded = false
                self.lastRefreshedAt = nil
            }
            return self.config
        }
        inFlightRefresh = (runID, task)
        let result = await task.value
        if inFlightRefresh?.id == runID {
            inFlightRefresh = nil
        }
        return result
    }

    func adopt(_ fresh: LAAStaffCallEngineConfig) {
        guard fresh != config else { return }
        config = fresh
        if persists, let data = try? JSONEncoder().encode(fresh) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

@MainActor
extension AppState {
    /// Bridge-backed GPT Live client for LAA staff calls (`billing == .api` only).
    /// Exchanges WebRTC offers through `GET /v1/calls/gpt-live/status` and
    /// `POST /v1/calls/gpt-live/session` on the paired Mac Bridge.
    func laaBridgeGPTLiveClient(profile: String, session: LAABridgeSession? = nil) -> GPTLiveClient {
        GPTLiveClient(
            profile: { profile },
            billing: { .api },
            statusPath: "/v1/calls/gpt-live/status",
            sessionPath: "/v1/calls/gpt-live/session",
            request: { path, method, body, timeoutMilliseconds in
                guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
                    throw DashboardTicketBridgeError.notReady
                }
                let bridge = session ?? LAABridgeSession()
                let encodedBody: Data? = try body.map {
                    try JSONSerialization.data(withJSONObject: $0, options: [])
                }
                let timeout = max(5.0, TimeInterval(timeoutMilliseconds) / 1000.0)
                do {
                    let response: LAABridgeResponse<LAABridgeJSONValue> = try await bridge.requestDetailed(
                        method: method, path: path, jsonBody: encodedBody, timeout: timeout)
                    return (response.data.foundationObject as? [String: Any]) ?? [:]
                } catch let error as LAABridgeHTTPError {
                    throw DashboardTicketBridgeError.http(
                        status: error.status,
                        detail: Self.gptLiveErrorDetail(error)
                    )
                }
            }
        )
    }

    /// Keeps the Bridge's GPT Live classification code in the host detail even
    /// when the server omits the wording the failure classifier looks for.
    static func gptLiveErrorDetail(_ error: LAABridgeHTTPError) -> String {
        let message = (error.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let code = (error.code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            return code.isEmpty ? "HTTP \(error.status)" : code
        }
        guard !code.isEmpty else { return message }
        let loweredMessage = message.lowercased()
        let loweredCode = code.lowercased()
        if loweredCode == "gpt_live_api_quota" {
            let markers = LAACallFailureCause.quotaReasonCodes.map { $0.lowercased() }
                + ["残高不足", "利用上限", "billing", "quota"]
            if !markers.contains(where: { loweredMessage.contains($0) }) {
                return "\(message) (\(code))"
            }
        } else if loweredCode == "gpt_live_api_rate_limited" {
            let markers = LAACallFailureCause.rateLimitReasonCodes.map { $0.lowercased() }
                + ["rate limit", "レート制限"]
            if !markers.contains(where: { loweredMessage.contains($0) }) {
                return "\(message) (\(code))"
            }
        }
        return message
    }

    // Freeze the profile and billing before signaling. A failed exchange or
    // reconnect must never reselect a different billing path.
    func laaStaffGPTLiveClient(for plan: LAAEmployeeCallPlan) -> GPTLiveClient {
        guard plan.usesGPTSubscription else { return laaBridgeGPTLiveClient(profile: plan.profile) }
        return gptLiveClient.captured(profile: plan.profile, billing: .subscription) { [weak self] in
            self?.laaStaffCallPlan?.id == plan.id
        }
    }

    func laaStaffCallEngine(profile: String) async -> VoiceCallEngine? {
        let config = await LAAStaffCallEngineStore.shared.refresh(force: true)
        return await resolveStandardLAAStaffCallEngine(config: config, profile: profile)
    }

    private func resolveStandardLAAStaffCallEngine(config: LAAStaffCallEngineConfig, profile: String) async -> VoiceCallEngine? {
        // Isolated uncensored Monet runs strictly on Mac mini Local Live (18765) + local uncensored LLM.
        if LAAStaff(profile: profile) == .monetUncensored {
            return config.isEnabled(.localLive) ? .localLive : nil
        }
        for engine in config.candidates {
            switch engine {
            case .geminiLive:
                guard LiveVoiceProviderConsent.isGranted(.geminiLive) else { continue }
                let host = geminiLiveTokenClient.captured(profile: profile)
                if let status = try? await host.availability(), status.isAvailable { return .geminiLive }
            case .localLive:
                return .localLive
            case .gptLive:
                // Never silently route to paid OpenAI API billing (`billing: .api`).
                // Subscription-first calls go through `laaStaffCallRoute` -> `.gptSubscription`.
                continue
            case .qwenLive, .grokLive:
                continue
            }
        }
        return nil
    }

    func laaStaffCallRoute(profile: String, surface: LAAStaffCallSurface = .phone) async -> LAAEmployeeCallPlan.Route? {
        let readStart = ContinuousClock.now
        LiveCallTrace.shared.beginPending()
        LiveCallTrace.shared.mark(.dialStart, at: readStart)
        let config = await LAAStaffCallEngineStore.shared.refresh(force: true)
        let elapsed = readStart.duration(to: .now)
        let elapsedMs = max(0, Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
        let fresh = LAAStaffCallEngineStore.shared.lastRefreshSucceeded
        LiveCallTrace.shared.notePending("Engine read done (\(elapsedMs)ms, fresh=\(fresh))")
        // Only an explicit GPT phone selection can use this preflight. The
        // dashboard status is not a meter, and older Codex voice is not 1.2.
        // Do not require `gpt_live_api.enabled` (OpenAI API key reference) to
        // use the ChatGPT subscription path, and never silently fall back to
        // paid OpenAI API billing (`billing: .api`).
        if config.mode == .gptLiveAPI {
            if LAAStaff(profile: profile) == .monetUncensored {
                return config.isEnabled(.localLive) ? .engine(.localLive) : nil
            }
            guard fresh,
                  config.gptLiveAPIModel == "gpt-live-1.2",
                  let staff = LAAStaff(profile: profile), staff.supportsCalls,
                  let usage = try? await LAAStaffCallEngineStore.shared.readUsage(),
                  !Task.isCancelled,
                  LAAStaffGPTQuota.hasRoom(usage.items),
                  let status = try? await gptLiveClient.captured(profile: profile, billing: .subscription).availability(),
                  !Task.isCancelled,
                  LAAStaffGPTQuota.supportsRequestedModel(status) else {
                return nil
            }
            return .gptSubscription
        }
        guard !Task.isCancelled else { return nil }
        let engine = await resolveStandardLAAStaffCallEngine(config: config, profile: profile)
        return engine.map(LAAEmployeeCallPlan.Route.engine)
    }
}

enum LAAStaffGPTQuota {
    static func supportsRequestedModel(_ status: GPTLiveAvailability) -> Bool {
        guard case .available(let model, _) = status else { return false }
        return model == "gpt-live-1.2" || model == "gpt-live-1.2-codex"
    }

    static func hasRoom(_ items: [LAAUsageItem], at now: Date = Date()) -> Bool {
        let meters = items.filter { $0.id == "provider.codex.quota" }
        guard meters.count == 1, let meter = meters.first, meter.kind == "quota",
              meter.source == "codexbar-usage-proxy", meter.availability == "available",
              meter.active != false, !meter.estimated, !meter.isExpired(now: now),
              !LAAUsageFreshness.isStale(meter, at: now),
              meter.weeklyWindow != nil else { return false }
        // ChatGPT Pro reports only the weekly window (no 300-minute window).
        // Require a valid weekly window and positive remaining headroom on
        // every ordinary window that is present.
        return meter.ordinaryWindows.allSatisfy { window in
            guard let left = window.remainingPercent, left.isFinite, left > 0, left <= 100,
                  let reset = LAAUsageItem.date(window.resetsAt) else { return false }
            return now < reset
        }
    }
}
#endif
