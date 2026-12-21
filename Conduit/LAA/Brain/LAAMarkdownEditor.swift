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
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model: LAAMarkdownDocumentModel
    @StateObject private var session: LAAMarkdownEditingSession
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
    /// A zero-size view inside the scroll view, for the heading scroll.
    @State private var scrollProbe = UIView()

    struct AttachmentVault { let root: URL; let notePath: String }
    let attachmentVault: AttachmentVault?
    let attachmentWriter: (@Sendable (Data) async throws -> String)?
    let autoFocus: Bool
    let isEnabled: Bool
    var alwaysShowFormatBar = false
    var textIdentifier = "laa.brain.edit.text"
    var focusRequestID = 0
    var placeholder: String? = nil
    var title: String? = nil
    var breadcrumb: String? = nil
    var status: String? = nil
    var readingPositions: LAABrainReadingPositions? = nil
    var positionKey = ""
    /// A heading to open at (a Chat link's `#heading`); the saved reading
    /// position yields to it.
    var anchor: String? = nil
    var attachments: ((String) -> AnyView)? = nil
    var footer: AnyView?
    var onOpenLink: ((String) -> Void)? = nil
    private let latestOnChange: (String) -> Void
    /// The draft as the save sheet holds it; a change that the editor did not
    /// make (a restored version, the other side of a conflict) reloads the
    /// document instead of leaving the old text under the caret.
    private let incomingText: String

    init(text: String, autoFocus: Bool = false, isEnabled: Bool = true,
         alwaysShowFormatBar: Bool = false,
         session: LAAMarkdownEditingSession? = nil,
         textIdentifier: String = "laa.brain.edit.text",
         focusRequestID: Int = 0,
         placeholder: String? = nil,
         title: String? = nil, breadcrumb: String? = nil, status: String? = nil,
         readingPositions: LAABrainReadingPositions? = nil, positionKey: String = "",
         anchor: String? = nil,
         attachments: ((String) -> AnyView)? = nil, footer: AnyView? = nil,
         attachmentVault: AttachmentVault? = nil,
         attachmentWriter: (@Sendable (Data) async throws -> String)? = nil,
         onOpenLink: ((String) -> Void)? = nil,
         onChange: @escaping (String) -> Void) {
        _model = StateObject(wrappedValue: LAAMarkdownDocumentModel(text: text, onChange: onChange))
        _session = StateObject(wrappedValue: session ?? LAAMarkdownEditingSession())
        self.incomingText = text
        self.latestOnChange = onChange
        self.autoFocus = autoFocus
        self.isEnabled = isEnabled
        self.alwaysShowFormatBar = alwaysShowFormatBar
        self.textIdentifier = textIdentifier
        self.focusRequestID = focusRequestID
        self.placeholder = placeholder
        self.title = title; self.breadcrumb = breadcrumb; self.status = status
        self.readingPositions = readingPositions; self.positionKey = positionKey
        self.anchor = anchor
        self.onOpenLink = onOpenLink; self.attachments = attachments; self.footer = footer
        self.attachmentVault = attachmentVault
        self.attachmentWriter = attachmentWriter
    }

    private var canInsertImage: Bool {
        isEnabled && (attachmentWriter != nil || attachmentVault != nil)
    }

    private var currentStyleToken: String {
        "\(LAASelectedTheme.shared.themeID)-\(colorScheme == .dark ? "d" : "l")-\(typeSize)"
    }

    var body: some View {
        let _ = { model.onChange = latestOnChange }()
        GeometryReader { geometry in
            let canvas = desktop ? LAACanvas.mac : .iphone
            let margin = typeSize.isAccessibilitySize ? canvas.marginCompact : canvas.margin
            let available = max(0, geometry.size.width - margin * 2)
            let columnWidth = desktop ? min(available, canvas.readingMeasure) : available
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
                        HStack(alignment: .top, spacing: LAASpacing.x2) {
                            Label { Text(verbatim: imageNotice) } icon: { Image(systemName: "exclamationmark.circle") }
                                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                                .accessibilityIdentifier("laa.markdown.image.notice")
                            Spacer(minLength: 0)
                            Button { self.imageNotice = nil } label: {
                                Image(systemName: "xmark")
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .frame(minWidth: 28, minHeight: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: LAACopy.Brain.cancel))
                        }
                    }
                    ForEach(model.segments) { segment in
                        segmentView(segment, width: columnWidth)
                    }
                    if isEnabled {
                        Color.clear
                            .frame(maxWidth: .infinity, minHeight: footer == nil ? max(160, geometry.size.height * 0.4) : LAASpacing.x6)
                            .contentShape(Rectangle())
                            .onTapGesture { session.focusEnd() }
                            .accessibilityHidden(true)
                    }
                    if !session.isEditing, let footer { footer }
                }
                .frame(width: columnWidth, alignment: .leading)
                .padding(.horizontal, margin)
                .padding(.vertical, title != nil ? LAASpacing.x6 : LAASpacing.x3)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(alignment: .topLeading) { LAAEditorScrollProbe(view: scrollProbe).frame(width: 0, height: 0) }
            }
            .modifier(BrainEditorReadingPosition(store: readingPositions, key: positionKey, hasAnchor: anchor != nil))
            .task(id: anchor) {
                // The text views lay out after the first pass; try until one
                // holds the heading (about 3 s at most).
                guard let anchor, !anchor.isEmpty else { return }
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled else { return }
                    if LAAChatDocLinkTouch.revealHeading(anchor, near: scrollProbe) { return }
                }
            }
            .modifier(LAADocPaperTopEdge())
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if session.isEditing || (alwaysShowFormatBar && isEnabled) {
                    LAAMarkdownFormatBar(session: session, imageAction: canInsertImage ? chooseImage : nil,
                                         imageBusy: imageTask != nil)
                        .padding(.horizontal, LAASpacing.x3)
                        .padding(.vertical, LAASpacing.x1)
                }
            }
        }
        .background(LAAColor.surface.ignoresSafeArea())
        .modifier(LAAMarkdownImageDrop(enabled: desktop && canInsertImage, perform: acceptProvider))
        .photosPicker(isPresented: $photoPickerOpen, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            writeImage { try await item.loadTransferable(type: Data.self) }
        }
        .fileImporter(isPresented: $filesOpen, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                writeImage {
                    try await Task.detached(priority: .userInitiated) {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                              size <= 96 * 1024 * 1024 else { throw LAABrainVaultError.tooLarge }
                        return try Data(contentsOf: url, options: .mappedIfSafe)
                    }.value
                }
            case .failure(let error):
                if (error as NSError).domain == NSCocoaErrorDomain && (error as NSError).code == NSUserCancelledError {
                    return
                }
                showImageFailure()
            }
        }
        .onDisappear { imageTask?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            if session.textView?.isFirstResponder != true {
                session.editingChanged(false)
            }
        }
        .sheet(item: $attachmentSelection) { selected in
            NavigationStack {
                TextEditor(text: $attachmentSource).laaInputTextFont(monospaced: true).padding(LAASpacing.x4)
                    .navigationTitle(String("Attachment Link"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(String("Cancel")) { attachmentSelection = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String("Apply")) {
                                model.updateAttachment(selected.id, source: attachmentSource, undoManager: session.undoManager,
                                                       restoreSelection: { [weak session] in session?.scheduleAttachmentSelection($0, $1) })
                                session.refreshUndoState()
                                attachmentSelection = nil
                            }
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
            session.refreshUndoState()
            heights.removeAll()
            model.reload(newValue)
        }
    }

    @ViewBuilder private func segmentView(_ segment: LAAMarkdownDocumentModel.Segment, width: CGFloat) -> some View {
        switch segment.content {
        case .text(let text):
            let _ = heights[segment.id]
            ZStack(alignment: .topLeading) {
                if let placeholder, !placeholder.isEmpty, text.isEmpty,
                   model.segments.count == 1, segment.id == firstTextSegment {
                    Text(verbatim: placeholder)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.secondaryText.opacity(0.6))
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                LAAMarkdownTextView(
                    text: text,
                    session: session,
                    height: Binding(get: { heights[segment.id] ?? LAASpacing.minimumTouchTarget },
                                    set: { heights[segment.id] = $0 }),
                    autoFocus: autoFocus && firstTextSegment == segment.id,
                    isEnabled: isEnabled,
                    identifier: textIdentifier,
                    segmentID: segment.id,
                    isTrailingSegment: lastTextSegment == segment.id,
                    containerWidth: width,
                    styleToken: currentStyleToken,
                    focusRequestID: firstTextSegment == segment.id ? focusRequestID : 0,
                    onOpenLink: onOpenLink,
                    onPasteImage: canInsertImage ? { _ = acceptProvider($0) } : nil,
                    onTextChange: { model.updateText(segment.id, text: $0) },
                    onSelectionChange: { _ in model.activeTextSegment = segment.id }
                )
            }
            .frame(minHeight: LAASpacing.minimumTouchTarget, alignment: .topLeading)
            .id(segment.id)
        case .attachment(let source):
            Group {
                if let attachments { attachments(source) }
                else { Text(verbatim: source).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }.id(segment.id)
                .contextMenu {
                    Button {
                        attachmentSource = source
                        attachmentSelection = AttachmentSelection(id: segment.id)
                    } label: {
                        Label { Text(verbatim: copy("Edit Link", "リンクを編集")) } icon: { Image(systemName: "link") }
                    }
                    if isEnabled {
                        Button(role: .destructive) {
                            model.removeAttachment(segment.id, undoManager: session.undoManager,
                                                   restoreSelection: { [weak session] in session?.scheduleAttachmentSelection($0, $1) })
                            session.refreshUndoState()
                        } label: {
                            Label { Text(verbatim: copy("Delete Image", "画像を削除")) } icon: { Image(systemName: "trash") }
                        }
                    }
                }
        case .table:
            LAAMarkdownTableEditor(model: model, segmentID: segment.id)
                .id(segment.id)
        }
    }

    private func copy(_ english: String, _ japanese: String) -> String {
        AppLocalization.formattingLocale.language.languageCode?.identifier == "ja" ? japanese : english
    }

    private func chooseImage() {
        guard captureInsertion() else { return }
        if desktop { filesOpen = true } else { photoPickerOpen = true }
    }

    private func captureInsertion() -> Bool {
        guard imageTask == nil, canInsertImage else { return false }
        session.commitPendingInput()
        if let view = session.textView, let segID = view.segmentID {
            let source = view.textStorage.string as NSString
            let selection = view.selectedRange
            let start = LAAMarkdownFormat.paragraph(in: source, at: selection.location)
            if view.literalKind(at: start.location) != nil {
                imageNotice = copy("Images cannot be inserted inside a code block.", "コードブロック内には画像を挿入できません。")
                return false
            }
            if let insertion = model.imageInsertion(at: selection, in: segID, liveText: view.text) {
                imageInsertion = insertion
                imageNotice = nil
                return true
            }
        }
        if let fallback = model.fallbackImageInsertion(preferring: session.textView?.segmentID) {
            imageInsertion = fallback
            imageNotice = nil
            return true
        }
        showImageFailure()
        return false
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
        guard let insertion = imageInsertion, imageTask == nil, canInsertImage else { return }
        let customWriter = attachmentWriter
        let vault = attachmentVault
        imageInsertion = nil
        imageTask = Task { @MainActor in
            defer { imageTask = nil }
            do {
                guard let data = try await loading() else { throw LAABrainVaultError.unreadable }
                try Task.checkCancellation()
                let filename: String
                if let customWriter {
                    filename = try await customWriter(data)
                } else if let vault {
                    let job = Task.detached(priority: .userInitiated) {
                        try LAABrainLocalVault.writeAttachment(root: vault.root, notePath: vault.notePath, image: data)
                    }
                    filename = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                } else {
                    throw LAABrainVaultError.unreadable
                }
                try Task.checkCancellation()
                let resolvedInsertion: LAAMarkdownDocumentModel.ImageInsertion?
                if model.contains(insertion) {
                    resolvedInsertion = insertion
                } else {
                    // If the user typed while the image was loading, insert at the end of the active run rather than dropping it.
                    session.commitPendingInput()
                    resolvedInsertion = model.fallbackImageInsertion(preferring: insertion.segmentID)
                }
                guard let target = resolvedInsertion,
                      model.insertImage(filename, at: target, undoManager: session.undoManager,
                                        restoreSelection: { [weak session] in session?.scheduleAttachmentSelection($0, $1) }) != nil else {
                    imageNotice = copy("Image saved. Add ![[\(filename)]] to insert it.",
                                       "画像は保存されました。挿入するには ![[\(filename)]] を入力してください。")
                    return
                }
                session.refreshUndoState()
            } catch is CancellationError { return }
            catch { showImageFailure() }
        }
    }

    private func showImageFailure() {
        imageNotice = copy("Could not insert the image.", "画像を挿入できませんでした。")
    }

    private var firstTextSegment: UUID? {
        model.segments.first { if case .text = $0.content { return true }; return false }?.id
    }

    private var lastTextSegment: UUID? {
        model.segments.last { if case .text = $0.content { return true }; return false }?.id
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

private struct LAAEditorScrollProbe: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view.isUserInteractionEnabled = false; return view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

private struct BrainEditorReadingPosition: ViewModifier {
    let store: LAABrainReadingPositions?
    let key: String
    var hasAnchor = false
    @ViewBuilder func body(content: Content) -> some View {
        if let store { content.modifier(LAABrainReadingPosition(store: store, key: key, loaded: true, hasAnchor: hasAnchor)) }
        else { content }
    }
}
#endif
