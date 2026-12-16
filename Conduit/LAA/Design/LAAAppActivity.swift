#if LAA_BUILD
import Combine
import Foundation
import SwiftUI
import UIKit

/// Pure foreground/visibility state for continuous animations and looping avatar video.
/// On Mac Catalyst, SwiftUI's `@Environment(\.scenePhase)` stays `.active` even while
/// Hortensia is unfocused, hidden, miniaturized, or fully occluded behind other windows,
/// which caused 24/7 `AVPlayerLooper` video decoding (`VTDecoderXPCService`) and 60 fps
/// `TimelineView` redraws on unattended Macs (2026-12-08 CPU profile).
struct LAAAppActivityState: Equatable, Sendable {
    var appActive: Bool
    var appHidden: Bool = false
    var windowOccluded: Bool = false

    /// True only while the app is frontmost/active, not hidden, and at least one window is visible.
    var isVisibleActive: Bool {
        appActive && !appHidden && !windowOccluded
    }

    /// True while some window can be seen, focused or not: the app is not hidden and not
    /// every tracked window is covered or miniaturized. Reads that keep what is on screen
    /// current (the chat list's poll, `sessions.changed`, Work and Studio polls) follow this
    /// rather than `isVisibleActive`, so a list left beside another app still updates (2026-12-10).
    var isOnScreen: Bool {
        !appHidden && !windowOccluded
    }

    /// Whether a view's periodic refresh or long-poll loop should run.
    /// On Mac Catalyst (`desktop == true`), an unfocused visible window may report
    /// `.inactive`, while a hidden, miniaturized, or fully occluded window keeps
    /// reporting `.active`; gating on `scenePhase != .background && isOnScreen`
    /// keeps side-by-side Mac windows current and stops off-screen Bridge traffic.
    /// On iOS (`desktop == false`), `TabView` keeps every visited tab resident in
    /// memory, so periodic polling also requires `tabActive` and `!covered`
    /// (not covered by a pushed detail screen on the same stack) in addition to
    /// `scenePhase == .active`.
    static func shouldPoll(
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool = true,
        covered: Bool = false
    ) -> Bool {
        guard tabActive, !covered else { return false }
        if desktop {
            return scenePhase != .background && isOnScreen
        }
        return scenePhase == .active
    }
}

#if targetEnvironment(macCatalyst)
/// Snapshot of an AppKit `NSWindow` queried via ObjC runtime on Mac Catalyst.
struct LAAMacWindowSnapshot: Equatable, Sendable {
    let id: ObjectIdentifier
    let isVisible: Bool
    let isMiniaturized: Bool
    let isOcclusionVisible: Bool
    let isContentWindow: Bool
}

/// Snapshot of AppKit's `NSApplication` active/hidden state and windows on Mac Catalyst.
struct LAAMacAppKitSnapshot: Equatable, Sendable {
    let isActive: Bool
    let isHidden: Bool
    let windows: [LAAMacWindowSnapshot]
}
#endif

/// Shared observer publishing `isVisibleActive` so continuous animations, Metal orbs,
/// and looping staff avatar videos pause immediately when unfocused, hidden, or occluded.
@MainActor
final class LAAAppActivity: ObservableObject {
    static let shared = LAAAppActivity()

    /// AppKit's `NSWindow.OcclusionState.visible` raw bit (`1 << 1`).
    static let macOcclusionVisibleBit: UInt = 1 << 1
    /// AppKit's `NSWindow.StyleMask.titled` raw bit (`1 << 0`).
    static let macTitledStyleBit: UInt = 1 << 0

    @Published private(set) var state: LAAAppActivityState
    var isVisibleActive: Bool { state.isVisibleActive }
    var isOnScreen: Bool { state.isOnScreen }

    private var trackedWindowsVisible: [ObjectIdentifier: Bool] = [:]
    private var tokens: [NSObjectProtocol] = []
    private let notificationCenter: NotificationCenter
    #if targetEnvironment(macCatalyst)
    private let macSnapshotProvider: (() -> LAAMacAppKitSnapshot?)?
    private var deferredSyncTask: Task<Void, Never>?
    #endif
    #if targetEnvironment(macCatalyst) && DEBUG
    private var appKitSyncSuspended = false
    private var isAppKitSyncSuspended: Bool { appKitSyncSuspended }
    #else
    private var isAppKitSyncSuspended: Bool { false }
    #endif

    #if targetEnvironment(macCatalyst)
    init(
        notificationCenter: NotificationCenter = .default,
        initialActive: Bool? = nil,
        macSnapshotProvider: (() -> LAAMacAppKitSnapshot?)? = nil
    ) {
        self.notificationCenter = notificationCenter
        if let initialActive {
            self.macSnapshotProvider = macSnapshotProvider
            self.state = LAAAppActivityState(appActive: initialActive)
            if let snapshot = macSnapshotProvider?() {
                applyMacSnapshot(snapshot)
            }
        } else {
            let provider = macSnapshotProvider ?? { LAAAppActivity.readMacAppKitSnapshot() }
            self.macSnapshotProvider = provider
            if let snapshot = provider() {
                self.state = LAAAppActivityState(appActive: snapshot.isActive, appHidden: snapshot.isHidden)
                applyMacSnapshot(snapshot)
            } else {
                self.state = LAAAppActivityState(appActive: UIApplication.shared.applicationState == .active)
            }
        }
        registerObservers()
        if initialActive == nil, self.macSnapshotProvider != nil, trackedWindowsVisible.isEmpty {
            scheduleDeferredAppKitSync()
        }
    }
    #else
    init(notificationCenter: NotificationCenter = .default, initialActive: Bool? = nil) {
        self.notificationCenter = notificationCenter
        let startActive = initialActive ?? (UIApplication.shared.applicationState != .background)
        self.state = LAAAppActivityState(appActive: startActive)
        registerObservers()
    }
    #endif

    deinit {
        #if targetEnvironment(macCatalyst)
        deferredSyncTask?.cancel()
        #endif
        for token in tokens {
            notificationCenter.removeObserver(token)
        }
    }

    private func registerObservers() {
        let onActive: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                self.handleBecomeActive()
            }
        }
        let onInactive: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                self.handleResignActive()
            }
        }
        let onBackground: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                self.handleEnterBackground()
            }
        }

        #if targetEnvironment(macCatalyst)
        // On Mac Catalyst, UIKit posts `UIApplication.didBecomeActiveNotification` and
        // `UIScene.didActivateNotification` during background (`open -g`) startup even when
        // `NSApplication.shared.isActive == false` and the window is occluded behind another app.
        // Never blindly promote `appActive = true` from UIKit activation; reconcile with AppKit.
        let onUIKitLifecycle: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                if self.macSnapshotProvider != nil {
                    self.syncFromAppKit()
                    self.scheduleDeferredAppKitSync()
                }
            }
        }
        tokens.append(notificationCenter.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: onUIKitLifecycle))
        tokens.append(notificationCenter.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main, using: onUIKitLifecycle))
        tokens.append(notificationCenter.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main, using: onUIKitLifecycle))
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidFinishLaunchingNotification"), object: nil, queue: .main, using: onUIKitLifecycle))
        tokens.append(notificationCenter.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: onInactive))
        tokens.append(notificationCenter.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: onBackground))

        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidBecomeActiveNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                self.applyMacTransition(active: true, hidden: false)
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidResignActiveNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                self.applyMacTransition(active: false)
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidHideNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                self.handleHide()
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidUnhideNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                self.applyMacTransition(hidden: false)
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSWindowDidChangeOcclusionStateNotification"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                if self.macSnapshotProvider != nil {
                    self.syncFromAppKit()
                    return
                }
                guard let window = note.object as? NSObject else { return }
                let selector = NSSelectorFromString("occlusionState")
                guard window.responds(to: selector),
                      let raw = (window.value(forKey: "occlusionState") as? NSNumber)?.uintValue else { return }
                let visible = (raw & Self.macOcclusionVisibleBit) != 0
                self.updateWindowVisibility(id: ObjectIdentifier(window), visible: visible)
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSWindowDidMiniaturizeNotification"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                if self.macSnapshotProvider != nil {
                    self.syncFromAppKit()
                } else if let window = note.object as AnyObject? {
                    self.updateWindowVisibility(id: ObjectIdentifier(window), visible: false)
                }
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSWindowDidDeminiaturizeNotification"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended else { return }
                if self.macSnapshotProvider != nil {
                    self.syncFromAppKit()
                } else if let window = note.object as AnyObject? {
                    self.updateWindowVisibility(id: ObjectIdentifier(window), visible: true)
                }
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSWindowWillCloseNotification"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, !self.isAppKitSyncSuspended, let window = note.object as AnyObject? else { return }
                if self.macSnapshotProvider != nil {
                    self.syncFromAppKit(excludingWindowID: ObjectIdentifier(window))
                } else {
                    self.removeTrackedWindow(id: ObjectIdentifier(window))
                }
            }
        })
        #else
        tokens.append(notificationCenter.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: onActive))
        tokens.append(notificationCenter.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: onInactive))
        tokens.append(notificationCenter.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: onBackground))
        #endif
    }

    #if targetEnvironment(macCatalyst)
    #if DEBUG
    /// Suspends live AppKit/UIKit observers and deferred AppKit syncs so Mac Catalyst
    /// unit tests exercising `LAAAppActivity.shared` cannot race with the live test
    /// host window's occlusion state. Pair with `endTestingIsolation()`.
    func beginTestingIsolation(
        appActive: Bool = true,
        appHidden: Bool = false,
        windowOccluded: Bool = false
    ) {
        appKitSyncSuspended = true
        deferredSyncTask?.cancel()
        deferredSyncTask = nil
        trackedWindowsVisible.removeAll()
        let next = LAAAppActivityState(
            appActive: appActive,
            appHidden: appHidden,
            windowOccluded: windowOccluded
        )
        if next != state { state = next }
    }

    /// Re-enables AppKit/UIKit observation and reconciles `state` from AppKit.
    func endTestingIsolation() {
        appKitSyncSuspended = false
        trackedWindowsVisible.removeAll()
        syncFromAppKit()
    }
    #endif

    /// Reconciles `state` and `trackedWindowsVisible` with AppKit's authoritative
    /// `NSApplication` active/hidden state and content-window occlusion states.
    func syncFromAppKit(excludingWindowID: ObjectIdentifier? = nil) {
        guard !isAppKitSyncSuspended else { return }
        guard let snapshot = macSnapshotProvider?() else { return }
        applyMacSnapshot(snapshot, excludingWindowID: excludingWindowID)
    }

    /// Trust the lifecycle notification for the in-flight transition. Publish it together
    /// with visibility so an unhide cannot briefly restart reads before checking windows.
    private func applyMacTransition(active: Bool? = nil, hidden: Bool? = nil) {
        var next = state
        if let active { next.appActive = active }
        if let hidden { next.appHidden = hidden }
        if let snapshot = macSnapshotProvider?() {
            next.windowOccluded = reconcileMacWindows(snapshot.windows)
        }
        if next != state { state = next }
    }

    /// An authoritative empty list (including the last window at willClose) means
    /// nothing is on screen. This differs from having no AppKit snapshot at all.
    private func reconcileMacWindows(_ windows: [LAAMacWindowSnapshot], excludingWindowID: ObjectIdentifier? = nil) -> Bool {
        let relevant = windows.filter {
            $0.id != excludingWindowID && $0.isContentWindow && ($0.isVisible || $0.isMiniaturized)
        }
        trackedWindowsVisible = Dictionary(
            uniqueKeysWithValues: relevant.map { ($0.id, $0.isVisible && !$0.isMiniaturized && $0.isOcclusionVisible) }
        )
        return !trackedWindowsVisible.values.contains(true)
    }

    func applyMacSnapshot(_ snapshot: LAAMacAppKitSnapshot, excludingWindowID: ObjectIdentifier? = nil) {
        let next = LAAAppActivityState(
            appActive: snapshot.isActive,
            appHidden: snapshot.isHidden,
            windowOccluded: reconcileMacWindows(snapshot.windows, excludingWindowID: excludingWindowID)
        )
        if next != state { state = next }
    }

    /// Coalesced one-shot re-check after window creation/visibility because macOS
    /// WindowServer computes initial `occlusionState` asynchronously after `open -g`
    /// orders a window behind another app.
    private func scheduleDeferredAppKitSync() {
        guard !isAppKitSyncSuspended else { return }
        deferredSyncTask?.cancel()
        deferredSyncTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }
            self?.syncFromAppKit()
        }
    }

    /// Queries AppKit's `NSApplication.sharedApplication` and its `windows` via ObjC runtime
    /// (`responds(to:)` + `method(for:)`) so Mac Catalyst never relies on KVC-throwing keys.
    static func readMacAppKitSnapshot() -> LAAMacAppKitSnapshot? {
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type else { return nil }
        let sharedSel = NSSelectorFromString("sharedApplication")
        guard appClass.responds(to: sharedSel),
              let app = appClass.perform(sharedSel)?.takeUnretainedValue() as? NSObject else {
            return nil
        }
        let isActive = objcBool(app, "isActive") ?? (UIApplication.shared.applicationState == .active)
        let isHidden = objcBool(app, "isHidden") ?? false
        guard let rawWindows = objcObjectArray(app, "windows") else { return nil }
        let windows = rawWindows.map { win -> LAAMacWindowSnapshot in
            let isVisible = objcBool(win, "isVisible") ?? false
            let isMiniaturized = objcBool(win, "isMiniaturized") ?? false
            let occlusionRaw = objcUInt(win, "occlusionState") ?? 0
            let isOcclusionVisible = (occlusionRaw & macOcclusionVisibleBit) != 0
            let level = objcInt(win, "level") ?? 0
            let styleMask = objcUInt(win, "styleMask") ?? 0
            let isContentWindow = level == 0 && ((styleMask & macTitledStyleBit) != 0 || isMiniaturized)
            return LAAMacWindowSnapshot(
                id: ObjectIdentifier(win),
                isVisible: isVisible,
                isMiniaturized: isMiniaturized,
                isOcclusionVisible: isOcclusionVisible,
                isContentWindow: isContentWindow
            )
        }
        return LAAMacAppKitSnapshot(isActive: isActive, isHidden: isHidden, windows: windows)
    }

    private static func objcBool(_ object: NSObject, _ selectorName: String) -> Bool? {
        let sel = NSSelectorFromString(selectorName)
        guard object.responds(to: sel), let imp = object.method(for: sel) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(imp, to: Getter.self)(object, sel)
    }

    private static func objcInt(_ object: NSObject, _ selectorName: String) -> Int? {
        let sel = NSSelectorFromString(selectorName)
        guard object.responds(to: sel), let imp = object.method(for: sel) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int
        return unsafeBitCast(imp, to: Getter.self)(object, sel)
    }

    private static func objcUInt(_ object: NSObject, _ selectorName: String) -> UInt? {
        let sel = NSSelectorFromString(selectorName)
        guard object.responds(to: sel), let imp = object.method(for: sel) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
        return unsafeBitCast(imp, to: Getter.self)(object, sel)
    }

    private static func objcObjectArray(_ object: NSObject, _ selectorName: String) -> [NSObject]? {
        let sel = NSSelectorFromString(selectorName)
        guard object.responds(to: sel),
              let result = object.perform(sel)?.takeUnretainedValue() as? [NSObject] else {
            return nil
        }
        return result
    }
    #endif

    func handleBecomeActive() {
        var next = state
        next.appActive = true
        next.appHidden = false
        if next != state { state = next }
    }

    func handleResignActive() {
        var next = state
        next.appActive = false
        if next != state { state = next }
    }

    func handleEnterBackground() {
        var next = state
        next.appActive = false
        if next != state { state = next }
    }

    func handleHide() {
        var next = state
        next.appHidden = true
        if next != state { state = next }
    }

    func handleUnhide() {
        var next = state
        next.appHidden = false
        if next != state { state = next }
    }

    func updateWindowVisibility(id: ObjectIdentifier, visible: Bool) {
        trackedWindowsVisible[id] = visible
        recomputeWindowOcclusion()
    }

    func removeTrackedWindow(id: ObjectIdentifier) {
        trackedWindowsVisible.removeValue(forKey: id)
        recomputeWindowOcclusion()
    }

    private func recomputeWindowOcclusion() {
        let occluded = !trackedWindowsVisible.isEmpty && !trackedWindowsVisible.values.contains(true)
        var next = state
        next.windowOccluded = occluded
        if next != state { state = next }
    }
}

// `@Entry var laaWindowOnScreen` and `@Entry var laaVisibleActive` live in
// `StaffAssets.swift` beside `laaTabActive` so Watch and NotificationService
// targets compile without pulling in `LAAAppActivity`.

private struct LAAWindowOnScreenModifier: ViewModifier {
    @State private var isOnScreen = LAAAppActivity.shared.isOnScreen
    @State private var isVisibleActive = LAAAppActivity.shared.isVisibleActive

    func body(content: Content) -> some View {
        content
            .environment(\.laaWindowOnScreen, isOnScreen)
            .environment(\.laaVisibleActive, isVisibleActive)
            .onReceive(
                LAAAppActivity.shared.$state
                    .map(\.isOnScreen)
                    .removeDuplicates()
            ) { visible in
                if isOnScreen != visible {
                    isOnScreen = visible
                }
            }
            .onReceive(
                LAAAppActivity.shared.$state
                    .map(\.isVisibleActive)
                    .removeDuplicates()
            ) { active in
                if isVisibleActive != active {
                    isVisibleActive = active
                }
            }
    }
}

extension View {
    /// Publishes `LAAAppActivityState.isOnScreen` down the environment without
    /// invalidating child views on focus-only switches (Cmd-Tab while visible).
    func laaTrackWindowOnScreen() -> some View {
        modifier(LAAWindowOnScreenModifier())
    }
}
#endif
