#if LAA_BUILD
import Foundation

/// Sanitized per-staff voice-slot metadata returned by Bridge (`/v1/calls/haru/voices`, `/status`, `/connect`).
struct HaruVoiceSlotInfo: Decodable, Equatable, Identifiable {
    let staff: String
    let mode: String
    let ready: Bool
    let durationSec: Double?
    let nonConfidentialAck: Bool?
    let updatedAtUtc: String?

    var id: String { staff }
    var isCustom: Bool { mode == "custom_slot" }
}

/// Short-lived WebSocket connect grant issued by Bridge `POST /v1/calls/haru/connect`.
/// `token` is strictly redacted from string interpolation and debug output.
struct HaruConnectGrant: Decodable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let webSocketUrl: String
    let `protocol`: String
    let token: String
    let rotated: Bool
    let kicked: Bool?
    let expiresAt: String
    let expiresInMs: Int
    let connectExpiresAt: String?
    let connectExpiresInMs: Int?
    let model: String?
    let gpu: String?
    let voiceLang: String
    let relayRegion: String?
    let framing: [String]
    let audioInputRate: Int
    let audioOutputRate: Int
    let nonConfidentialOnly: Bool
    let recordingDisabled: Bool
    let strict: Bool?
    let voiceSlot: String?
    let voiceSlots: [HaruVoiceSlotInfo]?

    init(
        webSocketUrl: String,
        protocol: String,
        token: String,
        rotated: Bool,
        kicked: Bool?,
        expiresAt: String,
        expiresInMs: Int,
        connectExpiresAt: String?,
        connectExpiresInMs: Int?,
        model: String?,
        gpu: String?,
        voiceLang: String,
        relayRegion: String?,
        framing: [String],
        audioInputRate: Int,
        audioOutputRate: Int,
        nonConfidentialOnly: Bool,
        recordingDisabled: Bool,
        strict: Bool? = true,
        voiceSlot: String?,
        voiceSlots: [HaruVoiceSlotInfo]?
    ) {
        self.webSocketUrl = webSocketUrl
        self.protocol = `protocol`
        self.token = token
        self.rotated = rotated
        self.kicked = kicked
        self.expiresAt = expiresAt
        self.expiresInMs = expiresInMs
        self.connectExpiresAt = connectExpiresAt
        self.connectExpiresInMs = connectExpiresInMs
        self.model = model
        self.gpu = gpu
        self.voiceLang = voiceLang
        self.relayRegion = relayRegion
        self.framing = framing
        self.audioInputRate = audioInputRate
        self.audioOutputRate = audioOutputRate
        self.nonConfidentialOnly = nonConfidentialOnly
        self.recordingDisabled = recordingDisabled
        self.strict = strict
        self.voiceSlot = voiceSlot
        self.voiceSlots = voiceSlots
    }

    var description: String {
        "HaruConnectGrant(model: \(model ?? "nil"), voiceLang: \(voiceLang), expiresInMs: \(expiresInMs), token: <redacted>)"
    }

    var debugDescription: String { description }

    static func isValidTokenFormat(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let sid = parts[0]
        let secret = parts[1]
        guard sid.count == 32, secret.count == 43 else { return false }
        for scalar in sid.unicodeScalars {
            let isHex = ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar)
            if !isHex { return false }
        }
        for scalar in secret.unicodeScalars {
            let isUrlSafe = ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
                || ("0"..."9").contains(scalar) || scalar == "_" || scalar == "-"
            if !isUrlSafe { return false }
        }
        return true
    }

    func validated(allowedHosts: [String]) throws -> ValidatedHaruConnectGrant {
        guard nonConfidentialOnly, recordingDisabled else {
            throw HaruGrantValidationError.policyViolation
        }
        guard framing.contains(HaruLiveProtocol.pcmFramingCapability),
              audioInputRate == Int(HaruLiveProtocol.inputSampleRate),
              audioOutputRate == Int(HaruLiveProtocol.outputSampleRate) else {
            throw HaruGrantValidationError.unsupportedFraming
        }
        guard expiresInMs > 0 else {
            throw HaruGrantValidationError.expired
        }
        guard Self.isValidTokenFormat(token) else {
            throw HaruGrantValidationError.invalidToken
        }
        guard let components = URLComponents(string: webSocketUrl),
              components.scheme?.lowercased() == "wss",
              let host = components.host?.lowercased(), !host.isEmpty,
              components.path == "/v1/client",
              components.query == nil, components.fragment == nil,
              components.user == nil, components.password == nil,
              let url = components.url else {
            throw HaruGrantValidationError.invalidURL
        }
        let normalizedAllowed = allowedHosts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        if !normalizedAllowed.isEmpty, !normalizedAllowed.contains(host) {
            throw HaruGrantValidationError.unpinnedHost
        }
        return ValidatedHaruConnectGrant(
            url: url,
            token: token,
            expiresInMs: expiresInMs,
            connectExpiresInMs: connectExpiresInMs ?? expiresInMs,
            model: model,
            voiceLang: voiceLang,
            strict: strict ?? true,
            voiceSlot: HaruLiveProtocol.normalizedVoiceSlot(voiceSlot)
        )
    }
}

struct ValidatedHaruConnectGrant: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let url: URL
    let token: String
    let expiresInMs: Int
    let connectExpiresInMs: Int
    let model: String?
    let voiceLang: String
    let strict: Bool
    let voiceSlot: String?

    var description: String {
        "ValidatedHaruConnectGrant(host: \(url.host ?? "nil"), model: \(model ?? "nil"), expiresInMs: \(expiresInMs), token: <redacted>)"
    }

    var debugDescription: String { description }
}

enum HaruGrantValidationError: Error, Equatable {
    case invalidURL
    case unpinnedHost
    case invalidToken
    case expired
    case unsupportedFraming
    case policyViolation
}

struct HaruRuntimeStatus: Decodable, Equatable {
    let available: Bool
    let enabled: Bool
    let backend: String?
    let promoted: Bool?
    let autoStart: Bool?
    let excludedStaff: [String]?
    let requireStaffVoice: Bool?
    let cuCapReached: Bool?
    let relayHostsConfigured: Bool?
    let relayHosts: [String]?
    let state: String
    let model: String?
    let gpu: String?
    let voiceLang: String?
    let originConnected: Bool
    let clientConnected: Bool
    let relayRegion: String?
    let expiresAt: String?
    let expiresInMs: Int
    let voiceSlots: [HaruVoiceSlotInfo]?
    let nonConfidentialOnly: Bool
    let recordingDisabled: Bool
    let reason: String?

    init(
        available: Bool,
        enabled: Bool,
        backend: String? = nil,
        promoted: Bool? = nil,
        autoStart: Bool? = nil,
        excludedStaff: [String]? = nil,
        requireStaffVoice: Bool? = nil,
        cuCapReached: Bool? = nil,
        relayHostsConfigured: Bool? = nil,
        relayHosts: [String]? = nil,
        state: String,
        model: String? = nil,
        gpu: String? = nil,
        voiceLang: String? = nil,
        originConnected: Bool = false,
        clientConnected: Bool = false,
        relayRegion: String? = nil,
        expiresAt: String? = nil,
        expiresInMs: Int = 0,
        voiceSlots: [HaruVoiceSlotInfo]? = nil,
        nonConfidentialOnly: Bool = true,
        recordingDisabled: Bool = true,
        reason: String? = nil
    ) {
        self.available = available
        self.enabled = enabled
        self.backend = backend
        self.promoted = promoted
        self.autoStart = autoStart
        self.excludedStaff = excludedStaff
        self.requireStaffVoice = requireStaffVoice
        self.cuCapReached = cuCapReached
        self.relayHostsConfigured = relayHostsConfigured
        self.relayHosts = relayHosts
        self.state = state
        self.model = model
        self.gpu = gpu
        self.voiceLang = voiceLang
        self.originConnected = originConnected
        self.clientConnected = clientConnected
        self.relayRegion = relayRegion
        self.expiresAt = expiresAt
        self.expiresInMs = expiresInMs
        self.voiceSlots = voiceSlots
        self.nonConfidentialOnly = nonConfidentialOnly
        self.recordingDisabled = recordingDisabled
        self.reason = reason
    }
}

struct HaruStartResult: Decodable, Equatable {
    let ok: Bool
    let state: String
    let model: String?
    let gpu: String?
    let voiceLang: String?
    let relayRegion: String?
    let startedAtUtc: String?
}

struct HaruDisconnectResult: Decodable, Equatable {
    let ok: Bool
    let active: Bool
    let rotated: Bool
    let kicked: Bool
    let originConnected: Bool
}

struct HaruStopResult: Decodable, Equatable {
    let stopped: Bool
    let vmStopped: Bool
    let remainingSessions: Int?
    let postStopClientHttp: Int?
    let clientTokenWiped: Bool
}

struct HaruVoicesResponse: Decodable, Equatable {
    let defaultMode: String
    let nonConfidentialOnly: Bool
    let slots: [HaruVoiceSlotInfo]
}

@MainActor
protocol HaruGrantProviding: AnyObject {
    func requestConnectGrant(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?, strict: Bool) async throws -> HaruConnectGrant
    func disconnectClient() async
    func disconnectClient(expectedToken: String?) async
    func requestStart() async throws -> HaruStartResult
}

extension HaruGrantProviding {
    func disconnectClient(expectedToken: String?) async {
        await disconnectClient()
    }
}

/// Authenticated Bridge client for Haru connect grants, status, voices, start, client-only disconnect, and VM stop.
@MainActor
final class HaruBridgeGrantClient: HaruGrantProviding {
    static let statusPath = "/v1/calls/haru/status"
    static let voicesPath = "/v1/calls/haru/voices"
    static let startPath = "/v1/calls/haru/start"
    static let connectPath = "/v1/calls/haru/connect"
    static let disconnectPath = "/v1/calls/haru/disconnect"
    static let stopPath = "/v1/calls/haru/stop"

    private let makeSession: @MainActor () -> LAABridgeSession

    init(makeSession: @escaping @MainActor () -> LAABridgeSession = { LAABridgeSession() }) {
        self.makeSession = makeSession
    }

    private struct ConnectBody: Encodable {
        let rotate: Bool
        let takeover: Bool
        let ttlMinutes: Int
        let voiceSlot: String?
        let strict: Bool?
    }

    func requestConnectGrant(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?, strict: Bool = true) async throws -> HaruConnectGrant {
        let session = makeSession()
        let normalizedSlot = HaruLiveProtocol.normalizedVoiceSlot(voiceSlot)
        let body = try JSONEncoder().encode(ConnectBody(
            rotate: rotate,
            takeover: takeover,
            ttlMinutes: ttlMinutes,
            voiceSlot: normalizedSlot,
            strict: normalizedSlot != nil && normalizedSlot != "default" ? strict : nil
        ))
        let response: LAABridgeResponse<HaruConnectGrant> = try await session.request(
            method: "POST",
            path: Self.connectPath,
            jsonBody: body,
            timeout: 15
        )
        return response.data
    }

    func requestStart() async throws -> HaruStartResult {
        let session = makeSession()
        let response: LAABridgeResponse<HaruStartResult> = try await session.request(
            method: "POST",
            path: Self.startPath,
            jsonBody: Data("{}".utf8),
            timeout: 30
        )
        return response.data
    }

    func disconnectClient() async {
        await disconnectClient(expectedToken: nil)
    }

    func disconnectClient(expectedToken: String?) async {
        let session = makeSession()
        let body: Data
        if let expectedToken, !expectedToken.isEmpty,
           let encoded = try? JSONEncoder().encode(["expectedToken": expectedToken]) {
            body = encoded
        } else {
            body = Data("{}".utf8)
        }
        let _: LAABridgeResponse<HaruDisconnectResult>? = try? await session.request(
            method: "POST",
            path: Self.disconnectPath,
            jsonBody: body,
            timeout: 8
        )
    }

    func status() async throws -> HaruRuntimeStatus {
        let session = makeSession()
        return try await session.read(Self.statusPath)
    }

    func voices() async throws -> HaruVoicesResponse {
        let session = makeSession()
        return try await session.read(Self.voicesPath)
    }

    func stopRuntime() async throws -> HaruStopResult {
        let session = makeSession()
        let response: LAABridgeResponse<HaruStopResult> = try await session.request(
            method: "POST",
            path: Self.stopPath,
            jsonBody: Data("{}".utf8),
            timeout: 120
        )
        return response.data
    }
}
#endif
