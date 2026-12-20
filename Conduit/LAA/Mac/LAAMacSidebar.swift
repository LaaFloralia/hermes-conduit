#if LAA_BUILD && targetEnvironment(macCatalyst)
import LAAKit
import SwiftUI
import UIKit

/// The Mac window's sidebar: one row per section (with the
/// pending decision count on Work, matching the phone's tab bar), and the
/// Mac's connection state with the app's icon beneath it (it opens the settings card).
///
/// The rows are drawn rather than a `List`'s selection, so the selected row
/// uses LAA's own colours — `LAAColor.selectionFill` behind `LAAColor.link` —
/// instead of the system's accent fill. The arrow keys walk the rows and
/// Return opens the focused one, because each row is a Button.
enum LAAMacSidebarBadge {
    /// Pending decision badge shown on the Work row, capped at `99+` like the
    /// phone's `LAAGlassTabBar`. Non-Work rows and non-positive counts show none.
    static func label(for section: LAAMacSection, decisionCount: Int) -> String? {
        guard section == .work else { return nil }
        return LAANotificationBadge.label(for: decisionCount)
    }

    /// Tooltip naming the section and its `⌘1`–`⌘7` shortcut.
    static func tooltip(for section: LAAMacSection) -> String {
        "\(section.title) (⌘\(section.shortcutNumber))"
    }
}

/// The Mac sidebar's resting Monet 3D companion: shown on non-Chat sections
/// (Work, Today, Doc, Astrantia, Usage) so Monet stays present as Hortensia's
/// guide without ever duplicating Chat's Ambient Panel or employee list.
enum LAAMacSidebarCompanion {
    static let staff: LAAStaff = .monet
    static let profile: String = "laa-\(LAAStaff.monet.rawValue)"
    static let name: String = LAAStaff.monet.name
    static let role: String = LAAStaff.monet.role
    static var mascotSize: CGFloat { LAASpace.s72 * LAAReadingStyle.platformScale }

    static func shows(for section: LAAMacSection) -> Bool {
        section != .chats
    }
}

/// The sidebar footer's Bridge connection state: status shape (`●`, `○`, `▲`)
/// paired with semantic colour and label, matching `LAAAppSettingsCard` so
/// status is never conveyed by colour alone.
struct LAAMacSidebarConnection: Equatable {
    enum Tone: Equatable { case positive, muted, caution }

    let text: String
    let mark: String
    let tone: Tone

    var colour: Color {
        switch tone {
        case .positive: return LAAColor.positive
        case .muted: return LAAColor.secondaryText
        case .caution: return LAAColor.caution
        }
    }

    static func resolve(bridgeStatus: LAABridgeSession.Status, isConnected: Bool, isConnecting: Bool) -> Self {
        switch bridgeStatus {
        case .unpaired: return Self(text: LAACopy.macNotPaired, mark: "○", tone: .muted)
        case .revoked, .unauthorized: return Self(text: LAACopy.macRePairRequired, mark: "▲", tone: .caution)
        case .keychainError: return Self(text: LAACopy.macKeychainError, mark: "▲", tone: .caution)
        case .paired:
            if isConnected { return Self(text: LAACopy.macConnected, mark: "●", tone: .positive) }
            if isConnecting { return Self(text: LAACopy.macChecking, mark: "○", tone: .muted) }
            return Self(text: LAACopy.macOffline, mark: "▲", tone: .caution)
        }
    }
}

struct LAAMacSidebar: View {
    @Binding var section: LAAMacSection
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    let onRequestSettings: () -> Void

    @AppStorage(LAAWatchAmbientSource.decisionCountKey) private var decisionCount = 0
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @State private var arrived = false
    @Namespace private var sidebarSelectionGlass
    @State private var hovered: LAAMacSection?
    @FocusState private var focused: LAAMacSection?

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    static let showsBrandHeading = false
    static let listTopPadding: CGFloat = LAASpacing.x3

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            quickSearchButton
                .padding(.top, Self.listTopPadding)
            ScrollView {
                LAAGlassClusterScope {
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        ForEach(LAAMacSection.allCases) { item in
                            row(item)
                        }
                    }
                }
                // Local to the rail for clicks, shortcuts and deep links. Never animate the detail's identity.
                .animation(LAAGlassMotion.spring(.snappy, reduceMotion: reduceMotion), value: section)
                .onAppear { arrived = true }
                .padding(.horizontal, LAACanvas.mac.margin * LAAType.platformScale)
                .padding(.top, Self.listTopPadding)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onKeyPress(.downArrow) { moveFocus(by: 1) }
            .onKeyPress(.upArrow) { moveFocus(by: -1) }
            if LAAMacSidebarCompanion.shows(for: section) {
                monetCompanion
            }
            footer
        }
        // No background of its own: the split view's floating sidebar is
        // system glass, and the window supplies the paper behind it.
        .accessibilityIdentifier("laa.mac.sidebar")
    }

    private var quickSearchButton: some View {
        Button {
            LAAMacCommandsModel.shared.quickSearch += 1
        } label: {
            HStack(spacing: LAASpacing.x2) {
                LAAIconImage(.search, size: LAAIconSize.inline / LAAMacWindow.scale)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: LAASearchCopy.title)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.text)
                Spacer(minLength: 0)
                Text(verbatim: "⌘K")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .padding(.horizontal, LAASpacing.x3)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: LAARadius.card)
                    .fill(LAAColor.subtleSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LAARadius.card)
                    .stroke(LAAColor.separator, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, LAACanvas.mac.margin * LAAType.platformScale)
        .padding(.bottom, LAASpace.s4)
        .accessibilityLabel(Text(verbatim: "\(LAASearchCopy.title) (⌘K)"))
        .accessibilityIdentifier("laa.mac.quickSearch")
        .help("\(LAASearchCopy.title) (⌘K)")
    }

    /// Chat wears Monet's silhouette, the same shape the iPhone bar draws (D-29
    /// item 13): the bar's own artwork, not a speech-bubble symbol. Supported primary
    /// destinations use `LAAMotionTabIcon` (1.5pt surgical single-shot micro-motion);
    /// remaining rows keep the app's line icons.
    @ViewBuilder private func rowIcon(_ item: LAAMacSection, selected: Bool) -> some View {
        let iconSize = LAAIconSize.inline / LAAMacWindow.scale
        if item == .chats, let glyph = UIImage(named: "LAAMonetTabGlyph") {
            Image(uiImage: glyph)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
        } else if let motionKind = LAAMotionTabKind(tab: item.tab) {
            LAAMotionTabIcon(kind: motionKind, isSelected: selected, size: iconSize)
        } else {
            LAAIconImage(item.tab.icon, size: iconSize, selected: selected)
        }
    }

    private func row(_ item: LAAMacSection) -> some View {
        let selected = section == item
        let badgeCount = item == .work ? decisionCount : 0
        return Button {
            section = item
        } label: {
            HStack(spacing: LAASpacing.x3) {
                rowIcon(item, selected: selected)
                    .frame(width: LAAIconSize.inline / LAAMacWindow.scale, alignment: .center)
                    .foregroundStyle(selected ? LAAColor.link : LAAColor.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: item.title)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .fontWeight(selected ? .semibold : .regular)
                Spacer(minLength: 0)
                LAANotificationBadge(count: badgeCount, style: .prominent, size: .compact, separationRing: false)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, LAASpacing.x2)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
            .background {
                if !selected && hovered == item {
                    RoundedRectangle(cornerRadius: LAARadius.selection)
                        .fill(LAAColor.subtleSurface)
                }
            }
            .modifier(SidebarLens(selected: selected, space: sidebarSelectionGlass, reduceMotion: reduceMotion))
            .scaleEffect(selected && !arrived && !reduceMotion ? 0.9 : 1, anchor: .leading)
            .offset(y: selected && !arrived && !reduceMotion ? LAASpace.s8 : 0)
            .animation(LAAGlassMotion.spring(.soft, reduceMotion: reduceMotion), value: arrived)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused, equals: item)
        .onHover { inside in
            LAAGlassMotion.perform(.tactilePress, reduceMotion: reduceMotion) {
                if inside { hovered = item } else if hovered == item { hovered = nil }
            }
        }
        .accessibilityLabel(Text(verbatim: item.title))
        .accessibilityValue(badgeCount > 0 ? Text(verbatim: "\(badgeCount)") : Text(""))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("laa.mac.section.\(item.rawValue)")
        .help(LAAMacSidebarBadge.tooltip(for: item))
    }

    /// The row has to be the glass's foreground. A glass background in the shared container
    /// refracts the row's own title on Catalyst, making the selected destination unreadable.
    private struct SidebarLens: ViewModifier {
        let selected: Bool
        let space: Namespace.ID
        let reduceMotion: Bool
        @Environment(\.accessibilityReduceTransparency) private var opaque
        @Environment(\.laaForceReduceTransparency) private var forceOpaque
        @Environment(\.colorSchemeContrast) private var contrast

        func body(content: Content) -> some View {
            let id = "laa.mac.sidebar.lens"
            if #available(iOS 26, *), !opaque, !forceOpaque, contrast != .increased {
                content
                    // laa-design:allow pill The native glass selection travels between sidebar buttons.
                    .glassEffect(selected ? .regular.tint(LAAColor.link.opacity(0.18)) : .identity, in: Capsule())
                    .glassEffectID(selected && !reduceMotion ? id : nil, in: space)
                    .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
            } else {
                content.background {
                    if selected { LAAGlassTravelingLens(id: id, in: space) }
                }
            }
        }
    }

    private func moveFocus(by delta: Int) -> KeyPress.Result {
        let sections = LAAMacSection.allCases
        guard let index = sections.firstIndex(where: { $0 == (focused ?? section) }) else {
            focused = sections.first
            return .handled
        }
        let next = min(max(index + delta, 0), sections.count - 1)
        focused = sections[next]
        section = sections[next]
        return .handled
    }

    private var monetCompanion: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            StaffMascotView(
                profile: LAAMacSidebarCompanion.profile,
                name: LAAMacSidebarCompanion.name,
                size: LAAMacSidebarCompanion.mascotSize,
                surface: .work
            )
            .onTapGesture { section = .chats }
            Button {
                section = .chats
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: LAAMacSidebarCompanion.name)
                        .laaTextStyle(.secondary)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.text)
                    Text(verbatim: LAAMacSidebarCompanion.role)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(LAAMacSidebarCompanion.name), \(LAAMacSidebarCompanion.role)"))
            .accessibilityHint(Text(verbatim: LAAMacSidebarBadge.tooltip(for: .chats)))
            .accessibilityIdentifier("laa.mac.sidebar.monet")
            .help("\(LAAMacSidebarCompanion.name) — \(LAAMacSidebarBadge.tooltip(for: .chats))")
        }
        .padding(.horizontal, LAASpacing.x4)
        .padding(.top, LAASpacing.x2)
        .padding(.bottom, LAASpacing.x2)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Rectangle().fill(LAAColor.separator).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                Text(verbatim: connection.mark)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(connection.colour)
                    .accessibilityHidden(true)
                Text(verbatim: connection.text)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("laa.mac.connection")
            // LAA's profile picture opens the same settings card as the iPhone's bar (its last row opens the
            // Settings window; ⌘, still does too).
            LAASidebarAppEntry(app: .owner(version: "")) {
                LAAAppSettingsCard(openSettings: onRequestSettings, showsMac: false)
                    // The popover is its own window: it does not inherit the
                    // objects the sidebar holds, and the card's rows read both.
                    .environmentObject(appState)
                    .environmentObject(bridge)
            }
            .help(LAACopy.settings)
        }
        .padding(.horizontal, LAASpacing.x4)
        .padding(.bottom, LAASpacing.x4)
        .padding(.top, LAASpacing.x2)
    }

    /// What the Mac shows about its Bridge: the same states and shapes the
    /// settings card names, and no claim beyond what was read.
    private var connection: LAAMacSidebarConnection {
        LAAMacSidebarConnection.resolve(bridgeStatus: bridge.status,
                                        isConnected: appState.isConnected,
                                        isConnecting: appState.isConnecting)
    }
}
#endif
