#if LAA_BUILD
import Foundation
import os
import UIKit

private let deviceBuildLog = Logger(subsystem: "com.laa.hortensia", category: "DeviceBuild")

/// Payload sent passively to Bridge (`POST /v1/devices/build`) on launch,
/// foreground, and background refresh so Mac mini can read back the installed
/// iPhone/Mac build via `laa-bridge devices` without driving iPhone Use
/// (req_3cd6d6d09f28).
struct LAADeviceBuildPayload: Codable, Equatable, Sendable {
    let build: String
    let version: String?
    let bundleId: String?
    let platform: String
    let osVersion: String?
    let trigger: String

    static func current(
        trigger: String,
        info: [String: Any]? = Bundle.main.infoDictionary,
        platform: String = LAABridgeClient.enrollmentPlatform,
        osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString
    ) -> LAADeviceBuildPayload? {
        guard let rawBuild = info?["CFBundleVersion"] as? String else { return nil }
        let build = rawBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !build.isEmpty else { return nil }
        let version = (info?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleId = (info?["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return LAADeviceBuildPayload(
            build: build,
            version: version?.isEmpty == false ? version : nil,
            bundleId: bundleId?.isEmpty == false ? bundleId : nil,
            platform: platform,
            osVersion: sanitizeOSVersion(osVersion),
            trigger: trigger
        )
    }

    /// Keep only characters accepted by Bridge's `OS_VERSION_RE` (1..48 chars).
    static func sanitizeOSVersion(_ raw: String) -> String? {
        let allowed = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz .()_-")
        let filtered = String(raw.unicodeScalars.filter { allowed.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filtered.isEmpty else { return nil }
        return String(filtered.prefix(48))
    }
}

/// Passively reports this device's installed build number to Bridge without
/// blocking UI or alerting the owner on offline/network failures.
@MainActor
final class LAADeviceBuildReporter {
    static let shared = LAADeviceBuildReporter()

    typealias Transport = @Sendable (LAADeviceBuildPayload, LAABridgeCredentials) async -> Bool

    private struct Stamp: Equatable {
        let deviceID: String
        let build: String
        let version: String?
    }

    private struct Ack: Decodable {
        let deviceId: String
    }

    private let minInterval: TimeInterval
    private let now: () -> Date
    private let readCredentials: () -> LAABridgeCredentials?
    private let makePayload: (String) -> LAADeviceBuildPayload?
    private let transport: Transport

    private var observer: NSObjectProtocol?
    private var inFlight = false
    private var lastSucceeded: (stamp: Stamp, at: Date)?

    init(
        minInterval: TimeInterval = 300,
        now: @escaping () -> Date = { Date() },
        readCredentials: @escaping () -> LAABridgeCredentials? = { try? LAABridgeKeychain().read() },
        makePayload: @escaping (String) -> LAADeviceBuildPayload? = { LAADeviceBuildPayload.current(trigger: $0) },
        transport: @escaping Transport = { payload, credentials in
            await LAADeviceBuildReporter.defaultSend(payload: payload, credentials: credentials)
        }
    ) {
        self.minInterval = minInterval
        self.now = now
        self.readCredentials = readCredentials
        self.makePayload = makePayload
        self.transport = transport
    }

    func start() {
        Task { @MainActor in
            _ = await self.report(trigger: "launch")
        }
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                _ = await self?.report(trigger: "foreground")
            }
        }
    }

    @discardableResult
    func report(trigger: String, credentials: LAABridgeCredentials? = nil, force: Bool = false) async -> Bool {
        guard !inFlight else { return false }
        guard let activeCredentials = credentials ?? readCredentials() else { return false }
        guard let payload = makePayload(trigger) else { return false }
        let stamp = Stamp(deviceID: activeCredentials.deviceID, build: payload.build, version: payload.version)
        let currentNow = now()
        if !force, let last = lastSucceeded, last.stamp == stamp,
           currentNow.timeIntervalSince(last.at) < minInterval {
            return true
        }
        inFlight = true
        defer { inFlight = false }
        let ok = await transport(payload, activeCredentials)
        if ok {
            lastSucceeded = (stamp, now())
        }
        return ok
    }

    @Sendable private static func defaultSend(payload: LAADeviceBuildPayload, credentials: LAABridgeCredentials) async -> Bool {
        guard let body = try? JSONEncoder().encode(payload) else { return false }
        do {
            let _: LAABridgeResponse<Ack> = try await LAABridgeClient().request(
                method: "POST", path: "/v1/devices/build", jsonBody: body, credentials: credentials, timeout: 10)
            deviceBuildLog.info("reported build \(payload.build, privacy: .public) trigger=\(payload.trigger, privacy: .public)")
            return true
        } catch {
            return false
        }
    }
}
#endif
