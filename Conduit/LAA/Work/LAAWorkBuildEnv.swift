#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

/// Primary build environment lanes displayed side-by-side in the Sessions header.
enum LAAWorkBuildEnvLaneID: String, CaseIterable, Identifiable, Hashable, Sendable {
    case xcodeCloud
    case grokMacVm

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .xcodeCloud: "Xcode Cloud"
        case .grokMacVm: "Grok VM"
        }
    }

    var detailName: String {
        switch self {
        case .xcodeCloud: "Xcode Cloud"
        case .grokMacVm: "Grok Build Mac VM"
        }
    }

    var roleSummary: String {
        switch self {
        case .xcodeCloud: "TestFlight・リリース archive 専用（月25h無料枠）"
        case .grokMacVm: "シミュレーター試験・撮影・公開 repo 開発ビルド（並列可）"
        }
    }
}

/// Closed build environment lane state returned by `GET /v1/sessions/build-env`.
/// Unrecognized values decode to `.unknown` (never `.idle`).
enum LAAWorkBuildEnvState: String, Hashable, Sendable, Decodable {
    case idle
    case running
    case queued
    case stale
    case capped
    case unavailable
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

/// Authenticated read-only snapshot from `GET /v1/sessions/build-env`.
struct LAAWorkBuildEnvSnapshot: Decodable, Equatable, Sendable {
    static let expectedSchema = "laa.build-env.v1"

    struct ParallelPolicy: Decodable, Equatable, Sendable {
        let releaseLane: String
        let simAndPublicDevLane: String
        let privateDevLane: String
        let xcodeCloudReleaseOnlyDefault: Bool
    }

    struct ActiveRun: Decodable, Equatable, Sendable {
        let app: String
        let kind: String
        let progress: String
        let startedAt: String?
        let stuck: Bool
    }

    struct LastRun: Decodable, Equatable, Sendable {
        let app: String
        let kind: String
        let status: String
        let finishedAt: String?
    }

    struct Budget: Decodable, Equatable, Sendable {
        let freeMinutes: Double
        let measuredMinutes: Double?
        let releaseMinutes: Double?
        let nonReleaseMinutes: Double?
        let remainingFreeMinutes: Double?
        let effectiveRemainingFreeMinutes: Double?
        let releaseReserveMinutes: Double
        let captureReserveMinutes: Double
        let fallbackThresholdMinutes: Double
        let releaseOnlyDefault: Bool
    }

    struct XcodeCloudLane: Decodable, Equatable, Sendable {
        let state: LAAWorkBuildEnvState
        let reason: String?
        let sourceStatus: String
        let parallelSupported: Bool
        let releaseAvailable: Bool
        let nonReleasePolicy: String
        let runningCount: Int
        let queuedCount: Int
        let stuckCount: Int
        let activeRuns: [ActiveRun]
        let lastRun: LastRun?
        let budget: Budget
        let updatedAt: String?
    }

    struct GrokActiveJob: Decodable, Equatable, Sendable {
        let app: String
        let kind: String
        let fixtureRepro: Bool
        let startedAt: String?
        let expiresAt: String?
    }

    struct GrokLastReceipt: Decodable, Equatable, Sendable {
        let app: String
        let kind: String
        let status: String
        let recordedAt: String?
    }

    struct GrokVmLane: Decodable, Equatable, Sendable {
        let state: LAAWorkBuildEnvState
        let reason: String?
        let sourceStatus: String
        let parallelSupported: Bool
        let publicReposOnly: Bool
        let githubAppAuthorized: Bool
        let activeCount: Int
        let activeJobs: [GrokActiveJob]
        let totalReceipts: Int
        let lastReceipt: GrokLastReceipt?
        let poolUsedPct: Double?
        let updatedAt: String?
    }

    struct MacMiniHolder: Decodable, Equatable, Sendable {
        let priority: String
        let label: String?
        let startedAt: String?
    }

    struct MacMiniLane: Decodable, Equatable, Sendable {
        let state: LAAWorkBuildEnvState
        let reason: String?
        let sourceStatus: String
        let holder: MacMiniHolder?
    }

    let schema: String
    let observedAt: String?
    let parallelPolicy: ParallelPolicy
    let xcodeCloud: XcodeCloudLane
    let grokMacVm: GrokVmLane
    let macMini: MacMiniLane
}

enum LAAWorkBuildEnvFailure: Equatable, Sendable {
    case unpaired
    case unauthorized
    case permissionDenied
    case unsupported
    case unreachable
    case invalidResponse
}

/// Conditional ETag / 304 polling outcome for `GET /v1/sessions/build-env`.
enum LAAWorkBuildEnvPoll: Equatable, Sendable {
    static let path = "/v1/sessions/build-env"
    static let requestTimeoutSeconds: TimeInterval = 4
    static let healthyIntervalSeconds: UInt64 = 10
    static let slowBackoffIntervalSeconds: UInt64 = 30

    case updated(LAAWorkBuildEnvSnapshot, etag: String?)
    case notModified(etag: String?)
    case cancelled
    case failed(LAAWorkBuildEnvFailure)

    @MainActor static func fetch(
        _ bridge: LAABridgeSession,
        ifNoneMatch: String?,
        timeout: TimeInterval = requestTimeoutSeconds
    ) async -> Self {
        do {
            let result: LAABridgeResponse<LAAWorkBuildEnvSnapshot> = try await bridge.request(
                method: "GET",
                path: path,
                ifNoneMatch: ifNoneMatch,
                timeout: timeout
            )
            guard result.data.schema == LAAWorkBuildEnvSnapshot.expectedSchema else {
                return .failed(.invalidResponse)
            }
            return .updated(result.data, etag: result.etag)
        } catch is CancellationError {
            return .cancelled
        } catch let error as LAABridgeHTTPError {
            if error.status == 304 {
                return .notModified(etag: error.currentETag ?? ifNoneMatch)
            }
            return .failed(classify(httpStatus: error.status))
        } catch let error as LAABridgeError {
            return .failed(classify(bridgeError: error))
        } catch is DecodingError {
            return .failed(.invalidResponse)
        } catch {
            return .failed(.unreachable)
        }
    }

    static func classify(httpStatus: Int) -> LAAWorkBuildEnvFailure {
        switch httpStatus {
        case 401: .unauthorized
        case 403: .permissionDenied
        case 404, 405: .unsupported
        default: .unreachable
        }
    }

    static func classify(bridgeError: LAABridgeError) -> LAAWorkBuildEnvFailure {
        switch bridgeError {
        case .unauthorized, .revoked: .unauthorized
        case .forbidden: .permissionDenied
        case .invalidResponse: .invalidResponse
        default: .unreachable
        }
    }

    static func nextDelaySeconds(after failure: LAAWorkBuildEnvFailure?) -> UInt64? {
        switch failure {
        case nil, .unreachable, .invalidResponse: healthyIntervalSeconds
        case .permissionDenied, .unsupported: slowBackoffIntervalSeconds
        case .unpaired, .unauthorized: nil
        }
    }
}

struct LAAWorkBuildEnvPollState: Equatable, Sendable {
    var snapshot: LAAWorkBuildEnvSnapshot?
    var etag: String?
    var deviceID: String?
    var failure: LAAWorkBuildEnvFailure?
    var hasResolved = false

    var requestETag: String? {
        (snapshot != nil && failure == nil) ? etag : nil
    }

    mutating func syncPairing(status: LAABridgeSession.Status, deviceID: String?) {
        switch status {
        case .paired:
            if self.deviceID != deviceID {
                snapshot = nil
                etag = nil
                self.deviceID = deviceID
                failure = nil
                hasResolved = false
            } else if failure == .unpaired || failure == .unauthorized {
                failure = nil
                hasResolved = snapshot != nil
            }
        case .unauthorized, .revoked:
            snapshot = nil
            etag = nil
            self.deviceID = nil
            failure = .unauthorized
            hasResolved = true
        case .unpaired, .keychainError:
            snapshot = nil
            etag = nil
            self.deviceID = nil
            failure = .unpaired
            hasResolved = true
        }
    }

    mutating func apply(_ outcome: LAAWorkBuildEnvPoll) {
        switch outcome {
        case .updated(let next, let nextETag):
            guard next.schema == LAAWorkBuildEnvSnapshot.expectedSchema else {
                apply(.failed(.invalidResponse))
                return
            }
            if snapshot != next { snapshot = next }
            if etag != nextETag { etag = nextETag }
            if failure != nil { failure = nil }
            if !hasResolved { hasResolved = true }
        case .notModified(let nextETag):
            if let nextETag, etag != nextETag { etag = nextETag }
            if failure != nil { failure = nil }
            if !hasResolved { hasResolved = true }
        case .cancelled:
            break
        case .failed(let nextFailure):
            if etag != nil { etag = nil }
            if snapshot != nil { snapshot = nil }
            if failure != nextFailure { failure = nextFailure }
            if !hasResolved { hasResolved = true }
        }
    }
}

struct LAAWorkBuildEnvLaneDisplay: Equatable {
    let laneID: LAAWorkBuildEnvLaneID
    let laneName: String
    let statusLabel: String
    let compactStatusLabel: String
    let statusColor: Color
    let mark: LAAWorkStatus
    let compactSubtitle: String
    let accessibilityLabel: String
    let accessibilityValue: String
}

enum LAAWorkBuildEnvPresentation {
    private static let exactFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = LAADateText.locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "M月d日 H:mm"
        return formatter
    }()

    static func shouldPoll(paired: Bool, isVisible: Bool, hasFixture: Bool = false) -> Bool {
        !hasFixture && paired && isVisible
    }

    static func formattedDate(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty, let date = MessageTimestampFormatter.date(from: iso) else { return nil }
        return exactFormatter.string(from: date)
    }

    static func remainingLabel(_ minutes: Double?) -> String {
        guard let minutes else { return "不明" }
        if minutes < 60 {
            return "残\(Int(minutes.rounded()))m"
        }
        let hours = minutes / 60.0
        return String(format: "残%.1fh", hours)
    }

    static func display(
        laneID: LAAWorkBuildEnvLaneID,
        poll: LAAWorkBuildEnvPollState
    ) -> LAAWorkBuildEnvLaneDisplay {
        if let failure = poll.failure {
            let reason = failureMessage(failure)
            return LAAWorkBuildEnvLaneDisplay(
                laneID: laneID,
                laneName: laneID.displayName,
                statusLabel: "Unavailable",
                compactStatusLabel: "未接続",
                statusColor: LAAColor.end,
                mark: .error,
                compactSubtitle: failure == .unsupported ? "未対応" : "取得不可",
                accessibilityLabel: "Build · \(laneID.detailName)",
                accessibilityValue: "Unavailable · \(reason)"
            )
        }

        guard let snapshot = poll.snapshot else {
            let checking = !poll.hasResolved
            return LAAWorkBuildEnvLaneDisplay(
                laneID: laneID,
                laneName: laneID.displayName,
                statusLabel: checking ? "Checking…" : "Unavailable",
                compactStatusLabel: checking ? "確認中" : "未確認",
                statusColor: checking ? LAAColor.secondaryText : LAAColor.end,
                mark: checking ? .pending : .error,
                compactSubtitle: checking ? "状態を確認中" : "状態未確認",
                accessibilityLabel: "Build · \(laneID.detailName)",
                accessibilityValue: checking ? "Checking" : "Unavailable"
            )
        }

        switch laneID {
        case .xcodeCloud:
            return displayXcodeCloud(snapshot.xcodeCloud)
        case .grokMacVm:
            return displayGrokVm(snapshot.grokMacVm)
        }
    }

    private static func displayXcodeCloud(_ lane: LAAWorkBuildEnvSnapshot.XcodeCloudLane) -> LAAWorkBuildEnvLaneDisplay {
        let style = statusStyle(lane.state)
        let rem = remainingLabel(lane.budget.remainingFreeMinutes)
        let subtitle: String
        var valueParts = [style.label]

        switch lane.state {
        case .running:
            if let first = lane.activeRuns.first {
                let extra = lane.runningCount > 1 ? " +\(lane.runningCount - 1)" : ""
                let queued = lane.queuedCount > 0 ? " · 待\(lane.queuedCount)" : ""
                subtitle = "\(first.app) \(first.kind)\(extra)\(queued)"
                valueParts.append("\(lane.runningCount) running")
                if lane.queuedCount > 0 { valueParts.append("\(lane.queuedCount) queued") }
                valueParts.append(first.app)
            } else {
                subtitle = "実行\(lane.runningCount) · \(rem)"
                valueParts.append("\(lane.runningCount) running")
            }
        case .queued:
            subtitle = "待機\(lane.queuedCount) · \(rem)"
            valueParts.append("\(lane.queuedCount) queued")
        case .stale:
            subtitle = "停滞\(lane.stuckCount) · \(rem)"
            valueParts.append("\(lane.stuckCount) stuck")
        case .capped:
            subtitle = "月25h上限 · 退避可"
            valueParts.append("free tier exhausted")
        case .idle:
            subtitle = lane.budget.releaseOnlyDefault ? "\(rem) · リリース専用" : rem
            valueParts.append(rem)
            if lane.budget.releaseOnlyDefault { valueParts.append("release only") }
        case .unavailable, .unknown:
            subtitle = reasonMessage(lane.reason)
            valueParts.append(subtitle)
        }

        return LAAWorkBuildEnvLaneDisplay(
            laneID: .xcodeCloud,
            laneName: LAAWorkBuildEnvLaneID.xcodeCloud.displayName,
            statusLabel: style.label,
            compactStatusLabel: style.compactLabel,
            statusColor: style.color,
            mark: style.mark,
            compactSubtitle: subtitle,
            accessibilityLabel: "Build · Xcode Cloud",
            accessibilityValue: valueParts.joined(separator: " · ")
        )
    }

    private static func displayGrokVm(_ lane: LAAWorkBuildEnvSnapshot.GrokVmLane) -> LAAWorkBuildEnvLaneDisplay {
        let style = statusStyle(lane.state)
        let poolPart = lane.poolUsedPct.map { String(format: "枠%.0f%%", $0) }
        let subtitle: String
        var valueParts = [style.label]

        switch lane.state {
        case .running:
            if let first = lane.activeJobs.first {
                let extra = lane.activeCount > 1 ? " +\(lane.activeCount - 1)" : ""
                subtitle = "\(first.app) \(first.kind)\(extra)"
                valueParts.append("\(lane.activeCount) active")
                valueParts.append(first.app)
            } else {
                subtitle = "実行\(lane.activeCount) · 並列可"
                valueParts.append("\(lane.activeCount) active")
            }
        case .idle:
            subtitle = poolPart.map { "\($0) · 並列可" } ?? "並列可 · 空き"
            valueParts.append("parallel ready")
            if let poolPart { valueParts.append(poolPart) }
        case .stale:
            subtitle = "要確認"
        case .queued, .capped:
            subtitle = style.compactLabel
        case .unavailable, .unknown:
            subtitle = reasonMessage(lane.reason)
            valueParts.append(subtitle)
        }

        return LAAWorkBuildEnvLaneDisplay(
            laneID: .grokMacVm,
            laneName: LAAWorkBuildEnvLaneID.grokMacVm.displayName,
            statusLabel: style.label,
            compactStatusLabel: style.compactLabel,
            statusColor: style.color,
            mark: style.mark,
            compactSubtitle: subtitle,
            accessibilityLabel: "Build · Grok Build Mac VM",
            accessibilityValue: valueParts.joined(separator: " · ")
        )
    }

    static func statusStyle(_ state: LAAWorkBuildEnvState) -> (label: String, compactLabel: String, color: Color, mark: LAAWorkStatus) {
        switch state {
        case .running: ("Running", "稼働", LAAColor.link, .running)
        case .queued: ("Queued", "待機", LAAColor.link, .pending)
        case .stale: ("Stale", "停滞", LAAColor.attention, .decision)
        case .capped: ("Capped", "上限", LAAColor.attention, .decision)
        case .idle: ("Idle", "空き", LAAColor.secondaryText, .pending)
        case .unavailable, .unknown: ("Unavailable", "不可", LAAColor.end, .error)
        }
    }

    static func failureMessage(_ failure: LAAWorkBuildEnvFailure) -> String {
        switch failure {
        case .unpaired: "未接続"
        case .unauthorized: "認証切れ"
        case .permissionDenied: "参照権限なし"
        case .unsupported: "Bridge未対応"
        case .unreachable: "接続不可"
        case .invalidResponse: "応答形式エラー"
        }
    }

    static func reasonMessage(_ reason: String?) -> String {
        switch reason {
        case "source_unconfigured": "未設定"
        case "state_missing": "台帳なし"
        case "permission_denied": "権限なし"
        case "symlink_rejected": "安全拒否"
        case "file_too_large": "上限超過"
        case "corrupt_json", "invalid_schema": "台帳破損"
        case "free_tier_exhausted": "無料枠終了"
        case "run_stuck": "停滞検知"
        default: "取得不可"
        }
    }
}

#if DEBUG
/// Deterministic local fixture hook for UI tests (`-laa-work-build-env-fixture <name>`).
/// Never compiled into Release binaries.
enum LAAWorkBuildEnvFixture {
    private static let launchNow = Date()

    static let launched: LAAWorkBuildEnvSnapshot? = {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-laa-work-build-env-fixture"),
              args.indices.contains(index + 1) else { return nil }
        return snapshot(named: args[index + 1], now: launchNow)
    }()

    static func snapshot(named name: String, now: Date) -> LAAWorkBuildEnvSnapshot? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp: (TimeInterval) -> String = { formatter.string(from: now.addingTimeInterval($0)) }
        let policy = LAAWorkBuildEnvSnapshot.ParallelPolicy(
            releaseLane: "xcode_cloud",
            simAndPublicDevLane: "grok_mac_vm",
            privateDevLane: "mac_mini",
            xcodeCloudReleaseOnlyDefault: true
        )

        switch name {
        case "idle":
            return LAAWorkBuildEnvSnapshot(
                schema: LAAWorkBuildEnvSnapshot.expectedSchema,
                observedAt: stamp(0),
                parallelPolicy: policy,
                xcodeCloud: .init(
                    state: .idle, reason: nil, sourceStatus: "ok", parallelSupported: true,
                    releaseAvailable: true, nonReleasePolicy: "release_only_default",
                    runningCount: 0, queuedCount: 0, stuckCount: 0, activeRuns: [],
                    lastRun: .init(app: "hortensia", kind: "testflight", status: "SUCCEEDED", finishedAt: stamp(-600)),
                    budget: .init(freeMinutes: 1500, measuredMinutes: 1227.71, releaseMinutes: 662.8, nonReleaseMinutes: 564.91,
                                  remainingFreeMinutes: 272.29, effectiveRemainingFreeMinutes: 272.29,
                                  releaseReserveMinutes: 300, captureReserveMinutes: 450, fallbackThresholdMinutes: 60,
                                  releaseOnlyDefault: true),
                    updatedAt: stamp(-30)
                ),
                grokMacVm: .init(
                    state: .idle, reason: nil, sourceStatus: "ok", parallelSupported: true,
                    publicReposOnly: true, githubAppAuthorized: false, activeCount: 0, activeJobs: [],
                    totalReceipts: 1,
                    lastReceipt: .init(app: "public-fixture", kind: "public-fixture", status: "SUCCEEDED", recordedAt: stamp(-1800)),
                    poolUsedPct: 1,
                    updatedAt: stamp(-30)
                ),
                macMini: .init(state: .idle, reason: nil, sourceStatus: "ok", holder: nil)
            )
        case "parallel-running":
            return LAAWorkBuildEnvSnapshot(
                schema: LAAWorkBuildEnvSnapshot.expectedSchema,
                observedAt: stamp(0),
                parallelPolicy: policy,
                xcodeCloud: .init(
                    state: .running, reason: nil, sourceStatus: "ok", parallelSupported: true,
                    releaseAvailable: true, nonReleasePolicy: "release_only_default",
                    runningCount: 1, queuedCount: 1, stuckCount: 0,
                    activeRuns: [
                        .init(app: "hortensia", kind: "testflight", progress: "RUNNING", startedAt: stamp(-180), stuck: false),
                        .init(app: "notes", kind: "archive-ios", progress: "PENDING", startedAt: stamp(-60), stuck: false),
                    ],
                    lastRun: .init(app: "hortensia", kind: "archive-ios", status: "SUCCEEDED", finishedAt: stamp(-900)),
                    budget: .init(freeMinutes: 1500, measuredMinutes: 1227.71, releaseMinutes: 662.8, nonReleaseMinutes: 564.91,
                                  remainingFreeMinutes: 272.29, effectiveRemainingFreeMinutes: 152.29,
                                  releaseReserveMinutes: 300, captureReserveMinutes: 450, fallbackThresholdMinutes: 60,
                                  releaseOnlyDefault: true),
                    updatedAt: stamp(-10)
                ),
                grokMacVm: .init(
                    state: .running, reason: nil, sourceStatus: "ok", parallelSupported: true,
                    publicReposOnly: true, githubAppAuthorized: false, activeCount: 2,
                    activeJobs: [
                        .init(app: "hortensia", kind: "sim-capture", fixtureRepro: false, startedAt: stamp(-120), expiresAt: stamp(3480)),
                        .init(app: "alstroemeria", kind: "sim-test", fixtureRepro: true, startedAt: stamp(-90), expiresAt: stamp(3510)),
                    ],
                    totalReceipts: 2,
                    lastReceipt: .init(app: "public-fixture", kind: "public-fixture", status: "SUCCEEDED", recordedAt: stamp(-1800)),
                    poolUsedPct: 3,
                    updatedAt: stamp(-10)
                ),
                macMini: .init(state: .running, reason: nil, sourceStatus: "ok",
                               holder: .init(priority: "quick", label: "hortensia-unit", startedAt: stamp(-45)))
            )
        case "unavailable":
            return LAAWorkBuildEnvSnapshot(
                schema: LAAWorkBuildEnvSnapshot.expectedSchema,
                observedAt: stamp(0),
                parallelPolicy: policy,
                xcodeCloud: .init(
                    state: .unavailable, reason: "state_missing", sourceStatus: "missing", parallelSupported: true,
                    releaseAvailable: false, nonReleasePolicy: "release_only_default",
                    runningCount: 0, queuedCount: 0, stuckCount: 0, activeRuns: [], lastRun: nil,
                    budget: .init(freeMinutes: 1500, measuredMinutes: nil, releaseMinutes: nil, nonReleaseMinutes: nil,
                                  remainingFreeMinutes: nil, effectiveRemainingFreeMinutes: nil,
                                  releaseReserveMinutes: 300, captureReserveMinutes: 450, fallbackThresholdMinutes: 60,
                                  releaseOnlyDefault: true),
                    updatedAt: nil
                ),
                grokMacVm: .init(
                    state: .capped, reason: nil, sourceStatus: "ok", parallelSupported: true,
                    publicReposOnly: true, githubAppAuthorized: false, activeCount: 0, activeJobs: [],
                    totalReceipts: 0, lastReceipt: nil, poolUsedPct: nil, updatedAt: nil
                ),
                macMini: .init(state: .unavailable, reason: "permission_denied", sourceStatus: "permission_denied", holder: nil)
            )
        default:
            return nil
        }
    }
}
#endif
#endif
