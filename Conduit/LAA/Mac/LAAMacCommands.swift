#if LAA_BUILD && targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

/// The Mac menu bar. Navigation and window items leave a request in
/// `LAAMacCommandsModel`; the items that act on a section's content read the
/// commands that section publishes, so ⌘N, ⌘F and ⌘R exist once — in the
/// menu — and only in the sections that can carry them out.
struct LAAMacCommands: Commands {
    @ObservedObject private var model = LAAMacCommandsModel.shared
    @FocusedValue(\.laaMacSectionCommands) private var section

    var body: some Commands {
        CommandMenu(LAACopy.macMenuGo) {
            ForEach(LAAMacSection.allCases) { item in
                Button(item.title) { model.pendingSection = item }
                    .keyboardShortcut(item.shortcutKey, modifiers: .command)
            }
        }
        // Work › Sessions' split panes; greyed in every other section.
        LAAWorkPaneMenu()
        // Where a Mac app keeps them, so no menu is named after one section:
        // Search in Edit, Toggle Sidebar / Reload / Close Chat in View.
        // On Mac Catalyst, `.textEditing` (both `after:` and `replacing:`) is
        // ignored by SwiftUI's menu builder, which dropped Search (⌘F) while
        // leaving UIKit's disabled Find submenu owning ⌘F. Anchoring after
        // `.pasteboard` keeps Undo/Redo and Cut/Copy/Paste/Delete/Select All,
        // drops the inert Find submenu, and puts Search (⌘F) in Edit.
        CommandGroup(after: .pasteboard) {
            Button(LAACopy.macQuickSearch) { model.quickSearch += 1 }
                .keyboardShortcut("k", modifiers: .command)
            Button(LAACopy.macSearch) { section?.focusSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(section?.canSearch != true)
        }
        CommandGroup(replacing: .sidebar) {
            Button(LAACopy.macToggleSidebar) { model.toggleSidebar += 1 }
                .keyboardShortcut("s", modifiers: [.command, .control])
        }
        // The app has no toolbar and no tabs of its own: replacing the group
        // keeps Reload and Close Chat without Show/Customize Toolbar.
        CommandGroup(replacing: .toolbar) {
            Button(LAACopy.macReload) { section?.reload() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(section?.canReload != true)
            // Escape closes the conversation where it is read (the
            // conversation's own key handler); the menu repeats the action
            // without taking the key from sheets and dialogs.
            Button(LAACopy.macCloseConversation) { model.closeConversation += 1 }
                .disabled(model.activeSection != .chats)
            Divider()
        }
        CommandGroup(after: .windowSize) {
            Button("Fit Window") { model.fitWindow += 1 }
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
        // New Window is not this app's: one window holds the LAA desktop.
        CommandGroup(replacing: .newItem) {
            Button(section?.newTitle ?? LAACopy.macNewChat) { section?.create() }
                .keyboardShortcut(section?.newShortcut ?? "n", modifiers: section?.newModifiers ?? .command)
                .disabled(section?.canCreate != true)
        }
        // No documents: Duplicate, Move, Rename… and Export As… have nothing
        // to act on, so the File menu keeps only what this app can do.
        CommandGroup(replacing: .saveItem) {}
        // A private build has no Apple feedback channel to send to.
        CommandGroup(replacing: .help) {}
        CommandGroup(replacing: .appSettings) {
            Button(LAACopy.macSettingsMenu) { model.openSettings += 1 }
                .keyboardShortcut(",", modifiers: .command)
        }
    }
}

/// Prunes UIKit's standard Catalyst menu groups that SwiftUI's `CommandGroup(replacing:)`
/// leaves behind on macOS (document commands, Apple feedback/help, and window-tabbing items
/// for this single-window app).
enum LAAMacMenuBuilder {
    static let windowTabbingSelectors: Set<Selector> = [
        NSSelectorFromString("toggleTabBar:"),
        NSSelectorFromString("toggleTabOverview:"),
        NSSelectorFromString("selectPreviousTab:"),
        NSSelectorFromString("selectNextTab:"),
        NSSelectorFromString("moveTabToNewWindow:"),
        NSSelectorFromString("mergeAllWindows:")
    ]

    static func prune(_ builder: UIMenuBuilder) {
        guard builder.system == .main else { return }
        builder.remove(menu: .document)
        builder.remove(menu: .help)
        for menuID in [UIMenu.Identifier.view, .window] {
            builder.replaceChildren(ofMenu: menuID) { children in
                children.compactMap(prunedElement)
            }
        }
        DispatchQueue.main.async {
            syncAppKitMenus()
        }
    }

    /// AppKit's Catalyst bridge keeps an empty `Help` NSMenuItem (to which
    /// macOS appends `Send … Feedback to Apple`) and re-enables window
    /// tabbing while creating scenes. Clean both on the live AppKit menu bar.
    static func syncAppKitMenus() {
        LAAMacWindow.turnOffAutomaticWindowTabbing()
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject else { return }
        let helpMenu = app.value(forKey: "helpMenu") as? NSObject
        if let mainMenu = app.value(forKey: "mainMenu") as? NSObject,
           let items = mainMenu.value(forKey: "itemArray") as? [NSObject] {
            // Top-level bar menus only (Services lives under the app menu):
            // remove the Help item whether referenced by `helpMenu` or left
            // empty after `builder.remove(menu: .help)`.
            for item in items {
                guard let sub = item.value(forKey: "submenu") as? NSObject else { continue }
                let count = (sub.value(forKey: "numberOfItems") as? Int) ?? -1
                if sub === helpMenu || count == 0 {
                    mainMenu.perform(NSSelectorFromString("removeItem:"), with: item)
                }
            }
        }
        let setHelp = NSSelectorFromString("setHelpMenu:")
        if app.responds(to: setHelp) {
            _ = app.perform(setHelp, with: nil)
        }
    }

    static func prunedElement(_ element: UIMenuElement) -> UIMenuElement? {
        if let command = element as? UICommand {
            return windowTabbingSelectors.contains(command.action) ? nil : command
        }
        if let menu = element as? UIMenu {
            guard !menu.children.isEmpty else { return menu }
            let kept = menu.children.compactMap(prunedElement)
            return kept.isEmpty ? nil : menu.replacingChildren(kept)
        }
        return element
    }
}
#endif
