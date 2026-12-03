#if LAA_BUILD
import SwiftUI

struct LAABrainLocalCreateTarget: Identifiable {
    let id = UUID()
    let parent: String
    let kind: LAABrainFolderStore.Kind
    var ensureParent: Bool = false
}

struct LAABrainLocalCreateView: View {
    @Environment(\.dismiss) private var dismiss
    let root: URL
    /// The chosen folder's name (Brain, HQ, or the folder picked on the phone).
    let rootName: String
    let target: LAABrainLocalCreateTarget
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

    init(root: URL, rootName: String, target: LAABrainLocalCreateTarget, draft: Binding<Draft>,
         created: @escaping (String, LAABrainFolderStore.Kind) -> Void) {
        self.root = root; self.rootName = rootName; self.target = target; _draft = draft; self.created = created
    }
    @State private var error: String?
    @State private var busy = false
    @State private var confirmDiscard = false
    private enum Field { case name, body }
    @FocusState private var focused: Field?

    private var isNote: Bool { if case .note = target.kind { return true }; return false }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(isNote ? AppLocalization.string("ノート名") : AppLocalization.string("フォルダ名"), text: $draft.name)
                        .focused($focused, equals: .name)
                        .accessibilityIdentifier("laa.brain.localCreate.name")
                        .submitLabel(isNote ? .next : .done)
                        .onSubmit {
                            if isNote { focused = .body } else { Task { await create() } }
                        }
                        .listRowBackground(LAAColor.surface)
                } footer: {
                    Text(verbatim: target.parent.isEmpty ? "\(rootName)の直下に作成します。" : "\(target.parent) に作成します。")
                }
                if isNote {
                    Section("本文（Markdown）") {
                        TextEditor(text: $draft.body).frame(minHeight: 180)
                            .focused($focused, equals: .body)
                            .accessibilityIdentifier("laa.brain.localCreate.body")
                            .scrollContentBackground(.hidden)
                            .listRowBackground(LAAColor.surface)
                    }
                }
                if let error {
                    Text(verbatim: error).foregroundStyle(LAAColor.attention)
                        .listRowBackground(LAAColor.surface)
                }
            }
            .laaTextStyle(.body)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .navigationTitle(isNote ? AppLocalization.string("新規ノート") : AppLocalization.string("新規フォルダ"))
            .navigationBarTitleDisplayMode(.inline)
            .tint(LAAColor.link)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LAACopy.Brain.cancel) {
                        if draft.isEmpty { dismiss() } else { confirmDiscard = true }
                    }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("作成") { Task { await create() } }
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
            .task { focused = .name }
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
