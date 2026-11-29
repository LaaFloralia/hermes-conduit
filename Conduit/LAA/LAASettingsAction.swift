#if LAA_BUILD

import SwiftUI

/// Equatable wrapper around the settings callback stored in `EnvironmentValues`.
/// A bare closure cannot conform to `Equatable`, so every environment update
/// invalidated views reading `@Environment(\.laaSettingsAction)` and fed a
/// Mac Catalyst layout/redraw loop (BUS-596).
struct LAASettingsAction: Equatable {
    final class Box {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
    }

    private let box: Box

    init(_ action: @escaping () -> Void) { self.box = Box(action) }
    init(box: Box) { self.box = box }

    func callAsFunction() { box.action() }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.box === rhs.box }
}

private struct LAASettingsActionKey: EnvironmentKey {
    static let defaultValue: LAASettingsAction? = nil
}

extension EnvironmentValues {
    /// Opens Conduit's settings (the same sheet the drawer's gear opens).
    var laaSettingsAction: LAASettingsAction? {
        get { self[LAASettingsActionKey.self] }
        set { self[LAASettingsActionKey.self] = newValue }
    }
}

private struct LAASettingsActionModifier: ViewModifier {
    let action: () -> Void
    @State private var box = LAASettingsAction.Box({})

    func body(content: Content) -> some View {
        box.action = action
        return content.environment(\.laaSettingsAction, LAASettingsAction(box: box))
    }
}

extension View {
    func laaSettingsAction(_ action: @escaping () -> Void) -> some View {
        modifier(LAASettingsActionModifier(action: action))
    }
}

/// Where Settings is entered. On the iPhone the app icon in the glass tab bar opens the settings card, whose
/// last row is Settings, so no tab draws a gear (2026-11-26). The Mac keeps its sidebar entry and ⌘,.
enum LAASettingsEntry {
    static var showsToolbarGear: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }
}

/// The same system toolbar control is used at the root of each tab. The Mac
/// keeps one Settings entry instead — the row under its sidebar — so the
/// toolbar button stays on the phone.
struct LAASettingsButton: View {
    @Environment(\.laaDesktop) private var laaDesktop
    let action: () -> Void

    var body: some View {
        if !laaDesktop, LAASettingsEntry.showsToolbarGear {
            LAAToolbarIconButton(systemName: "gearshape", label: "Settings", action: action)
                .accessibilityLabel(Text(verbatim: "Settings"))
                .accessibilityIdentifier("laa.settings.open")
                .macTooltip(LAACopy.settings)
        }
    }
}

#endif
