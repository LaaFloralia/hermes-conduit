#if LAA_BUILD
import LAAKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Editing a note as formatted Markdown: headings, lists, checkboxes and
/// tables read the way the saved note will, and the format bar changes the
/// block under the caret. The Markdown itself is still the document — nothing
/// is converted to a private rich-text format.
struct LAAMarkdownEditor: View {
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var model: LAAMarkdownDocumentModel
    @StateObject private var session = LAAMarkdownEditingSession()
    private struct AttachmentSelection: Identifiable { let id: UUID }
    @State private var attachmentSelection: AttachmentSelection?
    @State private var attachmentSource = ""
    @State private var heights: [UUID: CGFloat] = [:]
    @State private var photoPickerOpen = false
    @State private var filesOpen = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var imageInsertion: LAAMarkdownDocumentModel.ImageInsertion?
    @State private var imageTask: Task<Void, Never>?
    @State private var imageNotice: String?

    struct AttachmentVault { let root: URL; let notePath: String }
    let attachmentVault: AttachmentVault?
    let autoFocus: Bool
    let isEnabled: Bool
    var title: String? = nil
    var breadcrumb: String? = nil
    var status: String? = nil
    var readingPositions: LAABrainReadingPositions? = nil
    var positionKey = ""
    var attachments: ((String) -> AnyView)? = nil
    var footer: AnyView?
    var onOpenLink: ((String) -> Void)? = nil
    /// The draft as the save sheet holds it; a change that the editor did not
    /// make (a restored version, the other side of a conflict) reloads the
    /// document instead of leaving the old text under the caret.
    private let incomingText: String

    init(text: String, autoFocus: Bool = false, isEnabled: Bool = true,
         title: String? = nil, breadcrumb: String? = nil, status: String? = nil,
         readingPositions: LAABrainReadingPositions? = nil, positionKey: String = "",
         attachments: ((String) -> AnyView)? = nil, footer: AnyView? = nil, attachmentVault: AttachmentVault? = nil,
         onOpenLink: ((String) -> Void)? = nil,
         onChange: @escaping (String) -> Void) {
        _model = StateObject(wrappedValue: LAAMarkdownDocumentModel(text: text, onChange: onChange))
        self.incomingText = text
        self.autoFocus = autoFocus
        self.isEnabled = isEnabled
        self.title = title; self.breadcrumb = breadcrumb; self.status = status
        self.readingPositions = readingPositions; self.positionKey = positionKey
        self.onOpenLink = onOpenLink; self.attachments = attachments; self.footer = footer; self.attachmentVault = attachmentVault
    }

    var body: some View {
        GeometryReader { geometry in
            let canvas = desktop ? LAACanvas.mac : .iphone
            let margin = typeSize.isAccessibilitySize ? canvas.marginCompact : canvas.margin
            let available = max(0, geometry.size.width - margin * 2)
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x3) {
                    if let title {
                        VStack(alignment: .leading, spacing: LAASpacing.x2) {
                            if let breadcrumb, !breadcrumb.isEmpty {
                                Text(verbatim: breadcrumb).laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.secondaryText).lineLimit(1)
                            }
                            LAADocTitle(title: title).accessibilityIdentifier("laa.brain.note.title")
                            if let status {
                                Text(verbatim: status).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                                    .accessibilityIdentifier("laa.brain.edit.status")
                            }
                        }.padding(.bottom, LAASpacing.x3)
                    }
                    if let imageNotice {
                        Label { Text(verbatim: imageNotice) } icon: { Image(systemName: "exclamationmark.circle") }
                            .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                            .accessibilityIdentifier("laa.markdown.image.notice")
                    }
                    ForEach(model.segments) { segment in
                        segmentView(segment)
                    }
                    if !session.isEditing, let footer { footer }
                }
                .frame(width: desktop ? min(available, canvas.readingMeasure) : available, alignment: .leading)
                .padding(.horizontal, margin)
                .padding(.vertical, LAASpacing.x6)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .modifier(BrainEditorReadingPosition(store: readingPositions, key: positionKey))
            .modifier(LAADocPaperTopEdge())
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if session.isEditing {
                    LAAMarkdownFormatBar(session: session, imageAction: attachmentVault == nil || !isEnabled ? nil : chooseImage,
                                         imageBusy: imageTask != nil)
                        .padding(.horizontal, LAASpacing.x3)
                        .padding(.vertical, LAASpacing.x1)
                }
            }
        }
        .background(LAAColor.surface.ignoresSafeArea())
        .modifier(LAAMarkdownImageDrop(enabled: desktop && attachmentVault != nil && isEnabled, perform: acceptProvider))
        .photosPicker(isPresented: $photoPickerOpen, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            writeImage { try await item.loadTransferable(type: Data.self) }
        }
        .fileImporter(isPresented: $filesOpen, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { showImageFailure(); return }
            writeImage {
                try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size <= 96 * 1024 * 1024 else { throw LAABrainVaultError.tooLarge }
                    return try Data(contentsOf: url, options: .mappedIfSafe)
                }.value
            }
        }
        .onDisappear { imageTask?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in session.editingChanged(true) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in session.editingChanged(false) }
        .sheet(item: $attachmentSelection) { selected in
            NavigationStack {
                TextEditor(text: $attachmentSource).font(.body.monospaced()).padding(LAASpacing.x4)
                    .navigationTitle(String("Attachment Link"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(String("Cancel")) { attachmentSelection = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String("Apply")) { model.updateAttachment(selected.id, source: attachmentSource); attachmentSelection = nil }
                        }
                    }
            }
        }
        .onAppear { session.onInsertTable = { insertTable() } }
        .onChange(of: incomingText) { _, newValue in
            // Only a draft the editor did not produce (a restored version or
            // the other side of a conflict) reaches this: the editor's own
            // edits already equal the model's text.
            guard newValue != model.sourceText else { return }
            session.resignForStructureChange()
            session.undoManager.removeAllActions()
            model.reload(newValue)
        }
    }

    @ViewBuilder private func segmentView(_ segment: LAAMarkdownDocumentModel.Segment) -> some View {
        switch segment.content {
        case .text(let text):
            LAAMarkdownTextView(
                text: text,
                session: session,
                height: Binding(get: { heights[segment.id] ?? LAASpacing.minimumTouchTarget },
                                set: { heights[segment.id] = $0 }),
                autoFocus: autoFocus && firstTextSegment == segment.id,
                isEnabled: isEnabled,
                identifier: "laa.brain.edit.text",
                segmentID: segment.id,
                onOpenLink: onOpenLink,
                onPasteImage: desktop && attachmentVault != nil ? { _ = acceptProvider($0) } : nil,
                onTextChange: { model.updateText(segment.id, text: $0) },
                onSelectionChange: { _ in model.activeTextSegment = segment.id }
            )
            .frame(height: heights[segment.id] ?? LAASpacing.minimumTouchTarget)
            .id(segment.id)
        case .attachment(let source):
            Group {
                if let attachments { attachments(source) }
                else { Text(verbatim: source).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }.id(segment.id)
                .contextMenu { Button(String("Edit Link")) { attachmentSource = source; attachmentSelection = AttachmentSelection(id: segment.id) } }
        case .table:
            LAAMarkdownTableEditor(model: model, segmentID: segment.id)
                .id(segment.id)
        }
    }

    private func chooseImage() {
        guard captureInsertion() else { return }
        if desktop { filesOpen = true } else { photoPickerOpen = true }
    }

    private func captureInsertion() -> Bool {
        guard imageTask == nil, attachmentVault != nil, isEnabled, let view = session.textView,
              view.acceptsLiveStyling, let insertion = model.imageInsertion(at: view.selectedRange),
              view.segmentID == insertion.segmentID else { return false }
        let source = view.textStorage.string as NSString
        let start = LAAMarkdownFormat.paragraph(in: source, at: insertion.selection.location)
        let end = LAAMarkdownFormat.paragraph(in: source, at: NSMaxRange(insertion.selection))
        guard start.location == end.location, view.literalKind(at: start.location) == nil else {
            showImageFailure(); return false
        }
        imageInsertion = insertion
        imageNotice = nil
        return true
    }

    private func acceptProvider(_ provider: NSItemProvider) -> Bool {
        guard captureInsertion(), let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return false }
        writeImage {
            try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type) { bytes, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: bytes) }
                }
            }
        }
        return true
    }

    private func writeImage(loading: @escaping @MainActor () async throws -> Data?) {
        guard let vault = attachmentVault, let insertion = imageInsertion, let view = session.textView, imageTask == nil else { return }
        imageInsertion = nil
        imageTask = Task { @MainActor [weak view] in
            defer { imageTask = nil }
            do {
                guard let data = try await loading() else { throw LAABrainVaultError.unreadable }
                try Task.checkCancellation()
                guard model.contains(insertion) else { showImageFailure(); return }
                let job = Task.detached(priority: .userInitiated) {
                    try LAABrainLocalVault.writeAttachment(root: vault.root, notePath: vault.notePath, image: data)
                }
                let filename = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                try Task.checkCancellation()
                guard let view, view.window != nil, view.segmentID == insertion.segmentID,
                      view.text == insertion.source,
                      model.insertImage(filename, at: insertion, undoManager: session.undoManager,
                                        restoreSelection: { [weak session] in session?.scheduleAttachmentSelection($0, $1) }) != nil else {
                    let japanese = AppLocalization.formattingLocale.language.languageCode?.identifier == "ja"
                    imageNotice = japanese ? "画像は保存されました。挿入するには ![[\(filename)]] を入力してください。"
                        : "Image saved. Add ![[\(filename)]] to insert it."
                    return
                }
            } catch is CancellationError { return }
            catch { showImageFailure() }
        }
    }

    private func showImageFailure() {
        let japanese = AppLocalization.formattingLocale.language.languageCode?.identifier == "ja"
        imageNotice = japanese ? "画像を挿入できませんでした。" : "Could not insert the image."
    }

    private var firstTextSegment: UUID? {
        model.segments.first { if case .text = $0.content { return true }; return false }?.id
    }

    private func insertTable() {
        guard model.insertTable(selection: session.selection, into: model.activeTextSegment) else { return }
        session.resignForStructureChange()
    }
}
private struct LAAMarkdownImageDrop: ViewModifier {
    let enabled: Bool
    let perform: (NSItemProvider) -> Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [.image], isTargeted: nil) { providers in
                providers.first.map(perform) ?? false
            }
        } else { content }
    }
}

private struct BrainEditorReadingPosition: ViewModifier {
    let store: LAABrainReadingPositions?
    let key: String
    @ViewBuilder func body(content: Content) -> some View {
        if let store { content.modifier(LAABrainReadingPosition(store: store, key: key, loaded: true, hasAnchor: false)) }
        else { content }
    }
}
#endif
