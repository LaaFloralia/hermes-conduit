//
//  V2ConversationScreen.swift
//  Conduit
//
//  The open conversation, pushed over Chats (or Bots for a bot's chat) with
//  the tab bar hidden. The same ChatView and GroupChatView the drawer shell
//  showed; only the header changes: Back replaces the drawer button, and a
//  child session (a call's job, a chat's call) gets a gold link back to the
//  conversation it came from.
//

import SwiftUI
import LAAKit

private struct V2ComposerRestsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// V2's conversation: the composer rests as a slim bar beside the voice
    /// button and expands while it is in use.
    var v2ComposerRests: Bool {
        get { self[V2ComposerRestsKey.self] }
        set { self[V2ComposerRestsKey.self] = newValue }
    }
}

/// Whether a resting composer has expanded, so the voice button beside it
/// can step aside.
struct V2ComposerExpandedKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// Whether someone is typing in a resting composer (it has focus), so the
/// minimised call bar steps aside for the keyboard. Only typing hides it:
/// a running turn or a notice also expands the composer, and hiding the bar
/// then left a call started from the chat with no way back (#695).
struct V2ComposerTypingKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct V2ConversationScreen: View {
    @EnvironmentObject private var appState: AppState
    #if LAA_BUILD
    @EnvironmentObject private var employeeCalls: LAAEmployeeCallCoordinator
    @ObservedObject private var laaGroups = LAAGroupsStore.shared
    @EnvironmentObject private var laaBridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.laaDesktop) private var laaDesktop
    private var usesLAAChatBack: Bool { shell.isRootCovered && !shell.isSplit && !laaDesktop }
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.v2Shell) private var shell
    @State private var composerExpanded = false
    @AppStorage(V2ChatListPreference.key) private var chatListBeside = V2ChatListPreference.defaultValue
    @AppStorage(ChatVoiceButtonAction.key) private var appChatVoiceButton = ChatVoiceButtonAction.defaultValue.rawValue
    /// A voice message recorded while the big button is held keeps the
    /// button under the finger, though the composer opens beside it.
    @ObservedObject private var voiceMessages = VoiceMessageRecorder.shared

    private var hidesVoiceButton: Bool { composerExpanded && !voiceMessages.isHeld }
    @State private var chatTitlePendingRename: SessionSummary?
    @State private var chatTitlePendingDeletion: SessionSummary?
    @State private var confirmsRoomDisband = false
    @State private var choosesRoomPicture: GroupRoomPictureRequest?
    /// The open chat's ids while its Artifacts sheet shows.
    @State private var artifactSessionIDs: ArtifactSheetIDs?
    /// Artifacts beside the chat, on a window wide enough for both.
    @AppStorage(ChatSidePanel.key) private var sidePanelOpen = false
    @State private var sidePanelTab: ArtifactsTab = .made
    /// The chat's ids when the panel opened.
    @State private var sidePanelIDs: [String] = []
    @State private var screenWidth: CGFloat = 0

    private var fitsSidePanel: Bool { ChatSidePanel.fits(width: screenWidth) }
    private var showsSidePanel: Bool {
        sidePanelOpen && fitsSidePanel && appState.activeRoomSurface == nil
    }

    private var parent: SessionSummary? {
        guard appState.activeRoomSurface == nil,
              let session = appState.activeChatSessionSummary else { return nil }
        return appState.nestingParent(of: session)
    }

    @ViewBuilder private var conversation: some View {
        if appState.activeRoomSurface != nil {
            // Keyed by room: another room starts with its own draft.
#if LAA_BUILD
            GroupChatView(screenWidth: screenWidth, menu: AnyView(conversationMenu))
                .id(appState.activeRoomSurface?.room.roomID)
                .environment(\.v2ComposerRests, true)
#else
            GroupChatView()
                .id(appState.activeRoomSurface?.room.roomID)
                .environment(\.v2ComposerRests, true)
#endif
        } else {
            ChatView(ownsConversationBackground: false)
                .environment(\.v2ComposerRests, true)
#if LAA_BUILD
                .v2ChatHeader {
                    LAAEmployeeConversationHeader(screenWidth: screenWidth, menu: AnyView(conversationMenu))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, needsHeaderGap ? LAASpace.s8 : 0)
                }
#endif
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            chatColumn
                #if LAA_BUILD
                .environment(\.laaChatTurn, LAAChatWorking.turn(in: appState, groups: laaGroups, headerCalls: employeeCalls))
                #endif
            if showsSidePanel {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 1)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                ChatSidePanel(sessionIDs: sidePanelIDs, tab: $sidePanelTab) {
                    sidePanelOpen = false
                }
                .frame(width: ChatSidePanel.width)
                .transition(.move(edge: .trailing))
            }
        }
        .animation(ConduitMotion.ease(reduceMotion: reduceMotion), value: showsSidePanel)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { screenWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in screenWidth = width }
            }
        }
        // A file path tapped in a reply: the Folder tab beside the chat, or
        // in the chat's Artifacts sheet on a phone. The tab takes the path.
        .onChange(of: appState.workspaceReveal?.id) { _, id in
            guard id != nil, appState.activeRoomSurface == nil else { return }
            openArtifacts(tab: .folder)
        }
        .onAppear { sidePanelIDs = appState.activeChatArtifactSessionIDs }
        .onChange(of: appState.activeSessionId) { _, _ in
            sidePanelIDs = appState.activeChatArtifactSessionIDs
        }
#if !LAA_BUILD
        .modifier(V2FadingBarBackdrop())
#endif
        .onPreferenceChange(V2ComposerExpandedKey.self) { expanded in
            composerExpanded = expanded
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar { toolbarItems }
#if LAA_BUILD
        .laaHidesTabBar()
        .modifier(LAAInCallBarModifier())
        .navigationBarBackButtonHidden(usesLAAChatBack)
        // Hiding the system Back for LAA's also turns off the edge swipe;
        // the chat keeps it (owner, 2026-11-12).
        .laaEdgeSwipeBack(usesLAAChatBack)
#endif
        .laaConversationFeatures()
        .sheet(item: $artifactSessionIDs) { sheet in
            ChatArtifactsSheet(sessionIDs: sheet.ids, tab: sheet.tab) { artifactSessionIDs?.tab = $0 }
                .environmentObject(appState)
        }
        .modifier(ConversationDialogs(
            chatTitlePendingRename: $chatTitlePendingRename,
            chatTitlePendingDeletion: $chatTitlePendingDeletion,
            confirmsRoomDisband: $confirmsRoomDisband,
            choosesRoomPicture: $choosesRoomPicture
        ))
    }

    /// The chat's ⋯ › Artifacts, or a tapped file path: beside the chat
    /// when the window has room, else the sheet.
    private func openArtifacts(tab: ArtifactsTab) {
        let ids = appState.activeChatArtifactSessionIDs
        if fitsSidePanel {
            sidePanelIDs = ids
            sidePanelTab = tab
            sidePanelOpen = true
        } else if artifactSessionIDs?.tab != tab || tab == .made {
            // An open sheet on the other tab comes back on this one, where
            // its Folder takes the tapped path.
            artifactSessionIDs = ArtifactSheetIDs(ids: ids, tab: tab)
        }
    }

#if LAA_BUILD
    private var needsHeaderGap: Bool {
        !appState.isConnected || appState.isBusy
            || LAAConversationHeaderLayout.separateRow(compact: dynamicTypeSize.isAccessibilitySize, desktop: laaDesktop)
    }
#endif

    private var chatColumn: some View {
        ZStack {
            // A Bot Chat glows in its bot's color, as its working line does;
            // a group room keeps the profile in use.
            V2Backdrop(glowProfile: appState.activeRoomSurface == nil ? appState.conversationIdentityProfile : nil)
            conversation
                .overlay(alignment: .bottomTrailing) {
#if !LAA_BUILD
                    if appState.activeRoomSurface == nil {
                        // Beside the resting composer; it slides aside,
                        // shrinks and fades while the composer is expanded.
                        composerVoiceButton
                            .scaleEffect(hidesVoiceButton && !reduceMotion ? 0.4 : 1)
                            .offset(x: hidesVoiceButton && !reduceMotion ? 30 : 0)
                            .opacity(hidesVoiceButton ? 0 : 1)
                            .allowsHitTesting(!hidesVoiceButton)
                            .accessibilityHidden(hidesVoiceButton)
                            .padding(.trailing, 16)
                            .padding(.bottom, 12)
                            .animation(ConduitMotion.ease(reduceMotion: reduceMotion), value: hidesVoiceButton)
                    }
#endif
                }
                // On a wide window the transcript, the composer and the
                // voice button beside it keep to a readable column that
                // widens with the window, its text a size or more larger as
                // it does; the backdrop still fills it.
                .readableChatColumn()
#if LAA_BUILD
                // Keep the photo continuous behind the navigation bar, the
                // employee header and the scrolling transcript. GroupChatView
                // already owns its own full-height canvas and room key.
                .laaConversationBackground(enabled: appState.activeRoomSurface == nil)
#endif
        }
    }

    @ViewBuilder private var composerVoiceButton: some View {
        #if LAA_BUILD
        V2VoiceButton(context: .conversation, isHidden: hidesVoiceButton,
                      employeeCall: employeeComposerCall, employeeCallReason: employeeComposerCallReason)
        #else
        V2VoiceButton(context: .conversation, isHidden: hidesVoiceButton)
        #endif
    }

    #if LAA_BUILD
    private var employeeComposerCall: (() -> Void)? {
        // A group calls through its header's callee picker, never the chat's agent here.
        guard LAAStaff(profile: appState.conversationIdentityProfile) != nil, appState.laaActiveGroup == nil else { return nil }
        return { _ = employeeCalls.startEmployeeConversation(appState) }
    }

    private var employeeComposerCallReason: String? {
        guard employeeComposerCall != nil else { return nil }
        return LAAEmployeeCallAvailability.reason(appState: appState, bridge: laaBridge.status, calls: employeeCalls)
    }
    #endif

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
#if LAA_BUILD
        if usesLAAChatBack { LAABackToolbar(action: { dismiss() }) }
#endif
        // Beside the list on a wide window there is no Back: this
        // closes the chat, as Back does on a phone, and the column goes
        // back to offering a new one.
        if shell.isSplit {
            #if LAA_BUILD
            LAAChromeToolbarItem(placement: .topBarLeading) {
                LAACloseButton {
                    Haptics.light()
                    appState.showSidebar = true
                }
                .accessibilityIdentifier("conversation.close")
                .keyboardShortcut(.cancelAction)
            }
            #else
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Haptics.light()
                    appState.showSidebar = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 40, height: 40)
                        .modifier(V2PreGlassToolbarControl())
                }
                .accessibilityLabel(AppLocalization.string("Close"))
                .accessibilityIdentifier("conversation.close")
                // Escape closes the chat beside the list, as it does a sheet.
                .keyboardShortcut(.cancelAction)
            }
            #endif
        }
        // A window wide enough for two columns: hide the list for the
        // whole width, or bring it back beside the chat (#1164).
        if shell.canSplit {
            #if LAA_BUILD
            LAAChromeToolbarItem(placement: .topBarLeading) {
                LAAChromeIconButton(
                    systemName: "sidebar.left",
                    label: shell.isSplit ? AppLocalization.string("Hide chat list") : AppLocalization.string("Show chat list"),
                    identifier: "conversation.chatListToggle",
                    tint: LAAColor.secondaryText
                ) {
                    Haptics.light()
                    chatListBeside.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(!shell.isTabActive)
            }
            #else
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Haptics.light()
                    chatListBeside.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 40, height: 40)
                        .modifier(V2PreGlassToolbarControl())
                }
                // iPadOS's own sidebar shortcut. A tab kept behind the
                // selected one still holds its chat, and a shortcut
                // ignores opacity and hit testing: only the shown tab's.
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(!shell.isTabActive)
                .accessibilityLabel(shell.isSplit ? AppLocalization.string("Hide chat list") : AppLocalization.string("Show chat list"))
                .accessibilityIdentifier("conversation.chatListToggle")
            }
            #endif
        }
        // Session-only controls: an open room owns the title and actions.
        if appState.activeRoomSurface == nil {
#if LAA_BUILD
            LAAEmployeeChatToolbar()
#else
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    ChatTitleControl(
                        onRename: { chatTitlePendingRename = $0 },
                        onDelete: { chatTitlePendingDeletion = $0 },
                        compact: parent != nil
                    )
                    if let parent {
                        Button {
                            Haptics.light()
                            appState.requestOpenSession(parent.id)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.turn.left.up")
                                    .font(.caption.weight(.bold))
                                Text(parent.title)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Color.conduitAccent)
                            .frame(minHeight: 18)
                        }
                        .buttonStyle(.plain)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .accessibilityLabel(AppLocalization.string("From \(parent.title)"))
                        .accessibilityHint(AppLocalization.string("Opens the conversation this one came from"))
                    }
                    V2ConnectionLine()
                }
                .animation(ConduitMotion.ease(reduceMotion: reduceMotion), value: appState.isConnected)
                .animation(ConduitMotion.ease(reduceMotion: reduceMotion), value: appState.isRecoveringConnection)
                .animation(ConduitMotion.ease(reduceMotion: reduceMotion), value: appState.hidesBriefReconnect)
            }
#endif
        }
        // The big button does something else: a live call stays one
        // tap away up here.
#if !LAA_BUILD
        if appState.activeRoomSurface == nil,
           ChatVoiceButtonAction.resolved(profile: appState.chatVoiceButtonOverride, app: appChatVoiceButton) != .liveCall {
            ToolbarItem(placement: .topBarTrailing) {
                V2VoiceButton(context: .conversation, style: .toolbar)
            }
        }
#endif
#if LAA_BUILD
        // The LAA chat and room put the menu beside their call button.
#else
        ToolbarItem(placement: .topBarTrailing) { conversationMenu }
#endif
        // Artifacts beside the chat, on a window with room for both.
        if fitsSidePanel, appState.activeRoomSurface == nil {
            #if LAA_BUILD
            LAAChromeToolbarItem(placement: .topBarTrailing) {
                LAAChromeIconButton(
                    systemName: "sidebar.right",
                    label: sidePanelOpen ? AppLocalization.string("Hide artifacts") : AppLocalization.string("Show artifacts"),
                    identifier: "conversation.sidePanelToggle",
                    tint: sidePanelOpen ? LAAColor.link : LAAColor.secondaryText
                ) {
                    Haptics.light()
                    if sidePanelOpen {
                        sidePanelOpen = false
                    } else {
                        openArtifacts(tab: sidePanelTab)
                    }
                }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(!shell.isTabActive)
            }
            #else
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.light()
                    if sidePanelOpen {
                        sidePanelOpen = false
                    } else {
                        openArtifacts(tab: sidePanelTab)
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(sidePanelOpen ? Color.conduitAccent : Color.primary)
                        .frame(width: 40, height: 40)
                        .modifier(V2PreGlassToolbarControl())
                }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(!shell.isTabActive)
                .accessibilityLabel(sidePanelOpen ? AppLocalization.string("Hide artifacts") : AppLocalization.string("Show artifacts"))
                .accessibilityIdentifier("conversation.sidePanelToggle")
            }
            #endif
        }
    }

    private var conversationMenu: some View {
        V2ConversationMenu(
            onRename: { chatTitlePendingRename = $0 },
            onDelete: { chatTitlePendingDeletion = $0 },
            onDisbandRoom: { confirmsRoomDisband = true },
            onChooseRoomPicture: { choosesRoomPicture = $0 },
            onArtifacts: { openArtifacts(tab: .made) }
        )
    }
}

/// The conversation's rename sheet, delete alert, room picture picker and
/// disband confirmation.
private struct ConversationDialogs: ViewModifier {
    @EnvironmentObject private var appState: AppState
    @Binding var chatTitlePendingRename: SessionSummary?
    @Binding var chatTitlePendingDeletion: SessionSummary?
    @Binding var confirmsRoomDisband: Bool
    @Binding var choosesRoomPicture: GroupRoomPictureRequest?

    func body(content: Content) -> some View {
        content
            .sheet(item: $chatTitlePendingRename) { session in
                RenameSheet.conversation(session) { title in
                    Task { await appState.renameSession(session, to: title) }
                }
            }
            .alert("Delete conversation?", isPresented: Binding(
                get: { chatTitlePendingDeletion != nil },
                set: { if !$0 { chatTitlePendingDeletion = nil } }
            )) {
                Button("Delete", role: .destructive) {
                    guard let session = chatTitlePendingDeletion else { return }
                    chatTitlePendingDeletion = nil
                    Task { await appState.deleteSession(session) }
                }
                Button("Cancel", role: .cancel) { chatTitlePendingDeletion = nil }
            } message: {
                Text("This permanently deletes the conversation and cannot be undone.")
            }
            // On the screen, not the menu: a dialog raised as a menu closes
            // may never show.
            .modifier(GroupRoomPicturePicker(request: $choosesRoomPicture))
            .confirmationDialog(
                AppLocalization.string("Disband this group chat?"),
                isPresented: $confirmsRoomDisband,
                titleVisibility: .visible
            ) {
                Button(AppLocalization.string("Disband"), role: .destructive) {
                    Task { await appState.disbandActiveRoom() }
                }
                Button(AppLocalization.string("Cancel"), role: .cancel) {}
            } message: {
                Text(AppLocalization.string(
                    "The room, its history, and every member's session end permanently. This cannot be undone."
                ))
            }
    }
}

/// Artifacts beside the chat on a wide window (#1389): the chat's own
/// files and its Folder, as the ⋯ › Artifacts sheet shows them on a phone.
struct ChatSidePanel: View {
    static let key = "chatSidePanelOpen"
    static let width: CGFloat = 340

    /// Whether a window this wide keeps a readable chat beside the panel.
    static func fits(width: CGFloat) -> Bool {
        width >= V2SplitLayout.minimumChatWidth + Self.width + 1
    }

    @EnvironmentObject private var appState: AppState
    let sessionIDs: [String]
    @Binding var tab: ArtifactsTab
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Artifacts")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                #if LAA_BUILD
                LAAChromeIconButton(icon: .close, label: AppLocalization.string("Hide artifacts")) {
                    Haptics.light()
                    onClose()
                }
                #else
                Button {
                    Haptics.light()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLocalization.string("Hide artifacts"))
                #endif
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.top, 8)
            ChatArtifactsContent(sessionIDs: sessionIDs, tab: $tab, inPanel: true) { item in
                appState.showArtifactInChat(item, chatIsOpen: true)
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }
}

#if LAA_BUILD
extension View {
    func v2ChatHeader<Header: View>(@ViewBuilder header: () -> Header) -> some View {
        modifier(V2ChatHeaderLayout(header: header()))
    }
}

private extension EnvironmentValues {
    @Entry var chatHeaderOverlap: CGFloat = 0
}

/// A safe-area inset offsets the rows but leaves the scroll view's hit
/// region behind Retry. Keep its viewport below the real header and let
/// just the drawing extend upward. Measurement affects only the fade.
private struct V2ChatHeaderLayout<Header: View>: ViewModifier {
    let header: Header
    @State private var overlap: CGFloat = 0

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { overlap = $0 }
                .background { V2ChatHeaderBlur() }
                .zIndex(1)
            content.environment(\.chatHeaderOverlap, overlap)
        }
    }
}

/// A clear edge at both ends keeps the wallpaper visible above the
/// title, with no solid material fallback when transparency is reduced.
private struct V2ChatHeaderBlur: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency

    var body: some View {
        if !reduceTransparency && !forceReduceTransparency {
            Rectangle().fill(.thinMaterial)
                .mask {
                    // laa-design:allow gradient Alpha mask only: soften rows behind the title, never paint a bar.
                    LinearGradient(colors: [.clear, .primary.opacity(0.85), .primary.opacity(0.7), .clear],
                                   startPoint: .top, endPoint: .bottom)
                }
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Fade only the scrolling surface, never the wallpaper or the controls.
/// The native scroll edge can tint the photo.
struct V2ChatTranscriptEdge: ViewModifier {
    @Environment(\.chatHeaderOverlap) private var overlap

    @ViewBuilder private func scrolling(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }

    func body(content: Content) -> some View {
        scrolling(content)
            .scrollClipDisabled(overlap > 0)
            .contentShape(.interaction, Rectangle())
            // Expand only the mask's canvas, not the layout or hit area.
            .padding(.top, overlap)
            .mask {
                VStack(spacing: 0) {
                    // laa-design:allow gradient The transcript alpha follows the measured header, not the wallpaper.
                    LinearGradient(colors: [.clear, .primary.opacity(0.18), .primary],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: overlap)
                    Rectangle()
                }
            }
            .padding(.top, -overlap)
    }
}
#endif

/// Before iOS 26, a fading material behind the navigation bar, so the
/// transcript fades out under the header instead of ending at a line.
/// iOS 26 gets its soft scroll edge on the transcript itself (ChatView).
private struct V2FadingBarBackdrop: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.overlay(alignment: .top) {
                // Zero height at the top of the content: ignoring the safe
                // area grows it up over exactly the navigation bar.
                V2ScrollEdgeBackground()
                    .frame(height: 0)
            }
        }
    }
}

/// Shown under the title only while the gateway isn't connected, so the
/// header stays quiet when all is well. Coming back to the app, a
/// reconnect gets a few seconds to land before it shows (#296).
private struct V2ConnectionLine: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if !appState.isConnected, !appState.hidesBriefReconnect {
            let connecting = appState.isRecoveringConnection
            HStack(spacing: 4) {
                Image(systemName: connecting ? "arrow.triangle.2.circlepath" : "wifi.slash")
                    .font(.caption.weight(.bold))
                Text(connecting ? AppLocalization.string("Reconnecting…") : AppLocalization.string("Disconnected"))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .laaPhotoSupportingText()
            .foregroundStyle(connecting ? ChatCardInk.waiting : ChatCardInk.failed)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .transition(.opacity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(connecting ? AppLocalization.string("Reconnecting…") : AppLocalization.string("Disconnected"))
        }
    }
}

/// The header's one trailing control: refresh and the conversation's own
/// actions, with the gateway's state as a dot on the button and its
/// diagnostics one item away.
private struct V2ConversationMenu: View {
    @ObservedObject var appLanguage = AppLanguageStore.shared
    @EnvironmentObject private var appState: AppState
#if LAA_BUILD
    @Environment(\.laaDismissConversationInfo) private var dismissInfo
    @State private var confirmsDisband = false
    @State private var pictureRequest: GroupRoomPictureRequest?
#endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onRename: (SessionSummary) -> Void
    let onDelete: (SessionSummary) -> Void
    let onDisbandRoom: () -> Void
    let onChooseRoomPicture: (GroupRoomPictureRequest) -> Void
    let onArtifacts: () -> Void

    private var statusColor: Color {
        if appState.isConnected { return .green }
        return appState.isRecoveringConnection ? .orange : .red
    }

    private var statusWord: String {
        if appState.isConnected { return AppLocalization.string("Connected") }
        return appState.isRecoveringConnection ? AppLocalization.string("Reconnecting…") : AppLocalization.string("Disconnected")
    }

    var body: some View {
#if LAA_BUILD
        Form {
            Section {
                LAAConversationMenuItems()
                NavigationLink(String("会話内を検索")) { LAAConversationSearchView() }
            }
            if appState.activeRoomSurface != nil {
                Section { GroupRoomActionItems(onDisband: { confirmsDisband = true }, onChoosePicture: { pictureRequest = $0 }) }
            } else {
                Section {
                    Button(String("新しい会話")) { dismissInfo(); appState.startNewChat() }.disabled(!appState.canTapNewChat)
                    NavigationLink(String("これまでの会話")) { LAAConversationHistoryView() }
                    NavigationLink(String("モデル")) { ModelPickerView() }
                    Button(String("会話を更新")) { Task { await appState.refreshActiveSession() } }.disabled(!appState.isConnected)
                }
            }
            Section(String("接続")) {
                Text(verbatim: appState.isConnected ? "接続済み" : "Macに接続できません")
                NavigationLink(String("接続の状態")) { GatewayDiagnosticsSheet() }
            }
        }
        .modifier(GroupRoomPicturePicker(request: $pictureRequest))
        .confirmationDialog(String("このグループを解散しますか？"), isPresented: $confirmsDisband, titleVisibility: .visible) {
            Button(String("解散"), role: .destructive) {
                dismissInfo()
                Task { await appState.disbandActiveRoom() }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(verbatim: "グループと会話の履歴が削除されます。この操作は取り消せません。")
        }
#else
        Menu {
            #if LAA_BUILD
            LAAConversationMenuItems()
            #endif
            if appState.activeRoomSurface != nil {
                GroupRoomActionItems(onDisband: onDisbandRoom, onChoosePicture: onChooseRoomPicture)
            } else {
                Button {
                    Task { await appState.refreshActiveSession() }
                } label: {
                    Label(AppLocalization.string("Refresh conversation"), systemImage: "arrow.clockwise")
                }
                // A New Chat on its way has nothing to refresh yet.
                .disabled(!appState.isConnected || appState.isChatRefreshing || appState.showsPendingNewChat)
                Button(action: onArtifacts) {
                    Label(AppLocalization.string("Artifacts"), systemImage: "square.grid.2x2")
                }
                // A saved copy has no host to ask.
                .disabled(appState.activeChatArtifactSessionIDs.isEmpty)
                if let session = appState.activeChatSessionSummary {
                    Section {
                        SessionActionMenuItems(
                            session: session,
                            onRename: { onRename(session) },
                            onDelete: { onDelete(session) }
                        )
                    }
                }
            }
            Section(statusWord) {
                Button {
                    // The sheet loads its diagnostics as it opens.
                    appState.showGatewaySheet = true
                } label: {
                    Label(AppLocalization.string("Gateway"), systemImage: "antenna.radiowaves.left.and.right")
                }
            }
        } label: {
            // The two glyphs crossfade in one fixed frame, so the dot stays put.
            ZStack {
                // Mounted only while refreshing, so a hidden spinner never runs.
                if appState.isChatRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .transition(.opacity)
                }
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .opacity(appState.isChatRefreshing ? 0 : 1)
            }
            .animation(ConduitMotion.ease(reduceMotion: reduceMotion), value: appState.isChatRefreshing)
            .accessibilityHidden(true)
            .frame(width: 40, height: 40)
            .overlay(alignment: .topTrailing) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                    .offset(x: -8, y: 8)
                    .accessibilityHidden(true)
            }
            .modifier(V2PreGlassToolbarControl())
        }
        .menuIndicator(.hidden)
        .accessibilityLabel(AppLocalization.string("Conversation options"))
        .accessibilityValue(statusWord)
        .accessibilityIdentifier("conversation.menu")
#endif
    }
}

/// iOS 26 draws toolbar items on its own glass; earlier versions get the
/// app's glass circle so the control still reads as a button.
private struct V2PreGlassToolbarControl: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.laaToolbarGlass()
        } else {
            content.conduitGlassControl(cornerRadius: 20, tint: .conduitAccent.opacity(0.10))
        }
    }
}

/// The ids a chat's Artifacts sheet reads, as a sheet item.
private struct ArtifactSheetIDs: Identifiable {
    let id = UUID()
    let ids: [String]
    var tab: ArtifactsTab = .made
}
