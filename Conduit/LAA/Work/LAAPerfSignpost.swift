#if LAA_BUILD
import Foundation
#if canImport(MetricKit)
import MetricKit
#endif
import os
import UIKit

enum LAAPerfSurface: String, CaseIterable, Sendable {
    case workFMP = "hortensia.work.fmp"
    case workHistory = "hortensia.work.history"
    case staffSwitch = "hortensia.staff.switch"
    case inputReady = "hortensia.input.ready"
    case macColdLaunch = "hortensia.mac.cold_launch"

    var staticName: StaticString {
        switch self {
        case .workFMP: return "hortensia.work.fmp"
        case .workHistory: return "hortensia.work.history"
        case .staffSwitch: return "hortensia.staff.switch"
        case .inputReady: return "hortensia.input.ready"
        case .macColdLaunch: return "hortensia.mac.cold_launch"
        }
    }
}

@MainActor
final class LAAPerfSignpost {
    struct Event: Codable, Equatable, Sendable {
        let ts: String
        let app: String
        let surface: String
        let duration_ms: Double
        let platform: String
        let outcome: String
    }

    struct Interval {
        let surface: LAAPerfSurface
        let startedAt: ContinuousClock.Instant
        let osState: OSSignpostIntervalState
        let mxID: OSSignpostID
        fileprivate(set) var ended = false
    }

    typealias Transport = @Sendable (Data) async throws -> Void

    static let shared = LAAPerfSignpost()

    private static let bufferLimit = 64
    private static let immediateFlushCount = 16
    private static let debounce: Duration = .seconds(2)
    private static let timestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let metricLog: OSLog = {
        #if canImport(MetricKit)
        return MXMetricManager.makeLogHandle(category: "com.laa-inc.perf")
        #else
        return OSLog(subsystem: "com.laa-inc.perf", category: "Perf")
        #endif
    }()
    private static let signposter = OSSignposter(subsystem: "com.laa-inc.perf", category: "Perf")
    private static let logger = Logger(subsystem: "com.laa-inc.perf", category: "perf")

    private struct Acknowledgement: Decodable {}

    private weak var bridge: LAABridgeSession?
    private let injectedTransport: Transport?
    private var events: [Event] = []
    private var flushTask: Task<Void, Never>?
    private var flushing = false

    init(transport: Transport? = nil) {
        injectedTransport = transport
    }

    func attach(bridge: LAABridgeSession) {
        self.bridge = bridge
    }

    func begin(_ surface: LAAPerfSurface) -> Interval {
        let mxID = OSSignpostID(log: Self.metricLog)
        #if canImport(MetricKit)
        mxSignpost(.begin, log: Self.metricLog, name: surface.staticName, signpostID: mxID)
        #endif
        let state = Self.signposter.beginInterval(surface.staticName, id: mxID)
        return Interval(surface: surface, startedAt: ContinuousClock.now, osState: state, mxID: mxID)
    }

    func end(_ interval: inout Interval?, outcome: String = "ok", bridge: LAABridgeSession? = nil) {
        if let bridge { attach(bridge: bridge) }
        guard var current = interval, !current.ended else {
            interval = nil
            return
        }
        current.ended = true
        interval = nil
        Self.signposter.endInterval(current.surface.staticName, current.osState)
        #if canImport(MetricKit)
        mxSignpost(.end, log: Self.metricLog, name: current.surface.staticName, signpostID: current.mxID)
        #endif
        let elapsed = current.startedAt.duration(to: ContinuousClock.now).components
        let milliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1_000_000_000_000_000
        append(surface: current.surface, durationMs: milliseconds, outcome: outcome)
    }

    func record(_ surface: LAAPerfSurface, durationMs: Double, outcome: String = "ok", bridge: LAABridgeSession? = nil) {
        if let bridge { attach(bridge: bridge) }
        #if canImport(MetricKit)
        mxSignpost(.event, log: Self.metricLog, name: surface.staticName)
        #endif
        Self.signposter.emitEvent(surface.staticName)
        append(surface: surface, durationMs: durationMs, outcome: outcome)
    }

    /// Explicitly sends what is buffered. Errors are diagnostic loss only and
    /// are deliberately not surfaced to the owner.
    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while !events.isEmpty {
            let batch = events
            events.removeAll()
            struct Body: Encodable { let items: [Event] }
            guard let body = try? JSONEncoder().encode(Body(items: batch)) else { continue }
            do {
                try await send(body)
            } catch {
                // Signposts must never create user-visible failures or retry loops.
            }
        }
    }

    private func append(surface: LAAPerfSurface, durationMs: Double, outcome: String) {
        let duration = durationMs.isFinite ? max(0, durationMs) : 0
        let event = Event(
            ts: Self.timestamp.string(from: Date()),
            app: "hortensia",
            surface: surface.rawValue,
            duration_ms: duration,
            platform: Self.platform,
            outcome: Self.outcome(outcome)
        )
        Self.logger.notice("signpost surface=\(surface.rawValue, privacy: .public) duration_ms=\(duration, format: .fixed(precision: 1), privacy: .public) outcome=\(event.outcome, privacy: .public) platform=\(event.platform, privacy: .public)")
        events.append(event)
        while events.count > Self.bufferLimit { events.removeFirst() }
        if events.count >= Self.immediateFlushCount {
            flushTask?.cancel()
            flushTask = nil
            Task { @MainActor [weak self] in await self?.flush() }
        } else {
            scheduleFlush()
        }
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard let self, !Task.isCancelled else { return }
            self.flushTask = nil
            await self.flush()
        }
    }

    private static func outcome(_ value: String) -> String {
        value == "ok" || value == "cancelled" ? value : "error"
    }

    private static var platform: String {
        #if targetEnvironment(macCatalyst)
        return "macos"
        #else
        return "ios"
        #endif
    }

    private func send(_ body: Data) async throws {
        if let injectedTransport {
            try await injectedTransport(body)
            return
        }
        if let bridge {
            try await bridge.withAuthenticatedClient { client, credentials in
                let _: Acknowledgement = try await client.write(
                    "/v1/signposts", method: "POST", body: body,
                    credentials: credentials, key: LAABridgeIdempotencyKey())
            }
            return
        }
        try await Task.detached(priority: .utility) {
            guard let credentials = try LAABridgeKeychain().read() else { return }
            let _: Acknowledgement = try await LAABridgeClient().write(
                "/v1/signposts", method: "POST", body: body,
                credentials: credentials, key: LAABridgeIdempotencyKey())
        }.value
    }
}
#endif
