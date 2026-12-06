#if LAA_BUILD
import Foundation
#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import UIKit
import UserNotifications
#endif

/// The in-app call screen's state, as the call's Live Activity shows it
/// (HO-15). Pure, so the mapping is tested without ActivityKit.
enum LAAStaffCallActivityState {
    static func phase(of snapshot: LAAEmployeeCallSnapshot) -> LAAStaffCallPhase {
        switch snapshot.phase {
        case .connecting, .reconnecting: return .connecting
        case .ending, .ended, .failed: return .ended
        case .connected:
            if snapshot.muted { return .muted }
            if snapshot.speaking { return .speaking }
            if snapshot.activity == .thinking { return .thinking }
            return .listening
        }
    }

    static func content(of snapshot: LAAEmployeeCallSnapshot, now: Date = Date()) -> LAAStaffCallAttributes.ContentState {
        let phase = phase(of: snapshot)
        return LAAStaffCallAttributes.ContentState(phase: phase, connectedAt: snapshot.connectedAt,
                                                   endedAt: phase == .ended ? now : nil)
    }

    static func attributes(of context: LAAEmployeeCallContext) -> LAAStaffCallAttributes {
        LAAStaffCallAttributes(profile: context.profile, name: context.name,
                               link: context.conversationID.map { ConduitAppLink.session(id: $0, profile: context.profile).url })
    }

    /// Whether `next` is worth an ActivityKit update after `shown`: only the
    /// phase or the connection time matter; the end time never re-sends.
    static func differs(_ next: LAAStaffCallAttributes.ContentState, from shown: LAAStaffCallAttributes.ContentState?) -> Bool {
        guard let shown else { return true }
        return next.phase != shown.phase || next.connectedAt != shown.connectedAt
    }

    /// Which existing ActivityKit call cards should be dismissed immediately:
    /// every card when no call is active (or Live Activities are disabled),
    /// otherwise any stray/duplicate card other than `trackedID`.
    static func activitiesToEnd(activeIDs: [String], trackedID: String?, hasActiveCall: Bool, enabled: Bool = true) -> [String] {
        guard enabled, hasActiveCall else { return activeIDs }
        guard let trackedID else { return activeIDs }
        return activeIDs.filter { $0 != trackedID }
    }
}

/// Starts, updates and ends the call's Live Activity from the coordinator's
/// snapshot (`LAAEmployeeCallCoordinator.snapshot`). One call, one activity;
/// speaking and listening flip often, so updates are coalesced to one a
/// second. All termination paths serialize behind any pending update, end
/// every remaining `LAAStaffCallAttributes` activity with `.immediate`
/// dismissal inside a background task, and reconcile stale/orphaned cards on
/// launch, foreground and termination. Nothing on the Mac, where ActivityKit
/// is unavailable.
@MainActor
final class LAAStaffCallActivityController {
    static let shared = LAAStaffCallActivityController()

    #if os(iOS) && !targetEnvironment(macCatalyst)
    private static let staleWindow: TimeInterval = 5 * 60
    private static let heartbeatInterval: Duration = .seconds(120)

    private var activity: Activity<LAAStaffCallAttributes>?
    private var callID: UUID?
    private var shown: LAAStaffCallAttributes.ContentState?
    private var pending: LAAStaffCallAttributes.ContentState?
    private var flush: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var lifecycleInstalled = false
    private var lifecycleObservers: [NSObjectProtocol] = []
    #endif

    /// Observes app foreground and termination so orphaned call Live Activities
    /// (for example after a crash, jetsam, or background hangup) never remain
    /// stuck in the Dynamic Island.
    func installLifecycleObservers() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard !lifecycleInstalled, !Self.inUnitTests else { return }
        lifecycleInstalled = true
        let center = NotificationCenter.default
        let activeObserver = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let active = AppStateRuntimeRegistry.shared.existing?.isVoiceCallInProgress ?? false
                LAAStaffCallActivityController.shared.reconcile(hasActiveCall: active)
            }
        }
        let terminateObserver = center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                LAAStaffCallActivityController.shared.endAll()
            }
        }
        lifecycleObservers = [activeObserver, terminateObserver]
        #endif
    }

    func follow(_ snapshot: LAAEmployeeCallSnapshot?) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard !Self.inUnitTests else { return }
        guard LiveTurnActivities.isEnabled else { endAll(); return }
        guard let snapshot else { endAll(); return }
        let next = LAAStaffCallActivityState.content(of: snapshot)
        if next.callPhase == .ended { endAll(); return }
        if callID != snapshot.context.id || activity == nil {
            start(snapshot, initialState: next)
            return
        }
        guard LAAStaffCallActivityState.differs(next, from: pending ?? shown) else { return }
        pending = next
        scheduleFlushIfNeeded()
        #endif
    }

    /// Reconciles ActivityKit's active call cards against actual call state:
    /// dismisses all cards when no call is active (or Live Activities are off),
    /// and removes any stray duplicate cards when a call is active.
    func reconcile(hasActiveCall: Bool) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard !Self.inUnitTests else { return }
        guard LiveTurnActivities.isEnabled, hasActiveCall else {
            endAll()
            return
        }
        let trackedID = activity?.id
        let existing = Activity<LAAStaffCallAttributes>.activities.filter { $0.activityState != .dismissed }
        let staleIDs = Set(LAAStaffCallActivityState.activitiesToEnd(
            activeIDs: existing.map(\.id), trackedID: trackedID, hasActiveCall: true, enabled: true
        ))
        guard !staleIDs.isEmpty else { return }
        let targets = existing.filter { staleIDs.contains($0.id) }
        dismiss(targets, trackedID: nil, trackedConnectedAt: nil, after: nil)
        #endif
    }

    func reconcile(snapshot: LAAEmployeeCallSnapshot?) {
        if let snapshot, LAAStaffCallActivityState.phase(of: snapshot) != .ended {
            reconcile(hasActiveCall: true)
        } else {
            reconcile(hasActiveCall: false)
        }
    }

    /// Ends the tracked call Live Activity and every remaining
    /// `LAAStaffCallAttributes` activity with immediate dismissal.
    func endAll() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard !Self.inUnitTests else { return }
        endCurrent(keepingID: nil)
        #endif
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    /// The call tests drive the coordinator with a fake control; they must
    /// not leave cards on the simulator.
    private static let inUnitTests: Bool = {
        #if DEBUG
        return NSClassFromString("XCTestCase") != nil
        #else
        return false
        #endif
    }()

    private func start(_ snapshot: LAAEmployeeCallSnapshot, initialState state: LAAStaffCallAttributes.ContentState) {
        generation &+= 1
        let gen = generation
        let previousFlush = flush
        previousFlush?.cancel()
        flush = nil
        heartbeat?.cancel()
        heartbeat = nil
        pending = nil
        let previousActivity = activity
        let previousShown = shown
        activity = nil
        callID = nil
        shown = nil

        guard state.callPhase != .ended, ActivityAuthorizationInfo().areActivitiesEnabled else {
            dismissAll(including: previousActivity, trackedConnectedAt: previousShown?.connectedDate, keepingID: nil, after: previousFlush)
            return
        }
        do {
            let created = try Activity.request(
                attributes: LAAStaffCallActivityState.attributes(of: snapshot.context),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleWindow)),
                pushType: nil
            )
            activity = created
            callID = snapshot.context.id
            shown = state
            startHeartbeat(generation: gen)
            dismissAll(including: previousActivity, trackedConnectedAt: previousShown?.connectedDate, keepingID: created.id, after: previousFlush)
        } catch {
            dismissAll(including: previousActivity, trackedConnectedAt: previousShown?.connectedDate, keepingID: nil, after: previousFlush)
        }
    }

    private func scheduleFlushIfNeeded() {
        guard flush == nil else { return }
        let gen = generation
        flush = Task { @MainActor [weak self] in
            defer {
                if let self, self.generation == gen { self.flush = nil }
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, let self, self.generation == gen,
                  let state = self.pending, let activity = self.activity else { return }
            self.pending = nil
            self.shown = state
            await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleWindow)))
        }
    }

    private func startHeartbeat(generation gen: UInt64) {
        heartbeat?.cancel()
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.heartbeatInterval) } catch { return }
                guard !Task.isCancelled, let self, self.generation == gen,
                      let activity = self.activity, let state = self.shown,
                      !state.callPhase.isFinished else { return }
                await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleWindow)))
            }
        }
    }

    private func endCurrent(keepingID: String?) {
        generation &+= 1
        let previousFlush = flush
        previousFlush?.cancel()
        flush = nil
        heartbeat?.cancel()
        heartbeat = nil
        pending = nil
        let tracked = activity
        let lastShown = shown
        activity = nil
        callID = nil
        shown = nil
        dismissAll(including: tracked, trackedConnectedAt: lastShown?.connectedDate, keepingID: keepingID, after: previousFlush)
    }

    private func dismissAll(
        including tracked: Activity<LAAStaffCallAttributes>?,
        trackedConnectedAt: Date?,
        keepingID: String?,
        after previousFlush: Task<Void, Never>?
    ) {
        var targetsByID: [String: Activity<LAAStaffCallAttributes>] = [:]
        if let tracked, tracked.id != keepingID, tracked.activityState != .dismissed {
            targetsByID[tracked.id] = tracked
        }
        for existing in Activity<LAAStaffCallAttributes>.activities {
            guard existing.id != keepingID, existing.activityState != .dismissed else { continue }
            targetsByID[existing.id] = existing
        }
        let targets = Array(targetsByID.values)
        guard !targets.isEmpty else { return }
        dismiss(targets, trackedID: tracked?.id, trackedConnectedAt: trackedConnectedAt, after: previousFlush)
    }

    private func dismiss(
        _ targets: [Activity<LAAStaffCallAttributes>],
        trackedID: String?,
        trackedConnectedAt: Date?,
        after previousFlush: Task<Void, Never>?
    ) {
        let endBackgroundTask = beginEndBackgroundTask()
        Task { @MainActor in
            defer { endBackgroundTask() }
            if let previousFlush { await previousFlush.value }
            let now = Date()
            for target in targets {
                let connected = target.id == trackedID ? trackedConnectedAt : target.content.state.connectedDate
                let final = LAAStaffCallAttributes.ContentState(phase: .ended, connectedAt: connected, endedAt: now)
                await target.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
    }

    private func beginEndBackgroundTask() -> @MainActor () -> Void {
        var taskID: UIBackgroundTaskIdentifier = .invalid
        let finish: @MainActor () -> Void = {
            guard taskID != .invalid else { return }
            let id = taskID
            taskID = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }
        taskID = UIApplication.shared.beginBackgroundTask(withName: "LAAStaffCallActivityEnd") {
            Task { @MainActor in finish() }
        }
        return finish
    }
    #endif
}

#if DEBUG && os(iOS) && targetEnvironment(simulator)
/// `-LAA_AMBIENT_ACTIVITY_FIXTURE`: a Debug simulator launch starts one call
/// card (Morgan, speaking) and one turn card (Monet, thinking) from fixed
/// values, so the Lock Screen and Dynamic Island can be photographed
/// without a call, Hermes or the relay. It also asks for notification
/// permission, so a simulator `simctl push` shows its banner.
enum LAAAmbientActivityFixture {
    /// `-LAA_AMBIENT_ACTIVITY_FIXTURE call|turn`: Morgan's call while she
    /// speaks, or Monet's turn while she thinks; any other value starts both.
    static var mode: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-LAA_AMBIENT_ACTIVITY_FIXTURE") else { return nil }
        return arguments.indices.contains(index + 1) ? arguments[index + 1] : "both"
    }

    @MainActor static func startIfRequested() {
        guard let mode else { return }
        UNUserNotificationCenterBridge.requestAlerts()
        Task { @MainActor in
            for activity in Activity<LAAStaffCallAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
            for activity in Activity<HermesTurnAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
            // ActivityKit starts an activity only once the scene is active.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let now = Date()
            if mode != "turn" {
                let call = LAAStaffCallAttributes(profile: "laa-cfo", name: LAAStaff.cfo.name,
                                                  link: ConduitAppLink.session(id: "fixture-call", profile: "laa-cfo").url)
                _ = try? Activity.request(attributes: call,
                                          content: ActivityContent(state: .init(phase: .speaking, connectedAt: now.addingTimeInterval(-83)), staleDate: nil),
                                          pushType: nil)
            }
            if mode != "call" {
                let turn = HermesTurnAttributes(chatTitle: "週次の振り返り", startedAt: now.addingTimeInterval(-42), language: "ja",
                                                link: ConduitAppLink.session(id: "fixture-turn", profile: "laa-monet").url,
                                                sessionIDs: ["fixture-turn"], profileName: LAAStaff.monet.name)
                _ = try? Activity.request(attributes: turn,
                                          content: ActivityContent(state: .init(phase: .thinking, tools: 2, context: 34), staleDate: nil),
                                          pushType: nil)
            }
        }
    }
}

private enum UNUserNotificationCenterBridge {
    static func requestAlerts() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }
}
#endif
#endif
