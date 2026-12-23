#if LAA_BUILD
import LAAKit
import SwiftUI
import PhotosUI

struct LAAWorkMessageForm: View {
    enum Mode: Equatable { case followUp, resume }
    enum Readiness: Equatable {
        case send, resume, confirmStop, successor, refresh

        static func resolve(phase: String, needsDecision: Bool, stopPending: Bool, hasSuccessor: Bool) -> Self {
            if hasSuccessor { return .successor }
            if stopPending || phase == "stop_unconfirmed" { return .confirmStop }
            if phase == "stopped" { return .resume }
            // A failed provider turn is not a stopped conversation. The Bridge
            // checks the current turn and decision gate again before delivery.
            if needsDecision || ["created", "running", "waiting_capacity", "awaiting_decision",
                                 "awaiting_review", "idle", "error"].contains(phase) { return .send }
            return .refresh
        }

        var mode: Mode { self == .resume ? .resume : .followUp }
        var canSend: Bool { self == .send || self == .resume }
    }
    /// `delivery` is how a follow-up meets a running turn: "now" interrupts it
    /// and delivers at once (never queued).
    /// `messageId` is "msg_" + the request's idempotency key, so the app knows
    /// which outbox row is its own; a resend with it never becomes a second turn.
    struct Payload: Codable {
        let message: String; let requestId: String?; var images: [LAAWorkImagePayload]? = nil; var delivery: String? = nil
        var messageId: String? = nil
    }
    static func delivery(mode: Mode, queue: Bool = false) -> String? { mode == .followUp ? "now" : nil }

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var laaForceReduceMotion
    @Namespace private var glassNamespace
    @ObservedObject var drafts: ComposerDraftStore
    @ObservedObject private var submissions = LAAWorkSessionSubmissionCoordinator.shared
    let sessionID: String
    let readiness: Readiness
    let onCheckState: () -> Void
    let onDecision: () -> Void
    private var effectiveReduceMotion: Bool { reduceMotion || laaForceReduceMotion }
    private var mode: Mode { readiness.mode }
    private var canStart: Bool { readiness.canSend && (mode != .resume || attachments.isEmpty) }
    /// The model · Fast pills, from the session's controls: the follow-up row
    /// keeps them beside the picture, Send and the stop button.
    let settingsRow: AnyView?
    let interrupt: AnyView?
    let actionNotice: String?
    /// A message to quote into the field, from the transcript's 引用.
    let quote: LAAWorkQuoteRequest?
    /// A withdrawn follow-up to put back into the empty field.
    let restore: LAAWorkQuoteRequest?
    /// Told the text and pictures of a follow-up the Bridge accepted, so the
    /// transcript can show it until Paseo's history does.
    let onSent: ((String, [Attachment]) -> Void)?
    let onSuccess: (LAAWorkSession) -> Void
    @State private var focusRequest = 0
    @State private var dismissFocusRequest = 0
    @State private var sendButtonOrigin: CGPoint?
    @State private var text = ""
    @State private var attachments: [Attachment] = []
    @State private var photo: PhotosPickerItem?
    @State private var revision: UInt64 = 0
    @State private var sending = false
    @State private var showResolution = false
    @State private var error: String?
    @State private var held: String?
    @State private var refusedForDecision = false
    @State private var preview: LAAWorkImagePreview.Request?

    init(sessionID: String, readiness: Readiness, drafts: ComposerDraftStore,
         settingsRow: AnyView? = nil, interrupt: AnyView? = nil, actionNotice: String? = nil,
         quote: LAAWorkQuoteRequest? = nil, restore: LAAWorkQuoteRequest? = nil, onCheckState: @escaping () -> Void, onDecision: @escaping () -> Void,
         onSent: ((String, [Attachment]) -> Void)? = nil,
         onSuccess: @escaping (LAAWorkSession) -> Void) {
        self.sessionID = sessionID
        self.readiness = readiness
        self.drafts = drafts
        self.onCheckState = onCheckState
        self.onDecision = onDecision
        self.settingsRow = settingsRow
        self.interrupt = interrupt
        self.actionNotice = actionNotice
        self.quote = quote
        self.restore = restore
        self.onSent = onSent
        self.onSuccess = onSuccess
    }

    private var draftKey: ComposerDraftKey? {
        bridge.deviceID.map { LAAWorkDrafts.key(deviceID: $0, target: "message:\(sessionID)") }
    }
    /// Any reserved submission (in-flight OR unknown): prevents starting a
    /// conflicting second write on the same session while one is pending.
    private var anyPending: ComposerDraftStore.Submission? {
        draftKey.flatMap { LAAWorkDrafts.pending(drafts, key: $0) }
    }
    /// Only genuinely unresolved submissions (excludes active in-flight writes
    /// so normal sends never flash an unconfirmed warning card).
    private var unknownPending: ComposerDraftStore.Submission? {
        draftKey.flatMap { LAAWorkDrafts.unknownPending(drafts, key: $0) }
    }
    private var activePending: ComposerDraftStore.Submission? {
        draftKey.flatMap { LAAWorkDrafts.activePending(drafts, key: $0) }
    }
    private var activePhase: LAAWorkSubmissionPhase? {
        activePending.flatMap { submissions.phase(for: $0.id) }
    }
    private func pendingMode(_ item: ComposerDraftStore.Submission) -> Mode? {
        guard let (body, _) = LAAWorkDrafts.request(item), let payload = try? JSONDecoder().decode(Payload.self, from: body) else {
            return nil
        }
        return payload.requestId == nil ? .followUp : .resume
    }
    private var promptPlaceholder: String { mode == .resume ? "続きの指示" : "追加の指示" }
    private var composerPrefix: String { mode == .resume ? "work.resume.composer" : "work.composer" }
    private var canSubmit: Bool {
        canStart && !sending && anyPending == nil && !drafts.persistenceFailed
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var canAttach: Bool { !sending && anyPending == nil && attachments.count < 4 }

    /// The follow-up row, in the order the owner reads it: the picture, the
    /// model and Fast, then the stop and Send at the trailing edge. Everything
    /// is 36pt on the same glass; only the model name gives way when narrow.
    @ViewBuilder private var actionRow: some View {
        if let settingsRow {
            // The model's whole name never folds inside its capsule: when the
            // row is too narrow, the capsules and Fast take their own line
            // above the picture, stop and Send, as in Chat's composer.
            LAAComposerControlsRow(spacing: LAASpacing.x2, lineSpacing: LAAWrapRow.capsuleLineSpacing) {
                photoButton
                settingsRow
                HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                    if let interrupt { interrupt }
                    sendButton
                }
                .animation(LAAGlassMotion.spring(.snappy, reduceMotion: effectiveReduceMotion), value: interrupt != nil)
            }
        } else {
            HStack(spacing: LAASpacing.x2) {
                photoButton
                Spacer(minLength: LAASpacing.x2)
                HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                    if let interrupt { interrupt }
                    sendButton
                }
                .animation(LAAGlassMotion.spring(.snappy, reduceMotion: effectiveReduceMotion), value: interrupt != nil)
            }
        }
    }

    private var photoButton: some View {
        PhotosPicker(selection: $photo, matching: .images) {
            LAAGlassActionFace(systemImage: "photo", role: .neutral, enabled: canAttach)
        }
        .disabled(!canAttach)
        .accessibilityLabel(Text(verbatim: "Attach Image"))
        .accessibilityIdentifier("work.composer.photo")
    }

    /// The shared glass button; its colour stays as it was before anything
    /// was typed (owner, 2026-11-12), and it is only disabled when it cannot send.
    /// Carries the same Liquid Glass morph identity, press spring, and state
    /// transition as Chat's Send button.
    private var sendButton: some View {
        LAAGlassActionButton(
            systemImage: "arrow.up",
            label: LAACopy.WorkTab.send,
            role: .send,
            enabled: canSubmit,
            identifier: "\(composerPrefix).send",
            glassID: effectiveReduceMotion ? nil : "\(composerPrefix).send",
            namespace: glassNamespace,
            action: { submit() }
        )
        .animation(LAAGlassMotion.crossFade(.tactilePress, reduceMotion: effectiveReduceMotion), value: canSubmit)
        .onGeometryChange(for: CGPoint.self) { proxy in
            let frame = proxy.frame(in: .global)
            return CGPoint(x: frame.midX, y: frame.midY)
        } action: { center in
            sendButtonOrigin = center
        }
        // Keep the AX target on the button rather than any host
        // overlay that can extend into the keyboard during a cached reopen.
        .contentShape(.accessibility, Rectangle())
    }

    /// Attached pictures stay above the field as thumbnails (owner,
    /// 2026-11-12: a name alone could not be checked, and a tap removed it).
    /// A tap opens the picture; only the small × takes it off.
    private var chips: some View {
        LAAWorkAttachmentStrip(attachments: attachments, preview: $preview) { attachment in
            attachments.removeAll { $0.id == attachment.id }
            saveDraft(text)
        }
    }
}

/// Shared by New Session and the follow-up composer.
struct LAAWorkAttachmentStrip: View {
    let attachments: [Attachment]
    @Binding var preview: LAAWorkImagePreview.Request?
    var identifier = "work.composer"
    let remove: (Attachment) -> Void

    var body: some View {
        HStack(spacing: LAASpacing.x3) {
            ForEach(Array(attachments.enumerated()), id: \.element.id) { index, attachment in
                thumbnail(attachment, index: index)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, LAASpace.s8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(identifier).attachments")
    }

    private func thumbnail(_ attachment: Attachment, index: Int) -> some View {
        let image = LAAWorkAttachmentImage.image(attachment)
        return Button {
            let images = attachments.compactMap(LAAWorkAttachmentImage.image)
            guard !images.isEmpty else { return }
            let position = attachments.prefix(index).compactMap(LAAWorkAttachmentImage.image).count
            preview = .init(images: images, index: min(position, images.count - 1))
        } label: {
            LAAWorkAttachmentThumb(image: image)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: attachment.name))
        .accessibilityHint(Text(verbatim: "Open Fullscreen"))
        .accessibilityIdentifier("\(identifier).attachment.\(index)")
        .overlay(alignment: .topTrailing) {
            Button { remove(attachment) } label: {
                LAAIconImage(.close, size: LAAIconSize.inline * LAAType.platformScale)
                    .foregroundStyle(LAAColor.text)
                    .frame(width: LAASpace.s24, height: LAASpace.s24)
                    .laaInteractiveGlass(in: Circle())
                    // A 24 pt mark inside the platform's full transparent target, off the thumbnail's corner.
                    .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(LAATactilePressButtonStyle())
            .offset(x: LAASpace.s12, y: -LAASpace.s12)
            .accessibilityLabel(Text(verbatim: attachment.name + "を外す"))
            .accessibilityIdentifier("\(identifier).attachment.\(index).remove")
        }
    }
}

extension LAAWorkMessageForm {
    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            if mode == .resume {
                Text(verbatim: LAACopy.WorkTab.resumeNewConversation)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
            if activePhase == .reconciling {
                HStack(spacing: LAASpacing.x2) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: "送信結果を確認しています...")
                }
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                .accessibilityIdentifier("work.composer.reconciling")
            }
            if let pending = unknownPending {
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    Label(LAAWorkPresentation.japanese("送信結果は未確認"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(LAAColor.attention)
                    let resume = pendingMode(pending) == .resume
                    Text(verbatim: resume ? "状態を確認したうえで、同じ内容とIDで再照合できます。新しい送信は始めません。"
                                          : LAACopy.WorkTab.unknownFollowUp)
                    Text(verbatim: pending.draft.text).laaTextStyle(.secondary).lineLimit(4)
                    if resume {
                        LAAWorkTextAction(title: LAACopy.WorkTab.checkSuccessor) { Task { await reconcileOrRetry(pending, allowResend: false) } }.disabled(sending)
                    } else {
                        // Read-only check first, then replay the exact same body
                        // and idempotency key only if absent on the Bridge.
                        LAAWorkTextAction(title: LAACopy.WorkTab.resendSameID) { Task { await reconcileOrRetry(pending, allowResend: true) } }
                            .disabled(sending || !LAAWorkDrafts.canRepeat(pending))
                            .accessibilityIdentifier("work.composer.resendSameID")
                        LAAWorkTextAction(title: LAACopy.WorkTab.resolveSend) { showResolution = true }.disabled(sending)
                    }
                }.workCard()
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(LAAColor.attention) }
            if let held {
                Text(verbatim: held).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("work.composer.queued")
            }
            if refusedForDecision {
                LAAWorkTextAction(title: LAACopy.WorkTab.openPendingDecision, action: onDecision).foregroundStyle(LAAColor.link)
            } else if readiness == .refresh || readiness == .confirmStop {
                LAAWorkTextAction(title: LAACopy.WorkTab.refreshStatus, action: onCheckState).foregroundStyle(LAAColor.link)
            }
            if !attachments.isEmpty { chips }
            if mode == .resume && !attachments.isEmpty {
                Text(verbatim: LAACopy.WorkTab.resumeRemoveImages).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
            LAAWorkComposer(text: $text, revision: $revision, placeholder: promptPlaceholder,
                            enabled: !sending && anyPending == nil && !drafts.persistenceFailed, canSend: canStart,
                            onChange: saveDraft, onSubmit: { submit() },
                            submitLabel: mode == .resume ? LAACopy.WorkTab.startSuccessor : LAACopy.WorkTab.send,
                            accessibilityPrefix: mode == .resume ? "work.resume.composer" : "work.composer",
                            onImage: mode == .followUp ? addImage : nil,
                            compact: mode == .followUp, focusRequest: focusRequest,
                            dismissFocusRequest: dismissFocusRequest)
            if mode == .followUp { actionRow }
            if let actionNotice {
                Text(verbatim: actionNotice).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if drafts.persistenceFailed {
                Text(verbatim: "下書きを保存できません。送信せず、端末の保存状態を確認してください。")
                    .foregroundStyle(LAAColor.attention).laaTextStyle(.secondary)
            }
        }
        .task(id: bridge.revision) {
            guard let key = draftKey else { return }
            revision &+= 1
            text = drafts.draft(for: key).text
            attachments = drafts.draft(for: key).attachments
            #if DEBUG
            // The UI tests cannot drive the system photo picker: they ask for
            // two drawn pictures instead, through the same path a pick takes.
            if mode == .followUp, attachments.isEmpty,
               ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_WORK_ATTACHMENTS") {
                LAAWorkMessageForm.samplePictures().forEach(addImage)
            }
            #endif
            if let persisted = LAAWorkDrafts.unknownPending(drafts, key: key),
               let outcome = await submissions.reconcilePersistedMessage(key: key, sessionID: sessionID,
                                                                         drafts: drafts, transport: .live(bridge)) {
                applyMessageOutcome(outcome, item: persisted)
            }
        }
        .onChange(of: quote) { _, request in
            guard let request, mode == .followUp, anyPending == nil, !sending else { return }
            text = LAAWorkQuoteRequest.inserting(LAAWorkQuoteRequest.markdown(request.text), into: text)
            revision &+= 1
            saveDraft(text)
            focusRequest &+= 1
        }
        .onChange(of: restore) { _, request in
            guard let request, mode == .followUp, anyPending == nil, !sending,
                  text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            text = request.text
            revision &+= 1
            saveDraft(text)
            held = nil
            focusRequest &+= 1
        }
        .onChange(of: photo) { _, selected in
            Task { @MainActor in
                if let data = try? await selected?.loadTransferable(type: Data.self), let image = UIImage(data: data) { addImage(image) }
                photo = nil
            }
        }
        .laaImagePreview($preview)
        .confirmationDialog(LAAWorkPresentation.japanese("送信状況を確認しましたか？"), isPresented: $showResolution, titleVisibility: .visible) {
            if let pending = unknownPending, mode == .followUp {
                Button(LAACopy.WorkTab.confirmSent) { resolve(pending, restoring: false) }
                Button(LAACopy.WorkTab.restoreDraft) { resolve(pending, restoring: true) }
            }
            Button(LAACopy.WorkTab.hold, role: .cancel) { }
        } message: {
            Text(verbatim: "ログや回答を確認してください。未送信と確認できた場合だけ下書きに戻せます。判断できない場合は保留してください。")
        }
    }

    #if DEBUG
    static func samplePictures() -> [UIImage] {
        let size = CGSize(width: 1200, height: 900)
        let palettes: [(UIColor, UIColor, String)] = [
            (UIColor(LAAColor.background), UIColor(LAAColor.link), "doc.richtext"),
            (UIColor(LAAColor.text), UIColor(LAAColor.decorativeTan), "chart.bar.xaxis"),
        ]
        return palettes.map { paper, ink, symbol in
            UIGraphicsImageRenderer(size: size).image { context in
                paper.setFill(); context.fill(CGRect(origin: .zero, size: size))
                ink.setFill()
                context.fill(CGRect(x: 120, y: 140, width: 960, height: 14))
                context.fill(CGRect(x: 120, y: 746, width: 520, height: 14))
                let configuration = UIImage.SymbolConfiguration(pointSize: 300, weight: .light)
                UIImage(systemName: symbol, withConfiguration: configuration)?
                    .withTintColor(ink, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: 380, y: 230, width: 440, height: 440))
            }
        }
    }
    #endif

    /// The JPEG a Work Session picture goes up as: at most `maxBytes` (four fit the Bridge's
    /// 4 MiB image budget) with the longest side capped at 1600 pixels. The renderer works at
    /// scale 1 — at the screen's scale an iPhone screenshot came out three times that size and
    /// was refused — and quality, then size, steps down until the picture fits, so an ordinary
    /// screenshot or photo goes up without asking the owner to shrink it.
    static func attachmentJPEG(_ image: UIImage, maxBytes: Int = 900_000) -> Data? {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let longest = max(pixels.width, pixels.height)
        guard longest > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        var tried = Set<Int>()
        for cap: CGFloat in [1600, 1280, 1024, 800] {
            let side = min(cap, longest)
            guard tried.insert(Int(side.rounded())).inserted else { continue }
            let factor = side / longest
            let size = CGSize(width: max(1, (pixels.width * factor).rounded()), height: max(1, (pixels.height * factor).rounded()))
            let resized = UIGraphicsImageRenderer(size: size, format: format).image { context in
                // laa-design:allow hard-colour jpeg-upload-matte (JPEG has no alpha: the upload is flattened on white; never drawn as app UI)
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            for quality: CGFloat in [0.7, 0.55, 0.4] {
                if let data = resized.jpegData(compressionQuality: quality), data.count <= maxBytes { return data }
            }
        }
        return nil
    }

    static func picture(_ image: UIImage, number: Int) -> Attachment? {
        guard let data = attachmentJPEG(image) else { return nil }
        return Attachment(id: UUID().uuidString, name: "画像\(number)", uri: "data:image/jpeg;base64," + data.base64EncodedString(), mimeType: "image/jpeg", kind: .image)
    }

    private func addImage(_ image: UIImage) {
        guard attachments.count < 4 else { error = "画像は4枚までです。"; return }
        guard let picture = Self.picture(image, number: attachments.count + 1) else { error = "画像を小さくして再追加してください。"; return }
        attachments.append(picture)
        saveDraft(text)
    }

    private func resolve(_ item: ComposerDraftStore.Submission, restoring: Bool) {
        guard !sending, unknownPending?.id == item.id else { return }
        guard drafts.finishSubmission(item.id, restoring: restoring) else {
            error = "確認結果を端末に保存できませんでした。"; return
        }
        if restoring, let draftKey {
            revision &+= 1
            text = drafts.draft(for: draftKey).text
            attachments = drafts.draft(for: draftKey).attachments
        }
        error = nil
    }

    private func saveDraft(_ value: String) {
        guard let key = draftKey else { return }
        if !drafts.save(ComposerDraft(text: value, attachments: attachments), for: key) {
            error = "下書きを端末に保存できませんでした。"
        }
    }

    /// Collapse the submitted draft in the same animated transaction as keyboard
    /// dismissal, matching Chat's `ComposerBar.collapseSubmittedDraft`.
    private func collapseSubmittedDraft() {
        dismissFocusRequest &+= 1
        let updates = {
            revision &+= 1
            text = ""
            attachments = []
        }
        if effectiveReduceMotion {
            updates()
        } else {
            withAnimation(ConduitMotion.response) {
                updates()
            }
        }
    }

    private func submit() {
        guard let key = draftKey, canSubmit else { return }
        error = nil; held = nil; refusedForDecision = false
        let message = text
        let images = attachments.compactMap(LAAWorkImagePayload.picture)
        guard images.count == attachments.count else { error = "画像を読み込めません。追加し直してください。"; return }
        let idempotency = LAABridgeIdempotencyKey()
        let payload = Payload(message: message, requestId: mode == .resume ? UUID().uuidString.lowercased() : nil, images: images.isEmpty ? nil : images,
                              delivery: Self.delivery(mode: mode),
                              messageId: mode == .followUp ? "msg_" + idempotency.value : nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(payload),
              let item = LAAWorkDrafts.reserve(drafts, key: key, text: message, body: data,
                                               idempotency: idempotency, attachments: attachments) else {
            Haptics.error()
            error = "送信前に下書きと要求IDを保存できませんでした。"; return
        }
        collapseSubmittedDraft()
        #if targetEnvironment(macCatalyst)
        let effectOrigin = sendButtonOrigin
        #else
        let effectOrigin: CGPoint? = nil
        #endif
        LAASendEffect.trigger(id: item.id, reduceMotion: effectiveReduceMotion, origin: effectOrigin)
        Haptics.medium()
        Task { await perform(item) }
    }

    @MainActor private func perform(_ item: ComposerDraftStore.Submission) async {
        sending = true
        defer { sending = false }
        let outcome = await submissions.submitMessage(item, sessionID: sessionID, drafts: drafts, transport: .live(bridge))
        applyMessageOutcome(outcome, item: item)
    }

    @MainActor private func reconcileOrRetry(_ item: ComposerDraftStore.Submission, allowResend: Bool) async {
        sending = true
        defer { sending = false }
        let outcome = await submissions.reconcileOrRetryMessage(item, sessionID: sessionID, drafts: drafts,
                                                                transport: .live(bridge), allowResend: allowResend)
        applyMessageOutcome(outcome, item: item)
    }

    @MainActor private func applyMessageOutcome(_ outcome: LAAWorkSessionSubmissionCoordinator.MessageOutcome,
                                                item: ComposerDraftStore.Submission) {
        switch outcome {
        case .confirmed(let result, let requestMode, let heldEngineDown, _):
            error = nil
            refusedForDecision = false
            if requestMode == .followUp {
                if heldEngineDown {
                    held = LAACopy.WorkTab.followUpHeldEngineDown
                }
                onSent?(item.draft.text, item.draft.attachments)
            }
            onSuccess(result)
        case .rejected(let failure, let message, let restoredDraft):
            if restoredDraft, let draftKey {
                revision &+= 1
                text = drafts.draft(for: draftKey).text
                attachments = drafts.draft(for: draftKey).attachments
            }
            refusedForDecision = failure.code == "pending_decision_requires_reply"
            error = refusedForDecision ? LAACopy.WorkTab.followUpDecisionDraft : message
            Haptics.error()
            if ["pending_decision_requires_reply", "session_stopped", "stop_unconfirmed"].contains(failure.code ?? "") {
                onCheckState()
            }
        case .unconfirmed(_, let message):
            refusedForDecision = false
            error = message
            Haptics.error()
        case .localFailure(let message):
            error = message
            Haptics.error()
        }
    }
}

private struct LAAWorkAttachmentThumb: View {
    let image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(LAAColor.secondaryText)
            }
        }
        .frame(width: 56, height: 56)
        .background(LAAColor.subtleSurface)
        .clipShape(RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous).strokeBorder(LAAColor.separator, lineWidth: 0.5) }
    }
}
#endif
