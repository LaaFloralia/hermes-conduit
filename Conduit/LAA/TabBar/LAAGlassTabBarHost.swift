#if LAA_BUILD
import LAAKit
import SwiftUI

/// Each detail registers under the tab it lives in. TabView does
/// not always run onDisappear when its tab is left (BUS-360: a Work detail kept the bar hidden in the other
/// tabs), so a hider only hides the bar while its own tab is selected. A hider outside any tab (scope nil)
/// hides it everywhere.
@MainActor
final class LAATabBarVisibility: ObservableObject {
    static let shared = LAATabBarVisibility()
    @Published private(set) var hiders: [UUID: LAATab?] = [:]

    func isHidden(for tab: LAATab) -> Bool {
        hiders.values.contains { scope in scope == nil || scope == tab }
    }

    func hide(_ id: UUID, scope: LAATab? = nil) { hiders[id] = .some(scope) }
    func show(_ id: UUID) { hiders.removeValue(forKey: id) }

    nonisolated static func isCovered(legacyCallPresented: Bool, employeeCallActive: Bool,
                          employeeCallPresented: Bool) -> Bool {
        employeeCallActive ? employeeCallPresented : legacyCallPresented
    }
}

private struct LAATabBarHider: ViewModifier {
    @Environment(\.laaTabBarScope) private var scope
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { LAATabBarVisibility.shared.hide(id, scope: scope) }
            .onDisappear { LAATabBarVisibility.shared.show(id) }
    }
}

extension EnvironmentValues {
    /// Supplied only by the native tab shell, never the Catalyst sidebar.
    @Entry var laaProfileSheet: Binding<Bool>? = nil
    /// True while the profile sheet covers the tab's controls.
    @Entry var laaBehindSettingsCard = false
    /// The bottom tab this screen lives in (set on each tab root of the iPhone shell); nil outside the tabs.
    @Entry var laaTabBarScope: LAATab? = nil
}

private struct LAAHiddenBehindSettingsCard: ViewModifier {
    @Environment(\.laaBehindSettingsCard) private var behind
    func body(content: Content) -> some View { content.accessibilityHidden(behind) }
}

extension View {
    /// Navigation-bar actions live in UIKit, outside the card's modal scope: each one leaves the accessibility
    /// tree while the card is open (Studio > Drive's layout button stayed reachable, 2026-11-27).
    func laaHiddenBehindSettingsCard() -> some View { modifier(LAAHiddenBehindSettingsCard()) }
}

extension View {
    /// Only pushed or covering screens hide the system bar.
    func laaHidesTabBar() -> some View {
        toolbar(.hidden, for: .tabBar).modifier(LAATabBarHider())
    }
}

private struct LAAProfilePortrait: View {
    let size: CGFloat
    private let profile = LAAOwnerProfileStore.shared

    var body: some View {
        Group {
            if let avatar = profile.avatarImage {
                avatar.resizable().scaledToFill()
            } else {
                Text(verbatim: profile.initial).font(.headline).foregroundStyle(LAAColor.text)
            }
        }
        .frame(width: size, height: size)
        .background(LAAColor.subtleSurface)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct LAAProfileButton: View {
    @Environment(\.laaProfileSheet) private var sheet

    var body: some View {
        if let sheet {
            Button { sheet.wrappedValue = true } label: {
                LAAProfilePortrait(size: LAAButtonMetrics.chromeIcon.visual)
                    .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: LAAAppIdentity.owner().settingsAccessibilityLabel()))
            .accessibilityIdentifier("laa.tabbar.app")
        }
    }
}

/// The native sheet provides dismissal, focus isolation and glass. Settings
/// stays pinned even if the other rows need to scroll at large text sizes.
struct LAAProfileSheet: View {
    let openSettings: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack {
                HStack(spacing: LAASpace.s12) {
                    LAAProfilePortrait(size: LAATabBarToken.Card.headerIcon)
                    LAAOwnerHeader(name: LAAOwnerProfileStore.shared.displayName)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("laa.tabbar.card.header")
                Spacer(minLength: 0)
                LAACloseButton { dismiss() }.accessibilityIdentifier("laa.tabbar.close")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LAAAppSettingsCard(openSettings: openSettings, showsSettingsEntry: false)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            LAASettingsCardDivider()
            LAASettingsCardEntry(action: openSettings)
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.top, LAASpace.s24)
        .padding(.bottom, LAASpace.s8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.tabbar.card")
    }
}

/// The settings card the app icon opens (DESIGN.md「ナビ・タブ」). Rows are real settings from Settings,
/// the ones changed most, as direct controls; everything else stays one tap away in Settings.
///   Mac mini — 接続: the Bridge state the owner checks first, and reconnect.
///   Mode — 外観: System / Light / Dark, the most frequent appearance change.
///   Theme — 外観の組: the five theme sets as their two colour dots.
///   Notifications — 通知: whether this iPhone receives them; on/off.
///   Lofi — 作業用BGM: one-tap random Lofi radio playback, next station, and stop.
/// Left in Settings: model defaults (each Chat picks its model in the composer), Chat, Voice, calls,
/// skills, predictive input, data and licences.
struct LAAAppSettingsCard: View {
    let openSettings: () -> Void
    /// The Mac sidebar already shows the connection line above the entry; the card does not repeat it.
    var showsMac = true
    var showsSettingsEntry = true
    @ObservedObject var bgm: LAABGMPlayer = .shared
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var notifications = PushNotificationService.shared
    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaVisibleActive) private var visibleActive

    var body: some View {
        if showsMac {
            macRow
            LAASettingsCardDivider()
        }
        LAASettingsCardModeRow(
            selection: Binding(
                get: { appState.themePreference },
                set: { appState.themePreference = $0 }
            ),
            system: .system,
            light: .light,
            dark: .dark
        )
        LAASettingsCardDivider()
        LAASettingsCardThemeRow(store: LAAAppTheme.store) { id in
            LAAAppTheme.select(id)
        }
        LAASettingsCardDivider()
        LAASettingsCardRow("Notifications", icon: .notification) {
            Toggle("Notifications", isOn: Binding(
                get: { notifications.isEnabled },
                set: { on in
                    Task {
                        if on { await notifications.enable() } else { await notifications.disable() }
                        if on, notifications.isEnabled { await appState.refreshNotifierPluginStatus() }
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.laaLiquidGlassCompact)
            .disabled(notifications.isWorking)
        }
        .accessibilityIdentifier("laa.tabbar.notifications")
        LAASettingsCardDivider()
        LAABGMRow(player: bgm)
        if showsSettingsEntry {
            LAASettingsCardDivider()
            LAASettingsCardEntry(action: openSettings)
        }
    }

    private var macRow: some View {
        LAASettingsCardRow("Mac mini", icon: .mac) {
            HStack(spacing: LAASpace.s8) {
                Text(verbatim: connection.mark)
                    .foregroundStyle(connection.colour)
                    .accessibilityHidden(true)
                Text(verbatim: connection.text)
                    .laaFont(LAAPlatform.current.canvas.small)
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.trailing, -LAASpace.s8)
                let hit = LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea
                let needsAttention = bridge.status != .paired || !appState.isConnected
                let spinReconnect = appState.isConnecting && !reduceMotion && scenePhase == .active && visibleActive
                Button {
                    if bridge.status == .paired { Task { await appState.reconnect() } } else { openSettings() }
                } label: {
                    LAAIconImage(.refresh, size: LAAIconSize.inline * LAAType.platformScale)
                        .foregroundStyle(needsAttention ? palette.accent : palette.textMuted)
                        .rotationEffect(.degrees(spinReconnect ? 360 : 0))
                        .animation(
                            reduceMotion ? nil
                            : (spinReconnect ? .linear(duration: LAAMotionToken.gentle * 3).repeatForever(autoreverses: false) : .default),
                            value: spinReconnect
                        )
                        .frame(width: hit, height: hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Reconnect"))
                .accessibilityIdentifier("laa.tabbar.reconnect")
            }
        }
        .accessibilityIdentifier("laa.tabbar.mac")
    }

    /// The same states the Mac sidebar names, with the status shapes (● ▲ ○), never colour alone.
    private var connection: (text: String, mark: String, colour: Color) {
        switch bridge.status {
        case .unpaired: return (LAACopy.macNotPaired, "○", palette.textMuted)
        case .revoked, .unauthorized: return (LAACopy.macRePairRequired, "▲", palette.caution)
        case .keychainError: return (LAACopy.macKeychainError, "▲", palette.caution)
        case .paired:
            if appState.isConnected { return (LAACopy.macConnected, "●", palette.positive) }
            if appState.isConnecting { return (LAACopy.macChecking, "○", palette.textMuted) }
            return (LAACopy.macOffline, "▲", palette.caution)
        }
    }
}

#endif
