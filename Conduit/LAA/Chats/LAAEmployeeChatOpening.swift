#if LAA_BUILD
import LAAKit
import SwiftUI

extension AppState {
    func laaCancelOpeningEmployeeChat() { laaDismissEmployeeChatPreview() }
}

struct LAAConversationRoute: View {
    @EnvironmentObject private var appState: AppState
    @State private var composingProfile: String?
    var body: some View {
        Group {
            if let profile = appState.laaOpeningEmployeeChat ?? composingProfile {
                LAAEmployeeChatOpeningView(profile: profile, preview: appState.laaEmployeeChatPreview,
                    compositionChanged: { composingProfile = $0 ? profile : nil })
                    .id(profile)
            } else { V2ConversationScreen() }
        }.laaHidesTabBar()
    }
}

/// Never adopts the previous employee's live identity or pending send.
struct LAAEmployeeChatOpeningView: View {
    let profile: String
    @ObservedObject var preview: LAAEmployeeChatPreview
    var compositionChanged: (Bool) -> Void = { _ in }
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ChatTypography.inputPreferenceKey) private var inputTextSizeRaw = ChatTypography.defaultInputSize.rawValue
    @State private var draft = ""
    @State private var focused = false
    @State private var composing = false
    @State private var retainedMessages: [ChatMessage] = []
    /// The draft key the field reads and writes. It follows `draftKey` only
    /// when that moves no one's draft (`bind`), so each key keeps its own.
    @State private var savedKey: ComposerDraftKey?
    /// `savedKey`'s whole stored draft when the field took it up.
    @State private var boundDraft = ComposerDraft.empty
    @State private var connectingFired: LAAConnectionWait.Key?
    @State private var connectingStalled: LAAConnectionWait.Key?
    @State private var retries = 0
    @State private var rowDisclosure = ChatRowDisclosure()
    private var name: String { LAAStaff(profile: profile)?.name ?? "AI社員" }
    /// Exactly the rows the transcript below draws: the avatar shows when
    /// there are none, never a blank body (D-25).
    private var messages: [ChatMessage] {
        LAAEmployeeChatPreview.renderable(preview.presentation?.displayedMessages ?? retainedMessages)
    }
    private var openingBackgroundKey: LAABackgroundKey? {
        guard let workspace = preview.workspace, workspace.profile == profile,
              let session = preview.queueTargetSessionID, !session.isEmpty,
              session != ComposerDraftKey.newConversationSessionID else { return nil }
        return LAABackgroundKey(dashboard: workspace.dashboardID, profile: profile,
                                conversation: session, surface: .chat)
    }
    private var draftKey: ComposerDraftKey? {
        guard let workspace = preview.workspace else { return nil }
        return ComposerDraftKey(profile: profile,
            sessionID: preview.queueTargetSessionID ?? ComposerDraftKey.newConversationSessionID,
            dashboardID: workspace.dashboardID)
    }
    /// Still opening this employee's own route (AppState decides: a failure,
    /// a route kept up only for a composition, a preview cleared or for
    /// someone else, an inactive scene, no network and a sign-in wait are
    /// not a wait; D-15).
    private var isWaiting: Bool {
        guard let workspace = preview.workspace, workspace.profile == profile else { return false }
        return appState.laaIsEmployeeChatWaiting(for: workspace)
    }
    /// The 0.5 s and 10 s waits start over for another dashboard, employee
    /// or Retry.
    private var connectingScope: String {
        "\(preview.workspace?.dashboardID.uuidString ?? "")|\(profile)|\(retries)"
    }
    private var phase: LAAConnectionWait.Phase {
        LAAConnectionWait.phase(isWaiting ? LAAConnectionWait.connecting : "", scope: connectingScope,
                                fired: connectingFired, stalled: connectingStalled,
                                reason: appState.laaConnectionStallReason)
    }
    private var isStalled: Bool {
        if case .stalled = phase { return true }
        return false
    }
    private var status: String {
        if appState.laaEmployeeOpenAwaitsReconnect { return appState.laaConnectionStallReason }
        return preview.failure == nil ? connectingWords : "Macに接続できません"
    }
    /// Only an open that ended and won't resume by itself. A slow one ends
    /// with its lease (30 s); one the connection dropped under resumes.
    private var offersRetry: Bool {
        preview.failure != nil && !appState.laaEmployeeOpenAwaitsReconnect
    }
    private var connectingWords: String { LAAConnectionWait.text(phase) }
    /// The capsules before the live chat: the last confirmed model and
    /// effort by their clean names, else 確認中… while it opens and 未確認 with
    /// the reason once it stalled or failed; never a bare 不明 (D-25).
    private var runtimeDisplay: LAAChatRuntimeDisplay.Value {
        let last = preview.workspace.flatMap { LAAChatRuntimeCache.last(dashboardID: $0.dashboardID, profile: profile) }
        let wait: LAAChatRuntimeDisplay.Wait = preview.failure != nil
            ? .unavailable(preview.failure ?? LAAConnectionWait.slowMac)
            : isStalled ? .unavailable(appState.laaConnectionStallReason) : .checking
        return LAAChatRuntimeDisplay.resolve(live: LAAChatRuntime.Shown(model: nil, provider: nil, effort: nil),
                                             lastConfirmed: last, wait: wait)
    }
    /// Only the field's own key may send, and only text: the target is the
    /// key's chat, and a quote or attachment the preview can't show stays put.
    private var canQueue: Bool {
        appState.laaOpeningEmployeeChat == profile && preview.queueTargetSessionID != nil
            && savedKey != nil && savedKey == draftKey
            && boundDraft.attachments.isEmpty && boundDraft.replyReference == nil
            && preview.canQueue(draft, isComposing: composing)
    }
    private func queueSend() -> Bool {
        guard canQueue, let key = savedKey,
              appState.laaQueueEmployeeOpeningSend(draft, draftKey: key) else { return false }
        draft = ""
        LAASendEffect.trigger(reduceMotion: reduceMotion)
        return true
    }
    private var previewComposer: some View {
        var field = ReturnKeyTextEditor(text: $draft, isFocused: $focused,
            accessibilityLabel: LAACopy.chatMessage, accessibilityIdentifier: "laa.chats.preview.composer",
            maxLines: 8, inputTextSize: ChatTypography.inputSize(rawValue: inputTextSizeRaw),
            canSubmitFromReturn: canQueue, onSubmitFromReturn: queueSend)
        field.onCompositionChanged = { value in
            composing = value
            handoffIfReady()
        }
        return field.frame(minHeight: 22).background(alignment: .topLeading) {
            if draft.isEmpty { Text(verbatim: LAACopy.chatMessage).foregroundStyle(LAAColor.secondaryText).allowsHitTesting(false) }
        }
    }
    private var activeGroup: LAAGroup? {
        if let active = appState.laaActiveGroup { return active }
        if let sessionIDs = preview.presentation?.chatSessionIDs,
           let matched = LAAGroupsStore.shared.group(forSessionIDs: sessionIDs) {
            return matched
        }
        if let queuedID = preview.queueTargetSessionID,
           let matched = LAAGroupsStore.shared.group(forSessionIDs: [queuedID]) {
            return matched
        }
        return nil
    }
    /// Never borrow the still-active chat's showcase while a different
    /// employee opens. Resolve only the destination, including offline copies.
    private var openingAllStaff: LAAGroup? {
        guard profile == LAAGroup.monet else { return nil }
        let store = LAAGroupsStore.shared
        let target: LAAGroup?
        if let queued = preview.queueTargetSessionID {
            target = store.group(forSessionIDs: [queued])
        } else if let ids = preview.presentation?.chatSessionIDs {
            target = store.group(forSessionIDs: ids)
        } else {
            target = nil
        }
        return target?.isAllStaff == true ? target : nil
    }
    private var previewTargets: [ChatMessageScrollTarget] {
        var cache = ChatMessageScrollTargetCache()
        cache.update(for: messages)
        return cache.targets
    }
    var body: some View {
        let group = activeGroup
        let showcase = openingAllStaff
        let isGroupChat = group != nil
        let groupMain = group?.main
        let targets = previewTargets
        VStack(spacing: 0) {
            ScrollView {
            LazyVStack(spacing: LAATranscriptMetrics.rowGap) {
                if messages.isEmpty, showcase == nil {
                    VStack(spacing: LAASpace.s8) {
                        StaffAvatarView(profile: profile, name: name, size: 132)
                        Text(verbatim: name).font(LAAType.employeeName).laaWallpaperText(.name)
                    }.padding(.top, LAASpace.s96)
                }
                ForEach(targets) { target in
                    let message = target.message
                    let continues = LAASenderRun.continues(
                        target,
                        in: targets,
                        inGroup: isGroupChat,
                        groupMain: groupMain
                    )
                    // The live conversation's own rows (LAATranscript), so the
                    // preview hands over to it without a jump.
                    Group {
                        if message.role == .user {
                            let displayed = LAAGroupChatMentions.presenting(message, group: group)
                            LAATranscriptOwnerTurn(continues: continues, timestamp: message.timestamp) {
                                // Use exactly the live disclosure, including image-only and voice rows.
                                UserMessageContent(message: displayed, gatewayResolver: appState.gatewayMediaResolver,
                                                   sizeCategory: sizeCategory, chatTextSize: LAAReadingStyle.reading(.default))
                            }.laaChatColumn(.trailing)
                        } else if message.role == .assistant || message.role == .partial {
                            let author = LAASender.author(
                                speaker: message.laaSpeaker,
                                speakerInvalid: message.laaSpeakerInvalid,
                                sourceKind: message.laaSourceKind,
                                conversation: profile,
                                identity: ConversationAgentIdentity.workspace(name: name, photoURL: nil),
                                inGroup: isGroupChat,
                                groupMain: groupMain
                            )
                            LAATranscriptAgentTurn(
                                name: author.name,
                                continues: continues,
                                role: author.role,
                                sourceKind: author.sourceKind,
                                timestamp: message.timestamp,
                                avatarSize: LAATranscriptMetrics.speakerAvatar
                            ) {
                                LAATranscriptAvatar(author: author, size: LAATranscriptMetrics.speakerAvatar)
                            } content: {
                                switch LAAChatDigest.presentation(for: message) {
                                case .plain:
                                    MarkdownText(source: message.content).laaChatProse()
                                case .card(let digest):
                                    LAAChatDigestCard(messageID: message.id, model: digest)
                                case .proseWithEmbeddedCard(let prose, let digest):
                                    VStack(alignment: .leading, spacing: LAAChatDigestCard.embeddedSpacing) {
                                        MarkdownText(source: prose).laaChatProse()
                                        LAAChatDigestCard(messageID: message.id, model: digest)
                                    }
                                }
                            }.laaChatColumn(.leading)
                        }
                    }
                    .laaChatDaySection(
                        date: MessageTimestampFormatter.date(from: message.timestamp),
                        previous: LAAChatDay.previousDate(before: target.order, in: targets)
                    )
                }
                if let pending = preview.queuedSend {
                    PendingComposerSendBubble(pending: pending)
                }
            }.padding(.horizontal, LAASpace.s16 + LAASpace.s4).padding(.top, LAASpace.s16).padding(.bottom, LAASpace.s12)
            }.defaultScrollAnchor(.bottom)
                .onChange(of: preview.queuedSend?.id) { old, new in
                    if old != nil, new == nil, let savedKey { adoptStoredDraft(savedKey) }
                    bind(to: draftKey)
                }
            // The live chat's typography, so the hand-over keeps every line.
            .environment(\.chatRowDisclosure, rowDisclosure)
            .environment(\.chatTextSize, LAAReadingStyle.reading(ChatTextAppearance(size: ChatTypography.stored(),
                style: ChatTypography.resolveStyle(rawValue: UserDefaults.standard.string(forKey: ChatTypography.fontStylePreferenceKey)))))
        }
            // The same heading, in the same place and size as the connected
            // conversation's, so nothing moves when it takes over.
            .v2EdgeBar(.top) {
                Group {
                    if let showcase {
                        LAAGroupHeader(group: showcase, status: status, compact: dynamicTypeSize.isAccessibilitySize)
                    } else {
                        LAAEmployeeHeader(profile: profile, name: name, status: status,
                                          compact: dynamicTypeSize.isAccessibilitySize)
                    }
                }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .padding(.top, -(showcase == nil ? LAAConversationHeaderLayout.controlHeight : LAAConversationHeaderLayout.topOverlap))
                    #if DEBUG
                    .background { LAAConnectionWaitTestHook(words: preview.failure == nil ? connectingWords : "",
                        identifier: "laa.chats.opening.connecting") }
                    #endif
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: LAASpacing.x2) {
                    if offersRetry {
                        // Keeps the copy on screen and any queued message,
                        // which still goes once (D-15 begin()).
                        Button {
                            retries &+= 1
                            appState.laaRetryEmployeeChat()
                        } label: {
                            Label { Text(verbatim: LAAConnectionWait.retry) } icon: { LAASymbol("arrow.clockwise") }
                        }.laaPhotoSupportingText().accessibilityIdentifier("laa.chats.preview.retry")
                    }
                    previewComposer
                        .padding(.horizontal, LAASpace.s16).padding(.vertical, LAASpace.s12)
                        .laaComposerGlass(in: LAAComposerShape.field, interactive: false)
                        .accessibilityIdentifier("laa.chats.preview.composer")
                    HStack(spacing: LAASpacing.x2) {
                        let runtime = runtimeDisplay
                        LAAModelEffortPickers(harness: .hermes,
                            model: runtime.model, provider: runtime.provider, effort: runtime.effort,
                            current: runtime.current,
                            identifier: "laa.chats.preview.runtime", modelHint: "接続後に変更できます", effortHint: "接続後に変更できます",
                            placeholder: runtime.placeholder,
                            menuKey: [profile, runtime.model ?? "", runtime.provider ?? "", runtime.effort ?? "",
                                      runtime.reason ?? "", runtime.placeholder ?? ""].joined(separator: "\u{1E}")) {
                            if let reason = runtime.reason { LAAMenuReason(text: reason) }
                            LAAMenuReason(text: "接続後にモデルを変更できます")
                        } effortMenu: {
                            if let reason = runtime.reason { LAAMenuReason(text: reason) }
                            LAAMenuReason(text: "接続後に推論の強さを変更できます")
                        }
                        Spacer(minLength: 0)
                        LAAGlassActionButton(systemImage: "arrow.up", label: LAACopy.chatSend, role: .send,
                                             enabled: canQueue, identifier: "laa.chats.preview.send") {
                            _ = queueSend()
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.vertical, 8)
            }
            .laaConversationBackground(opening: openingBackgroundKey)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                // Keep the route mounted through connection completion until
                // its draft is saved, including an active Japanese composition.
                // Guard against laaOpeningEmployeeChat having already cleared
                // before onAppear ran so composingProfile cannot wedge mounted.
                if appState.laaOpeningEmployeeChat != nil || composing {
                    compositionChanged(true)
                }
                retainedMessages = preview.presentation?.displayedMessages ?? []
                handoffIfReady()
            }
            .laaConnectionWait(isWaiting ? LAAConnectionWait.connecting : "", scope: connectingScope, fired: $connectingFired,
                               stalled: $connectingStalled)
            .onChange(of: appState.laaOpeningEmployeeChat, initial: true) { _, _ in handoffIfReady() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused, composing {
                    composing = false
                    handoffIfReady()
                }
            }
            .onChange(of: preview.presentation?.displayedMessages) { _, value in
                if let value { retainedMessages = value }
            }
            .task(id: draftKey) {
                bind(to: draftKey)
                // Queueable from here: the field has its chat's key (D-25).
                if draftKey != nil, preview.queueTargetSessionID != nil { preview.noteComposerEditable() }
            }
            .onChange(of: draft) { _, value in
                if let savedKey { saveDraft(to: savedKey) }
                if value.isEmpty { bind(to: draftKey) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("laa.chats.opening")
    }
    /// Every keystroke is already saved under the field's own key, so the
    /// live chat finds it there; nothing is copied into another chat's key.
    private func handoffIfReady() {
        guard appState.laaOpeningEmployeeChat == nil, !composing else { return }
        compositionChanged(false)
    }

    /// Follows the preview's key (a cached chat arriving late, a dashboard)
    /// without moving anyone's draft. Untouched text stays where it was and
    /// the field shows the new key's own. Edited text keeps its own key,
    /// which cannot send to the other chat (`canQueue`), and the live chat
    /// takes over with each draft in its own place.
    private func bind(to key: ComposerDraftKey?) {
        guard let key, key != savedKey, preview.queuedSend == nil else { return }
        var stored = appState.composerDraftStore.draft(for: key)
        if !stored.text.isEmpty, stored.attachments.isEmpty, stored.replyReference == nil,
           LAAUnknownDelivery.alreadySentInCachedTranscript(stored.text, messages: messages) {
            _ = appState.composerDraftStore.removeDraft(for: key)
            stored = .empty
        }
        if !draft.isEmpty, draft != boundDraft.text {
            if savedKey != nil { return }
            // Typed before any key: it may only start an empty one.
            guard stored.isEmpty else { return }
            savedKey = key
            boundDraft = .empty
            saveDraft(to: key)
            return
        }
        savedKey = key
        boundDraft = stored
        if draft != stored.text { draft = stored.text }
    }

    /// A reservation on the field's key ended (edited, released, sent). The
    /// store holds the result, merged with what was typed meanwhile, so the
    /// field takes it rather than saving its own older words over it. Only
    /// an empty result leaves the field's words, which are then the copy.
    private func adoptStoredDraft(_ key: ComposerDraftKey) {
        let stored = appState.composerDraftStore.draft(for: key)
        boundDraft = stored
        if stored.text.isEmpty {
            if !draft.isEmpty { saveDraft(to: key) }
        } else if draft != stored.text {
            draft = stored.text
        }
    }

    private func saveDraft(to key: ComposerDraftKey) {
        var value = appState.composerDraftStore.draft(for: key)
        value.text = draft
        _ = appState.composerDraftStore.save(value, for: key)
    }
}
#endif
