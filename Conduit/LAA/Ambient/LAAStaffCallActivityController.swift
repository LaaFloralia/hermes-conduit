#if LAA_BUILD
import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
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

    /// Whether a voice call is genuinely active across any engine or surface.
    /// Deliberately excludes lingering failed or dismissed call sheet flags
    /// (`showVoiceSheet`, `showLocalLiveSheet`) so reconciliation never keeps a
    /// dead Dynamic Island card alive.
    static func hasActiveCall(
        isLiveVoiceCallActive: Bool,
        hasLiveVoiceSession: Bool,
        isNativeHermesCallActive: Bool,
        isCarPlayVoiceSurfaceActive: Bool,
        isWatchVoiceCallActive: Bool,
        hasMinimisedLiveVoice: Bool
    ) -> Bool {
        isLiveVoiceCallActive
            || hasLiveVoiceSession
            || isNativeHermesCallActive
            || isCarPlayVoiceSurfaceActive
            || isWatchVoiceCallActive
            || hasMinimisedLiveVoice
    }

    @MainActor
    static func hasActiveCall(in app: AppState?) -> Bool {
        guard let app else { return false }
        return hasActiveCall(
            isLiveVoiceCallActive: app.isLiveVoiceCallActive,
            hasLiveVoiceSession: app.voiceConversationController.hasLiveVoiceSession,
            isNativeHermesCallActive: app.isNativeHermesCallActive,
            isCarPlayVoiceSurfaceActive: app.isCarPlayVoiceSurfaceActive,
            isWatchVoiceCallActive: app.isWatchVoiceCallActive,
            hasMinimisedLiveVoice: app.minimisedLiveVoice != nil
        )
    }
}

enum LAAStaffCallActivityDismissalPolicy: Equatable {
    case immediate
}

struct LAAStaffCallActivityRecord: Equatable {
    let id: String
    let state: LAAStaffCallAttributes.ContentState
    let isDismissed: Bool
}

/// Injectable ActivityKit and background-task seam so unit tests can exercise
/// the full controller state machine deterministically without hitting OS
/// ActivityKit or `inUnitTests` short-circuits.
@MainActor
protocol LAAStaffCallActivityBackend: AnyObject {
    var isLiveActivitiesSettingEnabled: Bool { get }
    var areActivitiesEnabled: Bool { get }
    func existingActivities() -> [LAAStaffCallActivityRecord]
    func request(attributes: LAAStaffCallAttributes, state: LAAStaffCallAttributes.ContentState, staleDate: Date?) throws -> String
    func update(id: String, state: LAAStaffCallAttributes.ContentState, staleDate: Date?) async
    func end(id: String, state: LAAStaffCallAttributes.ContentState, staleDate: Date?, dismissalPolicy: LAAStaffCallActivityDismissalPolicy) async
    func beginBackgroundTask(name: String) -> @MainActor () -> Void
}

#if os(iOS) && !targetEnvironment(macCatalyst)
@MainActor
private final class LAAStaffCallActivityKitBackend: LAAStaffCallActivityBackend {
    private var activitiesByID: [String: Activity<LAAStaffCallAttributes>] = [:]

    var isLiveActivitiesSettingEnabled: Bool { LiveTurnActivities.isEnabled }
    var areActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func existingActivities() -> [LAAStaffCallActivityRecord] {
        let all = Activity<LAAStaffCallAttributes>.activities
        for item in all where item.activityState == .dismissed {
            activitiesByID.removeValue(forKey: item.id)
        }
        return all.map {
            LAAStaffCallActivityRecord(
                id: $0.id,
                state: $0.content.state,
                isDismissed: $0.activityState == .dismissed
            )
        }
    }

    func request(attributes: LAAStaffCallAttributes, state: LAAStaffCallAttributes.ContentState, staleDate: Date?) throws -> String {
        let created = try Activity.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: staleDate),
            pushType: nil
        )
        activitiesByID[created.id] = created
        return created.id
    }

    func update(id: String, state: LAAStaffCallAttributes.ContentState, staleDate: Date?) async {
        guard let target = resolve(id: id), target.activityState != .dismissed else { return }
        await target.update(ActivityContent(state: state, staleDate: staleDate))
    }

    func end(id: String, state: LAAStaffCallAttributes.ContentState, staleDate: Date?, dismissalPolicy: LAAStaffCallActivityDismissalPolicy) async {
        defer { activitiesByID.removeValue(forKey: id) }
        guard let target = resolve(id: id), target.activityState != .dismissed else { return }
        let policy: ActivityUIDismissalPolicy = switch dismissalPolicy {
        case .immediate: .immediate
        }
        await target.end(ActivityContent(state: state, staleDate: staleDate), dismissalPolicy: policy)
    }

    func beginBackgroundTask(name: String) -> @MainActor () -> Void {
        var taskID: UIBackgroundTaskIdentifier = .invalid
        let finish: @MainActor () -> Void = {
            guard taskID != .invalid else { return }
            let id = taskID
            taskID = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }
        taskID = UIApplication.shared.beginBackgroundTask(withName: name) {
            Task { @MainActor in finish() }
        }
        return finish
    }

    private func resolve(id: String) -> Activity<LAAStaffCallAttributes>? {
        if let tracked = activitiesByID[id] { return tracked }
        return Activity<LAAStaffCallAttributes>.activities.first { $0.id == id }
    }
}
#else
@MainActor
private final class LAAStaffCallActivityNoopBackend: LAAStaffCallActivityBackend {
    var isLiveActivitiesSettingEnabled: Bool { false }
    var areActivitiesEnabled: Bool { false }
    func existingActivities() -> [LAAStaffCallActivityRecord] { [] }
    func request(attributes: LAAStaffCallAttributes, state: LAAStaffCallAttributes.ContentState, staleDate: Date?) throws -> String {
        ""
    }
    func update(id: String, state: LAAStaffCallAttributes.ContentState, staleDate: Date?) async {}
    func end(id: String, state: LAAStaffCallAttributes.ContentState, staleDate: Date?, dismissalPolicy: LAAStaffCallActivityDismissalPolicy) async {}
    func beginBackgroundTask(name: String) -> @MainActor () -> Void { {} }
}
#endif

/// Starts, updates and ends the call's Live Activity from the coordinator's
/// snapshot (`LAAEmployeeCallCoordinator.snapshot`). One call, one activity;
/// speaking and listening flip often, so updates are coalesced to one a
/// second. All mutations (`update`, `heartbeat`, `end`) serialize on a single
/// operation chain, end every remaining `LAAStaffCallAttributes` activity with
/// `.immediate` dismissal inside a background task, and reconcile stale or
/// orphaned cards on launch, foreground, background and termination. Nothing on
/// the Mac singleton, where ActivityKit is unavailable.
@MainActor
final class LAAStaffCallActivityController {
    static let shared: LAAStaffCallActivityController = {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        return LAAStaffCallActivityController(
            backend: LAAStaffCallActivityKitBackend(),
            bypassInUnitTests: inUnitTests,
            lifecycleEnabled: true
        )
        #else
        return LAAStaffCallActivityController(
            backend: LAAStaffCallActivityNoopBackend(),
            bypassInUnitTests: inUnitTests,
            lifecycleEnabled: false
        )
        #endif
    }()

    private static let defaultStaleWindow: TimeInterval = 5 * 60
    private static let defaultFlushDelay: Duration = .seconds(1)
    private static let defaultHeartbeatInterval: Duration = .seconds(120)

    /// The call tests drive the coordinator with a fake control; the shared
    /// singleton must not leave cards on a device or simulator.
    private static let inUnitTests: Bool = {
        #if DEBUG
        return NSClassFromString("XCTestCase") != nil
        #else
        return false
        #endif
    }()

    private let backend: LAAStaffCallActivityBackend
    private let bypassInUnitTests: Bool
    private let lifecycleEnabled: Bool
    private let flushDelay: Duration
    private let heartbeatInterval: Duration
    private let staleWindow: TimeInterval
    private let notificationCenter: NotificationCenter
    private let activeCallProvider: @MainActor () -> Bool
    private let now: () -> Date

    private var trackedActivityID: String?
    private var callID: UUID?
    private var shown: LAAStaffCallAttributes.ContentState?
    private var pending: LAAStaffCallAttributes.ContentState?
    private var flush: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var lastMutation: Task<Void, Never>?
    private var mutationToken: UInt64 = 0
    private var inFlightDismissals: Set<String> = []
    private var lifecycleInstalled = false
    private var lifecycleObservers: [NSObjectProtocol] = []

    convenience init(
        backend: LAAStaffCallActivityBackend,
        flushDelay: Duration = LAAStaffCallActivityController.defaultFlushDelay,
        heartbeatInterval: Duration = LAAStaffCallActivityController.defaultHeartbeatInterval,
        staleWindow: TimeInterval = LAAStaffCallActivityController.defaultStaleWindow,
        notificationCenter: NotificationCenter = .default,
        activeCallProvider: @escaping @MainActor () -> Bool = {
            LAAStaffCallActivityState.hasActiveCall(in: AppStateRuntimeRegistry.shared.existing)
        },
        now: @escaping () -> Date = Date.init
    ) {
        self.init(
            backend: backend,
            bypassInUnitTests: false,
            lifecycleEnabled: true,
            flushDelay: flushDelay,
            heartbeatInterval: heartbeatInterval,
            staleWindow: staleWindow,
            notificationCenter: notificationCenter,
            activeCallProvider: activeCallProvider,
            now: now
        )
    }

    private init(
        backend: LAAStaffCallActivityBackend,
        bypassInUnitTests: Bool,
        lifecycleEnabled: Bool,
        flushDelay: Duration = LAAStaffCallActivityController.defaultFlushDelay,
        heartbeatInterval: Duration = LAAStaffCallActivityController.defaultHeartbeatInterval,
        staleWindow: TimeInterval = LAAStaffCallActivityController.defaultStaleWindow,
        notificationCenter: NotificationCenter = .default,
        activeCallProvider: @escaping @MainActor () -> Bool = {
            LAAStaffCallActivityState.hasActiveCall(in: AppStateRuntimeRegistry.shared.existing)
        },
        now: @escaping () -> Date = Date.init
    ) {
        self.backend = backend
        self.bypassInUnitTests = bypassInUnitTests
        self.lifecycleEnabled = lifecycleEnabled
        self.flushDelay = flushDelay
        self.heartbeatInterval = heartbeatInterval
        self.staleWindow = staleWindow
        self.notificationCenter = notificationCenter
        self.activeCallProvider = activeCallProvider
        self.now = now
    }

    /// Observes app foreground, background and termination so orphaned call
    /// Live Activities (for example after a crash, jetsam, failed call sheet,
    /// or background hangup) never remain stuck in the Dynamic Island.
    func installLifecycleObservers() {
        #if canImport(UIKit)
        guard !lifecycleInstalled, lifecycleEnabled, !bypassInUnitTests else { return }
        lifecycleInstalled = true
        let activeObserver = notificationCenter.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reconcile(hasActiveCall: self.activeCallProvider())
            }
        }
        let backgroundObserver = notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard !self.activeCallProvider() else { return }
                self.reconcile(hasActiveCall: false)
            }
        }
        let terminateObserver = notificationCenter.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endAll()
            }
        }
        lifecycleObservers = [activeObserver, backgroundObserver, terminateObserver]
        #endif
    }

    func uninstallLifecycleObservers() {
        for observer in lifecycleObservers {
            notificationCenter.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
        lifecycleInstalled = false
    }

    func follow(_ snapshot: LAAEmployeeCallSnapshot?) {
        guard !bypassInUnitTests else { return }
        guard backend.isLiveActivitiesSettingEnabled else { endAll(); return }
        guard let snapshot else { endAll(); return }
        let next = LAAStaffCallActivityState.content(of: snapshot, now: now())
        if next.callPhase == .ended { endAll(); return }
        if callID != snapshot.context.id || trackedActivityID == nil {
            start(snapshot, initialState: next)
            return
        }
        guard LAAStaffCallActivityState.differs(next, from: pending ?? shown) else { return }
        pending = next
        scheduleFlushIfNeeded()
    }

    /// Reconciles ActivityKit's active call cards against actual call state:
    /// dismisses all cards when no call is active (or Live Activities are off),
    /// and removes any stray duplicate cards when a call is active.
    func reconcile(hasActiveCall: Bool) {
        guard !bypassInUnitTests else { return }
        guard backend.isLiveActivitiesSettingEnabled, hasActiveCall else {
            endAll()
            return
        }
        let trackedID = trackedActivityID
        let existing = backend.existingActivities().filter { !$0.isDismissed }
        let staleIDs = Set(LAAStaffCallActivityState.activitiesToEnd(
            activeIDs: existing.map(\.id), trackedID: trackedID, hasActiveCall: true, enabled: true
        ))
        guard !staleIDs.isEmpty else { return }
        let targets = existing.filter { staleIDs.contains($0.id) && !inFlightDismissals.contains($0.id) }
        guard !targets.isEmpty else { return }
        dismiss(targets, trackedID: nil, trackedConnectedAt: nil, after: [])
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
        guard !bypassInUnitTests else { return }
        endCurrent(keepingID: nil)
    }

    /// Awaits all currently queued update/end mutations; used by unit tests.
    func waitForPendingMutations() async {
        while let mutation = lastMutation {
            let token = mutationToken
            await mutation.value
            if mutationToken == token { break }
        }
    }

    private func start(_ snapshot: LAAEmployeeCallSnapshot, initialState state: LAAStaffCallAttributes.ContentState) {
        generation &+= 1
        let gen = generation
        let previousFlush = flush
        previousFlush?.cancel()
        flush = nil
        let previousHeartbeat = heartbeat
        previousHeartbeat?.cancel()
        heartbeat = nil
        pending = nil
        let previousActivityID = trackedActivityID
        let previousShown = shown
        trackedActivityID = nil
        callID = nil
        shown = nil

        guard state.callPhase != .ended, backend.areActivitiesEnabled else {
            dismissAll(
                including: previousActivityID,
                trackedState: previousShown,
                keepingID: nil,
                after: [previousFlush, previousHeartbeat]
            )
            return
        }
        do {
            let createdID = try backend.request(
                attributes: LAAStaffCallActivityState.attributes(of: snapshot.context),
                state: state,
                staleDate: now().addingTimeInterval(staleWindow)
            )
            guard !createdID.isEmpty else {
                dismissAll(
                    including: previousActivityID,
                    trackedState: previousShown,
                    keepingID: nil,
                    after: [previousFlush, previousHeartbeat]
                )
                return
            }
            trackedActivityID = createdID
            callID = snapshot.context.id
            shown = state
            startHeartbeat(generation: gen)
            dismissAll(
                including: previousActivityID,
                trackedState: previousShown,
                keepingID: createdID,
                after: [previousFlush, previousHeartbeat]
            )
        } catch {
            dismissAll(
                including: previousActivityID,
                trackedState: previousShown,
                keepingID: nil,
                after: [previousFlush, previousHeartbeat]
            )
        }
    }

    private func scheduleFlushIfNeeded() {
        guard flush == nil else { return }
        let gen = generation
        let delay = flushDelay
        flush = Task { @MainActor [weak self] in
            defer {
                if let self, self.generation == gen {
                    self.flush = nil
                    if self.pending != nil {
                        self.scheduleFlushIfNeeded()
                    }
                }
            }
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, self.generation == gen,
                  let state = self.pending, let activityID = self.trackedActivityID else { return }
            self.pending = nil
            self.shown = state
            let staleDate = self.now().addingTimeInterval(self.staleWindow)
            let updateTask = self.enqueueMutation { [weak self] in
                guard let self, self.generation == gen, self.trackedActivityID == activityID else { return }
                await self.backend.update(id: activityID, state: state, staleDate: staleDate)
            }
            await updateTask.value
        }
    }

    private func startHeartbeat(generation gen: UInt64) {
        heartbeat?.cancel()
        let interval = heartbeatInterval
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard !Task.isCancelled, let self, self.generation == gen,
                      let activityID = self.trackedActivityID, let state = self.shown,
                      !state.callPhase.isFinished else { return }
                let staleDate = self.now().addingTimeInterval(self.staleWindow)
                let updateTask = self.enqueueMutation { [weak self] in
                    guard let self, self.generation == gen, self.trackedActivityID == activityID else { return }
                    await self.backend.update(id: activityID, state: state, staleDate: staleDate)
                }
                await updateTask.value
            }
        }
    }

    private func endCurrent(keepingID: String?) {
        generation &+= 1
        let previousFlush = flush
        previousFlush?.cancel()
        flush = nil
        let previousHeartbeat = heartbeat
        previousHeartbeat?.cancel()
        heartbeat = nil
        pending = nil
        let tracked = trackedActivityID
        let lastShown = shown
        trackedActivityID = nil
        callID = nil
        shown = nil
        dismissAll(
            including: tracked,
            trackedState: lastShown,
            keepingID: keepingID,
            after: [previousFlush, previousHeartbeat]
        )
    }

    private func dismissAll(
        including trackedID: String?,
        trackedState: LAAStaffCallAttributes.ContentState?,
        keepingID: String?,
        after priorTasks: [Task<Void, Never>?]
    ) {
        let existing = backend.existingActivities()
        let dismissedIDs = Set(existing.filter(\.isDismissed).map(\.id))
        var seen: Set<String> = []
        var targets: [LAAStaffCallActivityRecord] = []

        if let trackedID, trackedID != keepingID,
           !dismissedIDs.contains(trackedID), !inFlightDismissals.contains(trackedID) {
            let record = existing.first { $0.id == trackedID }
                ?? LAAStaffCallActivityRecord(
                    id: trackedID,
                    state: trackedState ?? LAAStaffCallAttributes.ContentState(phase: .ended),
                    isDismissed: false
                )
            seen.insert(trackedID)
            targets.append(record)
        }
        for item in existing {
            guard item.id != keepingID, !item.isDismissed,
                  !seen.contains(item.id), !inFlightDismissals.contains(item.id) else { continue }
            seen.insert(item.id)
            targets.append(item)
        }
        guard !targets.isEmpty else { return }
        dismiss(targets, trackedID: trackedID, trackedConnectedAt: trackedState?.connectedDate, after: priorTasks)
    }

    private func dismiss(
        _ targets: [LAAStaffCallActivityRecord],
        trackedID: String?,
        trackedConnectedAt: Date?,
        after priorTasks: [Task<Void, Never>?]
    ) {
        let targetIDs = targets.map(\.id)
        for id in targetIDs { inFlightDismissals.insert(id) }
        let endBackgroundTask = backend.beginBackgroundTask(name: "LAAStaffCallActivityEnd")
        let backend = self.backend
        let now = self.now
        enqueueMutation(after: priorTasks) { [weak self] in
            defer {
                if let self {
                    for id in targetIDs { self.inFlightDismissals.remove(id) }
                }
                endBackgroundTask()
            }
            let endedAt = now()
            for target in targets {
                let connected = target.id == trackedID ? (trackedConnectedAt ?? target.state.connectedDate) : target.state.connectedDate
                let final = LAAStaffCallAttributes.ContentState(phase: .ended, connectedAt: connected, endedAt: endedAt)
                await backend.end(id: target.id, state: final, staleDate: nil, dismissalPolicy: .immediate)
            }
        }
    }

    @discardableResult
    private func enqueueMutation(
        after priorTasks: [Task<Void, Never>?] = [],
        _ operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let previous = lastMutation
        mutationToken &+= 1
        let token = mutationToken
        let task = Task { @MainActor [weak self] in
            if let previous { await previous.value }
            for prior in priorTasks {
                if let prior { await prior.value }
            }
            await operation()
            if let self, self.mutationToken == token {
                self.lastMutation = nil
            }
        }
        lastMutation = task
        return task
    }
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
