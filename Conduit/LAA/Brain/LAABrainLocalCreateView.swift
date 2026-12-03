#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAABrainLocalCreateTarget: Identifiable {
    let id = UUID()
    let parent: String
    let kind: LAABrainFolderStore.Kind
    var ensureParent: Bool = false
}

struct LAABrainLocalCreateView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var phoneTitleSize = LAACanvas.iphone.title
    @ScaledMetric(relativeTo: .largeTitle) private var desktopTitleSize = LAACanvas.mac.title
    let root: URL
    /// The chosen folder's name (Brain, HQ, or the folder picked on the phone).
    let rootName: String
    let target: LAABrainLocalCreateTarget
    let local: LAABrainLocalVault?
    let files: [LAABrainFile]
    let created: (String, LAABrainFolderStore.Kind) -> Void
    @Binding var draft: Draft

    struct DraftKey: Hashable {
        let root: URL
        let parent: String
        let kind: LAABrainFolderStore.Kind
        init(root: URL, target: LAABrainLocalCreateTarget) { self.root = root; parent = target.parent; kind = target.kind }
    }
    struct Draft {
        var name = ""
        var body = ""
        var isEmpty: Bool { name.isEmpty && body.isEmpty }
    }

    init(root: URL, rootName: String, target: LAABrainLocalCreateTarget,
         local: LAABrainLocalVault? = nil, files: [LAABrainFile] = [],
         draft: Binding<Draft>,
         created: @escaping (String, LAABrainFolderStore.Kind) -> Void) {
        self.root = root; self.rootName = rootName; self.target = target
        self.local = local; self.files = files
        _draft = draft; self.created = created
    }

    @StateObject private var editorSession = LAAMarkdownEditingSession()
    @State private var error: String?
    @State private var busy = false
    @State private var confirmDiscard = false
    @State private var bodyFocusRequestID = 0
    @FocusState private var nameFocused: Bool

    private var isNote: Bool { if case .note = target.kind { return true }; return false }

    /// Attachments written before the note file is committed use the target
    /// parent folder so relative Obsidian attachment settings resolve cleanly.
    private var provisionalNotePath: String {
        target.parent.isEmpty ? "draft.md" : "\(target.parent)/draft.md"
    }

    private var destinationLabel: String {
        target.parent.isEmpty ? rootName : target.parent
    }

    var body: some View {
        NavigationStack {
            Group {
                if isNote {
                    noteComposer
                } else {
                    folderForm
                }
            }
            .navigationTitle(isNote ? AppLocalization.string("新規ノート") : AppLocalization.string("新規フォルダ"))
            .navigationBarTitleDisplayMode(.inline)
            .tint(LAAColor.link)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton {
                        editorSession.commitPendingInput()
                        if draft.isEmpty { dismiss() } else { confirmDiscard = true }
                    }
                    .accessibilityLabel(Text(verbatim: LAACopy.Brain.cancel))
                    .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("作成") {
                        editorSession.commitPendingInput()
                        Task { await create() }
                    }
                    .fontWeight(.semibold)
                    .disabled(busy || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("laa.brain.localCreate.confirm")
                }
            }
            .interactiveDismissDisabled(busy)
            .presentationDragIndicator(.visible)
            .alert("下書きを破棄しますか？", isPresented: $confirmDiscard) {
                Button("編集を続ける", role: .cancel) { }
                Button("破棄", role: .destructive) { draft = .init(); dismiss() }
            }
            .task { nameFocused = true }
        }
    }

    private var noteComposer: some View {
        let canvas = desktop ? LAACanvas.mac : .iphone
        let margin = typeSize.isAccessibilitySize ? canvas.marginCompact : canvas.margin
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                Text(verbatim: destinationLabel)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                TextField(AppLocalization.string("ノート名"), text: $draft.name)
                    .font(LAAKit.LAAType.display(size: desktop ? desktopTitleSize : phoneTitleSize))
                    .foregroundStyle(LAAColor.text)
                    .focused($nameFocused)
                    .accessibilityIdentifier("laa.brain.localCreate.name")
                    .submitLabel(.next)
                    .onSubmit {
                        nameFocused = false
                        bodyFocusRequestID += 1
                    }
                    .disabled(busy)
                if let error {
                    Text(verbatim: error)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                        .accessibilityIdentifier("laa.brain.localCreate.error")
                }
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
                text: draft.body,
                autoFocus: false,
                isEnabled: !busy,
                alwaysShowFormatBar: true,
                session: editorSession,
                textIdentifier: "laa.brain.localCreate.body",
                focusRequestID: bodyFocusRequestID,
                placeholder: "本文を入力（Markdown対応）",
                attachments: local.map { vault in
                    { source in AnyView(attachmentPreviews(source, vault: vault)) }
                },
                attachmentVault: .init(root: root, notePath: provisionalNotePath)
            ) { changed in
                draft.body = changed
            }
        }
        .background(LAAColor.surface.ignoresSafeArea())
    }

    private var folderForm: some View {
        Form {
            Section {
                TextField(AppLocalization.string("フォルダ名"), text: $draft.name)
                    .focused($nameFocused)
                    .accessibilityIdentifier("laa.brain.localCreate.name")
                    .submitLabel(.done)
                    .onSubmit { Task { await create() } }
                    .listRowBackground(LAAColor.surface)
            } footer: {
                Text(verbatim: target.parent.isEmpty ? "\(rootName)の直下に作成します。" : "\(target.parent) に作成します。")
            }
            if let error {
                Text(verbatim: error).foregroundStyle(LAAColor.attention)
                    .listRowBackground(LAAColor.surface)
            }
        }
        .laaTextStyle(.body)
        .scrollContentBackground(.hidden)
        .background(LAAColor.background)
    }

    @ViewBuilder private func attachmentPreviews(_ source: String, vault: LAABrainLocalVault) -> some View {
        let images = LAABrainDocument(source).parts(currentPath: provisionalNotePath, files: files).compactMap { part -> String? in
            if case .image(let value) = part { return value }; return nil
        }
        ForEach(Array(images.enumerated()), id: \.offset) { _, image in
            LAABrainEmbedView(source: image, currentPath: provisionalNotePath, files: files, local: vault,
                              isLocal: true, visited: [provisionalNotePath], depth: 0, maxPixelSize: 1600,
                              open: { _ in }, lookup: LAABrainPathLookup(files: files))
        }
    }

    @MainActor private func create() async {
        guard !busy else { return }
        busy = true; error = nil
        let input = draft.name, parent = target.parent, kind = target.kind, ensureParent = target.ensureParent, selectedRoot = root, body = Data(draft.body.utf8)
        do {
            let path = try await Task.detached(priority: .userInitiated) {
                if ensureParent && !parent.isEmpty {
                    try LAABrainFolderStore.ensureDirectory(root: selectedRoot, path: parent)
                }
                return try LAABrainFolderStore.create(root: selectedRoot, parent: parent, name: input, kind: kind, body: body)
            }.value
            busy = false
            draft = .init()
            dismiss()
            created(path, kind)
        } catch let failure as LAABrainFolderStore.Failure {
            switch failure {
            case .invalidName: error = "使えない名前です。記号や長さを確認してください。"
            case .invalidText: error = "本文をテキストとして保存できません。"
            case .tooLarge: error = "本文が大きすぎます。32 MB以内にしてください。"
            case .exists: error = "同じ名前がすでにあります。別の名前にしてください。"
            case .uncertain: error = "作成を確認できません。一覧を確認してからやり直してください。"
            case .invalidFolder, .coordination: error = "このフォルダに作成できません。保存先を確認してください。"
            case .unavailable: error = "作成できません。本文をコピーするか、保存先を確認してください。"
            }
            busy = false
        } catch {
            self.error = "作成を確認できません。一覧を確認してからやり直してください。"
            busy = false
        }
    }
}
#endif
