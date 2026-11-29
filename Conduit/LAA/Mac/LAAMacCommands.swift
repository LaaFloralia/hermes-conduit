#if LAA_BUILD && targetEnvironment(macCatalyst)
import SwiftUI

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
            Divider()
            Button(LAACopy.macToggleSidebar) { model.toggleSidebar += 1 }
                .keyboardShortcut("s", modifiers: [.command, .control])
        }
        // Work › Sessions' split panes; greyed in every other section.
        LAAWorkPaneMenu()
        // Where a Mac app keeps them, so no menu is named after one section:
        // Search in Edit, Reload and closing the conversation in View.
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
        // The app has no toolbar and no tabs of its own: replacing the group
        // keeps Reload and Close Session without Show/Customize Toolbar.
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
#endif
