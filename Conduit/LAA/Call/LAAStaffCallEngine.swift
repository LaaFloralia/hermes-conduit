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

    var voiceCallEngine: VoiceCallEngine? {
        switch self {
        case .geminiLive: return .geminiLive
        case .localLive: return .localLive
        }
    }
}

enum LAAStaffCallSurface: Equatable {
    case phone
    case watch
}

/// The Mac's choice of engine for employee calls. The app holds no choice of
/// its own: switching engines is a change on the Mac, not an app release.
struct LAAStaffCallEngineConfig: Codable, Equatable {
    struct Switch: Codable, Equatable {
        var enabled: Bool
        /// Why it is off (`waiting_for_contract`, `key_reference_missing`,
        /// `switched_off`, `runtime_unavailable`); nil while it is on.
        var code: String?
        var reason: String?
        var reasonJa: String?

        init(enabled: Bool, code: String? = nil, reason: String? = nil, reasonJa: String? = nil) {
            self.enabled = enabled
            self.code = code
            self.reason = reason
            self.reasonJa = reasonJa
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Anything but a clear `true` reads as off.
            enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
            code = (try? container.decodeIfPresent(String.self, forKey: .code)) ?? nil
            reason = (try? container.decodeIfPresent(String.self, forKey: .reason)) ?? nil
            reasonJa = (try? container.decodeIfPresent(String.self, forKey: .reasonJa)) ?? nil
        }
    }

    /// The engines in the order a call tries them.
    var order: [LAAStaffCallEngineName]
    var engines: [String: Switch]

    init(order: [LAAStaffCallEngineName], engines: [String: Switch]) {
        self.order = order
        self.engines = engines.filter { LAAStaffCallEngineName(rawValue: $0.key) != nil }
    }

    /// A name this build does not know drops only itself; a missing or
    /// malformed switch reads as off.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = (try? container.decodeIfPresent([String].self, forKey: .order)) ?? nil
        let switches = try? container.nestedContainer(keyedBy: EngineKey.self, forKey: .engines)
        let decoded = LAAStaffCallEngineName.allCases.compactMap { name -> (String, Switch)? in
            guard let key = EngineKey(stringValue: name.rawValue),
                  let value = try? switches?.decode(Switch.self, forKey: key) else { return nil }
            return (name.rawValue, value)
        }
        var order = (names ?? []).compactMap(LAAStaffCallEngineName.init(rawValue:))
        if order.isEmpty && names?.contains("haru_live") == true { order = [.localLive, .geminiLive] }
        self.init(order: order, engines: Dictionary(uniqueKeysWithValues: decoded))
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
    var candidates: [VoiceCallEngine] { order.filter(isEnabled).compactMap(\.voiceCallEngine) }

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
            case .qwenLive, .gptLive, .grokLive:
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
        let engine = await resolveStandardLAAStaffCallEngine(config: config, profile: profile)
        return engine.map(LAAEmployeeCallPlan.Route.engine)
    }
}
#endif
