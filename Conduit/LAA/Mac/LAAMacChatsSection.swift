#if LAA_BUILD && targetEnvironment(macCatalyst)
import SwiftUI

/// Chats on the Mac: the phone's list in the left column, the open
/// conversation beside it. Selecting a row switches the detail column; it
/// never pushes a screen, so Back and the tab bar stay out of the way.
struct LAAMacChatsSection: View {
    @EnvironmentObject private var appState: AppState
    @Binding var conversationShown: Bool
    /// The conversation column holds keyboard focus when it opens, so Escape
    /// returns to the list before a click has landed anywhere in it.
    @FocusState private var conversationFocused: Bool
    @FocusState private var projectFocused: Bool
    @State private var projectID: UUID?
    @State private var restoreProjectFocus: UUID?

    private var requiresLogin: Bool { LAAMacLogin.isRequired(appState) }

    private var hasConversation: Bool {
        appState.activeRoomSurface != nil || appState.activeSessionId != nil
    }

    /// The highlighted row: a group by the conversation open (it is one of
    /// Monet's), a room by its id, a person by the profile whose 1:1 is open.
    private var selection: LAAChatsListSelection {
        if let projectID, appState.laaOpeningEmployeeChat == nil {
            return LAAChatsListSelection(projectID: projectID)
        }
        let openChat = conversationShown && appState.activeRoomSurface == nil
        let group = openChat && appState.laaOpeningEmployeeChat == nil ? appState.laaActiveGroup : nil
        return LAAChatsListSelection(
            profile: appState.laaOpeningEmployeeChat ?? (openChat && group == nil
                ? appState.conversationIdentityProfile : nil),
            roomID: conversationShown ? appState.activeRoomSurface?.room.roomID : nil,
            groupID: group?.id
        )
    }

    var body: some View {
        #if DEBUG
        if Self.showsFixture { fixtureSplit } else { content }
        #else
        content
        #endif
    }

    @ViewBuilder private var content: some View {
        if requiresLogin {
            // Sign-in, where the phone's Chats tab shows it: a card at a
            // readable width in the middle of the window, not stretched
            // across it. The other sections keep their own screens.
            // The phone's sign-in draws its own backdrop and centres its own
            // form, so it fills the column rather than sitting in a frame:
            // framed, the backdrop showed as a floating rectangle with a hard
            // edge and the form left a wide empty margin beside it.
            // The bar's edge and colour match the other sections, so no
            // lighter band sits above the form.
            LoginView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.horizontalSizeClass, .compact)
                .background(LAAColor.background.ignoresSafeArea())
                .modifier(LAAMacFlatTopEdge())
        } else {
            split
        }
    }

    #if DEBUG
    /// `-LAA_MAC_CHAT_FIXTURE` (with the background fixture's arguments):
    /// the fixture's conversation in the detail column beside an empty list,
    /// so a window at any size can be photographed without a Bridge.
    static var showsFixture: Bool { ProcessInfo.processInfo.arguments.contains("-LAA_MAC_CHAT_FIXTURE") }
    @State private var fixtureDetail: String?

    private var fixtureSplit: some View {
        LAAMacListDetail(listWidth: LAADesktopMetrics.listIdealWidth) {
            if LAALabCaptureFixture.enabled {
                LAAChatsFixtureView(onOpenDetail: { fixtureDetail = $0 })
                    .environment(\.horizontalSizeClass, .compact)
            } else {
                LAAColor.background
            }
        } detail: {
            if let fixtureDetail {
                NavigationStack {
                    Text(verbatim: fixtureDetail).accessibilityIdentifier("laa.chats.fixture.selection")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button { self.fixtureDetail = nil } label: { Text(verbatim: "Done") }
                                    .accessibilityIdentifier("laa.chats.fixture.done")
                            }
                        }
                }
            } else {
                fixtureConversation
            }
        }
    }

    private var fixtureConversation: some View {
        LAABackgroundUITestFixtureScreen()
                .environment(\.v2Shell, V2ShellContext(values: .init(isTabActive: true, isRootCovered: false, isSplit: true)))
                .environment(\.horizontalSizeClass, .compact)
                .modifier(LAAMacFlatTopEdge())
                .laaStaffAmbientPanel(LAAStaffAmbientInputs(appState))
    }
    #endif

    private var split: some View {
        LAAMacListDetail(listWidth: LAADesktopMetrics.listIdealWidth) {
            LAAChatsView(appState: appState, selection: selection, onOpenProject: openProject,
                         onOpenConversation: { projectID = nil }, restoreProjectFocus: restoreProjectFocus)
                // The list polls only while it is the shown tab, exactly as
                // the phone's Chats tab does.
                .environment(\.v2Shell, V2ShellContext(values: .init(isTabActive: true, isRootCovered: false)))
                .environment(\.horizontalSizeClass, .compact)
        } detail: {
            detail
        }
        .onChange(of: appState.activeSessionId) { _, id in
            guard id != nil else { return }
            projectID = nil
            conversationShown = true
        }
        .onChange(of: appState.activeRoomSurface?.room.roomID) { _, id in
            guard id != nil else { return }
            projectID = nil
            conversationShown = true
        }
        .onChange(of: appState.laaOpeningEmployeeChat) { _, opening in
            if opening != nil { projectID = nil }
        }
        // A tapped employee answers at once in the detail column; the chat
        // underneath stays covered (not counted as seen) until the switch
        // lands and the launch uncovers it.
        .onChange(of: appState.laaOpeningEmployeeChat, initial: true) { _, opening in
            if opening != nil, !appState.showSidebar { appState.showSidebar = true }
        }
        .onChange(of: appState.showSidebar) { _, covered in
            if covered {
                conversationShown = false
            } else if !conversationShown, hasConversation {
                conversationShown = true
            }
        }
        .onChange(of: conversationShown, initial: true) { _, shown in
            // Covered means streaming rows needn't redraw and the chat isn't
            // counted as seen (AppState.showSidebar), as on the phone.
            if appState.showSidebar == shown { appState.showSidebar = !shown }
        }
        // Leaving a room ends its screen, as popping it does on the phone.
        .onChange(of: conversationShown) { _, shown in
            guard !shown, appState.activeRoomSurface != nil else { return }
            let epoch = appState.groupRoomEpoch
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                guard !conversationShown, appState.activeRoomSurface != nil else { return }
                if appState.groupRoomEpoch == epoch {
                    appState.closeGroupRoom()
                } else if !appState.isVoiceCallScreenPresented {
                    conversationShown = true
                }
            }
        }
    }

    private func openProject(_ id: UUID) {
        restoreProjectFocus = nil
        projectID = id
        conversationShown = false
        appState.showSidebar = true
    }

    private func closeProject(_ id: UUID) {
        guard projectID == id else { return }
        projectID = nil
        restoreProjectFocus = id
    }

    @ViewBuilder
    private var detail: some View {
        if let opening = appState.laaOpeningEmployeeChat {
            LAAEmployeeChatOpeningView(profile: opening, preview: appState.laaEmployeeChatPreview)
                .modifier(LAAMacFlatTopEdge())
        } else {
            conversationDetail
        }
    }

    @ViewBuilder
    private var conversationDetail: some View {
        switch LAAMacChatDetail.resolve(shown: conversationShown, hasConversation: hasConversation, projectID: projectID) {
        case .project(let id):
            NavigationStack {
                LAAChatProjectDetail(store: LAAChatProjectStore.shared, id: id,
                                     runtime: HermesChatProjectRuntime { [weak appState] in appState?.client },
                                     appState: appState, onClose: { closeProject(id) })
                    .id(id)
            }
            .modifier(LAAMacFlatTopEdge())
            .environment(\.horizontalSizeClass, .compact)
            .focusable()
            .focusEffectDisabled()
            .focused($projectFocused)
            .task(id: id) { projectFocused = true }
            .onKeyPress(.escape) {
                closeProject(id)
                return .handled
            }
        case .conversation:
            V2ConversationScreen()
                // Beside the list: no Back, and its close button returns the
                // column to the list (V2ConversationScreen's split branch).
                .environment(\.v2Shell, V2ShellContext(
                    values: .init(isTabActive: true, isRootCovered: false, isSplit: true)
                ))
                // The whole column, as beside the list on an iPad: the
                // screen keeps its transcript and composer to the chat's
                // readable column (readableChatColumn), which widens with
                // the window, while its backdrop and bar fill the column.
                .environment(\.horizontalSizeClass, .compact)
                .modifier(LAAMacFlatTopEdge())
                .accessibilityIdentifier("laa.mac.conversation")
                .laaStaffAmbientPanel(LAAStaffAmbientInputs(appState))
                // Escape returns to the list from anywhere in the column. The
                // column takes focus as it appears, and the handler sits on it
                // so the composer's keys reach it too; it is the only handler,
                // so the key never fires twice. The focus is for keys only:
                // its system halo drew a filled, outlined panel over the
                // transcript that read as a bubble around every reply.
                .focusable()
                .focusEffectDisabled()
                .focused($conversationFocused)
                .onAppear { conversationFocused = true }
                .onKeyPress(.escape) {
                    appState.showSidebar = true
                    return .handled
                }
        case .empty:
            LAAMacEmptyDetail(symbol: "bubble.left.and.bubble.right",
                              title: LAACopy.macNoChatTitle)
                .accessibilityIdentifier("laa.mac.chats.empty")
        }
    }
}

/// What the Chat section's detail column shows. A conversation is there only
/// when one is open and the list hasn't been returned to: the same rule the
/// phone's pushed screen follows, stated once so it can be tested.
enum LAAMacChatDetail: Equatable {
    case conversation
    case project(UUID)
    case empty

    static func resolve(shown: Bool, hasConversation: Bool, projectID: UUID? = nil) -> LAAMacChatDetail {
        if let projectID { return .project(projectID) }
        return shown && hasConversation ? .conversation : .empty
    }
}

/// The Mac shows sign-in in the Chat section, where the phone's Chats tab
/// shows it, instead of covering the whole window.
@MainActor
enum LAAMacLogin {
    static func isRequired(_ appState: AppState) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CONDUIT_UITEST"] == "1" {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-LAA_UI_TEST_FORCE_LOGIN") { return true }
            if arguments.contains("-LAA_UI_TEST_CHATS"), LAAMacWindow.snapshotPath != nil { return false }
        }
        #endif
        return appState.showLogin || (appState.connection == nil && appState.offlineChatPresentation == nil)
    }
}

#endif
