#if LAA_BUILD
import LAAKit
import SwiftUI

/// Desktop-only Brain navigation. The phone keeps NavigationLinks; on the Mac
/// the list selects the note that the detail column shows, so the list never
/// disappears behind a push.
struct LAABrainDesktopActions {
    /// The note currently shown in the detail column.
    let selectedPath: String
    /// The folder opened inside the list column.
    let folder: String
    let select: (LAABrainReference) -> Void
    let openFolder: (String) -> Void
}

private struct LAABrainDesktopActionsKey: EnvironmentKey {
    static let defaultValue: LAABrainDesktopActions? = nil
}

extension EnvironmentValues {
    var laaBrainDesktop: LAABrainDesktopActions? {
        get { self[LAABrainDesktopActionsKey.self] }
        set { self[LAABrainDesktopActionsKey.self] = newValue }
    }
}

/// Pure Mac desktop Doc helpers: remote-source policy, menu-bar command gates,
/// deduplicated keyboard traversal, and rename/delete state reconciliation.
enum LAABrainDesktopNavigation {
    struct CommandAvailability: Equatable {
        let canCreate: Bool
        let canSearch: Bool
        let canReload: Bool
    }

    struct DesktopLocation: Equatable {
        let folder: String
        let folderOpen: Bool
        let selection: LAABrainReference?
    }

    /// Mac Catalyst reads local Brain/HQ vaults directly (remote Bridge listing
    /// is only active under the `-laa-brain-fixture` test fixture). iPhone keeps
    /// its remote Mac-source fallback.
    static func allowsRemoteSource(macCatalyst: Bool, showMacSource: Bool, useBridgeFixture: Bool) -> Bool {
        macCatalyst ? useBridgeFixture : (showMacSource || useBridgeFixture)
    }

    /// Menu-bar command availability matching what is actually operable in the
    /// Mac Doc column (Search requires a rendered search bar; Reload disables
    /// while loading; Create disables while a modal sheet is open or no source
    /// is ready).
    static func commandAvailability(
        localReady: Bool,
        remoteBrowserAvailable: Bool,
        isLoading: Bool,
        modalOpen: Bool
    ) -> CommandAvailability {
        let canAccess = localReady || remoteBrowserAvailable
        return CommandAvailability(
            canCreate: canAccess && !modalOpen,
            canSearch: canAccess,
            canReload: canAccess && !isLoading
        )
    }

    /// Removes duplicate note paths while preserving first-seen display order
    /// (e.g., multiple search chunks in the same note, or a pinned note that is
    /// also shown under Recents) so ↑/↓ never get stuck on the first occurrence.
    static func deduplicatedPaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(paths.count)
        for path in paths where seen.insert(path).inserted {
            result.append(path)
        }
        return result
    }

    static func nextSelectionIndex(current: Int?, count: Int, delta: Int) -> Int? {
        guard count > 0 else { return nil }
        if let current {
            return min(max(current + delta, 0), count - 1)
        }
        return delta > 0 ? 0 : count - 1
    }

    static func returnSelectionIndex(current: Int?, count: Int) -> Int? {
        guard current == nil, count > 0 else { return nil }
        return 0
    }

    static func rowScrollID(for path: String) -> String {
        "laa.brain.desktop.row." + path
    }

    /// Updates Mac desktop folder and selected note after a local rename so the
    /// split view follows the renamed folder or note instead of showing a stale path.
    static func reconcileRename(
        folder: String,
        folderOpen: Bool,
        selection: LAABrainReference?,
        oldPath: String,
        newPath: String,
        isFolder: Bool
    ) -> DesktopLocation {
        guard oldPath != newPath else {
            return DesktopLocation(folder: folder, folderOpen: folderOpen, selection: selection)
        }
        if isFolder {
            let prefix = oldPath + "/"
            let nextFolder: String
            if folder == oldPath {
                nextFolder = newPath
            } else if folder.hasPrefix(prefix) {
                nextFolder = newPath + "/" + folder.dropFirst(prefix.count)
            } else {
                nextFolder = folder
            }
            let nextSelection: LAABrainReference?
            if let selection, selection.path.hasPrefix(prefix) {
                let remapped = newPath + "/" + selection.path.dropFirst(prefix.count)
                nextSelection = LAABrainReference(path: remapped, includeInbox: selection.inbox, anchor: selection.anchor)
            } else {
                nextSelection = selection
            }
            return DesktopLocation(folder: nextFolder, folderOpen: folderOpen, selection: nextSelection)
        }
        let nextSelection: LAABrainReference?
        if let selection, selection.path == oldPath {
            nextSelection = LAABrainReference(path: newPath, includeInbox: selection.inbox, anchor: selection.anchor)
        } else {
            nextSelection = selection
        }
        return DesktopLocation(folder: folder, folderOpen: folderOpen, selection: nextSelection)
    }

    /// Reconciles Mac desktop folder and selection after moving a local note or
    /// folder to `.trash`: clears a trashed selection and steps up to the parent
    /// folder (or root home) if the open folder was deleted.
    static func reconcileDelete(
        folder: String,
        folderOpen: Bool,
        selection: LAABrainReference?,
        removedPath: String,
        isFolder: Bool
    ) -> DesktopLocation {
        if isFolder {
            let prefix = removedPath + "/"
            let nextFolder: String
            let nextFolderOpen: Bool
            if folderOpen, folder == removedPath || folder.hasPrefix(prefix) {
                let parent = removedPath.split(separator: "/").dropLast().joined(separator: "/")
                if parent.isEmpty {
                    nextFolder = ""
                    nextFolderOpen = false
                } else {
                    nextFolder = parent
                    nextFolderOpen = true
                }
            } else {
                nextFolder = folder
                nextFolderOpen = folderOpen
            }
            let nextSelection: LAABrainReference?
            if let selection, selection.path == removedPath || selection.path.hasPrefix(prefix) {
                nextSelection = nil
            } else {
                nextSelection = selection
            }
            return DesktopLocation(folder: nextFolder, folderOpen: nextFolderOpen, selection: nextSelection)
        }
        let nextSelection = (selection?.path == removedPath) ? nil : selection
        return DesktopLocation(folder: folder, folderOpen: folderOpen, selection: nextSelection)
    }
}

/// Arrow keys move the selection, Return opens the selected row (or selects the
/// first row after Escape). The container only handles keys while it holds
/// focus, so typing in search stays untouched.
struct LAAMacKeyboardList<Content: View>: View {
    let count: Int
    let selectedIndex: Int?
    let move: (Int) -> Void
    let open: () -> Void
    var clear: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content
    @FocusState private var focused: Bool

    var body: some View {
        content()
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.upArrow) {
                guard let next = LAABrainDesktopNavigation.nextSelectionIndex(current: selectedIndex, count: count, delta: -1) else {
                    return .ignored
                }
                move(next)
                return .handled
            }
            .onKeyPress(.downArrow) {
                guard let next = LAABrainDesktopNavigation.nextSelectionIndex(current: selectedIndex, count: count, delta: 1) else {
                    return .ignored
                }
                move(next)
                return .handled
            }
            .onKeyPress(.return) {
                if selectedIndex != nil {
                    open()
                    return .handled
                }
                guard let first = LAABrainDesktopNavigation.returnSelectionIndex(current: selectedIndex, count: count) else {
                    return .ignored
                }
                move(first)
                return .handled
            }
            .onKeyPress(.escape) {
                guard selectedIndex != nil, let clear else { return .ignored }
                clear()
                return .handled
            }
    }
}

/// A note row in the desktop list: always highlighted while selected and on
/// hover, with the path as its tooltip.
struct LAABrainDesktopNoteRow: View {
    let file: LAABrainFile
    let isSelected: Bool
    let showsPath: Bool
    let isPinned: Bool
    var updatedLabel: String? = nil
    let open: () -> Void
    let togglePin: () -> Void
    var rename: (() -> Void)? = nil
    var delete: (() -> Void)? = nil
    var actionsDisabled = false
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: LAASpacing.x3) {
                Image(systemName: "doc.text")
                    .foregroundStyle(isSelected ? LAAColor.link : LAAColor.secondaryText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    Text(verbatim: file.title).laaTextStyle(.body).fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(LAAColor.text).lineLimit(2).multilineTextAlignment(.leading)
                    if showsPath {
                        Text(verbatim: file.path).laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText).lineLimit(1).truncationMode(.head)
                    }
                    if file.conflictOriginalPath != nil {
                        Text(verbatim: "Conflict Copy").laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                    }
                    if file.unreadable != nil {
                        Text(verbatim: "本文を読み込めません").laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                    }
                }
                Spacer(minLength: 0)
                if let updatedLabel {
                    Text(verbatim: updatedLabel)
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }
                if isPinned {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, LAASpacing.x3)
            .padding(.vertical, LAASpacing.x1)
            .frame(maxWidth: .infinity, minHeight: LAACanvas.mac.rowMinHeight, alignment: .leading)
            .background(background)
            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(file.path)
        .contextMenu {
            Button(isPinned ? LAACopy.Brain.unpin : LAACopy.Brain.pin, systemImage: isPinned ? "pin.slash" : "pin") {
                togglePin()
            }
            if let rename {
                Button { rename() } label: {
                    Label { Text(verbatim: "名前を変更") } icon: { Image(systemName: "pencil") }
                }
                .disabled(actionsDisabled)
            }
            if let delete {
                Divider()
                Button(role: .destructive) { delete() } label: {
                    Label { Text(verbatim: "削除") } icon: { Image(systemName: "trash") }
                }
                .disabled(actionsDisabled)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("laa.brain.note")
        .accessibilityHint(Text(verbatim: file.path))
    }

    private var background: Color {
        if isSelected { return LAAColor.selectionFill }
        return hovering ? LAAColor.subtleSurface.opacity(0.7) : .clear
    }
}

struct LAABrainDesktopFolderRow: View {
    let name: String
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: LAASpacing.x3) {
                Image(systemName: "folder").foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
                Text(verbatim: name).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LAASpacing.x3)
            .frame(maxWidth: .infinity, minHeight: LAACanvas.mac.rowMinHeight, alignment: .leading)
            .background(hovering ? LAAColor.subtleSurface : .clear)
            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(name)
    }
}

/// Header of the desktop list column: the screen name, then the actions that
/// phone keeps in the toolbar.
struct LAABrainDesktopHeader: View {
    let subtitle: String?
    let canCreate: Bool
    let canRefresh: Bool
    let isRefreshing: Bool
    let create: () -> Void
    let refresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                LAADocTitle(title: LAACopy.Brain.title)
                    .accessibilityIdentifier("laa.brain.title")
                Spacer(minLength: 0)
                if canRefresh {
                    LAAChromeIconButton(systemName: "arrow.clockwise", label: "再読み込み",
                                        identifier: "laa.brain.desktop.refresh", action: refresh)
                        .disabled(isRefreshing)
                        .help("Reload (⌘R)")
                }
                if canCreate {
                    LAAChromeIconButton(systemName: "plus", label: LAACopy.Brain.newNote,
                                        identifier: "laa.brain.desktop.create", action: create)
                        .help(LAACopy.Brain.newNote)
                }
            }
            if let subtitle {
                Text(verbatim: subtitle).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
        }
    }
}

/// Breadcrumb for the folder opened inside the desktop list.
struct LAABrainDesktopBreadcrumb: View {
    let folder: String
    let rootName: String
    let open: (String) -> Void
    @Environment(\.laaDesktop) private var desktop

    private var parts: [(String, String)] {
        var result: [(String, String)] = []
        var path = ""
        for name in folder.split(separator: "/").map(String.init) {
            path = path.isEmpty ? name : path + "/" + name
            result.append((name, path))
        }
        return result
    }

    /// Shows `root > sub1 > current` directly; collapses older middle segments
    /// into a menu only when the path is deeper than three folder levels.
    static func segments(for parts: [(String, String)]) -> (collapsed: [(String, String)], visible: [(String, String)]) {
        guard parts.count > 3 else { return ([], parts) }
        return (Array(parts.dropLast(2)), Array(parts.suffix(2)))
    }

    var body: some View {
        let target = (desktop ? LAACanvas.mac : .iphone).touchTarget
        let textRole: LAAType.TextRole = desktop ? .secondary : .body
        let segmentPadding: CGFloat = desktop ? 0 : LAASpace.s8
        let minWidth: CGFloat? = desktop ? nil : target
        let layout = Self.segments(for: parts)
        HStack(spacing: desktop ? LAASpacing.x1 : LAASpace.s4) {
            if parts.isEmpty {
                Text(verbatim: rootName)
                    .laaTextStyle(textRole)
                    .fontWeight(desktop ? .regular : .semibold)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                    .frame(minHeight: target, alignment: .leading)
                    .accessibilityIdentifier("laa.brain.folder.current")
            } else {
                Button { open("") } label: {
                    Text(verbatim: rootName)
                        .laaTextStyle(textRole)
                        .fontWeight(desktop ? .regular : .medium)
                        .foregroundStyle(LAAColor.link)
                        .lineLimit(1)
                        .padding(.horizontal, segmentPadding)
                        .frame(minWidth: minWidth, minHeight: target)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.brain.desktop.root")

                if !layout.collapsed.isEmpty {
                    chevron
                    Menu {
                        ForEach(layout.collapsed, id: \.1) { name, path in
                            Button(name) { open(path) }
                        }
                    } label: {
                        Text(verbatim: "…")
                            .laaTextStyle(textRole)
                            .fontWeight(desktop ? .regular : .medium)
                            .foregroundStyle(LAAColor.link)
                            .padding(.horizontal, segmentPadding)
                            .frame(minWidth: minWidth, minHeight: target)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Folders")
                    .accessibilityIdentifier("laa.brain.folder.parents")
                }

                ForEach(layout.visible.dropLast(), id: \.1) { name, path in
                    chevron
                    Button { open(path) } label: {
                        Text(verbatim: name)
                            .laaTextStyle(textRole)
                            .fontWeight(desktop ? .regular : .medium)
                            .foregroundStyle(LAAColor.link)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, segmentPadding)
                            .frame(minWidth: minWidth, minHeight: target)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("laa.brain.folder.crumb.\(path)")
                }

                if let current = layout.visible.last {
                    chevron
                    Text(verbatim: current.0)
                        .laaTextStyle(textRole)
                        .fontWeight(desktop ? .regular : .semibold)
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(minHeight: target)
                        .accessibilityIdentifier("laa.brain.folder.current")
                }
            }
        }
        .laaTextStyle(textRole)
        .frame(maxWidth: .infinity, minHeight: target, alignment: .leading)
    }

    private var chevron: some View {
        Image(systemName: "chevron.forward")
            .laaTextStyle(.section)
            .foregroundStyle(LAAColor.secondaryText)
            .accessibilityHidden(true)
    }
}

/// Brain's entries in the Mac menu bar. ⌘F, ⌘R and ⌘N live in the menu, which
/// reads the commands the shown section publishes: this view publishes them,
/// so the screen no longer registers the same keys behind invisible buttons.
struct LAABrainDesktopShortcuts: View {
    let canCreate: Bool
    let create: () -> Void
    let canSearch: Bool
    let search: () -> Void
    let canReload: Bool
    let reload: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .laaMacSectionCommands(LAAMacSectionCommands(
                newTitle: LAACopy.Brain.newNote,
                canCreate: canCreate,
                create: create,
                canSearch: canSearch,
                focusSearch: search,
                canReload: canReload,
                reload: reload
            ))
            .accessibilityHidden(true)
    }
}
#endif
