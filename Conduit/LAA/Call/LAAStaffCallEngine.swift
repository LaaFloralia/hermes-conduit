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
    /// Disposable full-duplex Haru runtime over Cloudflare WSS relay.
    /// Kept outside `VoiceCallEngine` so it never enters Watch, CarPlay,
    /// or `VoiceHistoryClient` / `VoiceTranscriptRecorder`.
    case haruLive = "haru_live"

    var voiceCallEngine: VoiceCallEngine? {
        switch self {
        case .geminiLive: return .geminiLive
        case .localLive: return .localLive
        case .haruLive: return nil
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
        /// For `haru_live`: active Haru runtime backend reported by Bridge (`"modal"` or `"colab"`).
        var backend: String?
        /// For `haru_live`: true only after live end-to-end verification promotes Haru to default.
        var promoted: Bool?
        /// For `haru_live`: true to auto-start Haru VM in the background when stopped at call start.
        var autoStart: Bool?
        /// For `haru_live`: staff IDs (`"cfo"`, `"argus"`, ...) excluded from Haru routing.
        var excludedStaff: [String]?
        /// For `haru_live`: true (default) to forbid silent fallback to default synthetic voice.
        var requireStaffVoice: Bool?
        /// For `haru_live`: pinned relay hostnames allowlisted by the Mac.
        var relayHosts: [String]?
        /// For `haru_live`: sanitized runtime state reported by Bridge (`"ready"`, `"starting"`, `"stopped"`, ...).
        var runtimeState: String?

        init(enabled: Bool, code: String? = nil, reason: String? = nil, reasonJa: String? = nil,
             backend: String? = nil,
             promoted: Bool? = nil, autoStart: Bool? = nil, excludedStaff: [String]? = nil,
             requireStaffVoice: Bool? = nil, relayHosts: [String]? = nil, runtimeState: String? = nil) {
            self.enabled = enabled
            self.code = code
            self.reason = reason
            self.reasonJa = reasonJa
            self.backend = backend
            self.promoted = promoted
            self.autoStart = autoStart
            self.excludedStaff = excludedStaff
            self.requireStaffVoice = requireStaffVoice
            self.relayHosts = relayHosts
            self.runtimeState = runtimeState
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Anything but a clear `true` reads as off.
            enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
            code = (try? container.decodeIfPresent(String.self, forKey: .code)) ?? nil
            reason = (try? container.decodeIfPresent(String.self, forKey: .reason)) ?? nil
            reasonJa = (try? container.decodeIfPresent(String.self, forKey: .reasonJa)) ?? nil
            backend = (try? container.decodeIfPresent(String.self, forKey: .backend)) ?? nil
            promoted = (try? container.decodeIfPresent(Bool.self, forKey: .promoted)) ?? nil
            autoStart = (try? container.decodeIfPresent(Bool.self, forKey: .autoStart)) ?? nil
            excludedStaff = (try? container.decodeIfPresent([String].self, forKey: .excludedStaff)) ?? nil
            requireStaffVoice = (try? container.decodeIfPresent(Bool.self, forKey: .requireStaffVoice)) ?? nil
            relayHosts = (try? container.decodeIfPresent([String].self, forKey: .relayHosts)) ?? nil
            runtimeState = (try? container.decodeIfPresent(String.self, forKey: .runtimeState)) ?? nil
        }
    }

    /// The engines in the order a call tries them.
    var order: [LAAStaffCallEngineName]
    var engines: [String: Switch]

    init(order: [LAAStaffCallEngineName], engines: [String: Switch]) {
        self.order = order
        self.engines = engines
    }

    /// A name this build does not know drops only itself; a missing or
    /// malformed switch reads as off.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = (try? container.decodeIfPresent([String].self, forKey: .order)) ?? nil
        order = (names ?? []).compactMap(LAAStaffCallEngineName.init(rawValue:))
        engines = ((try? container.decodeIfPresent([String: Switch].self, forKey: .engines)) ?? nil) ?? [:]
    }

    /// Before the Mac has answered once: Local Live, which needs nothing
    /// outside the Mac; Gemini Live waits for the contract and the key.
    static let fallback = LAAStaffCallEngineConfig(
        order: [.geminiLive, .localLive],
        engines: [
            LAAStaffCallEngineName.localLive.rawValue: Switch(enabled: true),
            LAAStaffCallEngineName.geminiLive.rawValue: Switch(
                enabled: false, code: "waiting_for_contract",
                reason: "waiting for the Google AI Ultra contract / Gemini API key",
                reasonJa: "Google AI Ultraの契約とGemini APIキーを待っています"),
        ])

    func isEnabled(_ name: LAAStaffCallEngineName) -> Bool { engines[name.rawValue]?.enabled == true }

    /// Standard non-Haru voice engines switched on, in the order a call tries them.
    var candidates: [VoiceCallEngine] { order.filter(isEnabled).compactMap(\.voiceCallEngine) }

    var haruSwitch: Switch? { engines[LAAStaffCallEngineName.haruLive.rawValue] }
    var haruBackend: String? { haruSwitch?.backend }
    var haruPromoted: Bool { haruSwitch?.promoted == true }
    var haruAutoStart: Bool { haruSwitch?.autoStart == true }
    var haruRequireStaffVoice: Bool { haruSwitch?.requireStaffVoice ?? true }
    var haruRelayHosts: [String] { haruSwitch?.relayHosts ?? [] }
    var haruRuntimeState: String? { haruSwitch?.runtimeState }
    var haruExcludedStaff: Set<String> {
        Set((haruSwitch?.excludedStaff ?? []).compactMap(HaruLiveProtocol.normalizedVoiceSlot))
    }

    func isHaruExcluded(profile: String) -> Bool {
        if LAAStaff(profile: profile) == .monetUncensored { return true }
        guard let slot = HaruLiveProtocol.normalizedVoiceSlot(profile) else { return false }
        if slot == LAAStaff.monetUncensored.rawValue { return true }
        return haruExcludedStaff.contains(slot)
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
    /// Haru never routes from a stale cached config when the Mac is unreachable.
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
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: data), !saved.order.isEmpty {
            config = saved
        } else {
            config = .fallback
        }
    }

    /// The engine a plan made without asking the Mac uses (a widget launch,
    /// the voice picker): the first non-Haru one switched on in the last answer.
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
    /// Resolves the non-Haru fallback voice engine (`gemini_live` or `local_live`).
    /// Used directly by Watch (`WatchDirectBroker`) and as the fallback target for Haru calls.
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

    /// Resolves the phone/watch call route: tries Haru on iPhone/Mac only when the Mac
    /// answered fresh, the staff member is not in `excludedStaff`, the device opted in
    /// (or Mac promoted Haru ahead of the fallback engine), and Haru is not in failure cooldown.
    /// When Haru is eligible but stopped and `autoStart` is true, places this call on the
    /// fallback engine and fires a single-shot start request (respecting cooldown).
    func laaStaffCallRoute(profile: String, surface: LAAStaffCallSurface = .phone) async -> LAAEmployeeCallPlan.Route? {
        let readStart = ContinuousClock.now
        LiveCallTrace.shared.beginPending()
        LiveCallTrace.shared.mark(.dialStart, at: readStart)
        let config = await LAAStaffCallEngineStore.shared.refresh(force: true)
        let elapsed = readStart.duration(to: .now)
        let elapsedMs = max(0, Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
        let fresh = LAAStaffCallEngineStore.shared.lastRefreshSucceeded
        LiveCallTrace.shared.notePending("Engine read done (\(elapsedMs)ms, fresh=\(fresh))")
        // Isolated uncensored Monet stays strictly on Mac mini Local Live (18765) + local uncensored LLM;
        // never route to Colab Haru or cloud Gemini Live.
        if LAAStaff(profile: profile) == .monetUncensored {
            let route: LAAEmployeeCallPlan.Route? = config.isEnabled(.localLive) ? .engine(.localLive) : nil
            LiveCallTrace.shared.notePending(route != nil ? "Route resolved: local_live (isolated)" : "Route resolved: none (isolated)")
            return route
        }
        let fallback = await resolveStandardLAAStaffCallEngine(config: config, profile: profile)
        let optIn = laaHaruOptInStore

        let haruPolicyEligible: Bool = {
            guard surface == .phone,
                  LAAStaffCallEngineStore.shared.lastRefreshSucceeded,
                  !config.isHaruExcluded(profile: profile),
                  !optIn.isCoolingDown else { return false }
            if let explicit = optIn.explicitChoice {
                return explicit
            }
            guard config.haruPromoted else { return false }
            guard let haruIdx = config.order.firstIndex(of: .haruLive) else { return false }
            if let fallback {
                let fbName: LAAStaffCallEngineName = (fallback == .geminiLive) ? .geminiLive : .localLive
                if let fbIdx = config.order.firstIndex(of: fbName) {
                    return haruIdx < fbIdx
                }
            }
            return true
        }()

        if haruPolicyEligible && config.isEnabled(.haruLive) {
            LiveCallTrace.shared.notePending("Route resolved: haru_live (fallback=\(fallback?.rawValue ?? "none"))")
            return .haru(fallback: fallback)
        }

        let haruStoppedButEnabled = config.haruSwitch?.code == "runtime_unavailable"
            && config.haruRuntimeState != "starting"
            && config.haruRuntimeState != "cu_cap"
        if haruPolicyEligible, fallback != nil, haruStoppedButEnabled, config.haruAutoStart {
            _ = requestLAAHaruAutoStartIfNeeded()
        }

        if let fallback {
            let haruReason = config.haruRuntimeState ?? config.haruSwitch?.code ?? "off"
            LiveCallTrace.shared.notePending("Route resolved: \(fallback.rawValue) (haru=\(haruReason))")
            return .engine(fallback)
        }
        LiveCallTrace.shared.notePending("Route resolved: none")
        return nil
    }
}
#endif
