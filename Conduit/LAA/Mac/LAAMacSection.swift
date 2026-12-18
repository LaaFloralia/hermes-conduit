// Imports outside the platform check: the shared block at the end of this file
// publishes menu commands from screens the phone also builds.
import Combine
import Foundation
import SwiftUI

#if LAA_BUILD && targetEnvironment(macCatalyst)

/// The Mac sidebar's sections, in the order the sidebar and ⌘1–⌘6 show them.
/// Astrantia contains Drive on both platforms; Doc lives in the standalone Notes app (`laanotes://`).
enum LAAMacSection: String, CaseIterable, Identifiable {
    case chats
    case work
    case today
    case focus
    case studio
    case usage

    var id: String { rawValue }

    var tab: LAATab {
        switch self {
        case .chats: return .chats
        case .work: return .work
        case .today: return .today
        case .focus: return .focus
        case .studio: return .studio
        case .usage: return .usage
        }
    }

    /// The section a widget link or a daily request asks for, or nil for a
    /// host this shell doesn't know (Doc/Brain/Task links forward to `laanotes://`).
    init?(linkHost: String) {
        switch linkHost.lowercased() {
        case "work": self = .work
        case "today": self = .today
        case "focus": self = .focus
        case "assets", "drive", "studio": self = .studio
        case "chat": self = .chats
        default: return nil
        }
    }

    /// Full-URL resolution preserving legacy `today/goals` and `today/alignment` aliases into Focus.
    init?(linkURL url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "laa" || scheme == "hortensia" else { return nil }
        if let tab = LAAFocusSection.destinationTab(for: url) {
            self = tab == .focus ? .focus : .today
            return
        }
        guard let host = url.host else { return nil }
        self.init(linkHost: host)
    }

    var title: String { LAACopy.macSectionTitle(self) }

    var symbol: String { tab.symbol }

    /// ⌘1 is the first section, ⌘6 the last.
    var shortcutNumber: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    #if DEBUG
    /// `-laa-mac-section usage` opens that section at launch, so the
    /// screenshot script doesn't have to drive the sidebar. A release build
    /// has no such argument.
    static var launched: LAAMacSection? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-laa-mac-section"),
              index + 1 < arguments.count else { return nil }
        return LAAMacSection(rawValue: arguments[index + 1])
    }
    #endif

    var shortcutKey: KeyEquivalent {
        switch shortcutNumber {
        case 1: return "1"
        case 2: return "2"
        case 3: return "3"
        case 4: return "4"
        case 5: return "5"
        case 6: return "6"
        default: return "7"
        }
    }
}

/// Whether `View > Close Chat` is enabled in the Mac menu bar: only in Chat
/// when a conversation is open and neither login nor a modal sheet is covering
/// the split.
enum LAAMacCloseChatCommand {
    static func isEnabled(
        activeSection: LAAMacSection,
        hasOpenConversation: Bool,
        requiresLogin: Bool = false,
        modalPresented: Bool = false
    ) -> Bool {
        activeSection == .chats && hasOpenConversation && !requiresLogin && !modalPresented
    }
}

/// What the menu bar asks the window to do. The window owns its selection and
/// its split view; commands only leave a request here, which the shell
/// consumes, so the menu and the window never hold two copies of the state.
@MainActor
final class LAAMacCommandsModel: ObservableObject {
    static let shared = LAAMacCommandsModel()

    /// A section the Go menu asked for, cleared once the shell shows it.
    @Published var pendingSection: LAAMacSection?
    /// The section the window shows, so a menu item about one section's
    /// content (the open conversation) knows whether it applies.
    @Published var activeSection: LAAMacSection = .chats
    /// True only when Chat holds an open conversation and no modal covers it.
    @Published var hasOpenConversation = false
    /// Counters: each request bumps one, and the shell acts on the change.
    @Published var toggleSidebar = 0
    @Published var openSettings = 0
    @Published var closeConversation = 0
    @Published var fitWindow = 0
    @Published var quickSearch = 0
}

extension LAACopy {
    static func macSectionTitle(_ section: LAAMacSection) -> String { tabTitle(section.tab) }

    // MARK: Menus

    static let macMenuGo = "Go"
    static let macToggleSidebar = "Toggle Sidebar"
    static let macQuickSearch = "Quick Search"
    static let macSearch = "Search"
    static let macReload = "Reload"
    static let macSettingsMenu = "Settings…"
    static let macCloseConversation = "Close Chat"
}

#endif

#if LAA_BUILD
// The Mac's screens that share code with the phone publish these too, so the
// type cannot live in the Catalyst-only block above.

/// What the menu bar can do in the section the window shows. A section
/// publishes one for its column and the menu reads it as a focused value, so
/// each of ⌘N, ⌘F and ⌘R has one implementation: the one the shown section
/// provides. A section that publishes nothing — or has nothing to do the
/// command acts on — leaves the item greyed instead of silently doing nothing.
struct LAAMacSectionCommands: Equatable {
    final class Handlers {
        var create: () -> Void
        var focusSearch: () -> Void
        var reload: () -> Void
        init(create: @escaping () -> Void = {},
             focusSearch: @escaping () -> Void = {},
             reload: @escaping () -> Void = {}) {
            self.create = create
            self.focusSearch = focusSearch
            self.reload = reload
        }
    }

    /// The File menu's new item names what it creates here.
    var newTitle: String = LAACopy.macNewChat
    var newShortcut: KeyEquivalent = "n"
    var newModifiers: EventModifiers = .command
    var canCreate = true
    var canSearch = false
    var canReload = false
    let handlers: Handlers

    var create: () -> Void { { handlers.create() } }
    var focusSearch: () -> Void { { handlers.focusSearch() } }
    var reload: () -> Void { { handlers.reload() } }

    init(newTitle: String = LAACopy.macNewChat,
         newShortcut: KeyEquivalent = "n",
         newModifiers: EventModifiers = .command,
         canCreate: Bool = true,
         create: @escaping () -> Void = {},
         canSearch: Bool = false,
         focusSearch: @escaping () -> Void = {},
         canReload: Bool = false,
         reload: @escaping () -> Void = {}) {
        self.newTitle = newTitle
        self.newShortcut = newShortcut
        self.newModifiers = newModifiers
        self.canCreate = canCreate
        self.canSearch = canSearch
        self.canReload = canReload
        self.handlers = Handlers(create: create, focusSearch: focusSearch, reload: reload)
    }

    init(copying other: LAAMacSectionCommands, handlers: Handlers) {
        self.newTitle = other.newTitle
        self.newShortcut = other.newShortcut
        self.newModifiers = other.newModifiers
        self.canCreate = other.canCreate
        self.canSearch = other.canSearch
        self.canReload = other.canReload
        self.handlers = handlers
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.newTitle == rhs.newTitle
            && lhs.newShortcut == rhs.newShortcut
            && lhs.newModifiers == rhs.newModifiers
            && lhs.canCreate == rhs.canCreate
            && lhs.canSearch == rhs.canSearch
            && lhs.canReload == rhs.canReload
            && lhs.handlers === rhs.handlers
    }
}

private struct LAAMacSectionCommandsKey: FocusedValueKey {
    typealias Value = LAAMacSectionCommands
}

extension FocusedValues {
    var laaMacSectionCommands: LAAMacSectionCommands? {
        get { self[LAAMacSectionCommandsKey.self] }
        set { self[LAAMacSectionCommandsKey.self] = newValue }
    }
}

private struct LAAMacModalPresentedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while a Mac shell-level modal (Quick Search or Usage) covers the
    /// active section, so background section/pane menu commands yield to it.
    var laaMacModalPresented: Bool {
        get { self[LAAMacModalPresentedKey.self] }
        set { self[LAAMacModalPresentedKey.self] = newValue }
    }
}

#if targetEnvironment(macCatalyst)
/// Publishes `LAAMacSectionCommands` with a stable handler box so SwiftUI's
/// `focusedSceneValue` only invalidates the Mac menu bar when titles,
/// shortcuts or enabled flags actually change (BUS-596).
private struct LAAMacSectionCommandsModifier: ViewModifier {
    let commands: LAAMacSectionCommands
    @State private var handlers = LAAMacSectionCommands.Handlers()

    func body(content: Content) -> some View {
        handlers.create = commands.handlers.create
        handlers.focusSearch = commands.handlers.focusSearch
        handlers.reload = commands.handlers.reload
        return content.focusedSceneValue(
            \.laaMacSectionCommands,
            LAAMacSectionCommands(copying: commands, handlers: handlers)
        )
    }
}

private struct LAAMacSectionCommandsWriter: View {
    let commands: LAAMacSectionCommands
    let enabled: Bool
    @Environment(\.laaMacModalPresented) private var modalPresented

    var body: some View {
        if enabled && !modalPresented {
            Color.clear
                .frame(width: 0, height: 0)
                .modifier(LAAMacSectionCommandsModifier(commands: commands))
                .accessibilityHidden(true)
        }
    }
}
#endif

extension View {
    /// Offers this section's menu commands to the window's menu bar. Scene
    /// scope, not focus scope: the list keeps its own keyboard focus, and the
    /// menu still knows what the column can do. Mac only: the Mac shows one
    /// section at a time, but the phone keeps every tab alive, and several
    /// tabs writing the one scene value redrew each other without end.
    @ViewBuilder
    func laaMacSectionCommands(_ commands: LAAMacSectionCommands, enabled: Bool = true) -> some View {
        #if targetEnvironment(macCatalyst)
        // Publish from a zero-sized background sibling so toggling `enabled`
        // (e.g. switching Astrantia between Atelier/Works and Drive, or
        // opening a sheet) removes the `focusedSceneValue` writer cleanly
        // without changing `self`'s structural identity or overwriting a
        // child publisher with `nil`.
        background {
            LAAMacSectionCommandsWriter(commands: commands, enabled: enabled)
        }
        #else
        self
        #endif
    }
}

extension LAACopy {
    /// The File menu's new item when the section names nothing else.
    static let macNewChat = "New Chat"

    // MARK: Empty detail columns

    // One line each, in the reader's language: the rules keep operation
    // labels English and say what is missing in Japanese.
    static let macNoChatTitle = "会話を選んでください。"
    static let macNoSessionTitle = "セッションを選んでください。"
    static let macNoProjectTitle = "プロジェクトを選んでください。"
    static let macNoEventTitle = "予定を選んでください。"

    // MARK: List states

    static let macNoSessions = "セッションはまだありません。"
    static let macNoArchivedSessions = "アーカイブしたセッションはありません。"
    static let macNoProjects = "プロジェクトはまだありません。"
    static let macNoArchivedProjects = "アーカイブしたプロジェクトはありません。"
    static let macNoEvents = "この期間に予定はありません。"
    static let macSessionsUnreadable = "セッションを読み取れません。"
    static let macProjectsUnreadable = "プロジェクトを読み取れません。"
    static let macListUnreadable = "一覧を読み取れません。"
    static let macScheduleUnknown = "日程不明"
}
#endif
