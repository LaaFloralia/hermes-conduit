#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

struct LAABrainCreateView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var phoneTitleSize = LAACanvas.iphone.title
    @ScaledMetric(relativeTo: .largeTitle) private var desktopTitleSize = LAACanvas.mac.title
    @Binding var pending: LAABrainPending?
    let open: (LAABrainCreated) -> Void
    @StateObject private var editorSession = LAAMarkdownEditingSession()
    @State private var name: String
    @State private var content: String
    @State private var scopeAllowed: Bool?
    @State private var scopeError: LAABridgeError?
    @State private var saving = false
    @State private var failure: String?
    @State private var created: LAABrainCreated?
    @State private var pendingLoaded = false
    @State private var bodyFocusRequestID = 0
    @StateObject private var remoteImageCache = LAABrainRemoteImageCache()
    @FocusState private var nameFocused: Bool
    #if DEBUG
    @State private var fixtureDidMark = false
    #endif
    private let pendingStore = LAABrainPendingStore()

    init(pending: Binding<LAABrainPending?>, open: @escaping (LAABrainCreated) -> Void) {
        self._pending = pending
        self.open = open
        let existing = pending.wrappedValue?.request
        _name = State(initialValue: existing.map { String($0.path.dropFirst("Inbox/".count).dropLast(3)) } ?? "")
        _content = State(initialValue: existing?.content ?? "")
    }

    private var saveDisabled: Bool {
        !pendingLoaded || saving
            || (pending != nil && pending?.deviceID != LAABrainData.deviceID(bridge))
            || (pending == nil && (scopeAllowed != true || LAABrainCreateBody.make(name: name, content: content) == nil))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let created {
                    createdResultView(created)
                } else {
                    composerView
                }
            }
            .navigationTitle(Text(verbatim: LAACopy.Brain.newNote))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton { dismiss() }.accessibilityIdentifier("laa.brain.create.close").disabled(saving)
                }
                if created == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            #if DEBUG
                            if LAABrainData.isMarkedTextFixture {
                                LAABrainData.fixtureMarkedAtSave = LAABrainMarkedTextFixture.hasMarkedText()
                            }
                            #endif
                            editorSession.commitPendingInput()
                            Task { await save() }
                        } label: {
                            if saving { ProgressView() }
                            else { Text(verbatim: pending == nil ? LAACopy.Brain.save : LAACopy.Brain.checkAgain).fontWeight(.semibold) }
                        }
                        .disabled(saveDisabled)
                        .accessibilityIdentifier("laa.brain.save")
                    }
                }
                #if DEBUG
                if created == nil {
                    ToolbarItemGroup(placement: .bottomBar) {
                        if LAABrainData.isTestFixture {
                            Button {
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            } label: { Text(verbatim: "Dismiss Keyboard") }
                            .accessibilityIdentifier("laa.brain.fixture.dismissKeyboard")
                        }
                        if LAABrainData.isMarkedTextFixture {
                            Button { fixtureDidMark = LAABrainMarkedTextFixture.compose() }
                                label: { Text(verbatim: "作成") }
                                .accessibilityIdentifier("laa.brain.fixture.compose")
                        }
                    }
                }
                #endif
            }
            .interactiveDismissDisabled(saving)
            .presentationDragIndicator(.visible)
            .tint(LAAColor.link)
            .task {
                do {
                    if let saved = try pendingStore.read() {
                        pending = saved
                        name = String(saved.request.path.dropFirst("Inbox/".count).dropLast(3))
                        content = saved.request.content
                    }
                    pendingLoaded = true
                } catch { failure = LAABridgeError.keychain.japaneseText }
                await checkScope()
            }
        }
    }

    private func createdResultView(_ created: LAABrainCreated) -> some View {
        Form {
            Section {
                Label { Text(verbatim: "新規メモを保存しました") } icon: { Image(systemName: "checkmark.circle") }
                Text(verbatim: created.path).textSelection(.enabled).accessibilityIdentifier("laa.brain.createdPath")
                if created.suffixApplied { Text(verbatim: "同名のメモがあるため、別の名前で保存しました。") }
                Button { open(created) } label: { Text(verbatim: LAACopy.Brain.openNote) }
            }
            #if DEBUG
            if LAABrainData.isMarkedTextFixture {
                Text(verbatim: LAABrainData.fixtureMarkedAtSave ? "marked" : "unmarked")
                    .accessibilityIdentifier("laa.brain.fixture.markedAtSave")
                Text(verbatim: LAABrainData.fixtureSubmittedContent ?? "missing")
                    .accessibilityIdentifier("laa.brain.fixture.submittedContent")
            }
            #endif
        }
        .laaTextStyle(.body)
        .scrollContentBackground(.hidden)
        .background(LAAColor.background)
    }

    private var composerView: some View {
        let canvas = desktop ? LAACanvas.mac : .iphone
        let margin = typeSize.isAccessibilitySize ? canvas.marginCompact : canvas.margin
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                Text(verbatim: "Inbox")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                TextField(text: $name) { Text(verbatim: LAACopy.Brain.name) }
                    .laaInputTextFont()
                    .foregroundStyle(LAAColor.text)
                    .focused($nameFocused)
                    .accessibilityIdentifier("laa.brain.newName")
                    .submitLabel(.next)
                    .onSubmit {
                        nameFocused = false
                        bodyFocusRequestID += 1
                    }
                    .disabled(pending != nil || saving)
                Text(verbatim: "Inboxにメモとして保存します。同じ名前のメモは上書きしません。本文は48KBまでです。")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                if scopeAllowed == false {
                    Text(verbatim: "メモを新規作成する権限がありません。Macで権限を付けた接続コードを発行し、再接続してください。")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                } else if let scopeError, pending == nil {
                    HStack(spacing: LAASpacing.x2) {
                        Text(verbatim: scopeError.japaneseText)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.attention)
                        Button { Task { await checkScope() } } label: {
                            Text(verbatim: LAACopy.Brain.checkPermission)
                                .laaTextStyle(.secondary)
                                .laaControlHitTarget()
                        }
                    }
                }
                if let failure {
                    Text(verbatim: failure)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                }
                if pending != nil {
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Text(verbatim: pending?.deviceID == LAABrainData.deviceID(bridge)
                             ? "保存結果が不明です。同じ操作を再確認します。別のメモとして作り直す前にInboxを確認してください。"
                             : "接続が変わったため、この操作は再送できません。別のメモとして作り直す前にInboxを確認してください。")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.attention)
                        Button { _ = clearPending() } label: {
                            Text(verbatim: LAACopy.Brain.checkInbox)
                                .laaTextStyle(.secondary)
                                .laaControlHitTarget()
                        }
                    }
                }
                #if DEBUG
                if LAABrainData.isMarkedTextFixture {
                    Text(verbatim: fixtureDidMark ? "marked" : "unmarked")
                        .accessibilityIdentifier("laa.brain.fixture.didMark")
                }
                #endif
            }
            .frame(maxWidth: desktop ? canvas.readingMeasure : .infinity, alignment: .leading)
            .padding(.horizontal, margin)
            .padding(.top, LAASpacing.x4)
            .padding(.bottom, LAASpacing.x3)
            .frame(maxWidth: .infinity, alignment: .center)
            .background(LAAColor.surface)

            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)

            LAAMarkdownEditor(
                text: content,
                autoFocus: false,
                isEnabled: pending == nil && !saving,
                alwaysShowFormatBar: true,
                session: editorSession,
                textIdentifier: "laa.brain.newContent",
                focusRequestID: bodyFocusRequestID,
                placeholder: "本文を入力（Markdown対応）",
                attachments: { source in AnyView(remoteAttachmentPreviews(source)) },
                attachmentWriter: (scopeAllowed == true && pending == nil) ? makeRemoteAttachmentWriter() : nil
            ) { changed in
                content = changed
            }
        }
        .background(LAAColor.surface.ignoresSafeArea())
    }

    private func makeRemoteAttachmentWriter() -> @Sendable (Data) async throws -> String {
        let session = bridge
        let cache = remoteImageCache
        return { imageData in
            let jpeg = try LAABrainLocalVault.jpegData(from: imageData)
            let uploaded = try await LAABrainData.uploadAttachment(jpeg: jpeg, bridge: session)
            if let image = UIImage(data: jpeg) {
                await MainActor.run {
                    cache.store(image, for: uploaded.filename)
                }
            }
            return uploaded.filename
        }
    }

    @ViewBuilder private func remoteAttachmentPreviews(_ source: String) -> some View {
        let spec = LAABrainEmbedSpec.parse(source)
        let target = spec?.target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if let image = remoteImageCache.image(for: target) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(verbatim: target.isEmpty ? "Image" : target))
                .accessibilityIdentifier("laa.brain.embed.image")
        } else {
            Label {
                Text(verbatim: target.isEmpty ? source : target)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            } icon: {
                Image(systemName: "photo")
                    .foregroundStyle(LAAColor.link)
            }
            .padding(LAASpacing.x3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.card))
        }
    }

    @MainActor private func checkScope() async {
        do {
            let device: LAABrainDevice = try await LAABrainData.read("/v1/me", bridge: bridge)
            scopeAllowed = device.scopes.contains("brain:create")
            scopeError = nil
        } catch is CancellationError { return }
        catch let error as LAABridgeError { scopeAllowed = nil; scopeError = error }
        catch { scopeAllowed = nil; scopeError = .invalidResponse }
    }

    @MainActor private func save() async {
        let reconciling = pending != nil
        saving = true; failure = nil
        defer { saving = false }
        do {
            let attempt: LAABrainPending
            if let pending {
                guard pending.deviceID == LAABrainData.deviceID(bridge) else { return }
                attempt = pending
            }
            else {
                guard let request = LAABrainCreateBody.make(name: name, content: content), let deviceID = LAABrainData.deviceID(bridge) else { return }
                attempt = LAABrainPending(request: request, bytes: try JSONEncoder().encode(request), keyValue: LAABridgeIdempotencyKey().value, deviceID: deviceID)
                try pendingStore.save(attempt)
                pending = attempt
            }
            guard let key = LAABridgeIdempotencyKey(restoring: attempt.keyValue) else { throw LAABridgeError.keychain }
            let result: LAABrainCreated = try await LAABrainData.write(body: attempt.bytes, key: key, bridge: bridge)
            try pendingStore.clear()
            pending = nil; created = result
        } catch let error as LAABridgeHTTPError {
            if reconciling && [400, 403, 413].contains(error.status) {
                failure = "以前の保存結果を確定できません。Inboxを確認してから次の操作を行ってください。"
            } else if error.status == 403 {
                if clearPending() {
                    failure = "この端末に新規作成の権限がないか、Inboxへの作成が許可されていません。接続権限とMac側の設定を確認してください。"
                }
            } else if error.status == 400 || error.status == 413 {
                if clearPending() { failure = "名前または本文を保存できません。名前と本文の長さを確認してください。" }
            } else if let code = error.code,
                      ["request_id_conflict", "idempotency_outcome_unknown", "brain_create_unverified", "brain_journal_incomplete"].contains(code) {
                failure = "保存結果を確定できません。Inboxを確認してから次の操作を行ってください。"
            } else {
                failure = error.legacyError.japaneseText
            }
        } catch let error as LAABridgeError {
            if reconciling {
                failure = error.japaneseText
            } else if error == .forbidden {
                if clearPending() { failure = "この端末に新規作成の権限がないか、Inboxへの作成が許可されていません。接続権限とMac側の設定を確認してください。" }
            } else if case .other(let status, _) = error, status == 400 || status == 413 {
                if clearPending() { failure = "名前または本文を保存できません。名前と本文の長さを確認してください。" }
            } else {
                failure = error.japaneseText
            }
        } catch is CancellationError { return }
        catch { failure = LAABridgeError.invalidResponse.japaneseText }
    }

    private func clearPending() -> Bool {
        do { try pendingStore.clear(); pending = nil; return true }
        catch { failure = LAABridgeError.keychain.japaneseText; return false }
    }
}

@MainActor private final class LAABrainRemoteImageCache: ObservableObject {
    @Published private var images: [String: UIImage] = [:]

    func store(_ image: UIImage, for filename: String) {
        images[filename] = image
    }

    func image(for target: String) -> UIImage? {
        images[target] ?? images[URL(fileURLWithPath: target).lastPathComponent]
    }
}

#if DEBUG
/// Exercises the same UITextInput marked range that an IME uses, without a
/// particular simulator keyboard layout or a live vault.
@MainActor private enum LAABrainMarkedTextFixture {
    private static func activeTextView(in view: UIView) -> UITextView? {
        if view.isFirstResponder { return view as? UITextView }
        for child in view.subviews {
            if let found = activeTextView(in: child) { return found }
        }
        return nil
    }

    private static func activeTextView() -> UITextView? {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                if let found = activeTextView(in: window) { return found }
            }
        }
        return nil
    }

    static func compose() -> Bool {
        guard let view = activeTextView() else { return false }
        view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0))
        view.delegate?.textViewDidChange?(view)
        return view.markedTextRange != nil
    }

    static func hasMarkedText() -> Bool { activeTextView()?.markedTextRange != nil }
}
#endif
#endif
