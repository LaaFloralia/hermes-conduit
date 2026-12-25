//
//  GroupRoomComposer.swift
//  Conduit
//
//  A group chat room's composer: the chat composer's card, attach menu and
//  dictation, without what only a session has (model, context ring, voice,
//  slash commands). It sends through `groups.send`; files go up through the
//  host's plugin first, since a room has no session to stage them in.
//

import AVFoundation
#if LAA_BUILD
import LAAKit
#endif
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct GroupRoomComposer: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
#if LAA_BUILD
    @Environment(\.laaForceReduceMotion) private var laaForceReduceMotion
    @Environment(\.laaBubble) private var bubble
    @Environment(\.laaInsideChatPlate) private var insidePlate
    @Namespace private var glassNamespace
#endif
    let members: [GroupMember]

    @State private var draft = ""
    @State private var draftRevision: UInt64 = 0
    /// A whole room message quoted with the next one (its Quote button).
    @State private var replyReference: ComposerReplyReference?
    /// The bots picked in the "To" row, by tag, in the order picked. The
    /// next message is addressed to them; none picked, it goes to every bot.
    @State private var recipients: [String] = []
    @Environment(\.groupMemberTints) private var tints
    @State private var attachments: [Attachment] = []
    @State private var isFocused = false
    @State private var isUploading = false
    @State private var isRegisteringSend = false
    /// The upload in flight, cancelled when the composer goes away.
    @State private var uploadTask: Task<Void, Never>?
    @State private var composerError: String?
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showDocumentPicker = false
    @State private var showCamera = false
    @State private var isShowingFullEditor = false
    @StateObject private var dictation = ComposerDictationService()
    @ObservedObject private var dictationClips = DictationClipInbox.shared
    /// The draft as it was when dictation began; dictated text goes after it.
    @State private var dictationPrefix = ""
    /// The draft as dictation last wrote it, to tell its writes from typing.
    @State private var dictatedDraft: String?
    @AppStorage(AttachmentSizeLimit.preferenceKey) private var attachmentLimitMegabytes = AttachmentSizeLimit.defaultMegabytes
    @AppStorage(ChatTypography.inputPreferenceKey) private var inputTextSizeRaw = ChatTypography.defaultInputSize.rawValue

    private let controlSize = ComposerShared.controlSize

    private var surface: AppState.GroupRoomSurface? { appState.activeRoomSurface }

    private var hasText: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the room takes a message at all right now.
    private var roomAccepts: Bool {
        !appState.activeRoomSendInFlight
            && !isRegisteringSend
            && !appState.composerDraftStore.persistenceFailed
            // An ambiguous-outcome pending message owns the composer: retry
            // it explicitly (same event id) or it stays visible — a NEW
            // message typed meanwhile would be silently swallowed.
            && appState.pendingRoomMessage == nil
            && unavailableRecipients.isEmpty
            && appState.groupCapabilities?.supports("groups.send") == true
            && surface?.room.isDisbanded == false
    }

    private var canSend: Bool {
        (hasText || !attachments.isEmpty) && roomAccepts && !isUploading
    }

    private func replaceDraft(_ value: String) {
        guard draft != value else { return }
        draftRevision &+= 1
        draft = value
    }

    /// A dictation's settle counts, so typing then ends it as in a chat.
    private var isDictationActive: Bool {
        dictation.isDictating || dictation.isCapturing || dictation.isStarting || dictation.isTranscribing
    }

    /// Send's place is dictation's Stop until its words are in, as in a
    /// chat (#1309), and the small mic steps aside meanwhile.
    private var dictationHoldsSendSlot: Bool {
        ComposerDictation.holdsSendSlot(isDictating: dictation.isDictating, isStarting: dictation.isStarting)
    }

    /// Resting, it is one slim bar: attach beside the field. Anything in
    /// progress opens the controls row under the field.
    private var rests: Bool {
        !isFocused && !hasText && attachments.isEmpty && !isDictationActive && !isUploading
            && composerError == nil && replyReference == nil && recipients.isEmpty
    }

    private var mentionCandidates: [MentionAutocomplete.Candidate] {
        guard isFocused, let query = MentionAutocomplete.activeQuery(in: draft) else { return [] }
        return MentionAutocomplete.filter(MentionAutocomplete.roomCandidates(members), query: query)
    }

    /// Solid, so the chat scrolling under the composer never shows
    /// through what is being typed.
    private var foundation: Color {
        colorScheme == .dark
            ? Color(red: 0.072, green: 0.080, blue: 0.106)
            : Color.white
    }

    private var stroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)
    }

    var body: some View {
        VStack(spacing: 0) {
            notices
            if !mentionCandidates.isEmpty {
                MentionSuggestionList(candidates: mentionCandidates) { candidate in
                    replaceDraft(MentionAutocomplete.completing(draft, with: candidate))
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .transition(rowTransition)
            }
            if !rests, !pickableMembers.isEmpty || !unavailableRecipients.isEmpty {
                recipientRow
                    .padding(.top, 8)
                    .transition(rowTransition)
            }
            if let replyReference {
                replyReferenceChip(replyReference)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
            }
            if !attachments.isEmpty {
                attachmentStrip
            }
#if LAA_BUILD
            VStack(spacing: 0) {
                // A chat's form (owner, 2026-11-12): the field, then + and
                // Send in 36 pt glass at the row's ends.
                field
                    .laaComposerPhotoInk()
                    .laaComposerGlass(in: LAAComposerShape.field, interactive: false)
                HStack(spacing: LAASpacing.x2) {
                    attachButton
                    Spacer(minLength: LAASpacing.x2)
                    sendSlot(size: ComposerShared.rowControlSize)
                }
                .padding(.top, LAASpacing.x2)
            }
            .laaComposerGlassGroup()
#else
            HStack(alignment: .bottom, spacing: 2) {
                if rests {
                    attachButton
                        .padding(.leading, 6)
                        .padding(.bottom, 6)
                        .transition(.opacity)
                }
                field
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
            .padding(.bottom, rests ? 6 : 0)
            if !rests {
                controlsRow
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
#endif
        }
#if !LAA_BUILD
        .laaComposerSurface(foundation)
#endif
        .laaComposerGlassScope()
#if !LAA_BUILD
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(stroke, lineWidth: 1)
        }
#endif
        .animation(rowMotion, value: rests)
        .animation(rowMotion, value: mentionCandidates.isEmpty)
        // Send and the mic give way to dictation's Stop, and come back.
        .animation(ConduitMotion.ease(reduceMotion: reduceMotion), value: dictationHoldsSendSlot)
#if LAA_BUILD
        .padding(.horizontal, 20)
        .padding(.top, LAASpacing.x2)
        .padding(.bottom, LAASpacing.x2)
#else
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
#endif
        // The view is keyed by room, so appear/change bracket exactly one
        // room: the draft and its files come back on reopen and are kept
        // as they change.
        .onAppear {
            replaceDraft(appState.activeRoomDraft())
            attachments = appState.activeRoomAttachments()
            let metadata = appState.activeRoomComposerMetadata()
            replyReference = metadata.replyReference
            recipients = metadata.roomRecipients ?? []
            applyQuoteRequest(appState.roomQuoteRequest)
            applyRecipientRequest(appState.roomRecipientRequest)
        }
        .onChange(of: appState.roomQuoteRequest) { _, request in
            applyQuoteRequest(request)
        }
        .onChange(of: appState.roomDropRequest) { _, request in
            guard let request, appState.consumeRoomDropRequest(request.id) else { return }
            importDroppedFiles(request.providers)
        }
        // A dictation Retry added words to this room's kept draft, which
        // tracks the field as it changes: show it. Reading the kept draft
        // keeps both of two Retries that land in the same update.
        .onChange(of: appState.roomDraftAppend) { _, append in
            guard let append, let surface,
                  append.dashboardID == surface.dashboardID, append.roomID == surface.room.roomID else { return }
            replaceDraft(appState.activeRoomDraft())
        }
        .onChange(of: appState.roomRecipientRequest) { _, request in
            applyRecipientRequest(request)
        }
        .onChange(of: replyReference) { _, reply in
            appState.saveActiveRoomReplyReference(reply)
        }
        .onChange(of: recipients) { _, picked in
            appState.saveActiveRoomRecipients(picked)
        }
        .onChange(of: draft) { _, text in
            appState.saveActiveRoomDraft(text)
            composerError = nil
            // Typing ends a dictation; the words so far stay.
            if ComposerDictation.isTyping(text, dictationWrote: dictatedDraft), isDictationActive {
                dictatedDraft = nil
                dictation.yieldToTyping()
            }
        }
        .onChange(of: attachments) { _, files in
            appState.saveActiveRoomAttachments(files)
        }
        .onChange(of: appState.isVoiceInUse) { _, inUse in
            // Voice took the microphone: dictation steps aside.
            if inUse { dictation.cancel() }
        }
        .onDisappear {
            // A send whose files were still going up stops here; they stay
            // in the room's draft for the next visit.
            dictation.cancel()
            uploadTask?.cancel()
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $photoItems,
            maxSelectionCount: ComposerBar.photoPickerSelectionLimit,
            selectionBehavior: .ordered,
            matching: .any(of: [.images, .videos])
        )
        .conduitOutOfProcessAccentTint()
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            importPhotos(items)
        }
        .fileImporter(
            isPresented: $showDocumentPicker,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true
        ) { result in
            importDocuments(result)
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraCapture { image in
                importCapturedPhoto(image)
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $isShowingFullEditor) {
            ComposerFullEditor(
                text: $draft,
                placeholder: messagePlaceholder,
                programmaticRevision: draftRevision,
                fieldIdentifier: "room.composer.fullEditor.field",
                enabled: true,
                onUserEdit: { _ in },
                onCollapse: { isShowingFullEditor = false },
                canSubmitFromReturn: canSubmitFromReturn,
                onSubmitFromReturn: { submitFromReturnKey() },
                onDropFiles: surface?.room.isDisbanded == false ? { providers in importDroppedFiles(providers) } : nil,
                attachments: {
                    // A drop on the editor that left files out says so here,
                    // not only behind the sheet.
                    if let composerError, !composerError.isEmpty {
                        Label(composerError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                    }
                    if let unavailableRecipientNotice {
                        Label(unavailableRecipientNotice, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                    }
                    if !attachments.isEmpty { attachmentStrip }
                },
                dictateButton: {
#if !LAA_BUILD
                    if !dictationHoldsSendSlot { dictateButton }
#endif
                },
                actionButton: { sendSlot(identifier: "room.composer.fullEditor.dictation.stop") }
            )
            .preferredColorScheme(appState.themePreference.colorScheme)
            .environmentObject(appState)
        }
    }

    // MARK: - Pieces

    @ViewBuilder
    private var notices: some View {
        if appState.composerDraftStore.persistenceFailed {
            notice(LAAChatLabels.text("Could not save your draft. Keep the app open and try again."), color: .red)
        }
        if let unavailableRecipientNotice {
            notice(unavailableRecipientNotice, color: .red)
        }
        if appState.activeRoomSendInFlight, appState.pendingRoomMessage == nil {
            // A poll can show the message delivered before the send's own
            // answer returns; Send stays off until it does.
            notice(LAAChatLabels.text("Sending…"), color: .secondary)
        }
        if isUploading {
            notice(LAAChatLabels.text("Uploading files…"), color: .secondary)
        }
        if appState.pendingRoomMessage != nil, !appState.activeRoomSendInFlight {
            #if LAA_BUILD
            notice("前のメッセージの送信結果が未確認です。グループから再送信してください。", color: .secondary)
            #else
            // The pending row owns the composer; say why Send is off
            // instead of leaving a silently disabled button.
            notice(LAAChatLabels.text(
                "Your previous message is still pending. Retry it from the room, or wait for it to deliver."), color: .secondary)
            #endif
        }
        UndeliveredDictationNotice(
            inbox: dictationClips,
            identity: dictationClipIdentity,
            delivering: appState.dictationClipsOnTheirWay,
            onRetry: retryDictationClip
        )
        // The session surface's error banner lives inside ChatView, which
        // this room surface replaces: room errors must render here.
        if let error = composerError ?? appState.shownErrorMessage, !error.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(error)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if error == ComposerBar.cameraAccessMessage {
                    Button(LAAChatLabels.text("Open Settings")) {
                        composerError = nil
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    }
                    .font(.caption.weight(.semibold))
                    // A 44 pt touch around one line of caption text.
                    .contentShape(Rectangle().inset(by: -14))
                }
            }
            .font(.caption)
            .foregroundStyle(.red)
            .padding(.horizontal, 14)
            .padding(.top, 10)
        }
    }

    /// At every height, as in a chat (owner, 2026-11-12).
    private var showsExpand: Bool { true }
    private var minimumFieldLines: Int {
#if LAA_BUILD
        1
#else
        3
#endif
    }
    private var messagePlaceholder: String {
#if LAA_BUILD
        surface?.room.policy != nil && surface?.room.chair != nil ? LAACopy.groupAgendaDraft : LAACopy.chatMessage
#else
        AppLocalization.string("Message the room")
#endif
    }

    private var maximumFieldLines: Int {
#if LAA_BUILD
        8
#else
        6
#endif
    }

    private func notice(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 10)
    }

    private var roomTextEditor: ReturnKeyTextEditor {
        let editor = ReturnKeyTextEditor(
            text: $draft,
            isFocused: $isFocused,
            accessibilityLabel: messagePlaceholder,
            accessibilityIdentifier: "room.composer.field",
            maxLines: maximumFieldLines,
            minLines: minimumFieldLines,
            inputTextSize: ChatTypography.inputSize(rawValue: inputTextSizeRaw),
            programmaticRevision: draftRevision,
            canSubmitFromReturn: canSubmitFromReturn,
            onSubmitFromReturn: { submitFromReturnKey() }
        )
        return editor
    }

    private var field: some View {
        roomTextEditor
            .background(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(messagePlaceholder)
#if LAA_BUILD
                        .foregroundStyle(LAAColor.secondaryText)
#else
                        .foregroundStyle(.tertiary)
#endif
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 12)
            // Clear of the expand button once it shows.
            .padding(.trailing, showsExpand ? 44 : 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                if showsExpand {
                    Button {
                        Haptics.selection()
                        isFocused = false
                        isShowingFullEditor = true
                    } label: {
                        #if LAA_BUILD
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .resizable()
                            .scaledToFit()
                            .fontWeight(.regular)
                            .foregroundStyle(LAAColor.secondaryText)
                            .frame(width: LAAIconSize.inline * LAAType.platformScale,
                                   height: LAAIconSize.inline * LAAType.platformScale)
                            .frame(width: LAAButtonMetrics.chromeIcon.hit, height: LAAButtonMetrics.chromeIcon.hit)
                            .contentShape(Rectangle())
                        #else
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                        #endif
                    }
                    .buttonStyle(.plain)
                    #if LAA_BUILD
                    .accessibilityLabel(Text(verbatim: LAACopy.chatExpandEditor))
                    #else
                    .accessibilityLabel(Text(LAAChatLabels.text("Expand editor")))
                    #endif
                    .transition(.opacity)
                }
            }
    }

    private var controlsRow: some View {
        HStack(spacing: 8) {
#if LAA_BUILD
            // As in a chat: no mic, and Send is Work's size at the row's
            // end (owner, 2026-11-09).
            Spacer(minLength: 0)
            sendSlot(size: ComposerShared.rowControlSize)
#else
            attachButton
            Spacer(minLength: 0)
            if !dictationHoldsSendSlot {
                dictateButton
            }
            sendSlot()
#endif
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    ComposerAttachmentChip(attachment: attachment, canRemove: !isUploading) {
                        attachments.removeAll { $0.id == attachment.id }
                        ComposerShared.discardStagedFile(attachment)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .frame(maxWidth: .infinity)
        .clipShape(Rectangle())
    }

    @ViewBuilder
    private var attachButton: some View {
        let canAttach = appState.canAttachRoomFiles
        Menu {
            if canAttach {
                if CameraCapture.isAvailable {
                    Button {
                        openCamera()
                    } label: {
                        Label(LAAChatLabels.text("Camera"), systemImage: "camera")
                    }
                }
                Button {
                    Haptics.selection()
                    showPhotoPicker = true
                } label: {
                    Label(LAAChatLabels.text("Photo Library"), systemImage: "photo")
                }
                Button {
                    Haptics.selection()
                    showDocumentPicker = true
                } label: {
                    Label(LAAChatLabels.text("Document"), systemImage: "doc")
                }
            } else {
                // Older plugins can't store a room's files; say what fixes it.
#if LAA_BUILD
                Text(verbatim: LAACopy.groupFilesUnavailable)
#else
                Text(LAAChatLabels.text("Update the Conduit plugin on your Hermes host to send files to group chats."))
#endif
            }
        } label: {
        #if LAA_BUILD
            // A chat's +: 36 pt glass that answers a 44 pt touch.
            LAAGlassActionFace(systemImage: "plus", role: .neutral, enabled: canAttach && !isUploading,
                               pressFeedback: true)
                .laaComposerPhotoInk()
        #else
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(canAttach ? Color.primary : Color.secondary)
                .frame(width: controlSize, height: controlSize)
                .contentShape(ComposerShared.controlHitShape)
        #endif
        }
        #if LAA_BUILD
        .accessibilityLabel(Text(verbatim: LAACopy.chatAttach))
        .accessibilityIdentifier("room.composer.attach")
        #else
        .accessibilityLabel(Text(LAAChatLabels.text("Attach")))
        #endif
        .disabled(isUploading)
#if LAA_BUILD
        .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(LAATactilePressButtonStyle()).fixedSize()
#else
        .conduitGlassControl(cornerRadius: controlSize / 2, tint: .conduitAccent.opacity(0.08))
#endif
        // The controls row is capped; touch and hold shows each control large.
        .accessibilityShowsLargeContentViewer {
            Label(LAAChatLabels.text("Attach"), systemImage: "plus")
        }
    }

    /// Tap to dictate into the draft, tap again to stop; the words are
    /// never sent on their own.
    private var dictateButton: some View {
        let canDictate = !appState.isVoiceInUse
        let isCapturing = dictation.isCapturing
        return Button {
            switch ComposerDictation.tap(
                isCapturing: dictation.isCapturing,
                isStarting: dictation.isStarting,
                canDictate: canDictate,
                isTranscribing: dictation.isTranscribing
            ) {
            case .start: beginDictation()
            case .stop: dictation.stop()
            case .cancelStart: dictation.cancel()
            case .nothing: break
            }
        } label: {
            LAAComposerMicGlyph(isCapturing: isCapturing, isActive: isDictationActive, canDictate: canDictate, reduceMotion: reduceMotion)
                .frame(width: ComposerShared.controlVisual, height: ComposerShared.controlVisual)
                .contentShape(ComposerShared.controlHitShape)
        }
        .buttonStyle(.plain)
        .disabled(!canDictate && !isDictationActive)
        .conduitGlassControl(
            cornerRadius: ComposerShared.controlVisual / 2,
            tint: isCapturing ? .red.opacity(0.16) : .primary.opacity(0.025),
            interactive: canDictate || isDictationActive
        )
        .frame(width: controlSize, height: controlSize)
        .accessibilityShowsLargeContentViewer {
            Label {
                dictateTitle(isCapturing: isCapturing)
            } icon: {
                LAASymbol(isCapturing ? "mic.fill" : "mic")
            }
        }
        .accessibilityLabel(dictateTitle(isCapturing: isCapturing))
        .accessibilityIdentifier("room.composer.dictate")
    }

    private func dictateTitle(isCapturing: Bool) -> Text {
        if isCapturing { return Text(LAAChatLabels.text("Stop dictation")) }
        if dictation.isStarting { return Text(LAAChatLabels.text("Cancel dictation")) }
        if dictation.isTranscribing { return Text(LAAChatLabels.text("Transcribing")) }
        return Text(LAAChatLabels.text("Dictate"))
    }

    @ViewBuilder
    private func sendSlot(identifier: String = "room.composer.dictation.stop",
                          size: CGFloat = ComposerShared.controlSize) -> some View {
#if LAA_BUILD
        if #available(iOS 26.0, *) {
            let still = reduceMotion || laaForceReduceMotion
            let glassID: String? = still ? nil : "room.composer.send"
            Group {
                if dictationHoldsSendSlot {
                    ComposerDictationStopButton(dictation: dictation, identifier: identifier)
                } else {
                    sendButton(size: size)
                }
            }
            .glassEffectID(glassID, in: glassNamespace)
            .glassEffectTransition(still ? .materialize : .matchedGeometry)
        } else if dictationHoldsSendSlot {
            ComposerDictationStopButton(dictation: dictation, identifier: identifier)
        } else {
            sendButton(size: size)
        }
#else
        if dictationHoldsSendSlot {
            ComposerDictationStopButton(dictation: dictation, identifier: identifier)
        } else {
            sendButton(size: size)
        }
#endif
    }

    private func sendButton(size: CGFloat) -> some View {
        Button {
            send()
        } label: {
#if LAA_BUILD
            // A chat's Send (LAAGlassActionButton's face): one colour before
            // and after typing (owner, 2026-11-12); it is only disabled.
            if isUploading {
                let metrics = LAAButtonMetrics.chromeIcon
                ProgressView().controlSize(.small)
                    .frame(width: metrics.visual, height: metrics.visual)
                    .laaInteractiveGlass(in: Circle(), interactive: false)
                    .frame(width: metrics.hit, height: metrics.hit)
            } else {
                LAAGlassActionFace(systemImage: "arrow.up", role: .send, enabled: canSend,
                                   pressFeedback: true)
                    .laaComposerPhotoInk()
            }
#else
            Group {
                if isUploading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            .foregroundStyle(canSend || isUploading ? Color.white : Color.secondary.opacity(0.48))
            .frame(width: size, height: size)
            .contentShape(ComposerShared.controlHitShape)
#endif
        }
#if LAA_BUILD
        .buttonStyle(LAATactilePressButtonStyle())
#endif
        .disabled(!canSend)
#if !LAA_BUILD
        .conduitGlassControl(
            cornerRadius: controlSize / 2,
            tint: canSend || isUploading ? Color.conduitAccent : Color.primary.opacity(0.025),
            prominent: canSend,
            interactive: canSend
        )
#endif
        .accessibilityShowsLargeContentViewer {
            Label(LAAChatLabels.text("Send"), systemImage: "arrow.up")
        }
#if LAA_BUILD
        .accessibilityLabel(Text(verbatim: LAACopy.chatSend))
#else
        .accessibilityLabel(Text(LAAChatLabels.text("Send")))
#endif
        .accessibilityIdentifier("room.composer.send")
    }

    // MARK: - Sending

    /// Return key sends (Settings > Chat > Keyboard), as in a chat: Return
    /// stands for Send, which is dictation's Stop while it runs.
    private var canSubmitFromReturn: Bool {
        canSend || dictationHoldsSendSlot
    }

    private func submitFromReturnKey() -> Bool {
        if dictationHoldsSendSlot {
            dictation.tapSlot()
            return true
        }
        guard canSend else { return false }
        send()
        return true
    }

    private func send() {
        guard canSend else { return }
        let typed = draft
        let reply = replyReference
        let picked = recipients
        // The picked bots' tags lead the user's own words, so they show in
        // the sent bubble too. Files sent alone still carry the tags, or
        // every bot would answer them.
        let addressed = GroupRoomRecipients.addressing(typed, to: picked, members: members)
        // The quoted message goes ahead of that; with nothing typed, the
        // chip waits for the next message.
        let quoted = reply.flatMap { reply in
            hasText ? GroupRoomReplyQuote.outboundText(quoting: reply.text, author: reply.authorName,
                                                       message: addressed, isOwnMessage: reply.isOwnMessage == true) : nil
        }
        let text = quoted ?? addressed
        let sendsReply = quoted != nil
        let sendsRecipients = !picked.isEmpty
        let files = attachments
        dictation.stop()
        Haptics.light()
#if LAA_BUILD
#if !targetEnvironment(macCatalyst)
        isFocused = false
#endif
        LAASendEffect.trigger(reduceMotion: reduceMotion)
#endif
        isShowingFullEditor = false
        if files.isEmpty {
            isRegisteringSend = true
            Task {
                defer { isRegisteringSend = false }
                let remainingText = !typed.isEmpty && draft.hasPrefix(typed)
                    ? String(draft.dropFirst(typed.count)).trimmingCharacters(in: .whitespacesAndNewlines) : draft
                let submitted = ComposerDraft(text: typed, attachments: [], replyReference: sendsReply ? reply : nil,
                                              roomRecipients: sendsRecipients ? picked : nil)
                let remaining = ComposerDraft(text: remainingText, attachments: attachments,
                                              replyReference: sendsReply && replyReference == reply ? nil : replyReference,
                                              roomRecipients: sendsRecipients && recipients == picked ? nil : recipients)
                _ = await appState.sendGroupRoomMessage(text, submittedDraft: submitted, remainingDraft: remaining) {
                    replaceDraft(remaining.text)
                    appState.saveActiveRoomDraft(remaining.text)
                    replyReference = remaining.replyReference
                    recipients = remaining.roomRecipients ?? []
                }
            }
            return
        }
        isUploading = true
        let roomID = surface?.room.roomID
        uploadTask = Task {
            defer { isUploading = false }
            let message: String
            do {
                message = try await appState.roomMessageText(text, attachments: files)
            } catch {
                // Left the room: the files stay in its draft.
                if Task.isCancelled { return }
                composerError = AppLocalization.string("Attachment failed: \(UserFacingError.message(for: error))")
                Haptics.error()
                restoreAfterDecline(reply: sendsReply ? reply : nil, recipients: sendsRecipients ? picked : [])
                return
            }
            // Left for another room while the files went up: they never go
            // to the room open now. The typed text and the files stay in
            // this room's draft.
            guard !Task.isCancelled, appState.activeRoomSurface?.room.roomID == roomID else { return }
            let remainingText = !typed.isEmpty && draft.hasPrefix(typed)
                ? String(draft.dropFirst(typed.count)).trimmingCharacters(in: .whitespacesAndNewlines) : draft
            let remainingFiles = attachments.filter { file in !files.contains { $0.id == file.id } }
            let submitted = ComposerDraft(text: typed, attachments: files, replyReference: sendsReply ? reply : nil,
                                          roomRecipients: sendsRecipients ? picked : nil)
            let remaining = ComposerDraft(text: remainingText, attachments: remainingFiles,
                                          replyReference: sendsReply && replyReference == reply ? nil : replyReference,
                                          roomRecipients: sendsRecipients && recipients == picked ? nil : recipients)
            let registered = await appState.sendGroupRoomMessage(message, submittedDraft: submitted, remainingDraft: remaining) {
                replaceDraft(remaining.text)
                attachments = remaining.attachments
                appState.saveActiveRoomDraft(remaining.text)
                appState.saveActiveRoomAttachments(remaining.attachments)
                replyReference = remaining.replyReference
                recipients = remaining.roomRecipients ?? []
            }
            if registered {
                files.forEach(ComposerShared.discardStagedFile)
            }
        }
    }

    // MARK: - Recipients

    private var pickableMembers: [GroupMember] { GroupRoomRecipients.pickable(members) }

    private var isGlass: Bool {
#if LAA_BUILD
        bubble == .glass && !insidePlate
#else
        false
#endif
    }

    private var recipientRowSpacing: CGFloat {
#if LAA_BUILD
        isGlass ? LAASpace.s8 : 6
#else
        6
#endif
    }

    private var recipientRowMinHeight: CGFloat? {
#if LAA_BUILD
        isGlass ? 44 : nil
#else
        nil
#endif
    }

    private var unavailableRecipients: [String] {
        GroupRoomRecipients.unavailable(recipients, members: members)
    }

    private var unavailableRecipientNotice: String? {
        guard !unavailableRecipients.isEmpty else { return nil }
        return LAAChatLabels.text("Unavailable") + ": " + unavailableRecipients.map { "@" + $0 }.joined(separator: ", ")
    }

    /// "To" and a chip per bot: tap to address the next message to it.
    private var recipientRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
#if LAA_BUILD
            if isGlass {
                LAAGlassClusterScope(spacing: 0) {
                    recipientRowContent
                }
            } else {
                recipientRowContent
            }
#else
            recipientRowContent
#endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LAAChatLabels.text("To"))
        .accessibilityHint(LAAChatLabels.text("Only the bots you pick answer. With none picked, every bot can answer."))
    }

    @ViewBuilder
    private var recipientRowContent: some View {
        HStack(spacing: recipientRowSpacing) {
            Text(LAAChatLabels.text("To"))
                .font(.caption.weight(.semibold))
#if LAA_BUILD
                .laaWallpaperText(.quiet)
#else
                .foregroundStyle(.secondary)
#endif
                .accessibilityHidden(true)
            ForEach(pickableMembers, id: \.identityKey) { member in
                recipientChip(member)
            }
            ForEach(unavailableRecipients, id: \.self) { handle in
                unavailableChip(handle)
            }
        }
        .frame(minHeight: recipientRowMinHeight)
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func unavailableChip(_ handle: String) -> some View {
        let button = Button {
            recipients.removeAll { $0.caseInsensitiveCompare(handle) == .orderedSame }
        } label: {
            Label {
                Text(verbatim: "@" + handle)
            } icon: {
                Image(systemName: "xmark.circle.fill")
            }
                .font(.caption.weight(.semibold))
#if LAA_BUILD
                .foregroundStyle(LAAColor.critical)
#else
                .foregroundStyle(.red)
#endif
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LAAChatLabels.text("Remove") + " @" + handle)
#if LAA_BUILD
        if isGlass {
            button.laaChatControlGlass(.metadata)
        } else {
            button
        }
#else
        button
#endif
    }

    @ViewBuilder
    private func recipientChip(_ member: GroupMember) -> some View {
        let handle = member.handle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = GroupRoomTurns.displayName(of: member)
        let picked = recipients.contains { $0.caseInsensitiveCompare(handle) == .orderedSame }
        let tint = tints[member.identityKey].map { Color(uiColor: $0.readableColor) } ?? Color.conduitAccent
        let button = Button {
            Haptics.selection()
            withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) {
                if picked {
                    recipients.removeAll { $0.caseInsensitiveCompare(handle) == .orderedSame }
                } else {
                    recipients.append(handle)
                }
            }
        } label: {
            recipientChipLabel(member: member, name: name, picked: picked, tint: tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier("room.composer.recipient.\(handle)")
#if LAA_BUILD
        if isGlass {
            button.laaChatControlGlass(picked ? .selected : .metadata)
        } else {
            button
        }
#else
        button
#endif
    }

    @ViewBuilder
    private func recipientChipLabel(member: GroupMember, name: String, picked: Bool, tint: Color) -> some View {
#if LAA_BUILD
        if isGlass {
            HStack(spacing: 6) {
                GroupMemberAvatar(member: member, name: name, size: 20)
                Text(name)
                    .font(.caption.weight(picked ? .semibold : .medium))
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
            }
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        } else {
            standardRecipientChipLabel(member: member, name: name, picked: picked, tint: tint)
        }
#else
        standardRecipientChipLabel(member: member, name: name, picked: picked, tint: tint)
#endif
    }

    private func standardRecipientChipLabel(member: GroupMember, name: String, picked: Bool, tint: Color) -> some View {
        HStack(spacing: 5) {
            GroupMemberAvatar(member: member, name: name, size: 20)
            Text(name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.leading, 3)
        .padding(.trailing, 10)
        .padding(.vertical, 3)
        .foregroundStyle(picked ? tint : Color.secondary)
        .background(
            Capsule().fill(picked ? tint.opacity(0.16) : Color.primary.opacity(0.05))
        )
        .overlay {
            Capsule().strokeBorder(picked ? tint.opacity(0.55) : Color.clear, lineWidth: 1)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func applyRecipientRequest(_ request: RoomRecipientRequest?) {
        guard let request else { return }
        appState.consumeRoomRecipientRequest(request.id)
        guard let member = pickableMembers.first(where: {
            $0.handle?.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(request.handle.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        }), let handle = member.handle?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        if !recipients.contains(where: { $0.caseInsensitiveCompare(handle) == .orderedSame }) {
            withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) {
                recipients.append(handle)
            }
        }
        Haptics.selection()
        isFocused = true
    }

    /// A send that didn't go through hands back its reply chip and picks,
    /// unless new ones were chosen meanwhile.
    private func restoreAfterDecline(reply: ComposerReplyReference?, recipients picked: [String]) {
        if let reply, replyReference == nil { replyReference = reply }
        if !picked.isEmpty, recipients.isEmpty { recipients = picked }
    }

    // MARK: - Quotes

    /// A quote from the room (#385 in a chat): selected text joins the draft
    /// as a `>` quote; a message's Quote button attaches the whole message
    /// as the "Replying to…" chip. Either way the composer takes focus.
    private func applyQuoteRequest(_ request: ComposerQuoteRequest?) {
        guard let request else { return }
        appState.consumeRoomQuoteRequest(request.id)
        let announcement: String
        switch request.content {
        case .text(let quote):
            dictation.yieldToTyping()
            replaceDraft(ChatQuote.inserting(quote, into: draft))
            announcement = LAAChatLabels.text("Quoted in your message")
        case .reply(let reference):
            withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) {
                replyReference = reference
            }
            announcement = AppLocalization.string("Replying to \(reference.authorName)")
        }
        Haptics.selection()
        isFocused = true
        UIAccessibility.post(
            notification: .announcement,
            argument: NSAttributedString(
                string: announcement,
                attributes: [.accessibilitySpeechQueueAnnouncement: true]
            )
        )
    }

    /// The composer's rows (mentions, recipients, a reply) coming and going.
    /// LAA: the shared bar spring (LAAInteractionMotion.bar), at once under
    /// Reduce Motion; elsewhere the upstream ease.
    private var rowMotion: Animation? {
#if LAA_BUILD
        LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion || laaForceReduceMotion)
#else
        ConduitMotion.ease(reduceMotion: reduceMotion)
#endif
    }

    /// A row rising from the field; a fade alone under Reduce Motion (LAA).
    private var rowTransition: AnyTransition {
#if LAA_BUILD
        LAAGlassMotion.transition(.move(edge: .bottom).combined(with: .opacity),
                                  reduceMotion: reduceMotion || laaForceReduceMotion)
#else
        .move(edge: .bottom).combined(with: .opacity)
#endif
    }

    private func replyReferenceChip(_ reference: ComposerReplyReference) -> some View {
#if LAA_BUILD
        LAAComposerReplyReference(reference: reference) {
            Haptics.selection()
            withAnimation(rowMotion) { replyReference = nil }
        }
#else
        HStack(spacing: 8) {
            Image(systemName: "quote.bubble")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.conduitAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(AppLocalization.string("Replying to \(reference.authorName)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(reference.excerpt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(LAAChatLabels.text("Sent with your next message"))
            Spacer(minLength: 0)
            Button {
                Haptics.selection()
                withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) {
                    replyReference = nil
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LAAChatLabels.text("Remove quoted reply"))
            .accessibilityIdentifier("room.composer.reply-reference.remove")
        }
        .padding(.leading, 12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    #endif
    }

    // MARK: - Dictation

    private func beginDictation() {
        guard let token = dictation.reserveStart() else { return }
        composerError = nil
        dictationPrefix = draft
        dictatedDraft = nil
        Haptics.medium()
        dictation.onTranscript = { transcript in
            let prefix: String
            if ComposerDictation.draftIsAsDictationLeftIt(draft, prefix: dictationPrefix, lastWrite: dictatedDraft) {
                prefix = dictationPrefix
            } else if dictation.isTranscribing {
                // Words that never reached the draft (a Hermes upload) go
                // after whatever it holds now.
                prefix = draft
                dictationPrefix = draft
            } else {
                dictation.cancel()
                return
            }
            let next = ComposerDictation.draft(before: prefix, dictated: transcript)
            dictatedDraft = next
            replaceDraft(next)
        }
        dictation.onFinish = { _ in Haptics.light() }
        dictation.onFailure = { message in composerError = message }
        Task {
            do {
                try await dictation.start(token: token, hermesGateway: { appState.makeVoiceGateway() })
            } catch {
                composerError = UserFacingError.message(for: error)
            }
        }
    }

    /// Where this room's dictations keep their recordings: none in a room
    /// that takes no messages (disbanded, or a host without room sends),
    /// so it offers nothing to retry. A send in flight or a pending
    /// message only holds Send; the draft still takes words.
    private var dictationClipIdentity: String? {
        guard surface?.room.isDisbanded == false,
              appState.groupCapabilities?.supports("groups.send") == true else { return nil }
        return appState.dictationClipIdentity
    }

    /// Retry on a dictation whose words never came: one more upload of
    /// its kept recording. The words go to this room's draft, even if
    /// another room or chat opened meanwhile.
    private func retryDictationClip(_ clip: DictationClip) {
        guard let gateway = appState.makeVoiceGateway(), let surface = appState.activeRoomSurface else {
            composerError = LAAChatLabels.text("Dictation with Hermes needs a connection to Hermes.")
            return
        }
        let dashboardID = surface.dashboardID
        let roomID = surface.room.roomID
        composerError = nil
        Task {
            do {
                let words = try await dictationClips.retry(clip, transcribe: gateway.transcribe)
                guard !words.isEmpty else {
                    composerError = LAAChatLabels.text("No speech was captured.")
                    return
                }
                // Through the room's kept draft: this composer may be gone,
                // or another one shows the room now. A room gone meanwhile
                // takes nothing: the recording stays for a Retry elsewhere.
                guard appState.appendToRoomDraft(words, dashboardID: dashboardID, roomID: roomID) else { return }
                dictationClips.delivered(clip.id)
            } catch is CancellationError {
                return
            } catch is DictationClipUnreadable {
                composerError = LAAChatLabels.text("The recording couldn't be read. Try again in a moment.")
            } catch {
                composerError = AppLocalization.string("Hermes couldn't transcribe that: \(UserFacingError.message(for: error))")
            }
        }
    }

    // MARK: - Attachments

    private func openCamera() {
        composerError = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                if granted { showCamera = true } else { showCameraAccessNotice() }
            }
        default:
            showCameraAccessNotice()
        }
    }

    private func showCameraAccessNotice() {
        composerError = ComposerBar.cameraAccessMessage
        Haptics.error()
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        let limit = GroupRoomFilesClient.stagingLimit(preference: attachmentLimitMegabytes)
        let roomID = surface?.room.roomID
        Task {
            var outcomes: [AttachmentStaging.StagedImport] = []
            for (index, item) in items.enumerated() {
                outcomes.append(await Task.detached(priority: .userInitiated) {
                    await ComposerBar.stagePickedItem(item, ordinal: index + 1, limitMegabytes: limit)
                }.value)
            }
            finishImport(outcomes, roomID: roomID)
        }
    }

    private func importDocuments(_ result: Result<[URL], Error>) {
        let urls: [URL]
        switch result {
        case .success(let picked):
            urls = picked
        case .failure(let error):
            composerError = AppLocalization.string("Could not open the file: \(UserFacingError.message(for: error))")
            Haptics.error()
            return
        }
        let limit = GroupRoomFilesClient.stagingLimit(preference: attachmentLimitMegabytes)
        let roomID = surface?.room.roomID
        Task {
            var outcomes: [AttachmentStaging.StagedImport] = []
            for url in urls {
                outcomes.append(await Task.detached(priority: .userInitiated) {
                    ComposerBar.stageDocument(at: url, limitMegabytes: limit)
                }.value)
            }
            finishImport(outcomes, roomID: roomID)
        }
    }

    /// Files dropped on the room (#1408), staged like picked documents,
    /// even while a send's files go up: a send takes only its own files
    /// out of the draft. A plugin that can't store a room's files says
    /// what fixes it, as the Attach menu does. A folder isn't attached;
    /// the notice names it and says to drop the files inside.
    private func importDroppedFiles(_ providers: [NSItemProvider]) {
        // A disbanded room sends nothing, whichever target took the drop.
        guard !providers.isEmpty, surface?.room.isDisbanded == false else { return }
        guard appState.canAttachRoomFiles else {
#if LAA_BUILD
            composerError = LAACopy.groupFilesUnavailable
#else
            composerError = LAAChatLabels.text("Update the Conduit plugin on your Hermes host to send files to group chats.")
#endif
            Haptics.error()
            return
        }
        let limit = GroupRoomFilesClient.stagingLimit(preference: attachmentLimitMegabytes)
        let roomID = surface?.room.roomID
        let files = providers.filter { !AttachmentDrop.isFolder($0) }
        let folders = files.count < providers.count ? AttachmentDrop.folderNames(in: providers) : nil
        Task {
            let outcomes = await AttachmentDrop.stage(files, limitMegabytes: limit)
            finishImport(outcomes, roomID: roomID, folders: folders)
        }
    }

    private func importCapturedPhoto(_ image: UIImage) {
        let limit = GroupRoomFilesClient.stagingLimit(preference: attachmentLimitMegabytes)
        let roomID = surface?.room.roomID
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                ComposerBar.stageCapturedPhoto(image, limitMegabytes: limit)
            }.value
            finishImport([outcome], roomID: roomID)
        }
    }

    /// One cue per selection: the error and its message when anything was
    /// left out, otherwise a light tap.
    private func finishImport(_ outcomes: [AttachmentStaging.StagedImport], roomID: String?, folders: [String]? = nil) {
        // Left the room while the files were staged: this composer is gone,
        // so their local copies are dropped.
        guard appState.activeRoomSurface?.room.roomID == roomID else {
            for case .staged(let attachment) in outcomes {
                ComposerShared.discardStagedFile(attachment)
            }
            return
        }
        var oversized: [String] = []
        var failed: [String] = []
        for outcome in outcomes {
            switch outcome {
            case .staged(let attachment): attachments.append(attachment)
            case .tooLarge(let name): oversized.append(name)
            case .failed(let name): failed.append(name)
            }
        }
        var messages: [String] = []
        if !oversized.isEmpty {
            messages.append(GroupRoomFilesClient.tooLargeMessage(names: oversized, preference: attachmentLimitMegabytes))
        }
        if !failed.isEmpty {
            let list = failed.joined(separator: ", ")
            messages.append(AppLocalization.string("Could not prepare \(list) for upload."))
        }
        if let folders {
            messages.append(AttachmentDrop.folderMessage(names: folders))
        }
        if messages.isEmpty {
            if !outcomes.isEmpty { Haptics.light() }
        } else {
            composerError = messages.joined(separator: "\n")
            Haptics.error()
        }
    }
}
