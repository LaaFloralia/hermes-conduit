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

/// Shared observer publishing `isVisibleActive` so continuous animations, Metal orbs,
/// and looping staff avatar videos pause immediately when unfocused, hidden, or occluded.
@MainActor
final class LAAAppActivity: ObservableObject {
    static let shared = LAAAppActivity()

    /// AppKit's `NSWindow.OcclusionState.visible` raw bit (`1 << 1`).
    static let macOcclusionVisibleBit: UInt = 1 << 1

    @Published private(set) var state: LAAAppActivityState
    var isVisibleActive: Bool { state.isVisibleActive }
    var isOnScreen: Bool { state.isOnScreen }

    private var trackedWindowsVisible: [ObjectIdentifier: Bool] = [:]
    private var tokens: [NSObjectProtocol] = []
    private let notificationCenter: NotificationCenter

    init(notificationCenter: NotificationCenter = .default, initialActive: Bool? = nil) {
        self.notificationCenter = notificationCenter
        let startActive: Bool
        if let initialActive {
            startActive = initialActive
        } else {
            #if targetEnvironment(macCatalyst)
            startActive = UIApplication.shared.applicationState == .active
            #else
            startActive = UIApplication.shared.applicationState != .background
            #endif
        }
        self.state = LAAAppActivityState(appActive: startActive)
        registerObservers()
    }

    deinit {
        for token in tokens {
            notificationCenter.removeObserver(token)
        }
    }

    private func registerObservers() {
        let onActive: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.handleBecomeActive() }
        }
        let onInactive: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.handleResignActive() }
        }
        let onBackground: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.handleEnterBackground() }
        }

        tokens.append(notificationCenter.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: onActive))
        tokens.append(notificationCenter.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: onInactive))
        tokens.append(notificationCenter.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: onBackground))

        #if targetEnvironment(macCatalyst)
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidBecomeActiveNotification"), object: nil, queue: .main, using: onActive))
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidResignActiveNotification"), object: nil, queue: .main, using: onInactive))
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidHideNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleHide() }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSApplicationDidUnhideNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleUnhide() }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSWindowDidChangeOcclusionStateNotification"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSObject else { return }
                let selector = NSSelectorFromString("occlusionState")
                guard window.responds(to: selector),
                      let raw = (window.value(forKey: "occlusionState") as? NSNumber)?.uintValue else { return }
                let visible = (raw & Self.macOcclusionVisibleBit) != 0
                self.updateWindowVisibility(id: ObjectIdentifier(window), visible: visible)
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSWindowDidMiniaturizeNotification"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as AnyObject? else { return }
                self.updateWindowVisibility(id: ObjectIdentifier(window), visible: false)
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSWindowDidDeminiaturizeNotification"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as AnyObject? else { return }
                self.updateWindowVisibility(id: ObjectIdentifier(window), visible: true)
            }
        })
        tokens.append(notificationCenter.addObserver(forName: Notification.Name("NSWindowWillCloseNotification"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as AnyObject? else { return }
                self.removeTrackedWindow(id: ObjectIdentifier(window))
            }
        })
        #endif
    }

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

extension EnvironmentValues {
    /// True while at least one Mac window can be seen on screen (unfocused counts;
    /// hidden, miniaturized, or fully occluded does not). Always true on iOS.
    @Entry var laaWindowOnScreen = true

    /// True while this screen's enclosing iPhone tab is the selected tab.
    /// Defaults to `true` on Mac Catalyst (where sidebar tabs unmount inactive
    /// destinations) and in standalone sheets or previews.
    @Entry var laaTabActive = true
}

private struct LAAWindowOnScreenModifier: ViewModifier {
    @State private var isOnScreen = LAAAppActivity.shared.isOnScreen

    func body(content: Content) -> some View {
        content
            .environment(\.laaWindowOnScreen, isOnScreen)
            .onReceive(
                LAAAppActivity.shared.$state
                    .map(\.isOnScreen)
                    .removeDuplicates()
            ) { visible in
                if isOnScreen != visible {
                    isOnScreen = visible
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
