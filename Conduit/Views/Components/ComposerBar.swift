//
//  ComposerBar.swift
//  Conduit
//
//  Composer controls are derived from AppState.turnState. A reconnecting or
//  synchronizing session is intentionally non-interactive until Hermes returns
//  an authoritative `running` value.
//

import AVFoundation
import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
#if LAA_BUILD
import LAAKit
#endif

/// Shared composer layout and staged-file helpers, usable without constructing a composer.
enum ComposerShared {
    #if LAA_BUILD
    static let controlSize: CGFloat = LAASpacing.minimumTouchTarget
    /// The row's slot, which is the touch target. The glass drawn inside it is
    /// `controlVisual` (owner, 2026-11-12: + and Send were too large).
    static let rowControlSize: CGFloat = LAAButtonMetrics.chromeIcon.hit
    /// The visible face of every composer control: 36 pt on iPhone, 28 pt on Mac.
    static let controlVisual: CGFloat = LAAButtonMetrics.chromeIcon.visual
    #else
    static let controlSize: CGFloat = 32
    static let rowControlSize: CGFloat = controlSize
    static let controlVisual: CGFloat = controlSize
    #endif
    /// Taps land a little outside each control, without overlapping its neighbours.
    static var controlHitShape: some Shape { Rectangle().inset(by: -4) }

    nonisolated static func discardStagedFile(_ attachment: Attachment) {
        guard let url = URL(string: attachment.uri), url.isFileURL else { return }
        // A restored draft can point to the journal's durable copy. That
        // copy may still be needed by an unresolved submission; only remove
        // temporary staging files here.
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"
        guard url.resolvingSymlinksInPath().path.hasPrefix(temporary) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

extension Image {
    /// A composer control's glyph: the 20 pt regular chrome icon (16 pt on Mac)
    /// in the LAA build, upstream's 15 pt semibold elsewhere.
    @ViewBuilder func composerControlGlyph() -> some View {
        #if LAA_BUILD
        resizable()
            .scaledToFit()
            .fontWeight(.regular)
            .frame(width: LAAButtonMetrics.chromeIcon.glyph, height: LAAButtonMetrics.chromeIcon.glyph)
        #else
        font(.system(size: 15, weight: .semibold))
        #endif
    }
}

#if LAA_BUILD
extension LAASymbol {
    /// The same control glyph as its Floralia drawing; the plain symbol where there is none.
    @ViewBuilder func composerControlGlyph() -> some View {
        if let name = LAAFloraData.symbols[systemName] {
            LAAFloraIcon(name, size: Double(LAAButtonMetrics.chromeIcon.glyph), selected: selected)
        } else {
            Image(systemName: systemName).composerControlGlyph()
        }
    }
}

/// The dictation microphone. At rest it is drawn like every other icon; from the tap until it stops it is
/// the plain symbol, pulsing, and red while it listens: there the colour is the state.
struct LAAComposerMicGlyph: View {
    let isCapturing: Bool
    let isActive: Bool
    let canDictate: Bool
    let reduceMotion: Bool

    var body: some View {
        if isCapturing || isActive {
            Image(systemName: isCapturing ? "mic.fill" : "mic")
                .composerControlGlyph()
                .foregroundStyle(isCapturing ? Color.red : (canDictate ? Color.primary : Color.secondary))
                // Pulses from the tap, so a start still waiting on
                // permission or the microphone shows it's in flight.
                .symbolEffect(.pulse, isActive: isActive && !reduceMotion)
                .contentTransition(.symbolEffect(.replace))
        } else {
            LAASymbol("mic")
                .composerControlGlyph()
                .foregroundStyle(canDictate ? Color.primary : Color.secondary)
        }
    }
}
#endif

/// Equatable by AppState identity, and mounted with `.equatable()`: its
/// StateObject would otherwise make every ChatView redraw rebuild it.
/// It redraws on its own for what it shows (ComposerUpdates), its state
/// and its environment.
struct ComposerBar: View, Equatable {
    @ObservedObject var appLanguage = AppLanguageStore.shared
    /// Redraws only when something the composer shows changes, not on
    /// every AppState publish (ComposerUpdates.swift).
    @StateObject private var updates: ComposerUpdates
    private var appState: AppState { updates.appState }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if LAA_BUILD
    @EnvironmentObject private var employeeCalls: LAAEmployeeCallCoordinator
    @EnvironmentObject private var laaBridge: LAABridgeSession
    @Environment(\.laaForceReduceMotion) private var laaForceReduceMotion
    #endif
    @State private var text = ""
    @State private var composerTextHeight = ComposerPasteTextView.minimumHeight
    @State private var attachments: [Attachment] = []
    /// A whole reply attached with its Quote button (#385); it rides along
    /// with the next message.
    @State private var replyReference: ComposerReplyReference?
    @State private var showAttachmentMenu = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showDocumentPicker = false
    @State private var showCamera = false
    @State private var isFocused = false
    @State private var isShowingSlashSuggestions = false
    @State private var composerErrorMessage: String?
    @State private var reviewedSubmission: ComposerDraftStore.Submission?
    #if LAA_BUILD
    @ObservedObject private var stockGroups = LAAGroupsStore.shared
    @State private var stockTrayExpanded = true
    @State private var isStockingDraft = false
    #endif
    /// NOT view state: the store is owned by AppState because it must
    /// outlive this view's unmount (the room surface swap destroys the
    /// subtree — a `@State` store here would die with the draft it holds).
    @ObservedObject private var draftStore: ComposerDraftStore
    @State private var editorIdentity = UUID()
    /// Generation of intentional composer text replacements. Every program
    /// path that replaces the composer content routes through
    /// `replaceComposerText(_:)` and advances this, so the UIKit editor
    /// bridge applies the change exactly once — and, crucially, so ordinary
    /// SwiftUI invalidations (streaming, reasoning, busy state) arrive with
    /// an UNCHANGED revision and can never rewrite the editor or move the
    /// cursor mid-typing.
    @State private var composerRevision: UInt64 = 0
    /// The latest replacement puts the cursor after the text.
    @State private var composerCursorAtEnd = false
    @State private var loadedDraftKey: ComposerDraftKey?
    /// The store's clear count when the draft was loaded: a sign-out or a
    /// server switch since then cleared the store on purpose.
    @State private var loadedDraftClearCount: UInt64 = 0
    @State private var photoImportContext: AsyncAttachmentContext?
    @State private var photoImportGeneration: UInt64 = 0
    @State private var documentImportContext: AsyncAttachmentContext?
    @State private var cameraImportContext: AsyncAttachmentContext?
    @State private var attachmentGeneration: UInt64 = 0
    @State private var suppressNextTextChangeSuggestions = false
    /// Round 6: non-nil presents the Repair Connection wizard seeded from
    /// the failed connection.
    @State private var repairContext: ConnectionRepairContext?
    /// Local, device-only input preference. Until it is set, Return sends
    /// on a Mac and inserts a newline on iPhone and iPad
    /// (`ComposerReturnKey.sendsByDefault`).
    @AppStorage(ComposerReturnKey.preferenceKey) private var returnKeySends = ComposerReturnKey.sendsByDefault
    @AppStorage(ChatTypography.inputPreferenceKey) private var inputTextSizeRaw = ChatTypography.defaultInputSize.rawValue
    @AppStorage(AttachmentSizeLimit.preferenceKey) private var attachmentLimitMegabytes = AttachmentSizeLimit.defaultMegabytes
    /// The app's choice for the big button beside the chat (V2); the
    /// profile's own, if any, is in `updates.inputs`.
    @AppStorage(ChatVoiceButtonAction.key) private var appChatVoiceButton = ChatVoiceButtonAction.defaultValue.rawValue
    /// A voice message recorded from the chat's big button (V2).
    @ObservedObject private var voiceMessages = VoiceMessageRecorder.shared
    @Namespace private var glassNamespace
    /// The dictate button types into the draft (#290, #335).
    @StateObject private var dictation = ComposerDictationService()
    /// Hermes dictations whose words never came, kept for Retry.
    @ObservedObject private var dictationClips = DictationClipInbox.shared
    /// The draft as it was when dictation began; dictated text goes after it.
    @State private var dictationPrefix = ""
    /// The draft as dictation last wrote it, so the full editor, which
    /// reports every change the same way, can tell it from typing.
    @State private var dictatedDraft: String?
    /// The full-screen editor for long drafts (#335).
    @State private var isShowingFullEditor = false
    /// V2's conversation: rest as a slim bar until the composer is used.
    @Environment(\.v2ComposerRests) private var restsWhenIdle
    /// Kept expanded a moment after use ends, so a tap on a control (which
    /// can take focus from the field) doesn't collapse it under the finger.
    @State private var holdsExpanded = false
    @State private var collapseTask: Task<Void, Never>?

    /// AppState lives as long as the app (ConduitApp), so the StateObject
    /// made for the first one is the one every later init names.
    private let appStateID: ObjectIdentifier

    init(appState: AppState) {
        appStateID = ObjectIdentifier(appState)
        _updates = StateObject(wrappedValue: ComposerUpdates(appState))
        _draftStore = ObservedObject(wrappedValue: appState.composerDraftStore)
    }

    nonisolated static func == (lhs: ComposerBar, rhs: ComposerBar) -> Bool {
        lhs.appStateID == rhs.appStateID
    }

    struct AsyncAttachmentContext: Equatable {
        let editorIdentity: UUID
        let draftKey: ComposerDraftKey
        let attachmentGeneration: UInt64
    }

    /// Offered at every height, empty or not, as in Work's follow-up field
    /// (owner, 2026-11-12).
    static func showsFullEditorButton(measuredHeight: CGFloat) -> Bool {
        true
    }

    static func composerDraftKey(for sessionID: String?, profile: String, dashboardID: UUID? = nil) -> ComposerDraftKey {
        ComposerDraftKey(
            profile: profile,
            sessionID: sessionID ?? ComposerDraftKey.newConversationSessionID,
            dashboardID: dashboardID
        )
    }

    /// The draft a composer that's leaving it (going away, or handing off
    /// to another chat) keeps: the one in the field, unless the store was
    /// cleared since it was loaded.
    static func draftKeyToKeep(
        loaded: ComposerDraftKey?,
        loadedClearCount: UInt64,
        storeClearCount: UInt64
    ) -> ComposerDraftKey? {
        guard loadedClearCount == storeClearCount else { return nil }
        return loaded
    }

    /// A prefill goes in only over the draft it was made for, or the same
    /// chat under its other id.
    static func shouldApplyPrefill(
        for target: ComposerDraftKey?,
        loaded: ComposerDraftKey?,
        identity: ChatScrollSessionIdentity
    ) -> Bool {
        guard let target, let loaded else { return false }
        return draftKeysAreEquivalent(target, loaded, identity: identity)
    }

    static func draftKeysAreEquivalent(
        _ lhs: ComposerDraftKey,
        _ rhs: ComposerDraftKey,
        identity: ChatScrollSessionIdentity
    ) -> Bool {
        guard lhs.profile == rhs.profile, lhs.dashboardID == rhs.dashboardID else { return false }
        if lhs == rhs { return true }
        guard !lhs.isNewConversation, !rhs.isNewConversation else { return false }
        return identity.areEquivalent(lhs.sessionID, rhs.sessionID)
    }

    static func shouldAcceptAsyncAttachmentCompletion(
        startedIn origin: AsyncAttachmentContext,
        currentEditorIdentity: UUID,
        currentDraftKey: ComposerDraftKey,
        currentAttachmentGeneration: UInt64
    ) -> Bool {
        origin.editorIdentity == currentEditorIdentity
            && origin.draftKey == currentDraftKey
            && origin.attachmentGeneration == currentAttachmentGeneration
    }

    static func photoImportContext(
        editorIdentity: UUID,
        draftKey: ComposerDraftKey,
        attachmentGeneration: UInt64
    ) -> AsyncAttachmentContext {
        AsyncAttachmentContext(
            editorIdentity: editorIdentity,
            draftKey: draftKey,
            attachmentGeneration: attachmentGeneration
        )
    }

    static func shouldAcceptPhotoPickerCompletion(
        openedIn origin: AsyncAttachmentContext?,
        currentEditorIdentity: UUID,
        currentDraftKey: ComposerDraftKey,
        currentAttachmentGeneration: UInt64
    ) -> Bool {
        guard let origin else { return false }
        return shouldAcceptAsyncAttachmentCompletion(
            startedIn: origin,
            currentEditorIdentity: currentEditorIdentity,
            currentDraftKey: currentDraftKey,
            currentAttachmentGeneration: currentAttachmentGeneration
        )
    }

    static func shouldClearPhotoImportContext(
        completingGeneration: UInt64,
        completingContext: AsyncAttachmentContext,
        currentGeneration: UInt64,
        currentContext: AsyncAttachmentContext?
    ) -> Bool {
        completingGeneration == currentGeneration && completingContext == currentContext
    }

    static func shouldShowSlashSuggestions(
        for text: String,
        isProgrammaticDraftRestore: Bool
    ) -> Bool {
        guard !isProgrammaticDraftRestore else { return false }
        return slashPrefix(in: text) != nil || slashArgumentQuery(in: text) != nil
    }

    private static func slashPrefix(in text: String) -> String? {
        let trimmed = text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
        guard trimmed.hasPrefix("/") else { return nil }
        let prefix = String(trimmed.dropFirst())
        guard !prefix.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        return prefix.lowercased()
    }

    /// `/fast ul` → ("fast", "ul"): the command typed and the first word of
    /// its argument so far, while that word is the last thing typed. Hermes'
    /// subcommands for the command complete it.
    static func slashArgumentQuery(in text: String) -> (command: String, partial: String)? {
        let trimmed = text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
        guard trimmed.hasPrefix("/"), !trimmed.contains(where: \.isNewline) else { return nil }
        let body = trimmed.drop(while: { $0 == "/" })
        guard let space = body.firstIndex(of: " ") else { return nil }
        let command = body[..<space]
        let partial = body[space...].drop(while: { $0 == " " })
        guard !command.isEmpty, !partial.contains(" ") else { return nil }
        return (command.lowercased(), partial.lowercased())
    }

    /// Hermes' subcommands for the command being typed that start with what
    /// is typed so far, as suggestion rows whose name is `command sub`.
    static func slashArgumentSuggestions(
        for text: String,
        commands: [SlashCommand],
        subcommands: [String: [String]]
    ) -> [SlashCommand] {
        guard let query = slashArgumentQuery(in: text),
              let command = commands.first(where: { $0.name == query.command || $0.aliases.contains(query.command) }),
              let subs = subcommands[command.name] else { return [] }
        return subs
            .filter { $0.lowercased().hasPrefix(query.partial) && $0.lowercased() != query.partial }
            .map { SlashCommand(name: "\(query.command) \($0)", description: "") }
    }

    static func pastedImageAttachmentMetadata(for typeIdentifier: String) -> (name: String, mimeType: String) {
        guard let type = UTType(typeIdentifier),
              type.conforms(to: .image),
              let mimeType = type.preferredMIMEType,
              let filenameExtension = type.preferredFilenameExtension,
              !mimeType.contains("/*") else {
            return ("pasted-image.png", "image/png")
        }
        return ("pasted-image.\(filenameExtension)", mimeType)
    }

    static func pastedImageErrorMessage(_ message: String) -> String {
        AppLocalization.string("Could not paste image: \(message)")
    }

    private var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The only sanctioned way to replace composer content programmatically.
    /// Advances the editor's programmatic revision alongside the text so the
    /// change is applied to the UIKit editor exactly once, and so the bridge
    /// can keep these replacements from ever surfacing as user input — the
    /// user-edit ownership signal lives in that bridge's
    /// `textViewDidChange`, guarded by the same machinery.
    private func replaceComposerText(_ newValue: String, cursorAtEnd: Bool = false) {
        text = newValue
        composerCursorAtEnd = cursorAtEnd
        composerRevision &+= 1
    }

    /// Adds `@tag ` to the draft from the + menu and puts the cursor after it.
    private func mention(_ candidate: MentionAutocomplete.Candidate) {
        Haptics.selection()
        replaceComposerText(MentionAutocomplete.inserting(text, with: candidate), cursorAtEnd: true)
        Task { @MainActor in
            isFocused = true
        }
    }


    /// "New Chat" beside the screenshot: what was typed goes with it, so
    /// none of it is left behind in this chat's draft.
    private func moveScreenshotToNewChat() {
        let carried = text
        replaceComposerText("")
        Task { await appState.moveComposerScreenshotToNewChat(carrying: carried) }
    }

    /// Returns the slash prefix being typed, or nil if the cursor has moved
    /// beyond the command name. Leading whitespace is accepted on purpose.
    private var slashPrefix: String? {
        Self.slashPrefix(in: text)
    }

    private var filteredSlashCommands: [SlashCommand] {
        guard let prefix = slashPrefix else {
            return Self.slashArgumentSuggestions(
                for: text,
                commands: appState.slashCommands,
                subcommands: appState.slashSubcommands
            )
        }
        if prefix.isEmpty {
            return appState.slashCommands
        }
        return appState.slashCommands.filter { cmd in
            cmd.name.lowercased().hasPrefix(prefix) ||
            cmd.aliases.contains(where: { $0.lowercased().hasPrefix(prefix) })
        }
    }

    /// Roster bots matching a trailing `@query`, while the editor has focus.
    private var mentionCandidates: [MentionAutocomplete.Candidate] {
        guard isFocused, let query = MentionAutocomplete.activeQuery(in: text) else { return [] }
        return MentionAutocomplete.filter(appState.composerMentionCandidates, query: query)
    }

    private var action: ComposerAction {
        resolvedAction()
    }

    private func resolvedAction(hasUnknownSubmission: Bool? = nil) -> ComposerAction {
        // A slash command runs on Hermes, so it waits for the chat itself
        // rather than being sent later.
        if appState.composerWaitsForChat, Self.slashPrefix(in: text) != nil { return .unavailable }
        // A waiting screenshot rides on the next new turn only, so while
        // Hermes replies it doesn't turn the typed message into a Queue.
        let screenshotCounts = pendingScreenshot != nil && !appState.turnState.isRunning
        let proposed = appState.composerAction(hasText: hasText, hasAttachments: !attachments.isEmpty || screenshotCounts)
        if proposed != .stop && (draftStore.persistenceFailed || (hasUnknownSubmission ?? (unknownSubmission != nil))) {
            return .unavailable
        }
        return proposed
    }

    private var unknownSubmission: ComposerDraftStore.Submission? {
        guard draftStore.hasUnknownSubmissions,
              let dashboardID = appState.activeDashboardID else { return nil }
        let currentKey = activeDraftKey
        return draftStore.firstUnknownSubmission {
            $0.dashboardID == dashboardID
                && $0.key.profile == currentKey.profile
                && appState.composerDraftKeysAreSameChat($0.key, currentKey)
        }
    }

    /// A screenshot from Ask Hermes About Screen waiting on this chat. It
    /// is AppState's, not the draft's, so a spoken question can carry it.
    private var pendingScreenshot: Attachment? {
        appState.pendingScreenshot(forSession: appState.activeSessionId)
    }

    /// The chat the composer types into: a saved copy's or a New Chat's
    /// while one is on screen (AppState+PendingSend.swift).
    private var activeDraftKey: ComposerDraftKey {
        appState.composerDraftKeyOnScreen
    }

    private var stopOnly: Bool {
        action == .stop
    }

    private func actionSymbol(for currentAction: ComposerAction) -> String {
        switch currentAction {
        case .stop: return "stop.fill"
        case .steer: return BusyInputMode.steer.symbol
        case .interrupt: return BusyInputMode.interrupt.symbol
        case .queue: return BusyInputMode.queue.symbol
        case .send: return "arrow.up"
        case .unavailable:
#if LAA_BUILD
            return "arrow.up"
#else
            return "lock"
#endif
        }
    }

    private var actionTitle: String? {
        nil
    }

    private func actionTint(for currentAction: ComposerAction) -> Color {
        switch currentAction {
        case .stop: return .red
        case .steer, .queue: return .conduitAura
        case .interrupt: return .orange
        case .send: return .conduitAccent
        case .unavailable: return .secondary.opacity(0.48)
        }
    }

    private func actionSurfaceTint(for currentAction: ComposerAction) -> Color {
        currentAction == .unavailable ? Color.primary.opacity(0.025) : actionTint(for: currentAction)
    }

    /// Solid, so the chat scrolling under the composer never shows
    /// through what is being typed.
    private var composerFoundation: Color {
        colorScheme == .dark
            ? Color(red: 0.072, green: 0.080, blue: 0.106)
            : Color.white
    }

    private var composerStroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)
    }

    /// Keep the modifier chains short enough for optimized builds to type-check.
    private var composerContainer: some View {
        Group {
#if LAA_BUILD
            composerContent.laaComposerGlassGroup()
#else
            if #available(iOS 26.0, *) {
                GlassEffectContainer(spacing: 16) {
                    composerContent
                }
            } else {
                composerContent
            }
#endif
        }
        // Resting, the voice button keeps its spot on the trailing side.
#if LAA_BUILD
        .padding(.horizontal, 20)
        .padding(.top, LAASpacing.x2)
        .padding(.bottom, LAASpacing.x2)
#else
        .padding(.leading, rests ? 16 : (restsWhenIdle ? 12 : 14))
        // A voice message recorded while the button is held keeps it too.
        .padding(.trailing, rests || voiceMessages.isHeld ? 84 : (restsWhenIdle ? 12 : 14))
        .padding(.top, 8)
        .padding(.bottom, 10)
#endif
#if LAA_BUILD
        .animation(restsWhenIdle ? LAAGlassMotion.spring(.bar, reduceMotion: composerReducesMotion) : nil, value: rests)
#else
        .animation(restsWhenIdle ? ConduitMotion.ease(reduceMotion: reduceMotion) : nil, value: rests)
#endif
        .preference(key: V2ComposerExpandedKey.self, value: restsWhenIdle && !rests)
        .preference(key: V2ComposerTypingKey.self, value: Self.hidesMinimisedCallBar(restsWhenIdle: restsWhenIdle, isFocused: isFocused))
        .onChange(of: composerInUse, initial: true) { _, inUse in
            guard restsWhenIdle else { return }
            composerUseChanged(inUse)
        }
    }

    private var composerWithDraftHandlers: some View {
        composerContainer
        // One photo picker for both attach buttons (resting and expanded),
        // so it survives the composer expanding under it.
        .photosPicker(
            isPresented: $showAttachmentMenu,
            selection: $photoItems,
            maxSelectionCount: Self.photoPickerSelectionLimit,
            selectionBehavior: .ordered,
            matching: .any(of: [.images, .videos])
        )
        .conduitOutOfProcessAccentTint()
        .onChange(of: text) { _, newValue in
            let isProgrammaticDraftRestore = suppressNextTextChangeSuggestions
            suppressNextTextChangeSuggestions = false
            composerErrorMessage = nil
            if newValue.isEmpty {
                composerTextHeight = ComposerPasteTextView.minimumHeight
            }
            // Show suggestions when actively typing a slash command prefix
            withAnimation(suggestionMotion) {
                isShowingSlashSuggestions = Self.shouldShowSlashSuggestions(
                    for: newValue,
                    isProgrammaticDraftRestore: isProgrammaticDraftRestore
                )
            }
            // The suggestion row folds while typing and asks once it pauses.
            appState.predictiveDraftChanged(newValue)
            persistCurrentDraft()
        }
        .onChange(of: attachments) { _, _ in persistCurrentDraft() }
        .onChange(of: replyReference) { _, _ in persistCurrentDraft() }
    }

    private var composerWithInputRequestHandlers: some View {
        composerWithDraftHandlers
        .onChange(of: updates.inputs.prefillToken) { _, _ in
            applyPendingPrefill()
        }
        .onChange(of: updates.inputs.quoteRequest) { _, request in
            applyQuoteRequest(request)
        }
        .onChange(of: updates.inputs.dropRequest) { _, request in
            guard let request, appState.consumeComposerDropRequest(request.id) else { return }
            handleDroppedFiles(request.providers)
        }
        .onChange(of: updates.inputs.predictiveRequest) { _, request in
            applyPredictiveRequest(request)
        }
        .onChange(of: updates.inputs.focusRequest) { _, request in
            applyFocusRequest(request)
        }
        .onChange(of: updates.inputs.dictationRequest) { _, request in
            applyDictationRequest(request)
        }
    }

    private var composerWithRequestHandlers: some View {
        composerWithInputRequestHandlers
        .onChange(of: updates.inputs.activeSessionId) { _, sessionID in
            // Another chat: a voice message for the last one is dropped.
            if voiceMessages.isActive, !voiceMessages.isSending, voiceMessages.sessionID != sessionID {
                voiceMessages.cancel()
            }
        }
        .onChange(of: voiceMessages.errorMessage) { _, message in
            // A recording that couldn't start or save has no bar to show
            // its reason in; the composer's own error line does.
            guard let message, !voiceMessages.isActive else { return }
            appState.errorMessage = message
            voiceMessages.errorMessage = nil
        }
        .onChange(of: photoItems) { _, _ in
            handlePhotoSelection()
        }
        .onChange(of: updates.inputs.chatTakeover?.readyToken) { _, _ in
            resendAfterChatTakeover()
        }
        .onChange(of: loadedDraftKey) { _, _ in
            // Back in a chat that was taken over while another was open:
            // its draft is loaded now, so send it.
            resendAfterChatTakeover()
        }
        .onChange(of: action) { _, _ in
            // The composer offers Send again (a turn finished, or sync
            // settled after the refusal).
            resendAfterChatTakeover()
        }
    }

    var body: some View {
        let _ = TranscriptPerf.note(.composerBarBody)
        composerWithRequestHandlers
        .laaComposerGlassScope()
        .onAppear {
            if loadedDraftKey == nil {
                loadDraft(for: activeDraftKey)
            }
            applyComposerRestoreRequests()
            applyPendingPrefill()
            // A screenshot chat can open before this composer is on screen.
            applyFocusRequest(appState.composerFocusRequest)
        }
        .onChange(of: updates.inputs.draftKeyOnScreen) { _, newKey in
            handoffComposer(to: newKey)
        }
        .onChange(of: updates.inputs.hasRoomSurface) { _, roomActive in
            // The room surface unmounts this composer's subtree. Persist the
            // typed draft BEFORE it goes, so returning to the session
            // restores exactly what the user had typed.
            if roomActive, let key = Self.draftKeyToKeep(
                loaded: loadedDraftKey,
                loadedClearCount: loadedDraftClearCount,
                storeClearCount: draftStore.clearCount
            ) {
                saveDraft(for: key)
            }
        }
        .onChange(of: updates.inputs.takesText) { _, takesText in
            // The sheet has no room for the composer's notices; the inline
            // composer explains why it is locked.
            if !takesText { isShowingFullEditor = false }
        }
        .onChange(of: updates.inputs.isEnabled) { _, enabled in
            if enabled { applyFocusRequest(appState.composerFocusRequest) }
        }
        .onChange(of: updates.inputs.restoreRequests) { _, _ in
            applyComposerRestoreRequests()
        }
        .onChange(of: updates.inputs.isVoiceInUse) { _, inUse in
            // Voice took the microphone: dictation steps aside.
            guard inUse else { return }
            dictation.cancel()
        }
        .confirmationDialog(
            LAAChatLabels.text("Resolve delivery"),
            isPresented: Binding(get: { reviewedSubmission != nil }, set: { if !$0 { reviewedSubmission = nil } }),
            titleVisibility: .visible,
            presenting: reviewedSubmission
        ) { submission in
            Button(LAAChatLabels.text("Restore to draft")) { resolveUnknownSubmission(submission, restoring: true) }
            #if LAA_BUILD
            if LAAGroupStockDraft.isStockJournal(submission.groupEventID) {
                Button { resolveUnknownSubmission(submission, restoring: false) } label: {
                    Text(verbatim: "ストック追加を確認済み")
                }
            } else {
                Button(LAAChatLabels.text("Confirmed sent")) { resolveUnknownSubmission(submission, restoring: false) }
            }
            #else
            Button(LAAChatLabels.text("Confirmed sent")) { resolveUnknownSubmission(submission, restoring: false) }
            #endif
            Button(LAAChatLabels.text("Cancel"), role: .cancel) { reviewedSubmission = nil }
        } message: { submission in
            #if LAA_BUILD
            if LAAGroupStockDraft.isStockJournal(submission.groupEventID) {
                Text(verbatim: "送信待ちストックと会話を確認してください。追加されていない場合だけ入力欄に戻してください。\n\n" + submission.draft.text)
            } else {
                Text(LAAChatLabels.text("Check the conversation to see whether this message was sent. Restore it only if it was not sent."))
                + Text(verbatim: "\n\n" + submission.draft.text)
            }
            #else
            Text(LAAChatLabels.text("Check the conversation to see whether this message was sent. Restore it only if it was not sent."))
            + Text(verbatim: "\n\n" + submission.draft.text)
            #endif
        }
        .onDisappear {
            dictation.cancel()
            if voiceMessages.isActive, !voiceMessages.isSending { voiceMessages.cancel() }
            collapseTask?.cancel()
            collapseTask = nil
            // Dependable second hook: whether this view leaves for a room
            // or the chat is closed (Back, another chat from the list), the
            // field lands in the app-lifetime store under the draft it
            // holds. A sign-out or server switch cleared the store on
            // purpose, so nothing goes back in after one.
            if let key = Self.draftKeyToKeep(
                loaded: loadedDraftKey,
                loadedClearCount: loadedDraftClearCount,
                storeClearCount: draftStore.clearCount
            ) {
                saveDraft(for: key)
            }
        }
        // A session resume can complete before the gateway has refreshed its
        // context accounting. Recheck once the active composer is on screen,
        // rather than making the user open the context sheet to populate it.
        .task(id: updates.inputs.activeSessionId) {
            let sessionID = appState.activeSessionId
            guard sessionID != nil else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, appState.activeSessionId == sessionID else { return }
            await appState.refreshContextUsage()
        }
        .fileImporter(
            isPresented: $showDocumentPicker,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true,
            onCompletion: { result in
                let origin = documentImportContext
                handleDocumentSelection(result, startedIn: origin)
                clearDocumentImportContextIfCurrent(origin)
            }
        )
        .fullScreenCover(isPresented: $showCamera, onDismiss: { cameraImportContext = nil }) {
            CameraCapture { image in
                handleCapturedPhoto(image, startedIn: cameraImportContext)
            }
            .ignoresSafeArea()
        }
    }

    private var composerContent: some View {
        VStack(spacing: 0) {
            if showsStateNotice {
                stateNotice
            }

            if let notice = appState.composerNotice {
                composerNoticeLine(notice)
            }

            if draftStore.persistenceFailed {
                pasteErrorNotice(LAAChatLabels.text("Could not save your draft. Keep the app open and try again."))
            }
            if let submission = unknownSubmission {
                VStack(alignment: .leading, spacing: 6) {
                    Text(LAAChatLabels.text("Delivery is unknown. Check this chat before sending again."))
                        .font(.footnote)
                    Text(submission.draft.text).font(.footnote).lineLimit(3)
                    if !submission.draft.attachments.isEmpty {
                        Text(submission.draft.attachments.map(\.name).joined(separator: ", "))
                            .font(.footnote).lineLimit(2)
                    }
                    Button(LAAChatLabels.text("Review message")) { reviewedSubmission = submission }
                        #if LAA_BUILD
                        .buttonStyle(.laaCompact)
                        #else
                        .font(.footnote.weight(.semibold))
                        #endif
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.top, 10)
                .accessibilityIdentifier("composer.unknown-delivery")
            }

            UndeliveredDictationNotice(
                inbox: dictationClips,
                identity: dictationClipIdentity,
                delivering: appState.dictationClipsOnTheirWay,
                onRetry: retryDictationClip
            )

            if appState.isCompressingActiveSession {
                compressingNotice
            }

            if updates.inputs.isCheckingSend {
                sendingNotice
            }

            if let takeover = appState.activeChatTakeover {
                chatTakeoverNotice(takeover)
            }

            if let composerErrorMessage, !composerErrorMessage.isEmpty {
                pasteErrorNotice(composerErrorMessage)
            }

            if let replyReference {
                replyReferenceChip(replyReference)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
            }

            if !attachments.isEmpty || pendingScreenshot != nil {
                attachmentStrip
            }

            if isShowingSlashSuggestions && !filteredSlashCommands.isEmpty {
                SlashSuggestionsOverlay(
                    commands: filteredSlashCommands,
                    onSelected: { cmd in
                        replaceComposerText("/\(cmd.name) ")
                        isShowingSlashSuggestions = false
                    }
                )
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .transition(trayTransition)
            }

            if (!isShowingSlashSuggestions || filteredSlashCommands.isEmpty) && !mentionCandidates.isEmpty {
                MentionSuggestionList(candidates: mentionCandidates) { candidate in
                    replaceComposerText(MentionAutocomplete.completing(text, with: candidate))
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .transition(trayTransition)
            }

            // A voice message being recorded or previewed takes the field's
            // place; the draft waits underneath.
            if showsVoiceMessage {
                VoiceMessageBar(recorder: voiceMessages) {
                    Task { await appState.sendRecordedVoiceMessage() }
                }
                    .transition(.opacity)
            } else {
#if LAA_BUILD
                // Work's follow-up form (owner, 2026-11-12): the field with
                // its expand control, and under it + at the start and Send
                // (or Stop) at the end, each 36 pt glass in a 44 pt target.
                VStack(spacing: LAASpacing.x2) {
                    if let group = activeStockGroup, updates.inputs.laaHasGroupStock {
                        stockTray(for: group)
                    }
                    composerField
#if LAA_BUILD
                    LAAChatAutoMEComposerPreview(
                        text: text,
                        isComposerEnabled: updates.inputs.isEnabled,
                        isGroup: appState.laaActiveGroup != nil || updates.inputs.laaGroupDiscussionActive,
                        isVoice: showsVoiceMessage || dictationHoldsSendSlot || dictation.isTranscribing
                            || updates.inputs.isVoiceInUse || updates.inputs.isVoiceCallInProgress,
                        isSessionCurrent: loadedDraftKey.map { $0 == updates.inputs.draftKeyOnScreen } ?? false
                    )
#endif
                    laaControlsRow
                }
                .onChange(of: activeStockGroup?.id) { _, _ in stockTrayExpanded = true }
                .onReceive(LAAGroupStockStore.shared.$lastReconciledRestore) { reconciled in
                    guard let record = reconciled?.record,
                          appState.activeDashboardID == record.dashboardID else { return }
                    let currentKey = loadedDraftKey ?? activeDraftKey
                    guard appState.composerDraftKeysAreSameChat(record.draftKey, currentKey) else { return }
                    let wasEmpty = text.isEmpty && attachments.isEmpty && replyReference == nil
                    loadDraft(for: currentKey)
                    if wasEmpty, let group = activeStockGroup, group.id == record.groupID,
                       group.members.contains(record.addressee) {
                        stockGroups.pick(record.addressee, in: group)
                    }
                }
#else
                // The field spans the card; every control sits in the row
                // below it, so a long draft wraps across the full width (#335).
                // Resting (V2), attach and dictate sit beside the field and the
                // row waits.
                HStack(spacing: 2) {
                    if rests {
                        attachmentButton
                            .padding(.leading, 6)
                            .transition(.opacity)
                    }
                    composerField
                    // Resting, the plain mic stays in reach: dictating needs no
                    // tap on the field first. Starting it expands the composer,
                    // whose controls row has the same button.
                    if rests && showsRestingDictateButton {
                        // Spaced like the controls row, so its widened hit
                        // shape stays clear of the field and Stop.
                        dictateButton
                            .padding(.leading, 6)
                            .padding(.trailing, stopOnly ? 6 : 4)
                            .transition(.opacity)
                    }
                    if rests && stopOnly {
                        trailingSlot()
                            .padding(.trailing, 4)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, rests ? 6 : 0)
                .padding(.top, rests ? 0 : 6)

                if !rests {
                    controlsRow
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
#endif
            }
#if LAA_BUILD
            if showsVoiceMessage { controlsRow.laaComposerPhotoInk(bare: true) }
#endif
        }
#if !LAA_BUILD
        .laaComposerSurface(composerFoundation)
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(composerStroke, lineWidth: 1)
        }
#endif
        .opacity(appState.turnState == .unsupportedGateway ? 0.7 : 1)
        .animation(actionMotion, value: action)
        // Send and the mic give way to dictation's Stop, and come back.
#if LAA_BUILD
        .animation(LAAGlassMotion.spring(.bar, reduceMotion: composerReducesMotion), value: dictationHoldsSendSlot)
#else
        .animation(ConduitMotion.ease(reduceMotion: reduceMotion), value: dictationHoldsSendSlot)
#endif
        .preferredColorScheme(appState.themePreference.colorScheme)
        .sheet(item: $repairContext) { context in
            ConnectionRepairSetupSheet(context: context)
                .environmentObject(appState)
        }
    }

    private var composerField: some View {
        ZStack(alignment: .topLeading) {
            let currentEditorIdentity = editorIdentity
            if text.isEmpty {
#if LAA_BUILD
                let placeholder = Text(verbatim: LAACopy.chatMessage)
                    .accessibilityIdentifier("composer.placeholder")
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
#else
                let placeholder = Text(appState.composerPlaceholder)
#endif
                placeholder
                    .foregroundStyle(ChatCardInk.supporting)
                    .padding(.horizontal, 14)
#if LAA_BUILD
                    // Leave room for the expand control at compact widths.
                    .padding(.trailing, showsFullEditorButton ? LAASpacing.x8 + LAASpacing.x2 : 0)
#endif
                    .padding(.vertical, 12)
                    // Gone with the first keystroke. The send button's
                    // spring would otherwise fade it out under the words
                    // being typed.
                    .transition(.identity)
            }
            ComposerPasteTextView(
                text: $text,
                isFocused: $isFocused,
                measuredHeight: $composerTextHeight,
                enabled: appState.composerTakesText,
                onPastedImage: { pastedImage in
                    handlePastedImage(pastedImage, editorIdentity: currentEditorIdentity)
                },
                onPastedImageError: { message in
                    handlePastedImageError(message, editorIdentity: currentEditorIdentity)
                },
                editorIdentity: editorIdentity,
                inputTextSize: ChatTypography.inputSize(rawValue: inputTextSizeRaw),
                onDroppedFiles: { providers in
                    guard currentEditorIdentity == editorIdentity else { return }
                    handleDroppedFiles(providers)
                },
                programmaticRevision: composerRevision,
                programmaticCursorAtEnd: composerCursorAtEnd,
                returnKeySends: returnKeySends,
                // May lag one render behind fast typing; the safe
                // failure mode is newline insertion, and
                // submitFromReturnKey() re-checks the live gate.
                canSubmitFromReturn: ComposerReturnKey.canSubmit(action: action) || dictationHoldsSendSlot,
                onSubmitFromReturn: { submitFromReturnKey() },
                onUserEdit: {
                    // Typed here: no later change matching dictation's last
                    // write is dictation's.
                    dictatedDraft = nil
                    appState.noteComposerUserEdit()
                    // Typing ends a dictation: its next result would rewrite
                    // the draft from where it began and drop the keystrokes.
                    // The words so far stay.
                    dictation.yieldToTyping()
                }
            )
            .id(editorIdentity)
            .padding(.leading, 5)
            // Room for the expand icon, so the text wraps before it.
            .padding(.trailing, showsFullEditorButton ? 40 : 5)
            .frame(height: composerTextHeight)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .overlay(alignment: .topTrailing) {
            if showsFullEditorButton {
                Button {
                    Haptics.selection()
                    // A dictation carries on into the sheet, which has its
                    // own dictate button.
                    isFocused = false
                    isShowingSlashSuggestions = false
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
                        .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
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
                .disabled(!appState.composerTakesText)
                #if LAA_BUILD
                .accessibilityLabel(Text(verbatim: LAACopy.chatExpandEditor))
#else
                .accessibilityLabel(Text("Expand editor"))
#endif
                .accessibilityIdentifier("composer.expand-editor")
                .transition(.opacity)
            }
        }
#if LAA_BUILD
        .laaComposerPhotoInk()
        .laaComposerGlass(in: LAAComposerShape.field, interactive: false)
#endif
        .animation(trayMotion, value: showsFullEditorButton)
        .sheet(isPresented: $isShowingFullEditor, onDismiss: {
            // The inline editor only takes programmatic changes, so hand it
            // what was written in the sheet, cursor at the end. An unchanged
            // draft keeps the cursor where it was.
            replaceComposerText(text, cursorAtEnd: true)
            // Typing a slash command in the sheet arms suggestions the sheet
            // never shows; they'd pop up over the unfocused inline field.
            isShowingSlashSuggestions = false
        }) {
            ComposerFullEditor(
                text: $text,
                placeholder: fullEditorPlaceholder,
                programmaticRevision: composerRevision,
                enabled: appState.composerTakesText,
                onUserEdit: { edited in
                    // Dictation writing the draft is not typing.
                    // Dictation's last write can be reported after it has
                    // finished, so this doesn't ask whether it is still running.
                    guard ComposerDictation.isTyping(edited, dictationWrote: dictatedDraft) else { return }
                    // Spent: the same text typed again by hand is typing.
                    dictatedDraft = nil
                    appState.noteComposerUserEdit()
                    // As inline: typing ends a dictation, keeping its words.
                    dictation.yieldToTyping()
                },
                onCollapse: { isShowingFullEditor = false },
                canSubmitFromReturn: ComposerReturnKey.canSubmit(action: action) || dictationHoldsSendSlot,
                onSubmitFromReturn: { submitFromReturnKey() },
                // Off while the composer is locked, as on the chat itself.
                onDropFiles: appState.composerIsEnabled ? { providers in handleDroppedFiles(providers) } : nil,
                attachments: {
                    // A drop on the editor that left files out says so here,
                    // not only behind the sheet.
                    if let composerErrorMessage, !composerErrorMessage.isEmpty {
                        pasteErrorNotice(composerErrorMessage)
                    }
                    if let replyReference {
                        replyReferenceChip(replyReference)
                            .padding(.horizontal, 12)
                            .padding(.top, 6)
                    }
                    if !attachments.isEmpty || pendingScreenshot != nil {
                        attachmentStrip
                    }
                },
                dictateButton: {
#if !LAA_BUILD
                    if !dictationHoldsSendSlot { dictateButton }
#endif
                },
                actionButton: {
                    HStack(spacing: 8) {
#if LAA_BUILD
                        groupStopCompanion
#endif
                        if dictationHoldsSendSlot {
                            ComposerDictationStopButton(dictation: dictation, identifier: "composer.fullEditor.dictation.stop")
                        } else {
                            composerActionButton()
                        }
                    }
                }
            )
            .preferredColorScheme(appState.themePreference.colorScheme)
        }
    }

    private var fullEditorPlaceholder: String {
#if LAA_BUILD
        LAACopy.chatMessage
#else
        appState.composerPlaceholder
#endif
    }

    private var showsFullEditorButton: Bool {
        Self.showsFullEditorButton(measuredHeight: composerTextHeight)
    }

#if LAA_BUILD
    /// The row under the field, in Work's order and spacing: + at the
    /// start, then the model · effort · Fast the chat runs on, and Send (or
    /// Stop) at the end, all 36 pt glass. Long model names put the capsules
    /// on a line of their own above + and Send (LAAComposerControlsRow).
    private var laaControlsRow: some View {
        LAAComposerControlsRow(lineSpacing: LAAWrapRow.capsuleLineSpacing) {
            attachmentButton
            // A group's addressee, else the chat's model and effort.
            LAAComposerRuntimeSlot(appState: appState)
            // One child, whatever the slot holds (Stop and Send while a reply runs).
            HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                if let group = activeStockGroup, updates.inputs.laaHasGroupStock {
                    // Adds only: the tray opens and closes with its own header control.
                    LAAGroupStockButton(groupID: group.id, check: stockCheck(in: group),
                                        onStock: stockCurrentDraft, onBlocked: showStockRefusal)
                        .zIndex(1)
                }
                groupStopCompanion
                trailingSlot(size: ComposerShared.rowControlSize)
            }
        }
    }

    private var activeStockGroup: LAAGroup? {
        guard AppState.profilesMatch(updates.inputs.conversationIdentityProfile, LAAGroup.monet),
              let group = stockGroups.group(forSessionIDs: appState.laaActiveSessionIDs),
              LAAGroupStockDraft.isAvailable(in: group) else { return nil }
        return group
    }

    /// Nil while the composer can't add at all (offline, a send or stock add
    /// in flight, dictation); else ready, empty, or refused with a reason.
    private func stockCheck(in group: LAAGroup) -> LAAGroupStockComposerCheck? {
        guard updates.inputs.isConnected, !updates.inputs.waitsForChat, !isStockingDraft,
              unknownSubmission == nil, !draftStore.persistenceFailed,
              !dictation.isDictating, !dictation.isStarting, !dictation.isTranscribing else { return nil }
        return LAAGroupStockDraft.check(text, attachments: attachments, hasScreenshot: pendingScreenshot != nil,
                                        hasVoiceMessage: showsVoiceMessage, reply: replyReference,
                                        addressee: stockGroups.addressee(in: group))
    }

    private func showStockRefusal(_ reason: String) {
        composerErrorMessage = reason
        Haptics.error()
    }

    @ViewBuilder
    private var groupStopCompanion: some View {
        // Keep Stop visible beside typed text or while dictation owns the action slot.
        if updates.inputs.laaGroupDiscussionActive, !stopOnly || dictationHoldsSendSlot {
            LAAGlassActionButton(systemImage: "stop.fill", label: LAACopy.chatStop, role: .stop,
                                 enabled: updates.inputs.isConnected && updates.inputs.isEnabled,
                                 identifier: "composer.group.stop", action: stopComposerResponse)
                .macTooltip(LAACopy.chatStop)
        }
    }

    private var canRestoreStockDraft: Bool {
        draftStore.isLoaded && !draftStore.persistenceFailed && text.isEmpty && attachments.isEmpty
            && pendingScreenshot == nil && replyReference == nil && unknownSubmission == nil
    }

    private func stockTray(for group: LAAGroup) -> some View {
        let key = loadedDraftKey ?? activeDraftKey
        let clearCount = draftStore.clearCount
        let canRestore = updates.inputs.activeDashboardID == key.dashboardID && canRestoreStockDraft
        return LAAGroupStockTray(group: group, client: updates.inputs.isConnected ? appState.client : nil,
                                 dashboardID: updates.inputs.activeDashboardID, draftKey: key, draftStore: draftStore,
                                 isExpanded: $stockTrayExpanded, canRestore: canRestore,
                                 onBeforeRestoreCommit: {
                                     if appState.activeDashboardID == key.dashboardID,
                                        draftStore.clearCount == clearCount,
                                        loadedDraftKey == key,
                                        appState.composerDraftKeysAreSameChat(key, activeDraftKey) {
                                         persistCurrentDraft()
                                     }
                                 },
                                 onRestoredDraft: { restored, committedKey, addressee in
                                     applyRestoredStockDraft(restored, committedKey: committedKey, addressee: addressee,
                                                             group: group, clearCount: clearCount)
                                 })
        .id(group.id)
    }

    private func applyRestoredStockDraft(_ restored: ComposerDraft, committedKey: ComposerDraftKey,
                                         addressee: String, group: LAAGroup, clearCount: UInt64) {
        // Only replace the live editor when the committed key is STILL the exact key loaded on screen,
        // so a stale-tray retry targeting an earlier draft key never overwrites text typed at a new key (P1#13).
        guard appState.activeDashboardID == committedKey.dashboardID, draftStore.clearCount == clearCount,
              loadedDraftKey == committedKey, appState.composerDraftKeysAreSameChat(committedKey, activeDraftKey) else { return }
        let wasEmpty = text.isEmpty && attachments.isEmpty && replyReference == nil
        if wasEmpty, group.members.contains(addressee) { stockGroups.pick(addressee, in: group) }
        replaceComposerText(restored.text, cursorAtEnd: true)
        attachments = restored.attachments
        replyReference = restored.replyReference
        isFocused = true
        Haptics.light()
    }

    private func stockCurrentDraft() {
        guard updates.inputs.laaHasGroupStock, let group = activeStockGroup,
              case .ready(let outboundText, _)? = stockCheck(in: group),
              let dashboardID = appState.activeDashboardID else { return }
        let key = loadedDraftKey ?? activeDraftKey
        guard appState.composerDraftKeysAreSameChat(key, activeDraftKey) else { return }
        let submittedReply = replyReference
        let submittedPictures = attachments.filter { $0.kind == .image }
        let addressee = stockGroups.addressee(in: group)
        let submission = ComposerDraftStore.Submission(
            id: UUID(), key: key, dashboardID: dashboardID,
            draft: ComposerDraft(text: text, attachments: submittedPictures, replyReference: submittedReply),
            pendingSendID: nil, groupEventID: LAAGroupStockDraft.journalGroup(group.id)
        )
        guard draftStore.beginSubmission(
            submission, clearingDraft: true, additionalClearedKeys: appState.equivalentComposerDraftKeys(for: key)
        ) else { Haptics.error(); return }

        isStockingDraft = true
        isShowingFullEditor = false
        composerErrorMessage = nil
        rotateAttachmentGeneration()
        collapseSubmittedDraft(clearingReply: submittedReply != nil)
        stockGroups.resetAddressee(group)
        Task { @MainActor in
            defer { isStockingDraft = false }
            var pictures: [LAAGroupStockPicture] = []
            var unreadable = false
            for attachment in submittedPictures {
                // Resized as a normal send resizes it (#1265).
                guard let picture = await AttachmentHelper.pictureForHermes(attachment), !picture.base64.isEmpty else {
                    unreadable = true
                    break
                }
                pictures.append(LAAGroupStockPicture(base64: picture.base64, filename: picture.filename))
            }
            let outcome: LAAGroupStockAddOutcome = unreadable
                ? .rejected("画像を読み込めませんでした。添付し直してください。")
                : await appState.stockComposerMessage(group: group, text: outboundText,
                                                      addressee: addressee, clientItemID: submission.id,
                                                      dashboardID: dashboardID, pictures: pictures)
            // An exact stock event may have closed this reservation before
            // the response; neither a late error nor a timeout can revive it.
            let sameDashboard = appState.activeDashboardID == dashboardID
            guard draftStore.submissions.contains(where: { $0.id == submission.id }) else {
                if sameDashboard { Haptics.light() }
                return
            }
            switch outcome {
            case .succeeded, .alreadyDispatched:
                draftStore.finishSubmission(submission.id, restoring: false)
                if sameDashboard {
                    stockTrayExpanded = true  // show what was added; the header chevron closes it
                    Haptics.light()
                }
            case .rejected(let message):
                let currentKey = loadedDraftKey ?? activeDraftKey
                let isCurrent = sameDashboard && appState.composerDraftKeysAreSameChat(key, currentKey)
                    && appState.composerDraftKeysAreSameChat(key, activeDraftKey)
                let hadNewDraft = !text.isEmpty || !attachments.isEmpty || replyReference != nil
                if isCurrent { persistCurrentDraft() }
                if draftStore.finishSubmission(submission.id, restoring: true, destination: isCurrent ? currentKey : key),
                   isCurrent {
                    loadDraft(for: currentKey)
                    if !hadNewDraft && stockGroups.addressee(in: group) == group.defaultAddressee {
                        stockGroups.pick(addressee, in: group)
                    }
                    composerErrorMessage = message
                }
                if sameDashboard { Haptics.error() }
            case .unknownDelivery:
                draftStore.markSubmissionUnknown(submission.id)
                if sameDashboard { Haptics.error() }
            }
        }
    }
#endif

    /// Anything that needs the full composer: focus, a draft, an
    /// attachment, a reply, dictation, steering a running turn, a notice, or
    /// a control's sheet. A running turn's Stop alone fits the resting bar.
    private var composerInUse: Bool {
        let hasDraft = isFocused || hasText || !attachments.isEmpty || pendingScreenshot != nil
            || replyReference != nil || isShowingFullEditor
        let isDictating = dictation.isDictating || dictation.isStarting || dictation.isTranscribing
        let turnControl = Self.turnControlExpandsComposer(action: action, restsWhenIdle: restsWhenIdle)
        let hasNotice = showsStateNotice || appState.composerNotice != nil || appState.isCompressingActiveSession
            || updates.inputs.isCheckingSend
            || appState.activeChatTakeover != nil || composerErrorMessage != nil
            || !dictationClips.offered(for: dictationClipIdentity, delivering: appState.dictationClipsOnTheirWay).isEmpty
        let pickerUp = showAttachmentMenu || showDocumentPicker || showCamera
        let sheetUp = appState.showModelPicker || appState.showContextSheet || appState.showAgentsSheet
        return hasDraft || isDictating || turnControl || hasNotice || pickerUp || sheetUp || showsVoiceMessage
    }

    /// This chat's voice message, recording or ready to send.
    private var showsVoiceMessage: Bool {
        voiceMessages.isActive && voiceMessages.sessionID == updates.inputs.activeSessionId
    }

    /// Steer and interrupt live in the controls row. Stop does too in the
    /// classic layout, but V2 keeps it in the resting bar, so the big voice
    /// button beside it can start a call while Hermes replies (#762).
    static func turnControlExpandsComposer(action: ComposerAction, restsWhenIdle: Bool) -> Bool {
        switch action {
        case .steer, .interrupt, .queue: return true
        case .stop: return !restsWhenIdle
        case .send, .unavailable: return false
        }
    }

    /// The minimised call bar above a V2 composer hides only while someone
    /// types. A running turn, a notice or a draft left unfocused keeps it,
    /// so a call minimised in a chat can always be brought back (#695).
    static func hidesMinimisedCallBar(restsWhenIdle: Bool, isFocused: Bool) -> Bool {
        restsWhenIdle && isFocused
    }

    /// V2's resting composer: attach and the placeholder in a slim bar.
    private var rests: Bool {
        restsWhenIdle && !composerInUse && !holdsExpanded
    }

    private func composerUseChanged(_ inUse: Bool) {
        collapseTask?.cancel()
        if inUse {
            holdsExpanded = true
            return
        }
        guard holdsExpanded else { return }
        collapseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            collapseTask = nil
#if LAA_BUILD
            withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: composerReducesMotion)) { holdsExpanded = false }
#else
            withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) { holdsExpanded = false }
#endif
        }
    }

    /// "42%", for the context ring's large content viewer.
    private var contextPercentLabel: String {
        "\(Int(appState.runtime.contextPercent.rounded()))%"
    }

    private var controlsRow: some View {
        HStack(spacing: 8) {
#if !LAA_BUILD
            attachmentButton
#endif

            modelButton

            if let callID = appState.activeVoiceCallSessionID, appState.canResumeVoiceCall {
                #if LAA_BUILD
                // Staff calls resume through the employee header or either
                // chat voice button, which first creates the employee plan.
                if LAAStaff(profile: appState.conversationIdentityProfile) == nil {
                    resumeVoiceCallButton(callID)
                }
                #else
                resumeVoiceCallButton(callID)
                #endif
            }

            Button {
                Haptics.selection()
                appState.showContextSheet = true
            } label: {
                ContextRingView(percent: appState.runtime.contextPercent)
                    #if LAA_BUILD
                    .frame(width: ComposerShared.controlVisual, height: ComposerShared.controlVisual)
                    .frame(width: ComposerShared.rowControlSize, height: ComposerShared.rowControlSize)
                    .contentShape(Rectangle())
                    #else
                    .frame(width: ComposerShared.rowControlSize, height: ComposerShared.rowControlSize)
                    .contentShape(ComposerShared.controlHitShape)
                    #endif
            }
            .buttonStyle(.plain)
            .accessibilityShowsLargeContentViewer {
                Label {
                    Text(verbatim: AppLocalization.string("Context \(contextPercentLabel)"))
                } icon: {
                    LAASymbol("chart.pie")
                }
            }
            .accessibilityLabel("Context usage, \(Int(appState.runtime.contextPercent.rounded())) percent")

            if appState.activeAgents > 0 {
                Button {
                    Haptics.selection()
                    appState.showAgentsSheet = true
                } label: {
                    #if LAA_BUILD
                    Label {
                        Text("\(appState.activeAgents)")
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: "person.2")
                            .resizable()
                            .scaledToFit()
                            .fontWeight(.regular)
                            .frame(width: LAAIconSize.inline * LAAType.platformScale,
                                   height: LAAIconSize.inline * LAAType.platformScale)
                    }
                    .laaFont(13, weight: .semibold)
                    .foregroundStyle(.conduitAccent)
                    .frame(minHeight: 32)
                    .frame(minWidth: ComposerShared.rowControlSize, minHeight: ComposerShared.rowControlSize)
                    .contentShape(ComposerShared.controlHitShape)
                    #else
                    Label("\(appState.activeAgents)", systemImage: "person.2")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.conduitAccent)
                        .frame(minWidth: ComposerShared.rowControlSize, minHeight: ComposerShared.rowControlSize)
                        .contentShape(ComposerShared.controlHitShape)
                    #endif
                }
                .buttonStyle(.plain)
                .accessibilityShowsLargeContentViewer {
                    Label {
                        Text(verbatim: AppLocalization.string("Delegate agents, \(Int(appState.activeAgents)) active"))
                    } icon: {
                        LAASymbol("person.2")
                    }
                }
                .accessibilityLabel(AppLocalization.string("Delegate agents, \(Int(appState.activeAgents)) active"))
            }

#if LAA_BUILD
            // No mic or voice button: calls start from the header's phone,
            // and Send is Work's size at the row's end (owner, 2026-11-09).
            trailingSlot(size: ComposerShared.rowControlSize)
#else
            if !dictationHoldsSendSlot {
                dictateButton
            }

            trailingSlot()
#endif
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 10)
        // Seven controls share one row of fixed 32 pt circles; past this
        // size the model chip shrinks to nothing and glyphs spill out.
        // The typed text above still follows the full Text Size.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// Why the composer is locked. While the chat on screen is on its way
    /// the composer takes a message anyway, so the line about syncing
    /// stays away; an error or a repair still shows.
    private var showsStateNotice: Bool {
        guard !appState.composerIsEnabled else { return false }
        guard appState.composerWaitsForChat else { return true }
        return appState.shownErrorMessage != nil || showsRepairConnection
    }

    private var showsRepairConnection: Bool {
        appState.showsConnectionRepair
    }

    @ViewBuilder
    private var stateNotice: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !appState.composerWaitsForChat {
                HStack(spacing: 8) {
                if appState.turnState == .unsupportedGateway {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else if appState.syncWatchdogTimedOut {
                    Image(systemName: "arrow.clockwise.circle")
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(appState.turnState == .unsupportedGateway
                     ? LAAChatLabels.text("Update this Hermes gateway to recover active turns safely.")
                     : LAAChatLabels.text("Synchronizing with Hermes before enabling chat controls"))
                    .font(.footnote)
                    .foregroundStyle(ChatCardInk.supporting)
                    Spacer(minLength: 0)
                    if appState.showsSyncRetryAction {
                        Button {
                            Haptics.light()
                            appState.retryStalledSync()
                        } label: {
                            Text(LAAChatLabels.text("Resync"))
                                #if !LAA_BUILD
                                .font(.footnote.weight(.semibold))
                                #endif
                        }
                        #if LAA_BUILD
                        .buttonStyle(.laaText)
                        #else
                        .buttonStyle(.borderless)
                        #endif
                        .tint(.conduitAccent)
                        .accessibilityIdentifier("composer.sync-retry")
                    }
                }
            }

            if let error = appState.shownErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(ChatCardInk.failed)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Entering repair hands recovery authority to the user; the
            // automatic retry loop stays stopped until the repair reconnects
            // or the user retries manually.
            if showsRepairConnection {
                Button {
                    Haptics.light()
                    repairContext = appState.beginConnectionRepair()
                } label: {
                    Label { Text("Repair Connection") } icon: { LAASymbol("wrench.and.screwdriver") }
                    #if !LAA_BUILD
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6).frame(minHeight: 34)
                    #endif
                }
                #if LAA_BUILD
                .laaGlassButton()
                #else
                .buttonStyle(.bordered)
                .tint(.conduitAccent)
                #endif
                .accessibilityIdentifier("composer.repair-connection")
                .accessibilityLabel("Repair Connection")
                .accessibilityHint("Test and fix the failed connection, then reconnect")
            }
        }
        #if LAA_BUILD
        .laaPhotoSupportingText()
        #endif
        .padding(.horizontal, 14)
        .padding(.top, 10)
        #if LAA_BUILD
        .padding(.bottom, LAASpacing.x2)
        #else
        .padding(.bottom, 2)
        #endif
    }

    /// Offered when Hermes refused a send because Hermes Desktop or a
    /// terminal owns this chat (#304). Taking over waits for a reply running
    /// there to finish, then sends the draft again.
    private func chatTakeoverNotice(_ takeover: ChatTakeoverState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                switch takeover.phase {
                case .waiting:
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(Text("Waiting to take this chat over"))
                case .failed, .heldHere, .unavailable:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                case .offered, .ready:
                    LAASymbol(takeover.owner == .otherBot ? "person.2" : "desktopcomputer")
                        .foregroundStyle(.secondary)
                }
                Text(Self.chatTakeoverMessage(takeover))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    Haptics.selection()
                    appState.dismissChatTakeover()
                } label: {
                    #if LAA_BUILD
                    Image(systemName: "xmark")
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.regular)
                        .frame(width: LAAIconSize.inline * LAAType.platformScale,
                               height: LAAIconSize.inline * LAAType.platformScale)
                        .laaControlHitTarget()
                    #else
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .frame(width: 28, height: 28)
                    #endif
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(takeover.phase == .waiting
                    ? LAAChatLabels.text("Stop waiting")
                    : LAAChatLabels.text("Dismiss"))
            }

            switch takeover.phase {
            case .offered, .failed:
                Button {
                    Haptics.light()
                    appState.takeOverChat()
                } label: {
                    Label("Take over this chat", systemImage: "arrow.down.to.line")
                    #if !LAA_BUILD
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6).frame(minHeight: 34)
                    #endif
                }
                #if LAA_BUILD
                .laaGlassButton()
                #else
                .buttonStyle(.bordered)
                .tint(.conduitAccent)
                #endif
                .accessibilityIdentifier("composer.take-over-chat")
                .accessibilityHint("Makes Conduit the app for this chat, then sends your message")
            case .waiting, .ready, .heldHere, .unavailable:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    static func chatTakeoverMessage(_ takeover: ChatTakeoverState) -> String {
        switch takeover.phase {
        case .offered:
            return takeover.openElsewhereMessage
        case .waiting:
            return takeover.takingOverMessage
        case .ready:
            return LAAChatLabels.text("This chat is yours now. Send your message again.")
        case .failed(let message), .unavailable(let message):
            return message
        case .heldHere:
            return ChatTakeoverState.heldHereMessage
        }
    }

    /// The chat is Conduit's now: send the refused draft again, exactly as
    /// the Send button would. When that can't happen here (another chat is
    /// open, the composer isn't offering Send, or its draft isn't the refused
    /// message, as after a refused voice turn), the ready notice stays and
    /// asks the user to send again.
    private func resendAfterChatTakeover() {
        guard let takeover = appState.activeChatTakeover, takeover.phase == .ready,
              case .send = action else { return }
        // The refused text carried the quoted reply, if one was attached.
        let outbound = ComposerReplyReference.outboundText(
            text.trimmingCharacters(in: .whitespacesAndNewlines),
            hasAttachments: !attachments.isEmpty,
            replyingTo: replyReference
        )
        guard takeover.isRefusedMessage(outbound, hasAttachments: !attachments.isEmpty) else { return }
        appState.dismissChatTakeover()
        submit()
    }

    /// Small in-flight affordance for the dedicated `session.compress` RPC
    /// (manual compression is LLM-bound and can take minutes). Upstream
    /// exposes no incremental compression progress, so this is deliberately
    /// just a spinner and a label.
    private var compressingNotice: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(LAAChatLabels.text("Compressing…"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    /// A sent message checking Hermes before it shows (#1401): the field
    /// is empty, so this says it's on its way.
    private var sendingNotice: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            Text(LAAChatLabels.text("Sending…"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("composer.sending")
    }

    private func pasteErrorNotice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if message == Self.cameraAccessMessage {
                Button("Open Settings") {
                    composerErrorMessage = nil
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                #if LAA_BUILD
                .buttonStyle(.laaText)
                #else
                .font(.caption.weight(.semibold))
                #endif
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    /// Scrolls inside the composer card: clipped to the card's width so a
    /// long row never runs past its rounded edges or off-screen (#334).
    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let pendingScreenshot {
                    ComposerAttachmentChip(
                        attachment: pendingScreenshot,
                        canRemove: appState.composerIsEnabled
                    ) {
                        appState.discardPendingScreenshot(forSession: appState.activeSessionId)
                    }
                    if appState.canMoveComposerScreenshotToNewChat {
                        ScreenshotNewChatButton(placement: .composer, action: moveScreenshotToNewChat)
                    }
                }
                ForEach(attachments) { attachment in
                    ComposerAttachmentChip(
                        attachment: attachment,
                        canRemove: appState.composerIsEnabled
                    ) {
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

    private var attachmentButton: some View {
        Menu {
            if CameraCapture.isAvailable {
                Button {
                    openCamera()
                } label: {
                    Label("Camera", systemImage: "camera")
                }
            }
            Button {
                openPhotoLibraryPicker()
            } label: {
                Label("Photo Library", systemImage: "photo")
            }
            Button {
                documentImportContext = asyncAttachmentContext
                showDocumentPicker = true
            } label: {
                Label("Document", systemImage: "doc")
            }
            // V2 keeps the chat's folder in ⋯ › Artifacts (#1389); the
            // drawer shell has no Artifacts, so it stays here.
            if !V2ShellPreference.isOn {
                Button {
                    Haptics.selection()
                    appState.openWorkspace()
                } label: {
                    Label("Workspace", systemImage: "folder")
                }
            }
            // The other bots, for a tag without typing `@` (the same tag
            // the @ list inserts; the chat's own bot is left out).
            let bots = appState.composerMentionCandidates
            if !bots.isEmpty {
                Menu {
                    ForEach(bots) { candidate in
                        Button {
                            mention(candidate)
                        } label: {
                            // Two bots can share a title; the tag tells them apart.
                            Text(verbatim: candidate.title)
                            Text(verbatim: "@\(candidate.tag)")
                        }
                    }
                } label: {
                    Label(AppLocalization.string("Mention a Bot"), systemImage: "at")
                }
            }
        } label: {
        #if LAA_BUILD
            LAAGlassActionFace(systemImage: "plus", role: .neutral, enabled: appState.composerIsEnabled,
                               pressFeedback: true)
                .laaComposerPhotoInk()
        #else
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .medium))
                .frame(width: ComposerShared.controlSize, height: ComposerShared.controlSize)
                .contentShape(ComposerShared.controlHitShape)
        #endif
        }
        #if LAA_BUILD
        .accessibilityLabel(Text(verbatim: LAACopy.chatAttach))
        .accessibilityIdentifier("composer.attach")
        #else
        .accessibilityLabel(Text("Attach"))
        #endif
        // Open while Hermes replies: the files go as Queue (#1146).
        .disabled(!appState.composerIsEnabled)
#if LAA_BUILD
        .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(LAATactilePressButtonStyle()).fixedSize()
#else
        .conduitGlassControl(cornerRadius: ComposerShared.controlSize / 2, tint: .conduitAccent.opacity(0.08))
#endif
        .accessibilityShowsLargeContentViewer {
            Label("Attach", systemImage: "plus")
        }
    }

    /// What the single trailing slot of the input row holds.
    enum TrailingControl: Equatable {
        case voice
        case action
        /// A dictation is running: a wide Stop until its words are in (#1309).
        case dictation
    }

    /// Voice and send share one trailing slot, like Messages (#194): with
    /// nothing to send the slot offers voice (when it's enabled for the
    /// profile), and any sendable draft or live turn swaps it for the
    /// action button. The slot itself never disappears, so the row keeps
    /// its layout as the first character is typed. Dictation has its own
    /// button beside it (#335). While it dictates, the slot is a wide Stop
    /// in its place, and Send shows up once the words are in (#1309).
    static func trailingControl(
        action: ComposerAction,
        showsVoiceButton: Bool,
        holdsDictation: Bool = false
    ) -> TrailingControl {
        if holdsDictation { return .dictation }
        return action == .unavailable && showsVoiceButton ? .voice : .action
    }

#if LAA_BUILD
    /// Every real send action (Send, Interrupt, Steer, Queue) plays the
    /// bottom-up primary-blue wave once across both tap and Return/Enter.
    static func sendEffectPlays(for action: ComposerAction) -> Bool {
        switch action {
        case .send, .interrupt, .steer, .queue: true
        case .stop, .unavailable: false
        }
    }
#endif

    @ViewBuilder
    private func trailingSlot(size: CGFloat = ComposerShared.controlSize) -> some View {
#if LAA_BUILD
        let showsVoice = false
#else
        let showsVoice = appState.showsComposerVoiceButton
#endif
        let control = Self.trailingControl(
            action: action,
            showsVoiceButton: showsVoice,
            holdsDictation: dictationHoldsSendSlot
        )
        if #available(iOS 26.0, *) {
#if LAA_BUILD
            let still = reduceMotion || laaForceReduceMotion
            let glassID: String? = still ? nil : "composer-action"
            trailingControlButton(control, size: size)
                .glassEffectID(glassID, in: glassNamespace)
                .glassEffectTransition(still ? .materialize : .matchedGeometry)
#else
            trailingControlButton(control, size: size)
                .glassEffectID("composer-action", in: glassNamespace)
#endif
        } else {
            trailingControlButton(control, size: size)
        }
    }

    @ViewBuilder
    private func trailingControlButton(_ control: TrailingControl, size: CGFloat) -> some View {
        switch control {
        case .voice: voiceButton
        case .action: composerActionButton(size: size)
        case .dictation: ComposerDictationStopButton(dictation: dictation)
        }
    }

    /// Send's slot is dictation's Stop until the words are in (#1309), and
    /// the small mic beside it steps aside meanwhile.
    private var dictationHoldsSendSlot: Bool {
        ComposerDictation.holdsSendSlot(isDictating: dictation.isDictating, isStarting: dictation.isStarting)
    }

    /// With other ways to send, a menu whose tap is the action and whose
    /// touch and hold lists them. A context menu on the button lost the
    /// hold to the button's large content viewer, so a hold sent like a
    /// tap; the menu form has no large content viewer (as ChatTitleControl).
    @ViewBuilder
    private func composerActionButton(size: CGFloat = ComposerShared.controlSize) -> some View {
        let currentAction = action
        let choices = sendChoices(for: currentAction)
        let label = accessibilityLabel(for: currentAction)
        let chrome = composerActionChrome(for: currentAction)
        if choices.isEmpty {
            Button(action: performComposerAction) {
                composerActionFace(size: size, action: currentAction)
            }
            .disabled(currentAction == .unavailable)
            .modifier(chrome)
            #if LAA_BUILD
            .buttonStyle(LAATactilePressButtonStyle())
            #endif
            .accessibilityShowsLargeContentViewer {
                Label {
                    Text(actionTitle ?? label)
                } icon: {
                    LAASymbol(actionSymbol(for: currentAction))
                }
            }
            .accessibilityLabel(label)
#if LAA_BUILD
            .accessibilityIdentifier("composer.action")
#endif
        } else {
            Menu {
                ForEach(choices) { choice in
                    Button {
                        submit(choice)
                    } label: {
                        Label(choice.title, systemImage: choice.symbol)
                    }
                }
            } label: {
                composerActionFace(size: size, action: currentAction)
            } primaryAction: {
                performComposerAction()
            }
            #if LAA_BUILD
            .menuStyle(.borderlessButton)
            .buttonStyle(LAATactilePressButtonStyle())
            #else
            .menuStyle(.button)
            .buttonStyle(.plain)
            #endif
            .menuIndicator(.hidden)
            .modifier(chrome)
            .accessibilityLabel(label)
#if LAA_BUILD
            .accessibilityIdentifier("composer.action")
#endif
            .accessibilityHint(LAAChatLabels.text("Touch and hold for other ways to send"))
            .accessibilityAction(named: Text(label)) {
                performComposerAction()
            }
            .accessibilityActions {
                ForEach(choices) { choice in
                    Button(choice.title) { submit(choice) }
                }
            }
        }
    }

    private func performComposerAction() {
        if stopOnly { stopComposerResponse() }
        else { submit() }
    }

    private func stopComposerResponse() {
        dismissComposer()
        isShowingFullEditor = false
        Haptics.warning()
        Task { await appState.cancelCurrent() }
    }

    @ViewBuilder
    private func composerActionFace(size: CGFloat, action currentAction: ComposerAction) -> some View {
        let isStop = currentAction == .stop
        let symbol = actionSymbol(for: currentAction)
#if LAA_BUILD
        // Work's Send (LAAGlassActionButton's face): 36 pt glass that answers
        // a 44 pt touch, one colour before and after typing (owner,
        // 2026-11-12). With nothing to send it is only disabled.
        LAAGlassActionFace(systemImage: symbol, role: isStop ? .stop : .send,
                           enabled: currentAction != .unavailable, pressFeedback: true)
            .laaComposerPhotoInk()
            // The glyph changes in place on the same 36 pt glass: the press
            // spring, or a 150 ms cross-fade under Reduce Motion.
            .animation(LAAGlassMotion.crossFade(.tactilePress, reduceMotion: composerReducesMotion), value: currentAction)
#else
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: isStop ? 12 : 14, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
            if let actionTitle {
                Text(actionTitle)
                    .font(.caption.weight(.semibold))
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .foregroundStyle(currentAction == .unavailable ? Color.secondary.opacity(0.48) : Color.white)
        .frame(minWidth: actionTitle == nil ? size : 86, minHeight: size)
        .padding(.horizontal, actionTitle == nil ? 0 : 4)
        .contentShape(ComposerShared.controlHitShape)
        .animation(ConduitMotion.transition, value: currentAction)
#endif
    }

    private func composerActionChrome(for currentAction: ComposerAction) -> ComposerActionChrome {
        ComposerActionChrome(tint: actionSurfaceTint(for: currentAction), action: currentAction)
    }

    /// What touch and hold on the action button offers: the busy modes the
    /// tap doesn't use and the side agents (ComposerSendChoice).
    private func sendChoices(for currentAction: ComposerAction) -> [ComposerSendChoice] {
        guard !appState.composerWaitsForChat, pendingScreenshot == nil else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ComposerSendChoice.choices(
            for: currentAction,
            hasAttachments: !attachments.isEmpty,
            isSlashCommand: AppState.parseSlashCommand(trimmed) != nil
        )
    }

    /// The model and effort, truncating first when the row is crowded.
    private var modelButton: some View {
        HStack(spacing: 2) {
            Button {
                openModelPicker()
            } label: {
                HStack(spacing: 5) {
                    Text(appState.runtime.model.isEmpty ? LAAChatLabels.text("Model") : appState.runtime.model)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if appState.runtime.yolo {
                        Image(systemName: "shield.slash.fill")
                            #if LAA_BUILD
                            .resizable()
                            .scaledToFit()
                            .fontWeight(.regular)
                            .frame(width: LAAIconSize.inline * LAAType.platformScale,
                                   height: LAAIconSize.inline * LAAType.platformScale)
                            #else
                            .font(.caption2.weight(.bold))
                            #endif
                            .foregroundStyle(Color.orange)
                    }
                }
                #if LAA_BUILD
                .frame(minHeight: 32, alignment: .leading)
                .frame(minHeight: ComposerShared.rowControlSize, alignment: .leading)
                #else
                .frame(minHeight: 44, alignment: .leading)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The controls row is capped; touch and hold shows the model large.
            .accessibilityShowsLargeContentViewer {
                Text(appState.runtime.model.isEmpty ? LAAChatLabels.text("Model") : appState.runtime.model)
            }
            .accessibilityLabel(modelAccessibilityLabel)

            if !appState.runtime.model.isEmpty {
                // The model name gives way first, then the effort.
                reasoningMenu
                    .layoutPriority(1)
            }
        }
        #if LAA_BUILD
        .laaFont(13, weight: .semibold)
        .frame(maxWidth: .infinity, minHeight: ComposerShared.rowControlSize, alignment: .leading)
        #else
        .font(.footnote.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        #endif
        // The rest of the chip's width still opens the sheet.
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { openModelPicker() }
                .accessibilityHidden(true)
        }
    }

    private func openModelPicker() {
        Haptics.selection()
        appState.showModelPicker = true
    }

    /// One tap to change reasoning, the setting changed most, without opening
    /// the Model sheet. Hermes applies it to the live agent at once.
    private var reasoningMenu: some View {
        let current = ReasoningEffortLevel(runtimeEffort: appState.runtime.reasoningEffort)
        return Menu {
            Picker(
                selection: Binding<ReasoningEffortLevel?>(
                    get: { current },
                    set: { level in
                        guard let level, level != current, !appState.isWritingReasoningEffort else { return }
                        Haptics.selection()
                        Task { @MainActor in
                            // The state notice only shows while the composer
                            // is disabled, so report it in the composer's own
                            // notice.
                            if case .failed(let message) = await appState.setReasoningEffort(level.rawValue) {
                                composerErrorMessage = message
                                Haptics.error()
                                UIAccessibility.post(notification: .announcement, argument: message)
                            }
                        }
                    }
                )
            ) {
                ForEach(ReasoningEffortLevel.allCases) { level in
                    Text(level.title).tag(Optional(level))
                }
            } label: {
                Text("Reasoning")
            }
        } label: {
            HStack(spacing: 3) {
                Text(ReasoningEffortLevel.displayTitle(for: appState.runtime.reasoningEffort))
                    .lineLimit(1)
                #if LAA_BUILD
                Image(systemName: "chevron.up.chevron.down")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.regular)
                    .frame(width: LAAIconSize.inline * LAAType.platformScale,
                           height: LAAIconSize.inline * LAAType.platformScale)
                #else
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                #endif
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            #if LAA_BUILD
            .frame(minWidth: 44, minHeight: 32)
            .frame(minHeight: ComposerShared.rowControlSize)
            #else
            .frame(minWidth: 44, minHeight: 44)
            #endif
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        // Picks land in order: the next waits for this write.
        .disabled(appState.isWritingReasoningEffort)
        .accessibilityShowsLargeContentViewer {
            Text(ReasoningEffortLevel.displayTitle(for: appState.runtime.reasoningEffort))
        }
        .accessibilityLabel(Text("Reasoning"))
        .accessibilityValue(Text(ReasoningEffortLevel.displayTitle(for: appState.runtime.reasoningEffort)))
    }

    /// Return-shortcut entry point. Invokes the exact same submission path
    /// as the composer action button, but only for typed-message actions
    /// (send/steer/interrupt): Return never acts as the stop-only control.
    /// While a dictation runs it does what the Stop in Send's place does
    /// instead, and sends nothing (#1309).
    /// The gate is re-checked here so the existing composer action state —
    /// not the text view — stays authoritative. Reports whether the press
    /// was handled (a message went out, a dictation was stopped, or the
    /// Stop is waiting for its words and the press does nothing), so a
    /// declined shortcut press falls back to the text view's default
    /// newline behavior instead of being swallowed.
    @discardableResult
    private func submitFromReturnKey() -> Bool {
        // Return stands for Send, which is dictation's Stop while it runs.
        if dictationHoldsSendSlot {
            dictation.tapSlot()
            return true
        }
        guard ComposerReturnKey.canSubmit(action: action) else { return false }
        return submit()
    }

    /// `choice` is a long-press pick for this message only; nil keeps the
    /// action the button shows.
    @discardableResult
    private func submit(_ choice: ComposerSendChoice? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty || pendingScreenshot != nil else { return false }
        guard unknownSubmission == nil, !draftStore.persistenceFailed else { return false }
        if appState.composerWaitsForChat {
            return queueUntilChatIsReady(trimmed)
        }
        guard let submittedDashboardID = appState.activeDashboardID else { return false }

        // Send waits out a dictation (#1309), but a predicted reply or a
        // resend can still go mid-dictation: the words so far go out, and
        // late results must not refill the emptied field.
        // The send haptic stands for both.
        // A Hermes dictation still transcribing keeps going instead: none
        // of its words were sent, and they land in the emptied field.
        if !dictation.isTranscribing {
            dictation.onFinish = nil
            dictation.cancel()
        }
        let submittedText = text
        let submittedAttachments = attachments
        // A slash command leaves the reply attached for the next message.
        let submittedReply = ComposerReplyReference.appliesToDraft(
            trimmed,
            hasAttachments: !submittedAttachments.isEmpty
        ) ? replyReference : nil
        let repliedText = ComposerReplyReference.outboundText(
            trimmed,
            hasAttachments: !submittedAttachments.isEmpty,
            replyingTo: submittedReply
        )
        // A side agent takes the message, quote and all, as its command.
        let outboundText = choice?.slashCommand.map { "/\($0) \(repliedText)" } ?? repliedText
        let submittedAction = choice.map { $0.busyInputMode?.composerAction ?? .send } ?? action
        let submittedDraftKey = loadedDraftKey ?? activeDraftKey
        let snapshotAttachments = submittedAttachments + [pendingScreenshot].compactMap { $0 }
        let submission = ComposerDraftStore.Submission(
            id: UUID(), key: submittedDraftKey, dashboardID: submittedDashboardID,
            draft: ComposerDraft(text: submittedText, attachments: snapshotAttachments, replyReference: submittedReply),
            pendingSendID: nil, screenshotID: pendingScreenshot?.id
        )
        guard draftStore.beginSubmission(
            submission,
            clearingDraft: true,
            additionalClearedKeys: appState.equivalentComposerDraftKeys(for: submittedDraftKey)
        ) else { Haptics.error(); return false }
        isShowingFullEditor = false
        let submissionContext = appState.composerSubmissionContext()
        rotateAttachmentGeneration()
        collapseSubmittedDraft(clearingReply: submittedReply != nil)

#if LAA_BUILD
        if Self.sendEffectPlays(for: submittedAction) {
            LAASendEffect.trigger(id: submission.id, reduceMotion: reduceMotion)
        }
#endif
        switch submittedAction {
        case .send: Haptics.medium()
        case .steer, .queue: Haptics.light()
        case .interrupt: Haptics.warning()
        case .stop, .unavailable: break
        }

        Task {
            let didSubmit = await appState.submitComposer(
                text: outboundText,
                attachments: submittedAttachments,
                context: submissionContext,
                busyMode: choice?.busyInputMode,
                onConversationReady: { ready in
                    guard let sessionID = ready.sessionID else { return false }
                    let key = ComposerDraftKey(profile: submittedDraftKey.profile,
                                               sessionID: appState.durableComposerSessionID(for: sessionID),
                                               dashboardID: submittedDashboardID)
                    return draftStore.rebindSubmission(submission.id, to: key)
                }
            )
            guard didSubmit else {
                _ = appState.takeComposerSubmissionOfUnknownDelivery(submissionContext)
                draftStore.markSubmissionUnknown(submission.id)
                #if LAA_BUILD
                // Recovery may have hydrated the persisted row before the
                // submission was marked unknown. Settle against that evidence now.
                appState.settleUnknownSubmissionsThatLanded()
                #endif
                Haptics.error()
                return
            }
            draftStore.finishSubmission(submission.id, restoring: false)
            guard loadedDraftKey == submittedDraftKey else { return }
            // A prefill the reply asked for (a slash command's) goes in
            // here if its update hasn't put it in yet.
            applyPendingPrefill()
            isShowingSlashSuggestions = Self.shouldShowSlashSuggestions(for: text, isProgrammaticDraftRestore: false)
        }
        return true
    }

    private func resolveUnknownSubmission(_ submission: ComposerDraftStore.Submission, restoring: Bool) {
        guard let key = loadedDraftKey else { return }
        persistCurrentDraft()
        if let pendingID = submission.pendingSendID,
           !appState.removePendingComposerSendFile(id: pendingID, dashboardID: submission.dashboardID, profile: submission.key.profile) {
            return
        }
        guard draftStore.finishSubmission(submission.id, restoring: restoring, destination: key) else { return }
        if let screenshotID = submission.screenshotID, pendingScreenshot?.id == screenshotID {
            appState.discardPendingScreenshot(forSession: appState.activeSessionId)
        }
        reviewedSubmission = nil
        if restoring { loadDraft(for: key) }
        appState.schedulePendingComposerSendCheck()
    }

    /// The chat on screen is still on its way: the message (text and/or
    /// attachments) waits in it as "Sends when connected" and goes once the
    /// chat is ready (AppState+PendingSend.swift).
    private func queueUntilChatIsReady(_ trimmed: String) -> Bool {
        guard action == .send, pendingScreenshot == nil else { return false }
        let submittedAttachments = attachments
        let submittedReply = ComposerReplyReference.appliesToDraft(trimmed, hasAttachments: !submittedAttachments.isEmpty)
            ? replyReference : nil
        let submittedDraftKey = loadedDraftKey ?? activeDraftKey
        let composerDraft = ComposerDraft(text: text, attachments: submittedAttachments, replyReference: submittedReply)
        guard appState.sendWhenConnected(trimmed, attachments: submittedAttachments, replyReference: submittedReply,
                                         draftKey: submittedDraftKey, composerDraft: composerDraft) else {
            // If persistence failed after a reservation was made, its journal
            // owns the words and needs review; don't leave a second copy in
            // the visible field.
            if unknownSubmission != nil {
                if !submittedAttachments.isEmpty { rotateAttachmentGeneration() }
                collapseSubmittedDraft(clearingReply: submittedReply != nil)
                Haptics.error()
                return true
            }
            Haptics.error()
            return false
        }
        if !dictation.isTranscribing {
            dictation.onFinish = nil
            dictation.cancel()
        }
        isShowingFullEditor = false
        if !submittedAttachments.isEmpty { rotateAttachmentGeneration() }
        collapseSubmittedDraft(clearingReply: submittedReply != nil)
        draftStore.removeDraft(for: submittedDraftKey)
        for aliasKey in appState.equivalentComposerDraftKeys(for: submittedDraftKey) where aliasKey != submittedDraftKey {
            draftStore.removeDraft(for: aliasKey)
        }
#if LAA_BUILD
        LAASendEffect.trigger(reduceMotion: reduceMotion)
#endif
        Haptics.medium()
        return true
    }

    /// Words AppState puts back: a waiting message that wasn't sent, or
    /// the one its Edit took back. Into the field when they're this draft's,
    /// otherwise into their chat's stored draft.
    private func applyComposerRestoreRequests() {
        guard let loadedDraftKey else { return }
        for request in appState.composerRestoreRequests where request.dashboardID == appState.activeDashboardID {
            #if LAA_BUILD
            if appState.composerRestoreRequestAlreadyLanded(request) {
                if appState.consumeComposerRestoreRequest(request.id), let pendingID = request.pending?.id {
                    draftStore.forgetRestoredPending(pendingID)
                }
                continue
            }
            #endif
            let onScreen = restoreRequest(request, belongsTo: loadedDraftKey)
            let key = onScreen ? loadedDraftKey
                : (draftStore.keys.first { appState.composerDraftKeysAreSameChat($0, request.key) } ?? request.key)
            let pendingID = request.pending?.id
            if let pendingID, draftStore.hasRestoredPending(pendingID) {
                if appState.consumeComposerRestoreRequest(request.id) { draftStore.forgetRestoredPending(pendingID) }
                continue
            }
            let current = onScreen ? ComposerDraft(text: text, attachments: attachments, replyReference: replyReference)
                                   : draftStore.draft(for: key)
            let restored = current.restoring(request.draft)
            let saved = pendingID.map { draftStore.saveRestoredPending($0, draft: restored, for: key) }
                ?? draftStore.save(restored, for: key)
            guard saved else { continue }
            if onScreen {
                // Put back, not typed: a "/cmd" draft opens no suggestions.
                if text != restored.text { suppressNextTextChangeSuggestions = true }
                replaceComposerText(restored.text, cursorAtEnd: true)
                attachments = restored.attachments
                replyReference = restored.replyReference
                if request.focuses {
                    // After this update, as a focus request does.
                    Task { @MainActor in
                        isFocused = true
                    }
                }
            }
            if appState.consumeComposerRestoreRequest(request.id), let pendingID {
                draftStore.forgetRestoredPending(pendingID)
            }
        }
    }

    private func restoreRequest(_ request: ComposerRestoreRequest, belongsTo key: ComposerDraftKey) -> Bool {
        guard request.key.profile == key.profile else { return false }
        return appState.composerDraftKeysAreSameChat(request.key, key)
    }

    /// Why a waiting message came back, until the next edit or send.
    private func composerNoticeLine(_ notice: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            LAASymbol(appState.composerNoticeSystemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(notice)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                appState.dismissComposerNotice()
            } label: {
                #if LAA_BUILD
                Image(systemName: "xmark")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.regular)
                    .foregroundStyle(LAAColor.secondaryText)
                    .frame(width: LAAIconSize.inline * LAAType.platformScale,
                           height: LAAIconSize.inline * LAAType.platformScale)
                    .laaControlHitTarget()
                #else
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                #endif
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss notice"))
            .accessibilityValue(Text(notice))
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 2)
        .accessibilityIdentifier("composer.notice")
    }

    /// A saved live call: pick it up with a new live call that continues
    /// the same row, as the voice button there does too.
    private func resumeVoiceCallButton(_ callID: String) -> some View {
        Button {
            dismissComposer()
            Haptics.selection()
            Task { await appState.resumeVoiceCall(sessionID: callID) }
        } label: {
            Group {
                if appState.isPreparingVoiceResume {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "phone.arrow.up.right").composerControlGlyph()
                }
            }
            .foregroundStyle(Color.conduitAccent)
            .frame(width: ComposerShared.controlVisual, height: ComposerShared.controlVisual)
            .contentShape(ComposerShared.controlHitShape)
        }
        .buttonStyle(.plain)
        .disabled(appState.isPreparingVoiceResume || appState.voiceWaitsForRunningTurn)
        .conduitGlassControl(cornerRadius: ComposerShared.controlVisual / 2, tint: .conduitAura.opacity(0.14), interactive: true)
        .frame(width: ComposerShared.rowControlSize, height: ComposerShared.rowControlSize)
        .accessibilityShowsLargeContentViewer {
            Label(LAAChatLabels.text("Resume call"), systemImage: "phone.arrow.up.right")
        }
        .accessibilityLabel(LAAChatLabels.text("Resume call"))
        .accessibilityHint(LAAChatLabels.text("Starts a new live call that continues this one"))
    }

    /// Opens Voice. A waveform, so it reads as "talk live", apart from the
    /// plain mic that dictates.
    private var voiceButton: some View {
        let canOpenVoice = canOpenVoiceFromComposer
        let voiceAvailable = composerVoiceAvailable
        return Button {
            openVoiceFromComposer()
        } label: {
            LAASymbol(voiceAvailable ? "waveform" : "waveform.slash")
                .composerControlGlyph()
                .foregroundStyle(canOpenVoice ? Color.accentColor : Color.secondary)
                .frame(width: ComposerShared.controlVisual, height: ComposerShared.controlVisual)
                .contentShape(ComposerShared.controlHitShape)
        }
        .buttonStyle(.plain)
        .disabled(!canOpenVoice)
        .conduitGlassControl(
            cornerRadius: ComposerShared.controlVisual / 2,
            tint: voiceAvailable ? .conduitAura.opacity(0.14) : .secondary.opacity(0.06),
            interactive: canOpenVoice
        )
        .frame(width: ComposerShared.controlSize, height: ComposerShared.controlSize)
        .accessibilityShowsLargeContentViewer {
            Label { Text("Start voice conversation") } icon: { LAASymbol("waveform") }
        }
        .accessibilityLabel(Text("Start voice conversation"))
        #if LAA_BUILD
        .accessibilityIdentifier("composer.voice")
        #endif
        .accessibilityHint(composerVoiceUnavailableReason
            ?? LAAChatLabels.text("Starts a voice call; in a chat with messages, the call works in that chat"))
    }

    /// Tap to dictate into the draft, tap again to stop; the words are
    /// never sent on their own. Neutral glass, so the tinted voice/send
    /// slot stays the one "go" control.
    private var dictateButton: some View {
        let canDictate = canDictateFromComposer
        let isCapturing = dictation.isCapturing
        // A Hermes dictation still transcribing pulses too, and a tap
        // waits for its words.
        let isActive = isCapturing || dictation.isStarting || dictation.isTranscribing
        return Button {
            switch ComposerDictation.tap(
                isCapturing: dictation.isCapturing,
                isStarting: dictation.isStarting,
                canDictate: canDictate,
                isTranscribing: dictation.isTranscribing
            ) {
            case .start: beginDictation()
            case .stop: dictation.stop()
            // Tapped again before the microphone came up.
            case .cancelStart: dictation.cancel()
            case .nothing: break
            }
        } label: {
            LAAComposerMicGlyph(isCapturing: isCapturing, isActive: isActive, canDictate: canDictate, reduceMotion: reduceMotion)
                .frame(width: ComposerShared.controlVisual, height: ComposerShared.controlVisual)
                .contentShape(ComposerShared.controlHitShape)
        }
        .buttonStyle(.plain)
        .disabled(!canDictate && !isActive)
        .conduitGlassControl(
            cornerRadius: ComposerShared.controlVisual / 2,
            tint: isCapturing ? .red.opacity(0.16) : .primary.opacity(0.025),
            interactive: canDictate || isActive
        )
        .frame(width: ComposerShared.controlSize, height: ComposerShared.controlSize)
        .accessibilityShowsLargeContentViewer {
            Label {
                dictateTitle(isCapturing: isCapturing)
            } icon: {
                LAASymbol(isCapturing ? "mic.fill" : "mic")
            }
        }
        .accessibilityLabel(dictateTitle(isCapturing: isCapturing))
        .accessibilityIdentifier("composer.dictate")
        .accessibilityHint(isCapturing
            ? LAAChatLabels.text("Stops dictating; the words stay in the message")
            : (dictation.isStarting || dictation.isTranscribing ? "" : (appState.isVoiceInUse
                ? LAAChatLabels.text("Dictation is unavailable while a voice conversation has the microphone")
                : LAAChatLabels.text("Types what you say into the message"))))
    }

    private func dictateTitle(isCapturing: Bool) -> Text {
        if isCapturing { return Text("Stop dictation") }
        if dictation.isStarting { return Text("Cancel dictation") }
        if dictation.isTranscribing { return Text("Transcribing") }
        return Text("Dictate")
    }

    private func openVoiceFromComposer() {
        dismissComposer()
        Haptics.selection()
        #if LAA_BUILD
        if isEmployeeConversation {
            guard composerVoiceUnavailableReason == nil else { return }
            _ = employeeCalls.startEmployeeConversation(appState)
            return
        }
        #endif
        Task {
            _ = await appState.openVoiceConversation(
                PendingVoiceIntent(
                    profile: appState.activeProfile,
                    startsFreshConversation: false,
                    source: .composer
                )
            )
        }
    }

    private var canOpenVoiceFromComposer: Bool {
        #if LAA_BUILD
        if isEmployeeConversation {
            return composerVoiceUnavailableReason == nil && appState.composerIsEnabled
        }
        #endif
        return appState.canStartPhoneVoiceConversation && !appState.voiceWaitsForRunningTurn && appState.composerIsEnabled
    }

    private var composerVoiceAvailable: Bool {
        #if LAA_BUILD
        if isEmployeeConversation { return composerVoiceUnavailableReason == nil }
        #endif
        return appState.canStartPhoneVoiceConversation
    }

    private var composerVoiceUnavailableReason: String? {
        #if LAA_BUILD
        if isEmployeeConversation {
            return LAAEmployeeCallAvailability.reason(appState: appState, bridge: laaBridge.status, calls: employeeCalls)
        }
        #endif
        return appState.phoneVoiceUnavailableReason
    }

    #if LAA_BUILD
    private var isEmployeeConversation: Bool {
        appState.activeRoomSurface == nil && LAAStaff(profile: appState.conversationIdentityProfile) != nil
    }
    #endif

    private var canDictateFromComposer: Bool {
        appState.composerIsEnabled && !appState.isVoiceInUse
    }

    private func beginDictation() {
        // Reserved first: it ends a dictation still settling, whose
        // callbacks must not be the new ones.
        guard let token = dictation.reserveStart() else { return }
        dictationPrefix = text
        dictatedDraft = nil
        Haptics.medium()
        dictation.onTranscript = { transcript in
            // Typed or replaced since dictation last wrote it: the sheet
            // reports typing only on its next update, which can trail this
            // result. End the dictation instead of writing over the change.
            let prefix: String
            if ComposerDictation.draftIsAsDictationLeftIt(
                text, prefix: dictationPrefix, lastWrite: dictatedDraft
            ) {
                prefix = dictationPrefix
            } else if dictation.isTranscribing {
                // Words that never reached the draft (a Hermes upload)
                // go after whatever it holds now, sent or typed.
                prefix = text
                dictationPrefix = text
            } else {
                dictation.cancel()
                return
            }
            let draft = ComposerDictation.draft(before: prefix, dictated: transcript)
            dictatedDraft = draft
            // The cursor follows the words, so the next dictation or typing
            // carries on after them.
            replaceComposerText(draft, cursorAtEnd: true)
        }
        dictation.onFinish = { _ in
            Haptics.light()
        }
        dictation.onFailure = { message in
            composerErrorMessage = message
        }
        Task {
            do {
                try await dictation.start(token: token, hermesGateway: { appState.makeVoiceGateway() })
            } catch {
                composerErrorMessage = UserFacingError.message(for: error)
            }
        }
    }

    /// Where this composer's dictations keep their recordings: none while
    /// it takes no text, so a locked composer offers nothing to retry.
    private var dictationClipIdentity: String? {
        appState.composerTakesText ? appState.dictationClipIdentity : nil
    }

    /// Retry on a dictation whose words never came: one more upload of
    /// its kept recording. The words go to the draft that was on screen
    /// when it was tapped, even if another chat opened meanwhile.
    private func retryDictationClip(_ clip: DictationClip) {
        guard let gateway = appState.makeVoiceGateway(), let dashboardID = appState.activeDashboardID else {
            composerErrorMessage = LAAChatLabels.text("Dictation with Hermes needs a connection to Hermes.")
            return
        }
        let key = appState.durableComposerDraftKeyOnScreen
        composerErrorMessage = nil
        Task {
            do {
                let words = try await dictationClips.retry(clip, transcribe: gateway.transcribe)
                guard !words.isEmpty else {
                    composerErrorMessage = LAAChatLabels.text("No speech was captured.")
                    return
                }
                appState.restoreRetriedDictation(words, clipID: clip.id, dashboardID: dashboardID, key: key)
            } catch is CancellationError {
                return
            } catch is DictationClipUnreadable {
                composerErrorMessage = LAAChatLabels.text("The recording couldn't be read. Try again in a moment.")
            } catch {
                composerErrorMessage = AppLocalization.string("Hermes couldn't transcribe that: \(UserFacingError.message(for: error))")
            }
        }
    }

#if LAA_BUILD
    /// The system setting or LAA's own override (previews, captures).
    private var composerReducesMotion: Bool { reduceMotion || laaForceReduceMotion }
#endif

    /// The composer's rows and trays coming and going (slash list, reply,
    /// expand control, the draft collapsing). LAA: the shared bar spring
    /// (LAAInteractionMotion.bar); nothing travels under Reduce Motion.
    private var trayMotion: Animation? {
#if LAA_BUILD
        LAAGlassMotion.spring(.bar, reduceMotion: composerReducesMotion)
#else
        reduceMotion ? nil : ConduitMotion.response
#endif
    }

    /// The slash list following the text. LAA: the tray's bar spring; the
    /// upstream build keeps its response spring.
    private var suggestionMotion: Animation? {
#if LAA_BUILD
        trayMotion
#else
        ConduitMotion.response
#endif
    }

    /// A list rising from the field. Under Reduce Motion it only fades.
    private var trayTransition: AnyTransition {
#if LAA_BUILD
        LAAGlassMotion.transition(.move(edge: .bottom).combined(with: .opacity), reduceMotion: composerReducesMotion)
#else
        .move(edge: .bottom).combined(with: .opacity)
#endif
    }

    /// The composer's layout following its action (mic, Send, Stop). LAA: the
    /// bar spring; at once under Reduce Motion.
    private var actionMotion: Animation? {
#if LAA_BUILD
        LAAGlassMotion.spring(.bar, reduceMotion: composerReducesMotion)
#else
        ConduitMotion.transition
#endif
    }

    /// Collapse the draft in the same transaction that dismisses the keyboard.
    /// Waiting for the gateway RPC leaves the side controls aligned to the old
    /// multiline field while the keyboard's safe area is already animating.
    private func collapseSubmittedDraft(clearingReply: Bool) {
        dismissComposer()
        let updates = {
            replaceComposerText("")
            attachments = []
            if clearingReply { replyReference = nil }
            composerTextHeight = ComposerPasteTextView.minimumHeight
        }
        if let trayMotion {
            withAnimation(trayMotion) {
                updates()
            }
        } else {
            updates()
        }
    }

    private func restoreSubmittedDraftIfNeeded(
        text submittedText: String,
        attachments submittedAttachments: [Attachment],
        replyReference submittedReply: ComposerReplyReference?,
        for key: ComposerDraftKey,
        restoringTo durableKey: ComposerDraftKey,
        dashboardID: UUID?,
        chatTitle: String,
        stoppedQuietly: Bool,
        clearCount: UInt64
    ) {
        // A sign-out or server switch cleared the drafts while it was on
        // its way: the outgoing account's words don't come back.
        guard Self.draftKeyToKeep(loaded: key, loadedClearCount: clearCount, storeClearCount: draftStore.clearCount) != nil else {
            return
        }
        let failed = ComposerDraft(
            text: submittedText,
            attachments: submittedAttachments,
            replyReference: submittedReply
        )
        // AppState hands them to the composer on screen, which may not be
        // this one: leaving the chat mid-send replaces it, and words put in
        // this one's field then were lost (#1401). Words typed meanwhile
        // stay, below the message that didn't go.
        if let dashboardID {
            appState.returnFailedComposerSubmission(
                failed,
                key: durableKey,
                dashboardID: dashboardID,
                title: chatTitle,
                stoppedQuietly: stoppedQuietly
            )
            return
        }
        let restorationKey: ComposerDraftKey
        if Self.draftKeysAreEquivalent(
            key,
            activeDraftKey,
            identity: appState.activeChatScrollSessionIdentity
        ) {
            restorationKey = activeDraftKey
        } else {
            restorationKey = key
        }

        guard loadedDraftKey == restorationKey else {
            draftStore.restoreFailedSubmission(failed, for: restorationKey)
            return
        }
        let restored = ComposerDraft(text: text, attachments: attachments, replyReference: replyReference)
            .restoring(failed)
        // Put back, not typed: a failed "/cmd" opens no suggestions.
        if text != restored.text { suppressNextTextChangeSuggestions = true }
        replaceComposerText(restored.text, cursorAtEnd: true)
        attachments = restored.attachments
        replyReference = restored.replyReference
    }

    /// A screenshot chat opened with the keyboard: the field takes focus.
    private func applyFocusRequest(_ request: ComposerFocusRequest?) {
        // A locked composer keeps the request until it unlocks.
        guard let request, appState.composerIsEnabled else { return }
        appState.consumeComposerFocusRequest(request.id)
        // Left for another chat before it applied: dropped.
        guard request.sessionID == appState.activeSessionId else { return }
        // After this update: the new chat's draft load, which can land in
        // the same update, unfocuses the field.
        Task { @MainActor in
            isFocused = true
        }
    }

    /// The chat's big button asked to dictate: start, as the mic does.
    private func applyDictationRequest(_ request: ComposerDictationRequest?) {
        guard let request else { return }
        appState.consumeComposerDictationRequest(request.id)
        // Left for another chat before it applied: dropped.
        guard request.sessionID == appState.activeSessionId else { return }
        // Already dictating: the button's second tap does what the Stop in
        // Send's place does, a settle included (#1309).
        if dictationHoldsSendSlot {
            dictation.tapSlot()
            return
        }
        switch ComposerDictation.tap(
            isCapturing: dictation.isCapturing,
            isStarting: dictation.isStarting,
            canDictate: canDictateFromComposer,
            isTranscribing: dictation.isTranscribing
        ) {
        case .start: beginDictation()
        // Already dictating: the button's second tap stops it.
        case .stop: dictation.stop()
        case .cancelStart: dictation.cancel()
        case .nothing: break
        }
    }

    /// The resting bar's mic, unless the big button beside the composer
    /// already dictates.
    private var showsRestingDictateButton: Bool {
        Self.showsRestingDictateButton(
            chatVoiceButton: ChatVoiceButtonAction.resolved(
                profile: updates.inputs.chatVoiceButtonOverride,
                app: appChatVoiceButton
            )
        )
    }

    static func showsRestingDictateButton(chatVoiceButton: ChatVoiceButtonAction) -> Bool {
        chatVoiceButton != .dictation
    }

    /// A quote from the transcript (#385): selected text joins the draft as
    /// a `>` quote with the cursor below it; a reply's Quote button attaches
    /// the whole reply as the "Replying to…" chip. Either way the composer
    /// takes focus for the reply.
    /// A guess from the suggestion row: sent as if typed, put in to edit,
    /// or put after the draft it continues (Predictive.swift).
    private func applyPredictiveRequest(_ request: PredictiveComposerRequest?) {
        guard let request else { return }
        appState.consumePredictiveComposerRequest(request.id)
        // Left for another chat before it applied: dropped.
        guard appState.composerIsEnabled, request.sessionID == appState.activeSessionId,
              Self.shouldApplyPrefill(
                  for: request.draftKey, loaded: loadedDraftKey,
                  identity: appState.activeChatScrollSessionIdentity
              ) else { return }
        appState.noteComposerUserEdit()
        switch request.action {
        case .insert:
            // The draft moved on since the guess was offered.
            guard text == request.draft else { return }
            replaceComposerText(Predictive.inserting(request.text, into: text), cursorAtEnd: true)
            Task { @MainActor in isFocused = true }
        case .edit:
            replaceComposerText(request.text, cursorAtEnd: true)
            Task { @MainActor in isFocused = true }
        case .send:
            // Sent in place of the draft, through the same path as Send.
            replaceComposerText(request.text, cursorAtEnd: true)
            submit()
        }
    }

    private func applyQuoteRequest(_ request: ComposerQuoteRequest?) {
        guard let request else { return }
        appState.consumeComposerQuoteRequest(request.id)
        // The composer can lock in the same update that delivers the quote
        // (the connection dropped); a locked draft takes nothing.
        guard appState.composerIsEnabled else { return }
        // Quoting is composing: a pending automatic chat resume must not
        // switch away from the draft it just changed.
        appState.noteComposerUserEdit()
        let announcement: String
        switch request.content {
        case .text(let quote):
            // A running dictation would rewrite the draft from where it began.
            dictation.yieldToTyping()
            replaceComposerText(ChatQuote.inserting(quote, into: text), cursorAtEnd: true)
            isShowingSlashSuggestions = false
            announcement = LAAChatLabels.text("Quoted in your message")
        case .reply(let reference):
            withAnimation(trayMotion) {
                replyReference = reference
            }
            announcement = AppLocalization.string("Replying to \(reference.authorName)")
        }
        Haptics.selection()
        isFocused = true
        // VoiceOver hears where the quote went, queued behind what it says
        // about the newly focused composer rather than cut off by it.
        UIAccessibility.post(
            notification: .announcement,
            argument: NSAttributedString(
                string: announcement,
                attributes: [.accessibilitySpeechQueueAnnouncement: true]
            )
        )
    }

    private func replyReferenceChip(_ reference: ComposerReplyReference) -> some View {
#if LAA_BUILD
        LAAComposerReplyReference(reference: reference) {
            Haptics.selection()
            withAnimation(trayMotion) { replyReference = nil }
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
                withAnimation(reduceMotion ? nil : ConduitMotion.response) {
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
            .accessibilityIdentifier("composer.reply-reference.remove")
        }
        .padding(.leading, 12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    #endif
    }

    /// Sending, steering, and stopping all move attention back to the live
    /// conversation. The UIKit text view observes this binding and resigns
    /// first responder, which dismisses the software keyboard.
    private func dismissComposer() {
        isFocused = false
        isShowingSlashSuggestions = false
    }

    private func composerDraftKey(for sessionID: String?) -> ComposerDraftKey {
        Self.composerDraftKey(for: sessionID, profile: appState.activeProfile)
    }

    private var asyncAttachmentContext: AsyncAttachmentContext {
        Self.photoImportContext(
            editorIdentity: editorIdentity,
            draftKey: activeDraftKey,
            attachmentGeneration: attachmentGeneration
        )
    }

    private func shouldAcceptAsyncAttachmentCompletion(startedIn origin: AsyncAttachmentContext) -> Bool {
        Self.shouldAcceptAsyncAttachmentCompletion(
            startedIn: origin,
            currentEditorIdentity: editorIdentity,
            currentDraftKey: activeDraftKey,
            currentAttachmentGeneration: attachmentGeneration
        )
    }

    private func shouldAcceptPhotoPickerCompletion(openedIn origin: AsyncAttachmentContext?) -> Bool {
        Self.shouldAcceptPhotoPickerCompletion(
            openedIn: origin,
            currentEditorIdentity: editorIdentity,
            currentDraftKey: activeDraftKey,
            currentAttachmentGeneration: attachmentGeneration
        )
    }

    static var cameraAccessMessage: String {
        LAAChatLabels.text("Taking a photo needs camera access. You can allow it in Settings.")
    }

    /// Asks for camera access first when it hasn't been decided, so a "Don't
    /// Allow" never leaves the picker open on a black screen; when access is
    /// off, the composer says so with a way to Settings instead.
    private func openCamera() {
        composerErrorMessage = nil
        let origin = asyncAttachmentContext
        let present = {
            cameraImportContext = origin
            showCamera = true
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            present()
        case .notDetermined:
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else { return }
                if granted { present() } else { showCameraAccessNotice() }
            }
        default:
            showCameraAccessNotice()
        }
    }

    private func showCameraAccessNotice() {
        composerErrorMessage = Self.cameraAccessMessage
        Haptics.error()
    }

    private func openPhotoLibraryPicker() {
        // A fresh selection each time, so items an earlier import is still
        // staging aren't picked up again.
        photoItems = []
        photoImportContext = asyncAttachmentContext
        photoImportGeneration &+= 1
        showAttachmentMenu = true
    }

    @discardableResult
    private func saveDraft(for key: ComposerDraftKey) -> Bool {
        let draft = ComposerDraft(text: text, attachments: attachments, replyReference: replyReference)
        #if LAA_BUILD
        // Rendering a durable restore triggers onChange. Do not invalidate its
        // rollback token with a second write of the exact same draft.
        if draftStore.isLoaded, !draftStore.persistenceFailed, draftStore.draft(for: key) == draft { return true }
        #endif
        return draftStore.save(draft, for: key)
    }

    private func persistCurrentDraft() {
        guard let key = Self.draftKeyToKeep(
            loaded: loadedDraftKey, loadedClearCount: loadedDraftClearCount,
            storeClearCount: draftStore.clearCount
        ) else { return }
        saveDraft(for: key)
    }

    private func loadDraft(for key: ComposerDraftKey) {
        // Kept under another of the chat's ids (typed over its saved copy,
        // or in the New Chat that created it): it's this chat's draft.
        if !draftStore.hasDraft(for: key),
           let other = draftStore.keys.first(where: { $0 != key && appState.composerDraftKeysAreSameChat($0, key) }) {
            draftStore.migrateDraft(from: other, to: key)
        }
        let draft = draftStore.draft(for: key)
        if text != draft.text {
            suppressNextTextChangeSuggestions = true
        }
        replaceComposerText(draft.text)
        attachments = draft.attachments
        replyReference = draft.replyReference
        loadedDraftKey = key
        loadedDraftClearCount = draftStore.clearCount
        composerTextHeight = ComposerPasteTextView.minimumHeight
        isFocused = false
        isShowingSlashSuggestions = false
    }

    private func handoffComposer(to destinationKey: ComposerDraftKey) {
        guard loadedDraftKey != destinationKey else { return }
        // A sign-out or server switch cleared the store on the way here:
        // the field's draft isn't put back, and the destination's loads.
        let keptKey = Self.draftKeyToKeep(
            loaded: loadedDraftKey,
            loadedClearCount: loadedDraftClearCount,
            storeClearCount: draftStore.clearCount
        )
        // The same chat under another id (a saved copy's chat opening, the
        // chat a New Chat created): the field stays as it is, focus and
        // dictation with it.
        if let loadedDraftKey = keptKey, appState.composerDraftKeysAreSameChat(loadedDraftKey, destinationKey) {
            // Persist at the original key first. Another device or an earlier
            // visit may already own a draft at the destination; neither copy
            // may replace the other merely because runtime ids changed.
            guard saveDraft(for: loadedDraftKey) else { return }
            let emptyHandoff = !draftStore.hasDraft(for: loadedDraftKey)
                && !draftStore.hasDraft(for: destinationKey)
                && !draftStore.submissions.contains(where: { $0.key == destinationKey })
            if emptyHandoff || draftStore.migrateDraft(from: loadedDraftKey, to: destinationKey) {
                self.loadedDraftKey = destinationKey
                applyPendingPrefill()
                return
            }
            // A failed atomic write keeps the current editor and old key.
            // A destination collision follows the ordinary handoff below,
            // leaving the original draft stored while loading the destination.
            if draftStore.persistenceFailed { return }
        }
        // Dictated words belong to the draft they started in, and the full
        // editor to the chat it was opened in.
        dictation.cancel()
        isShowingFullEditor = false
        if let loadedDraftKey = keptKey {
            saveDraft(for: loadedDraftKey)
            // The authoritative same-chat check above already rejected this
            // handoff (or found a collision). A historical scroll alias must
            // not override a catalog that reassigned the runtime to a new chat.
        }
        composerErrorMessage = nil
        isFocused = false
        isShowingSlashSuggestions = false
        rotateAttachmentGeneration()
        editorIdentity = UUID()
        loadDraft(for: destinationKey)
        composerTextHeight = ComposerPasteTextView.minimumHeight
        isFocused = false
        // A prefill for this chat goes in over its draft; one for a chat
        // left behind is dropped.
        if let target = appState.composerPrefillDraftKey,
           !Self.draftKeysAreEquivalent(target, destinationKey, identity: appState.activeChatScrollSessionIdentity) {
            appState.consumeComposerPrefill(appState.composerPrefillToken)
        } else {
            applyPendingPrefill()
        }
    }

    /// Puts a waiting prefill in once its chat's draft is the one loaded.
    /// Opening a chat with a prefill (Try a test call, Have Hermes watch
    /// for this) changes the chat and the prefill in one update, and that
    /// chat's draft load can run after the prefill: put in first, it was
    /// saved into the chat being left and the new chat opened blank.
    private func applyPendingPrefill() {
        guard Self.shouldApplyPrefill(
            for: appState.composerPrefillDraftKey,
            loaded: loadedDraftKey,
            identity: appState.activeChatScrollSessionIdentity
        ) else { return }
        appState.consumeComposerPrefill(appState.composerPrefillToken)
        replaceComposerText(appState.composerPrefillText)
        isFocused = !text.isEmpty
        isShowingSlashSuggestions = Self.shouldShowSlashSuggestions(for: text, isProgrammaticDraftRestore: false)
    }

    private func rotateAttachmentGeneration() {
        attachmentGeneration &+= 1
        photoImportGeneration &+= 1
        photoItems = []
        photoImportContext = nil
        documentImportContext = nil
        cameraImportContext = nil
        editorIdentity = UUID()
    }

    private func handlePastedImage(_ pastedImage: PastedImage, editorIdentity callbackEditorIdentity: UUID) {
        guard callbackEditorIdentity == editorIdentity else { return }
        composerErrorMessage = nil
        let metadata = Self.pastedImageAttachmentMetadata(
            for: pastedImage.typeIdentifier
        )
        addAttachment(
            data: pastedImage.data,
            name: metadata.name,
            mimeType: metadata.mimeType,
            kind: .image
        )
    }

    private func handlePastedImageError(_ message: String, editorIdentity callbackEditorIdentity: UUID) {
        guard callbackEditorIdentity == editorIdentity else { return }
        composerErrorMessage = Self.pastedImageErrorMessage(message)
        Haptics.error()
    }

    /// Photos and videos picked together, numbered in the order they were
    /// tapped (#334).
    static let photoPickerSelectionLimit = 10

    private func handlePhotoSelection() {
        let items = photoItems
        guard !items.isEmpty else { return }
        guard let origin = photoImportContext else {
            photoItems = []
            return
        }
        let completionGeneration = photoImportGeneration
        let limitMegabytes = attachmentLimitMegabytes
        Task {
            var tally = ImportTally()
            for (index, item) in items.enumerated() {
                guard shouldAcceptPhotoPickerCompletion(openedIn: origin) else { break }
                // File copies and JPEG re-encodes stay off the main actor;
                // only the strip update comes back here.
                let outcome = await Task.detached(priority: .userInitiated) {
                    await Self.stagePickedItem(item, ordinal: index + 1, limitMegabytes: limitMegabytes)
                }.value
                guard shouldAcceptPhotoPickerCompletion(openedIn: origin) else {
                    if case .staged(let attachment) = outcome { ComposerShared.discardStagedFile(attachment) }
                    break
                }
                record(outcome, in: &tally)
            }
            if shouldAcceptPhotoPickerCompletion(openedIn: origin) {
                finishImport(tally, limitMegabytes: limitMegabytes)
            }
            clearPhotoImportContextIfCurrent(
                completingGeneration: completionGeneration,
                completingContext: origin
            )
        }
    }

    typealias StagedImport = AttachmentStaging.StagedImport

    struct ImportTally {
        var stagedAny = false
        var oversized: [String] = []
        var failed: [String] = []
        var folders: [String]?
    }

    private func record(_ outcome: StagedImport, in tally: inout ImportTally) {
        switch outcome {
        case .staged(let attachment):
            attachments.append(attachment)
            tally.stagedAny = true
        case .tooLarge(let name):
            tally.oversized.append(name)
        case .failed(let name):
            tally.failed.append(name)
        }
    }

    /// One cue per selection: the error haptic and message when anything
    /// was left out, otherwise a light tap if something was staged.
    private func finishImport(_ tally: ImportTally, limitMegabytes: Int) {
        if tally.oversized.isEmpty && tally.failed.isEmpty && tally.folders == nil {
            if tally.stagedAny { Haptics.light() }
            return
        }
        reportImportProblems(
            oversized: tally.oversized,
            failed: tally.failed,
            folders: tally.folders,
            limitMegabytes: limitMegabytes
        )
    }

    /// Copies one picked item into the staging folder under its real name
    /// and type. Videos stay files end to end; images in a format model
    /// providers can't read (HEIC...) are re-encoded as JPEG.
    nonisolated static func stagePickedItem(_ item: PhotosPickerItem, ordinal: Int, limitMegabytes: Int) async -> StagedImport {
        let pickedType = item.supportedContentTypes.first
        let fallbackName = AttachmentTypePolicy.filename(suggested: nil, type: pickedType, ordinal: ordinal)
        if let file = try? await item.loadTransferable(type: PickedMediaFile.self) {
            let type = UTType(filenameExtension: file.url.pathExtension) ?? pickedType
            let name = AttachmentTypePolicy.filename(suggested: file.originalName, type: type, ordinal: ordinal)
            return AttachmentStaging.finishStaging(fileAt: file.url, name: name, type: type, limitMegabytes: limitMegabytes)
        }
        // Some images only hand over their bytes. Videos never take this
        // path: it would hold the whole file in memory.
        guard pickedType?.conforms(to: .image) == true,
              let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty else {
            return .failed(fallbackName)
        }
        do {
            let url = try AttachmentStaging.destination(for: fallbackName)
            try data.write(to: url, options: .atomic)
            return AttachmentStaging.finishStaging(fileAt: url, name: fallbackName, type: pickedType, limitMegabytes: limitMegabytes)
        } catch {
            return .failed(fallbackName)
        }
    }

    private func reportImportProblems(oversized: [String], failed: [String], folders: [String]? = nil, limitMegabytes: Int) {
        var messages: [String] = []
        if !oversized.isEmpty {
            messages.append(AttachmentSizeLimit.tooLargeMessage(names: oversized, megabytes: limitMegabytes))
        }
        if !failed.isEmpty {
            let list = failed.joined(separator: ", ")
            messages.append(AppLocalization.string("Could not prepare \(list) for upload."))
        }
        if let folders {
            messages.append(AttachmentDrop.folderMessage(names: folders))
        }
        guard !messages.isEmpty else { return }
        composerErrorMessage = messages.joined(separator: "\n")
        Haptics.error()
    }

    private func clearPhotoImportContextIfCurrent(
        completingGeneration: UInt64,
        completingContext: AsyncAttachmentContext
    ) {
        guard Self.shouldClearPhotoImportContext(
            completingGeneration: completingGeneration,
            completingContext: completingContext,
            currentGeneration: photoImportGeneration,
            currentContext: photoImportContext
        ) else { return }
        photoItems = []
        photoImportContext = nil
    }

    private func handleDocumentSelection(
        _ result: Result<[URL], Error>,
        startedIn origin: AsyncAttachmentContext?
    ) {
        guard let origin,
              shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else { return }
        let urls: [URL]
        switch result {
        case .success(let picked):
            urls = picked
        case .failure(let error):
            composerErrorMessage = AppLocalization.string("Could not open the file: \(UserFacingError.message(for: error))")
            Haptics.error()
            return
        }
        let limitMegabytes = attachmentLimitMegabytes
        Task {
            var tally = ImportTally()
            for url in urls {
                guard shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else { break }
                // Copied, checked and (for images) re-encoded off the main
                // actor, like picked photos.
                let outcome = await Task.detached(priority: .userInitiated) {
                    Self.stageDocument(at: url, limitMegabytes: limitMegabytes)
                }.value
                guard shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else {
                    if case .staged(let attachment) = outcome { ComposerShared.discardStagedFile(attachment) }
                    break
                }
                record(outcome, in: &tally)
            }
            if shouldAcceptAsyncAttachmentCompletion(startedIn: origin) {
                finishImport(tally, limitMegabytes: limitMegabytes)
            }
        }
    }

    /// Files dropped on the chat or its text field (#1408), staged one by
    /// one like picked documents. A locked composer takes none, as its
    /// Attach menu is off then. A folder isn't attached; the notice names
    /// it and says to drop the files inside.
    private func handleDroppedFiles(_ providers: [NSItemProvider]) {
        guard appState.composerIsEnabled, !providers.isEmpty else { return }
        composerErrorMessage = nil
        let origin = asyncAttachmentContext
        let limitMegabytes = attachmentLimitMegabytes
        let files = providers.filter { !AttachmentDrop.isFolder($0) }
        let hasFolders = files.count < providers.count
        let folderNames = AttachmentDrop.folderNames(in: providers)
        Task {
            var tally = ImportTally()
            if hasFolders { tally.folders = folderNames }
            for (index, provider) in files.enumerated() {
                guard shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else { break }
                let outcome = await AttachmentDrop.stage(provider, ordinal: index + 1, limitMegabytes: limitMegabytes)
                guard shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else {
                    if case .staged(let attachment) = outcome { ComposerShared.discardStagedFile(attachment) }
                    break
                }
                record(outcome, in: &tally)
            }
            if shouldAcceptAsyncAttachmentCompletion(startedIn: origin) {
                finishImport(tally, limitMegabytes: limitMegabytes)
            }
        }
    }

    /// Stages a file from the document picker the same way as a picked
    /// photo: size checked before it is read, copied rather than loaded.
    nonisolated static func stageDocument(at url: URL, limitMegabytes: Int) -> StagedImport {
        let name = url.lastPathComponent
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        return AttachmentStaging.stageCopy(
            of: url,
            name: name,
            type: UTType(filenameExtension: url.pathExtension),
            limitMegabytes: limitMegabytes
        )
    }

    /// A photo from the Camera item, staged like a picked one: encoded as
    /// JPEG off the main actor, then size checked.
    private func handleCapturedPhoto(_ image: UIImage, startedIn origin: AsyncAttachmentContext?) {
        guard let origin, shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else { return }
        composerErrorMessage = nil
        let limitMegabytes = attachmentLimitMegabytes
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.stageCapturedPhoto(image, limitMegabytes: limitMegabytes)
            }.value
            guard shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else {
                if case .staged(let attachment) = outcome { ComposerShared.discardStagedFile(attachment) }
                return
            }
            var tally = ImportTally()
            record(outcome, in: &tally)
            finishImport(tally, limitMegabytes: limitMegabytes)
        }
    }

    nonisolated static func stageCapturedPhoto(_ image: UIImage, limitMegabytes: Int) -> StagedImport {
        let name = AttachmentTypePolicy.jpegFilename(for: "photo")
        guard let data = image.jpegData(compressionQuality: 0.9),
              let url = try? AttachmentStaging.destination(for: name),
              (try? data.write(to: url, options: .atomic)) != nil else { return .failed(name) }
        return AttachmentStaging.finishStaging(fileAt: url, name: name, type: .jpeg, limitMegabytes: limitMegabytes)
    }

    private func clearDocumentImportContextIfCurrent(_ completingContext: AsyncAttachmentContext?) {
        guard documentImportContext == completingContext else { return }
        documentImportContext = nil
    }

    /// Pasted images: written to the staging folder off the main actor and
    /// normalized like picked photos (a pasted HEIC goes up as JPEG).
    private func addAttachment(data: Data, name: String, mimeType: String, kind: Attachment.Kind) {
        guard !data.isEmpty else { return }
        let limitMegabytes = attachmentLimitMegabytes
        guard AttachmentSizeLimit.allows(byteCount: Int64(data.count), megabytes: limitMegabytes) else {
            reportImportProblems(oversized: [name], failed: [], limitMegabytes: limitMegabytes)
            return
        }
        let origin = asyncAttachmentContext
        let type = UTType(mimeType: mimeType)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> StagedImport in
                guard let url = try? AttachmentStaging.destination(for: name),
                      (try? data.write(to: url, options: .atomic)) != nil else { return .failed(name) }
                return AttachmentStaging.finishStaging(fileAt: url, name: name, type: type, limitMegabytes: limitMegabytes)
            }.value
            guard shouldAcceptAsyncAttachmentCompletion(startedIn: origin) else {
                if case .staged(let attachment) = outcome { ComposerShared.discardStagedFile(attachment) }
                return
            }
            var tally = ImportTally()
            record(outcome, in: &tally)
            finishImport(tally, limitMegabytes: limitMegabytes)
        }
    }

    private func accessibilityLabel(for currentAction: ComposerAction) -> String {
#if LAA_BUILD
        switch currentAction {
        case .stop: return LAACopy.chatStop
        case .steer: return LAACopy.chatSteer
        case .interrupt: return LAACopy.chatInterrupt
        case .queue: return LAACopy.chatQueue
        case .send: return LAACopy.chatSend
        case .unavailable: return LAACopy.chatComposerUnavailable
        }
#else
        switch currentAction {
        case .stop: return LAAChatLabels.text("Stop response")
        case .steer: return LAAChatLabels.text("Steer with message")
        case .interrupt: return LAAChatLabels.text("Interrupt and correct response")
        case .queue: return LAAChatLabels.text("Queue message")
        case .send: return LAAChatLabels.text("Send message")
        case .unavailable: return LAAChatLabels.text("Composer unavailable")
        }
#endif
    }

    private var modelAccessibilityLabel: String {
        let model = appState.runtime.model.isEmpty ? LAAChatLabels.text("Model") : appState.runtime.model
        // Reasoning has its own control beside the model name.
        let approvals = appState.runtime.yolo ? LAAChatLabels.text(", auto-approve enabled") : ""
        let activity = appState.turnState == .running ? LAAChatLabels.text(", agent working") : ""
        return "\(model)\(approvals)\(activity)"
    }
}

// MARK: - Context Ring

struct ContextRingView: View {
    let percent: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.2), lineWidth: 3)
            Circle()
                .trim(from: 0, to: min(percent / 100, 1))
                .stroke(Color.conduitAccent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            // Fixed size: it sits inside the fixed 32 pt ring.
            Text("\(String(Int(percent.rounded())))%")
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
        }
    }
}

// MARK: - Slash Suggestions Overlay

/// The suggestion popup floats above the composer, in the operation layer:
/// the LAA build gives it one sheet of regular glass on iOS 26, opaque paper
/// with Reduce Transparency, and keeps the material before iOS 26.
private struct ComposerSuggestionSurface: ViewModifier {
    let cornerRadius: CGFloat

    @ViewBuilder func body(content: Content) -> some View {
        #if LAA_BUILD
        content.laaInteractiveGlass(in: shape, interactive: false)
        #else
        material(content)
        #endif
    }

    @ViewBuilder private func material(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay { shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1) }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}

private struct SlashSuggestionsOverlay: View {
    let commands: [SlashCommand]
    let onSelected: (SlashCommand) -> Void
#if LAA_BUILD
    @ScaledMetric(relativeTo: .caption2) private var categoryBadgeSize: CGFloat = LAAType.sectionSize
#else
    @ScaledMetric(relativeTo: .caption2) private var categoryBadgeSize: CGFloat = 9
#endif

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(commands.enumerated()), id: \.element.id) { index, cmd in
                    Button {
                        Haptics.selection()
                        onSelected(cmd)
                    } label: {
                        HStack(spacing: 10) {
                            // Command name
                            HStack(spacing: 0) {
                                Text("/")
                                    .foregroundStyle(.secondary)
                                Text(cmd.name)
                                    .foregroundStyle(.primary)
                            }
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .frame(minWidth: 90, alignment: .leading)

                            // Description
                            if !cmd.description.isEmpty {
                                Text(cmd.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 0)

                            // Category badge
                            if let category = cmd.category, !category.isEmpty {
                                Text(category == "Hermes" ? AppLocalization.string("Hermes") : category)
                                    .font(.system(size: categoryBadgeSize, weight: .medium))
                                    .foregroundStyle(.conduitAccent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
#if LAA_BUILD
                                    .background(.conduitAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous))
#else
                                    .background(.conduitAccent.opacity(0.12), in: Capsule())
#endif
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #if LAA_BUILD
                        .frame(minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
                        #endif
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < commands.count - 1 {
                        Divider()
                            .opacity(0.3)
                    }
                }
            }
        }
        .frame(maxHeight: 280)
        .modifier(ComposerSuggestionSurface(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// The action button's glass, shared by its button and menu forms.
private struct ComposerActionChrome: ViewModifier {
    let tint: Color
    let action: ComposerAction

    func body(content: Content) -> some View {
#if LAA_BUILD
        // The face carries its own glass (composerActionFace); leave the
        // button untouched so the outer tactile press style keeps its spring.
        content
#else
        content.conduitGlassControl(
            cornerRadius: ComposerShared.controlSize / 2,
            tint: tint,
            prominent: action == .send,
            interactive: action != .unavailable
        )
#endif
    }
}
