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
    let voiceSlot: String?
    let voiceSlots: [HaruVoiceSlotInfo]?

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
    let promoted: Bool?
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
    func requestConnectGrant(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?) async throws -> HaruConnectGrant
    func disconnectClient() async
}

/// Authenticated Bridge client for Haru connect grants, status, voices, client-only disconnect, and VM stop.
@MainActor
final class HaruBridgeGrantClient: HaruGrantProviding {
    static let statusPath = "/v1/calls/haru/status"
    static let voicesPath = "/v1/calls/haru/voices"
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
    }

    func requestConnectGrant(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?) async throws -> HaruConnectGrant {
        let session = makeSession()
        let body = try JSONEncoder().encode(ConnectBody(
            rotate: rotate,
            takeover: takeover,
            ttlMinutes: ttlMinutes,
            voiceSlot: HaruLiveProtocol.normalizedVoiceSlot(voiceSlot)
        ))
        let response: LAABridgeResponse<HaruConnectGrant> = try await session.request(
            method: "POST",
            path: Self.connectPath,
            jsonBody: body,
            timeout: 15
        )
        return response.data
    }

    func disconnectClient() async {
        let session = makeSession()
        let _: LAABridgeResponse<HaruDisconnectResult>? = try? await session.request(
            method: "POST",
            path: Self.disconnectPath,
            jsonBody: Data("{}".utf8),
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
