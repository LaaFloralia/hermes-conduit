#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

/// Fixed identity of the two isolated Dots seats.
enum LAAWorkDotsSeatID: String, CaseIterable, Codable, Hashable, Sendable {
    case pro
    case plus

    var defaultName: String {
        switch self {
        case .pro: "Dots1"
        case .plus: "Dots2"
        }
    }

    var roleSummary: String {
        switch self {
        case .pro: "Pro · 公開リサーチ・定期"
        case .plus: "Plus · Session補助・定期"
        }
    }

    var compactRoleHint: String {
        switch self {
        case .pro: "リサーチ"
        case .plus: "補助"
        }
    }
}

/// Closed activity state returned by `GET /v1/sessions/dots`.
/// Unrecognized values decode to `.unknown` (never `.idle`).
enum LAAWorkDotsSeatState: String, Hashable, Sendable, Decodable {
    case running
    case waiting
    case submitting
    case submissionUncertain = "submission_uncertain"
    case busyExternal = "busy_external"
    case reserved
    case idle
    case stale
    case unavailable
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

/// Authenticated metadata-only snapshot from `GET /v1/sessions/dots`.
struct LAAWorkDotsSnapshot: Decodable, Equatable, Sendable {
    static let expectedSchema = "laa.dots-activity.v1"

    struct FreshWindow: Decodable, Equatable, Sendable {
        let pro: Int?
        let plus: Int?
    }

    let schema: String
    let observedAt: String?
    let freshWindowMs: FreshWindow?
    let seats: [LAAWorkDotsSeat]

    /// Always returns a row for `id`, synthesizing `.unavailable` if omitted.
    func seat(for id: LAAWorkDotsSeatID) -> LAAWorkDotsSeat {
        seats.first(where: { $0.seat == id.rawValue }) ?? .unavailable(id: id, reason: "source_corrupt")
    }
}

struct LAAWorkDotsSeat: Decodable, Equatable, Identifiable, Sendable {
    enum CallerKind: String, Decodable, Equatable, Sendable {
        case employee, session, routine, system, unassigned, unknown

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .unknown
        }
    }

    enum WorkKind: String, Decodable, Equatable, Sendable {
        case session, adviser, routine, proactive, requirement, catalog, external, unknown

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .unknown
        }
    }

    enum Evidence: String, Decodable, Equatable, Sendable {
        case linkedSession = "linked_session"
        case lease
        case schedulerWave = "scheduler_wave"
        case queueItem = "queue_item"
        case externalStatus = "external_status"
        case none

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .none
        }
    }

    enum SourceStatus: String, Decodable, Equatable, Sendable {
        case ok, unconfigured, missing
        case permissionDenied = "permission_denied"
        case corrupt, unreadable, stale, error, unknown

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .unknown
        }
    }

    enum QueueStatus: String, Decodable, Equatable, Sendable {
        case ok, unconfigured
        case permissionDenied = "permission_denied"
        case corrupt, unreadable, unknown

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .unknown
        }
    }

    struct Caller: Decodable, Equatable, Sendable {
        let kind: CallerKind
        let profile: String?
        let name: String?
        let verified: Bool
    }

    struct SessionTarget: Decodable, Equatable, Sendable {
        let id: String
        let ref: String?
        let title: String?
        let verified: Bool
    }

    struct ProjectTarget: Decodable, Equatable, Sendable {
        let id: String
        let ref: String?
        let name: String?
    }

    struct RoutineTarget: Decodable, Equatable, Sendable {
        let id: String
        let label: String
        let scoped: Bool
    }

    struct Target: Decodable, Equatable, Sendable {
        let session: SessionTarget?
        let project: ProjectTarget?
        let requirementId: String?
        let routine: RoutineTarget?

        static let empty = Target(session: nil, project: nil, requirementId: nil, routine: nil)
    }

    struct Queue: Decodable, Equatable, Sendable {
        let status: QueueStatus
        let pending: Int?
        let blocked: Int?
        let adviserPending: Int?
    }

    struct Source: Decodable, Equatable, Sendable {
        let status: SourceStatus
        let stale: Bool
        let updatedAt: String?
        let lastTickAt: String?
        let staleAfterMs: Int?
    }

    let seat: String
    let name: String
    let state: LAAWorkDotsSeatState
    let lastKnownState: LAAWorkDotsSeatState?
    let reason: String?
    let workKind: WorkKind?
    let evidence: Evidence
    let submissionUncertain: Bool
    let startedAt: String?
    let subagents: Int?
    let waveId: String?
    let caller: Caller
    let target: Target
    let queue: Queue
    let source: Source

    var id: String { seat }

    static func unavailable(id: LAAWorkDotsSeatID, reason: String?) -> LAAWorkDotsSeat {
        LAAWorkDotsSeat(
            seat: id.rawValue,
            name: id.defaultName,
            state: .unavailable,
            lastKnownState: nil,
            reason: reason,
            workKind: nil,
            evidence: .none,
            submissionUncertain: false,
            startedAt: nil,
            subagents: nil,
            waveId: nil,
            caller: Caller(kind: .unknown, profile: nil, name: nil, verified: false),
            target: .empty,
            queue: Queue(status: .unconfigured, pending: nil, blocked: nil, adviserPending: nil),
            source: Source(status: .unknown, stale: false, updatedAt: nil, lastTickAt: nil, staleAfterMs: nil)
        )
    }
}

/// Transport/client-level failure isolated from the Sessions list poll.
enum LAAWorkDotsFailure: Equatable, Sendable {
    case unpaired
    case unauthorized
    case permissionDenied
    case unsupported
    case unreachable
    case invalidResponse
}

/// Conditional ETag / 304 polling outcome for `GET /v1/sessions/dots`.
enum LAAWorkDotsPoll: Equatable, Sendable {
    static let path = "/v1/sessions/dots"
    static let requestTimeoutSeconds: TimeInterval = 4
    static let healthyIntervalSeconds: UInt64 = 5
    static let slowBackoffIntervalSeconds: UInt64 = 30

    case updated(LAAWorkDotsSnapshot, etag: String?)
    case notModified(etag: String?)
    case cancelled
    case failed(LAAWorkDotsFailure)

    @MainActor static func fetch(
        _ bridge: LAABridgeSession,
        ifNoneMatch: String?,
        timeout: TimeInterval = requestTimeoutSeconds
    ) async -> Self {
        do {
            let result: LAABridgeResponse<LAAWorkDotsSnapshot> = try await bridge.request(
                method: "GET",
                path: path,
                ifNoneMatch: ifNoneMatch,
                timeout: timeout
            )
            guard result.data.schema == LAAWorkDotsSnapshot.expectedSchema else {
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

    static func classify(httpStatus: Int) -> LAAWorkDotsFailure {
        switch httpStatus {
        case 401: .unauthorized
        case 403: .permissionDenied
        case 404, 405: .unsupported
        default: .unreachable
        }
    }

    static func classify(bridgeError: LAABridgeError) -> LAAWorkDotsFailure {
        switch bridgeError {
        case .unauthorized, .revoked: .unauthorized
        case .forbidden: .permissionDenied
        case .invalidResponse: .invalidResponse
        default: .unreachable
        }
    }

    static func nextDelaySeconds(after failure: LAAWorkDotsFailure?) -> UInt64? {
        switch failure {
        case nil, .unreachable, .invalidResponse: healthyIntervalSeconds
        case .permissionDenied, .unsupported: slowBackoffIntervalSeconds
        case .unpaired, .unauthorized: nil
        }
    }
}

/// Keeps the last Dots snapshot and weak ETag scoped to the paired device so
/// unchanged 304 responses perform zero SwiftUI state writes.
struct LAAWorkDotsPollState: Equatable, Sendable {
    var snapshot: LAAWorkDotsSnapshot?
    var etag: String?
    var deviceID: String?
    var failure: LAAWorkDotsFailure?
    var hasResolved = false
    /// Preserves only the last known source timestamp per seat while unreachable
    /// so we never present an old `idle`/`running` state as live.
    var lastObservedAt: [LAAWorkDotsSeatID: String] = [:]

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
                lastObservedAt = [:]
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
            lastObservedAt = [:]
        case .unpaired, .keychainError:
            snapshot = nil
            etag = nil
            self.deviceID = nil
            failure = .unpaired
            hasResolved = true
            lastObservedAt = [:]
        }
    }

    mutating func apply(_ outcome: LAAWorkDotsPoll) {
        switch outcome {
        case .updated(let next, let nextETag):
            guard next.schema == LAAWorkDotsSnapshot.expectedSchema else {
                apply(.failed(.invalidResponse))
                return
            }
            if snapshot != next { snapshot = next }
            if etag != nextETag { etag = nextETag }
            if failure != nil { failure = nil }
            if !hasResolved { hasResolved = true }
            var stamps: [LAAWorkDotsSeatID: String] = [:]
            for seatID in LAAWorkDotsSeatID.allCases {
                if let stamp = next.seat(for: seatID).source.updatedAt {
                    stamps[seatID] = stamp
                }
            }
            if lastObservedAt != stamps { lastObservedAt = stamps }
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
            if nextFailure != .unreachable && !lastObservedAt.isEmpty {
                lastObservedAt = [:]
            }
        }
    }
}

/// Pure display projection for one compact seat cell/row.
struct LAAWorkDotsSeatDisplay: Equatable {
    let seatID: LAAWorkDotsSeatID
    let seatName: String
    let statusLabel: String
    let compactStatusLabel: String
    let statusColor: Color
    let mark: LAAWorkStatus
    let ageLabel: String?
    let exactTimestamp: String?
    let subtitle: String
    let compactSubtitle: String
    let detailSummary: String
    let callerLabel: String
    let targetLabel: String
    let queueLabel: String?
    let openableSessionID: String?
    let rawSeat: LAAWorkDotsSeat?

    var accessibilityLabel: String {
        "Dots · \(seatName)"
    }

    var accessibilityValue: String {
        var parts = [statusLabel, callerLabel, targetLabel]
        if let queueLabel { parts.append(queueLabel) }
        if let exactTimestamp { parts.append(exactTimestamp) }
        else if let ageLabel { parts.append(ageLabel) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

enum LAAWorkDotsPresentation {
    private static let exactFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = LAADateText.locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "M月d日 H:mm:ss"
        return formatter
    }()

    static func parseDate(_ iso: String?) -> Date? {
        guard let iso, !iso.isEmpty else { return nil }
        return MessageTimestampFormatter.date(from: iso)
    }

    /// Relative observation age using the app's shared formatter, clamping minor
    /// negative clock skew without using Foundation `Date <=` / `Date >=`.
    static func relativeAge(_ iso: String?, now: Date) -> String? {
        guard let date = parseDate(iso) else { return nil }
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 0 {
            return "たった今"
        }
        return LAADateText.relative(date, now: now)
    }

    static func exactDate(_ iso: String?) -> String? {
        guard let date = parseDate(iso) else { return nil }
        return exactFormatter.string(from: date)
    }

    /// Changes only when a visible seat's formatted relative age string changes,
    /// keeping steady-state 5 s polls free of redundant SwiftUI updates.
    static func ageSignature(for state: LAAWorkDotsPollState, now: Date) -> String {
        LAAWorkDotsSeatID.allCases.map { id in
            let stamp = state.snapshot?.seat(for: id).source.updatedAt ?? state.lastObservedAt[id]
            return relativeAge(stamp, now: now) ?? "-"
        }.joined(separator: "|")
    }

    static func shouldPoll(paired: Bool, isVisible: Bool, hasFixture: Bool = false) -> Bool {
        !hasFixture && paired && isVisible
    }

    static func displaySeatName(raw: String, seatID: LAAWorkDotsSeatID) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return seatID.defaultName }
        switch (seatID, trimmed) {
        case (.pro, "Monet"), (.pro, "Monet Pro"): return "Dots1"
        case (.plus, "Monet Plus"), (.plus, "Monetプラス"): return "Dots2"
        default: return trimmed
        }
    }

    static func display(
        seatID: LAAWorkDotsSeatID,
        poll: LAAWorkDotsPollState,
        now: Date
    ) -> LAAWorkDotsSeatDisplay {
        if let failure = poll.failure {
            let lastStamp = failure == .unreachable ? poll.lastObservedAt[seatID] : nil
            let detail = failureMessage(failure)
            return LAAWorkDotsSeatDisplay(
                seatID: seatID,
                seatName: seatID.defaultName,
                statusLabel: "Unavailable",
                compactStatusLabel: "未接続",
                statusColor: LAAColor.end,
                mark: .error,
                ageLabel: relativeAge(lastStamp, now: now),
                exactTimestamp: exactDate(lastStamp),
                subtitle: detail,
                compactSubtitle: failure == .unsupported ? "未対応" : "接続不可",
                detailSummary: detail,
                callerLabel: "Unknown",
                targetLabel: detail,
                queueLabel: nil,
                openableSessionID: nil,
                rawSeat: nil
            )
        }

        guard let snapshot = poll.snapshot else {
            let checking = !poll.hasResolved
            return LAAWorkDotsSeatDisplay(
                seatID: seatID,
                seatName: seatID.defaultName,
                statusLabel: checking ? "Checking…" : "Unavailable",
                compactStatusLabel: checking ? "確認中" : "未確認",
                statusColor: checking ? LAAColor.secondaryText : LAAColor.end,
                mark: checking ? .pending : .error,
                ageLabel: nil,
                exactTimestamp: nil,
                subtitle: checking ? "状態を確認中…" : "未確認",
                compactSubtitle: checking ? seatID.compactRoleHint : "状態未確認",
                detailSummary: checking ? "Dots の稼働状態を確認しています。" : "Dots の稼働状態が未確認です。空きとは判定しません。",
                callerLabel: "Unknown",
                targetLabel: checking ? "確認中" : "未取得",
                queueLabel: nil,
                openableSessionID: nil,
                rawSeat: nil
            )
        }

        return display(seat: snapshot.seat(for: seatID), fallbackID: seatID, now: now)
    }

    static func display(
        seat: LAAWorkDotsSeat,
        fallbackID: LAAWorkDotsSeatID,
        now: Date
    ) -> LAAWorkDotsSeatDisplay {
        let name = displaySeatName(raw: seat.name, seatID: fallbackID)
        let status = statusStyle(seat.state)
        let age = relativeAge(seat.source.updatedAt, now: now)
        let exact = exactDate(seat.source.updatedAt)
        let caller = callerText(seat)
        let target = targetText(seat)
        let queue = queueText(seat.queue)
        let openable = seat.target.session?.verified == true ? seat.target.session?.id : nil
        let detail = detailExplanation(seat)

        let subtitle: String
        let compactSubtitle: String
        switch seat.state {
        case .idle:
            subtitle = [caller, queue].compactMap { $0 }.joined(separator: " · ")
            compactSubtitle = queue ?? "\(fallbackID.compactRoleHint) · 空き"
        case .stale:
            let base = target.isEmpty ? "最終観測から更新なし" : "\(target) · 更新停止"
            subtitle = base
            compactSubtitle = age.map { "停止 \($0)" } ?? "更新停止"
        case .unavailable, .unknown:
            let reason = reasonMessage(seat.reason)
            subtitle = target.isEmpty ? reason : "\(target) · \(reason)"
            compactSubtitle = compactReason(seat.reason)
        case .submissionUncertain, .submitting:
            let note = seat.state == .submitting ? "投入を確認中" : "投入結果が未確定"
            subtitle = target.isEmpty ? note : "\(target) · \(note)"
            compactSubtitle = seat.state == .submitting ? "投入確認中" : "投入未確定"
        case .busyExternal:
            let note = seat.reason == "external_pending_collect" ? "外部回収待ち" : "外部作業中"
            subtitle = [caller, note, queue].compactMap { $0 }.joined(separator: " · ")
            compactSubtitle = seat.reason == "external_pending_collect" ? "回収待ち" : "外部作業中"
        case .running, .waiting, .reserved:
            var parts: [String] = []
            if shouldShowCallerBesideTarget(seat: seat, caller: caller, target: target) {
                parts.append(caller)
            }
            if !target.isEmpty {
                parts.append(target)
            }
            if let queue, parts.count < 2 {
                parts.append(queue)
            }
            subtitle = parts.isEmpty ? caller : parts.joined(separator: " · ")
            compactSubtitle = compactTargetLine(seat: seat, fallbackID: fallbackID, caller: caller, queue: queue)
        }

        return LAAWorkDotsSeatDisplay(
            seatID: fallbackID,
            seatName: name,
            statusLabel: status.label,
            compactStatusLabel: status.compactLabel,
            statusColor: status.color,
            mark: status.mark,
            ageLabel: age,
            exactTimestamp: exact,
            subtitle: subtitle,
            compactSubtitle: compactSubtitle,
            detailSummary: detail,
            callerLabel: caller,
            targetLabel: target.isEmpty ? (seat.state == .idle ? "割当なし" : "対象不明") : target,
            queueLabel: queue,
            openableSessionID: openable,
            rawSeat: seat
        )
    }

    private static func compactTargetLine(
        seat: LAAWorkDotsSeat,
        fallbackID: LAAWorkDotsSeatID,
        caller: String,
        queue: String?
    ) -> String {
        if let routine = seat.target.routine {
            return routine.label
        }
        if let session = seat.target.session {
            let prefix = seat.workKind == .adviser ? "Adv " : ""
            if let ref = session.ref, !ref.isEmpty {
                if seat.caller.kind == .employee, !caller.isEmpty {
                    return "\(caller) · \(prefix)\(ref)"
                }
                if let title = session.title, !title.isEmpty {
                    return "\(prefix)\(ref) \(title)"
                }
                return "\(prefix)\(ref)"
            }
            if let title = session.title, !title.isEmpty {
                return "\(prefix)\(title)"
            }
        }
        if let project = seat.target.project {
            if let name = project.name, !name.isEmpty { return name }
            if let ref = project.ref, !ref.isEmpty { return ref }
        }
        if let req = seat.target.requirementId {
            return req
        }
        if let queue { return queue }
        return fallbackID.compactRoleHint
    }

    private static func compactReason(_ reason: String?) -> String {
        switch reason {
        case "permission_denied", "queue_permission_denied": "権限なし"
        case "state_missing", "source_unconfigured": "未設定"
        case "corrupt_json", "invalid_schema", "queue_corrupt": "破損"
        case "tick_stale": "更新停止"
        default: "取得不可"
        }
    }

    private static func shouldShowCallerBesideTarget(seat: LAAWorkDotsSeat, caller: String, target: String) -> Bool {
        if seat.caller.kind == .session, let ref = seat.target.session?.ref, target.hasPrefix(ref) {
            return false
        }
        if seat.caller.kind == .routine, seat.target.routine != nil {
            return true
        }
        return !caller.isEmpty && caller != target
    }

    private static func statusStyle(_ state: LAAWorkDotsSeatState) -> (label: String, compactLabel: String, color: Color, mark: LAAWorkStatus) {
        switch state {
        case .running: ("Running", "稼働", LAAColor.link, .running)
        case .waiting: ("Waiting", "待機", LAAColor.link, .pending)
        case .submitting: ("Submitting", "確認中", LAAColor.attention, .decision)
        case .submissionUncertain: ("Unconfirmed", "未確定", LAAColor.attention, .decision)
        case .busyExternal: ("Busy", "占有", LAAColor.attention, .decision)
        case .reserved: ("Reserved", "予約", LAAColor.link, .pending)
        case .idle: ("Idle", "空き", LAAColor.secondaryText, .pending)
        case .stale: ("Stale", "停止", LAAColor.end, .error)
        case .unavailable, .unknown: ("Unavailable", "不可", LAAColor.end, .error)
        }
    }

    private static func callerText(_ seat: LAAWorkDotsSeat) -> String {
        switch seat.caller.kind {
        case .employee:
            if let profile = seat.caller.profile, let staff = LAAStaff(profile: profile) {
                return staff.name
            }
            return seat.caller.name ?? "Employee"
        case .session:
            return seat.caller.name ?? seat.target.session?.ref ?? "Session"
        case .routine:
            return "Routine"
        case .system:
            return "Auto"
        case .unassigned:
            return "Unassigned"
        case .unknown:
            return "Unknown"
        }
    }

    private static func targetText(_ seat: LAAWorkDotsSeat) -> String {
        if let routine = seat.target.routine {
            return routine.scoped ? "\(routine.label)（限定）" : routine.label
        }
        if let session = seat.target.session {
            let prefix = seat.workKind == .adviser ? "Adviser " : ""
            if let ref = session.ref, let title = session.title, !title.isEmpty {
                return "\(prefix)\(ref) \(title)"
            }
            if let title = session.title, !title.isEmpty {
                return "\(prefix)\(title)"
            }
            if let ref = session.ref {
                return "\(prefix)\(ref)"
            }
            return "\(prefix)\(session.id)"
        }
        if let project = seat.target.project {
            let label = [project.ref, project.name].compactMap { $0 }.joined(separator: " ")
            if !label.isEmpty { return label }
            return project.id
        }
        if let req = seat.target.requirementId {
            return req
        }
        return ""
    }

    private static func queueText(_ queue: LAAWorkDotsSeat.Queue) -> String? {
        switch queue.status {
        case .ok:
            guard let pending = queue.pending, pending > 0 else { return nil }
            return "Queue \(pending)"
        case .unconfigured:
            return nil
        case .permissionDenied, .corrupt, .unreadable, .unknown:
            return "Queue ?"
        }
    }

    static func failureMessage(_ failure: LAAWorkDotsFailure) -> String {
        switch failure {
        case .unpaired: "未接続（空きとは判定できません）"
        case .unauthorized: "認証が切れています（再接続してください）"
        case .permissionDenied: "この端末には参照権限がありません"
        case .unsupported: "MacのBridgeが未対応です"
        case .unreachable: "接続できません（空きとは判定できません）"
        case .invalidResponse: "応答形式を読み取れません"
        }
    }

    static func reasonMessage(_ reason: String?) -> String {
        switch reason {
        case "source_unconfigured": "監視元が未設定です"
        case "state_missing": "状態ファイルがありません"
        case "permission_denied", "queue_permission_denied": "参照権限がありません"
        case "symlink_rejected": "安全な状態ファイルではありません"
        case "file_too_large": "状態ファイルが上限を超えています"
        case "corrupt_json", "invalid_schema", "queue_corrupt": "状態ファイルが破損しています"
        case "invalid_timestamp", "missing_timestamp": "更新時刻を確認できません"
        case "tick_stale": "定期更新の期限を過ぎています"
        case "awaiting_submit_review": "投入結果が未確定のため確認待ちです"
        case "submitting": "投入を確認中です"
        case "ui_busy_external": "外部の作業が進行中です"
        case "external_pending_collect": "外部ジョブの回収待ちです"
        case "ui_unverified": "画面状態を確認できません"
        case "inspect_error": "実行状態の確認に失敗しました"
        case "submit_failed": "直前の投入に失敗しました"
        case "scheduler_error": "スケジューラの定期実行が失敗したため、状態を確認してください"
        case "item_rejected": "直前の項目が拒否されました"
        case "interactive_lease": "Sessionのため予約中です"
        case "awaiting_delivery": "返却を待機中です"
        default: "状態を確認できません"
        }
    }

    private static func detailExplanation(_ seat: LAAWorkDotsSeat) -> String {
        switch seat.state {
        case .running:
            return "現在この席で処理を実行中です。"
        case .waiting:
            return "投入済みで返却の到着を待っています。"
        case .submitting:
            return "送信を確認中です。空きとは見なされません。"
        case .submissionUncertain:
            return "送信結果が未確定です。二重送信を防ぐため自動再投入せず確認待ちです。"
        case .busyExternal:
            return seat.reason == "external_pending_collect"
                ? "別経路の回収待ちのため占有されています。"
                : "自動キュー外の作業で占有されています。"
        case .reserved:
            return "進行中のSession向けに予約されています。"
        case .idle:
            return "直近の観測時点で割当はありません。"
        case .stale:
            if seat.submissionUncertain {
                return "最新の定期観測が届いておらず、直前は投入未確定でした。空きとは判定しません。"
            }
            return "最新の定期観測が期限を過ぎているため、空きとは判定しません。"
        case .unavailable, .unknown:
            return reasonMessage(seat.reason)
        }
    }

    static func evidenceLabel(_ evidence: LAAWorkDotsSeat.Evidence) -> String {
        switch evidence {
        case .linkedSession: "Linked session"
        case .lease: "Seat reservation"
        case .schedulerWave: "Scheduler state"
        case .queueItem: "Queue metadata"
        case .externalStatus: "External status"
        case .none: "None"
        }
    }

    static func workKindLabel(_ kind: LAAWorkDotsSeat.WorkKind?) -> String {
        switch kind {
        case .session: "Session"
        case .adviser: "Adviser"
        case .routine: "Routine"
        case .proactive: "Proactive"
        case .requirement: "Requirement"
        case .catalog: "Catalog"
        case .external: "External"
        case .unknown: "Unknown"
        case nil: "None"
        }
    }
}

#if DEBUG
/// Deterministic local fixture hook for UI tests (`-laa-work-dots-fixture <name>`).
/// Never compiled into Release binaries.
enum LAAWorkDotsFixture {
    private static let launchNow = Date()

    static let launched: LAAWorkDotsSnapshot? = {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-laa-work-dots-fixture"),
              args.indices.contains(index + 1) else { return nil }
        return snapshot(named: args[index + 1], now: launchNow)
    }()

    static func snapshot(named name: String, now: Date) -> LAAWorkDotsSnapshot? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp: (TimeInterval) -> String = { formatter.string(from: now.addingTimeInterval($0)) }

        let proSeat: LAAWorkDotsSeat
        let plusSeat: LAAWorkDotsSeat
        switch name {
        case "dual-active":
            proSeat = LAAWorkDotsSeat(
                seat: "pro", name: "Dots1", state: .running, lastKnownState: nil, reason: nil,
                workKind: .session, evidence: .linkedSession, submissionUncertain: false,
                startedAt: stamp(-120), subagents: 6, waveId: "dots-fixture-pro",
                caller: .init(kind: .employee, profile: "laa-cto", name: "Ada", verified: true),
                target: .init(
                    session: .init(id: "ses_1111111111111111", ref: "S1", title: "Hortensia｜Dots表示", verified: true),
                    project: .init(id: "prj_111111111111", ref: "P1", name: "Hortensia"),
                    requirementId: nil, routine: nil
                ),
                queue: .init(status: .ok, pending: 4, blocked: 0, adviserPending: nil),
                source: .init(status: .ok, stale: false, updatedAt: stamp(-5), lastTickAt: stamp(-5), staleAfterMs: 420_000)
            )
            plusSeat = LAAWorkDotsSeat(
                seat: "plus", name: "Dots2", state: .running, lastKnownState: nil, reason: nil,
                workKind: .adviser, evidence: .linkedSession, submissionUncertain: false,
                startedAt: stamp(-90), subagents: 6, waveId: "dots-fixture-plus",
                caller: .init(kind: .session, profile: nil, name: "S2", verified: true),
                target: .init(
                    session: .init(id: "ses_2222222222222222", ref: "S2", title: "Bridge｜ETag最適化", verified: true),
                    project: .init(id: "prj_222222222222", ref: "P2", name: "Bridge"),
                    requirementId: nil, routine: nil
                ),
                queue: .init(status: .ok, pending: 2, blocked: 0, adviserPending: 1),
                source: .init(status: .ok, stale: false, updatedAt: stamp(-8), lastTickAt: stamp(-8), staleAfterMs: 600_000)
            )
        case "mixed-states":
            proSeat = LAAWorkDotsSeat(
                seat: "pro", name: "Dots1", state: .submissionUncertain, lastKnownState: nil,
                reason: "awaiting_submit_review", workKind: .routine, evidence: .schedulerWave,
                submissionUncertain: true, startedAt: stamp(-180), subagents: 6, waveId: "dots-fixture-sub",
                caller: .init(kind: .routine, profile: nil, name: "Routine", verified: true),
                target: .init(session: nil, project: nil, requirementId: nil, routine: .init(id: "mail-watch", label: "Mail check", scoped: true)),
                queue: .init(status: .ok, pending: 0, blocked: 0, adviserPending: nil),
                source: .init(status: .ok, stale: false, updatedAt: stamp(-10), lastTickAt: stamp(-10), staleAfterMs: 420_000)
            )
            plusSeat = LAAWorkDotsSeat(
                seat: "plus", name: "Dots2", state: .stale, lastKnownState: .running,
                reason: "tick_stale", workKind: .catalog, evidence: .schedulerWave,
                submissionUncertain: false, startedAt: stamp(-900), subagents: 6, waveId: "dots-fixture-stale",
                caller: .init(kind: .system, profile: nil, name: "Auto research", verified: false),
                target: .init(session: nil, project: .init(id: "prj_333333333333", ref: "P3", name: "Harness"), requirementId: nil, routine: nil),
                queue: .init(status: .ok, pending: 1, blocked: 0, adviserPending: 0),
                source: .init(status: .stale, stale: true, updatedAt: stamp(-720), lastTickAt: stamp(-720), staleAfterMs: 600_000)
            )
        case "idle":
            proSeat = LAAWorkDotsSeat(
                seat: "pro", name: "Dots1", state: .idle, lastKnownState: nil, reason: nil,
                workKind: nil, evidence: .none, submissionUncertain: false,
                startedAt: nil, subagents: nil, waveId: nil,
                caller: .init(kind: .unassigned, profile: nil, name: nil, verified: true),
                target: .empty,
                queue: .init(status: .ok, pending: 0, blocked: 0, adviserPending: nil),
                source: .init(status: .ok, stale: false, updatedAt: stamp(-4), lastTickAt: stamp(-4), staleAfterMs: 420_000)
            )
            plusSeat = LAAWorkDotsSeat(
                seat: "plus", name: "Dots2", state: .idle, lastKnownState: nil, reason: nil,
                workKind: nil, evidence: .none, submissionUncertain: false,
                startedAt: nil, subagents: nil, waveId: nil,
                caller: .init(kind: .unassigned, profile: nil, name: nil, verified: true),
                target: .empty,
                queue: .init(status: .ok, pending: 0, blocked: 0, adviserPending: 0),
                source: .init(status: .ok, stale: false, updatedAt: stamp(-4), lastTickAt: stamp(-4), staleAfterMs: 600_000)
            )
        case "unavailable":
            proSeat = .unavailable(id: .pro, reason: "permission_denied")
            plusSeat = LAAWorkDotsSeat(
                seat: "plus", name: "Dots2", state: .busyExternal, lastKnownState: nil,
                reason: "external_pending_collect", workKind: .external, evidence: .externalStatus,
                submissionUncertain: false, startedAt: nil, subagents: nil, waveId: nil,
                caller: .init(kind: .unknown, profile: nil, name: nil, verified: false),
                target: .empty,
                queue: .init(status: .ok, pending: 3, blocked: 0, adviserPending: 0),
                source: .init(status: .ok, stale: false, updatedAt: stamp(-6), lastTickAt: stamp(-6), staleAfterMs: 600_000)
            )
        default:
            return nil
        }

        return LAAWorkDotsSnapshot(
            schema: LAAWorkDotsSnapshot.expectedSchema,
            observedAt: stamp(0),
            freshWindowMs: .init(pro: 420_000, plus: 600_000),
            seats: [proSeat, plusSeat]
        )
    }
}
#endif
#endif
