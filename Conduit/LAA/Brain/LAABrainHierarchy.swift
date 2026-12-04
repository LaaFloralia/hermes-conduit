#if LAA_BUILD
import LAAKit
import SwiftUI

/// Pure hierarchy, root-routing, and rename/delete state helpers for Doc on iPhone.
enum LAABrainHierarchy {
    static func folderPaths(for files: [LAABrainFile]) -> [String] {
        var folders = Set<String>()
        for file in files {
            var prefix = ""
            for part in file.folder.split(separator: "/") {
                prefix = prefix.isEmpty ? String(part) : prefix + "/" + part
                folders.insert(prefix)
            }
        }
        return folders.sorted()
    }

    static func rootFolderName(named target: String, in folderPaths: [String]) -> String? {
        let topLevel = folderPaths.filter { !$0.contains("/") }
        if let exact = topLevel.first(where: { $0 == target }) {
            return exact
        }
        return topLevel.first { $0.caseInsensitiveCompare(target) == .orderedSame }
    }

    /// `rootName` is the selected folder's own name. Choosing Brain or HQ
    /// itself, instead of the folder that holds both, makes that row open the
    /// root; the other row then asks for the containing folder (2026-12-03: HQ
    /// chosen directly left the HQ row empty).
    static func brainDestination(in folderPaths: [String], rootName: String? = nil) -> String {
        if rootName?.caseInsensitiveCompare("Brain") == .orderedSame { return "" }
        if let found = rootFolderName(named: "Brain", in: folderPaths) { return found }
        if let rootName, rootName.caseInsensitiveCompare("HQ") == .orderedSame { return "Brain" }
        return ""
    }

    static func hqDestination(in folderPaths: [String], rootName: String? = nil) -> String {
        if let rootName, rootName.caseInsensitiveCompare("HQ") == .orderedSame { return "" }
        return rootFolderName(named: "HQ", in: folderPaths) ?? "HQ"
    }

    /// The Inbox row on Doc's first page (owner, 2026-12-04: Daily Note, Brain,
    /// HQ and Inbox). Inbox lives in Brain, so with HQ chosen directly it sits
    /// outside the selected root and the row asks for the containing folder.
    static func inboxDestination(in folderPaths: [String], rootName: String? = nil) -> String {
        if let rootName, rootName.caseInsensitiveCompare("HQ") == .orderedSame { return "Brain/Inbox" }
        return inboxParent(in: folderPaths)
    }

    /// A Brain, HQ or Inbox row whose top folder (Brain or HQ) is not under the
    /// selected root: the page asks for the folder that holds both instead of
    /// showing an empty list.
    static func isMissingContainer(_ folder: String, in folderPaths: [String]) -> Bool {
        guard let top = folder.split(separator: "/", omittingEmptySubsequences: false).first.map(String.init),
              !top.isEmpty,
              top.caseInsensitiveCompare("HQ") == .orderedSame
                || top.caseInsensitiveCompare("Brain") == .orderedSame else { return false }
        return !folderPaths.contains(top)
    }

    static func inboxParent(in folderPaths: [String]) -> String {
        if let brain = rootFolderName(named: "Brain", in: folderPaths) {
            let prefix = brain + "/"
            if let existing = folderPaths.first(where: {
                $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/")
                    && String($0.dropFirst(prefix.count)).caseInsensitiveCompare("Inbox") == .orderedSame
            }) {
                return existing
            }
            return brain + "/Inbox"
        }
        return rootFolderName(named: "Inbox", in: folderPaths) ?? "Inbox"
    }

    static func backTitle(for folder: String) -> String {
        let parts = folder.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return "Doc" }
        return parts[parts.count - 2]
    }

    static func backTitle(for path: [LAABrainRoute]) -> String {
        guard path.count >= 2 else { return "Doc" }
        switch path[path.count - 2] {
        case .folder(let folder):
            if folder.isEmpty { return "Brain" }
            return folder.split(separator: "/").last.map(String.init) ?? "Doc"
        case .note(let reference):
            let name = URL(fileURLWithPath: reference.path).deletingPathExtension().lastPathComponent
            return LAADateText.noteTitle(name)
        }
    }

    static func routePath(to folder: String) -> [LAABrainRoute] {
        guard !folder.isEmpty else { return [.folder("")] }
        var routes: [LAABrainRoute] = []
        var current = ""
        for part in folder.split(separator: "/").map(String.init) {
            current = current.isEmpty ? part : current + "/" + part
            routes.append(.folder(current))
        }
        return routes
    }

    static func updatedPins(_ pins: Set<String>, renamingItem oldPath: String, to newPath: String, isFolder: Bool) -> Set<String> {
        guard oldPath != newPath else { return pins }
        if !isFolder {
            guard pins.contains(oldPath) else { return pins }
            var updated = pins
            updated.remove(oldPath)
            updated.insert(newPath)
            return updated
        }
        let prefix = oldPath + "/"
        return Set(pins.map { path in
            guard path.hasPrefix(prefix) else { return path }
            return newPath + "/" + path.dropFirst(prefix.count)
        })
    }

    static func updatedPins(_ pins: Set<String>, removingItem path: String, isFolder: Bool) -> Set<String> {
        if !isFolder {
            var updated = pins
            updated.remove(path)
            return updated
        }
        let prefix = path + "/"
        return pins.filter { $0 != path && !$0.hasPrefix(prefix) }
    }

    static func updatedRoutePath(_ routes: [LAABrainRoute], renamingFolder oldPath: String, to newPath: String) -> [LAABrainRoute] {
        let prefix = oldPath + "/"
        return routes.map { route in
            switch route {
            case .folder(let current):
                if current == oldPath { return .folder(newPath) }
                if current.hasPrefix(prefix) { return .folder(newPath + "/" + current.dropFirst(prefix.count)) }
                return route
            case .note(let reference):
                if reference.path.hasPrefix(prefix) {
                    let next = newPath + "/" + reference.path.dropFirst(prefix.count)
                    return .note(LAABrainReference(path: next, includeInbox: reference.inbox, anchor: reference.anchor))
                }
                return route
            }
        }
    }

    static func updatedRoutePath(_ routes: [LAABrainRoute], removingFolder path: String) -> [LAABrainRoute] {
        let prefix = path + "/"
        var kept: [LAABrainRoute] = []
        for route in routes {
            let routePath: String
            switch route {
            case .folder(let current): routePath = current
            case .note(let reference): routePath = reference.path
            }
            if routePath == path || routePath.hasPrefix(prefix) {
                break
            }
            kept.append(route)
        }
        return kept
    }
}

enum LAABrainItemTarget: Identifiable, Equatable {
    case folder(path: String, name: String)
    case note(LAABrainFile)

    var id: String {
        switch self {
        case .folder(let path, _): return "folder:" + path
        case .note(let file): return "note:" + file.path
        }
    }

    var path: String {
        switch self {
        case .folder(let path, _): return path
        case .note(let file): return file.path
        }
    }

    var displayName: String {
        switch self {
        case .folder(_, let name): return name
        case .note(let file): return LAADateText.noteTitle(file.title)
        }
    }

    var editableBaseName: String {
        switch self {
        case .folder(_, let name): return name
        case .note(let file):
            return URL(fileURLWithPath: file.path).deletingPathExtension().lastPathComponent
        }
    }

    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
}

struct LAABrainRenameView: View {
    @Environment(\.dismiss) private var dismiss
    let root: URL
    let rootName: String
    let target: LAABrainItemTarget
    let renamed: (String) -> Void

    @State private var name: String
    @State private var error: String?
    @State private var busy = false
    @FocusState private var focused: Bool

    init(root: URL, rootName: String, target: LAABrainItemTarget, renamed: @escaping (String) -> Void) {
        self.root = root
        self.rootName = rootName
        self.target = target
        self.renamed = renamed
        _name = State(initialValue: target.editableBaseName)
    }

    private var parentLabel: String {
        let parent = target.path.split(separator: "/").dropLast().joined(separator: "/")
        return parent.isEmpty ? "\(rootName) の直下で名前を変更します。" : "\(parent) 内で名前を変更します。"
    }

    private var canSubmit: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !busy && !trimmed.isEmpty && trimmed != target.editableBaseName
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(target.isFolder ? AppLocalization.string("フォルダ名") : AppLocalization.string("ノート名"), text: $name)
                        .focused($focused)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("laa.brain.rename.name")
                        .submitLabel(.done)
                        .onSubmit { if canSubmit { Task { await commit() } } }
                        .listRowBackground(LAAColor.surface)
                } footer: {
                    Text(verbatim: parentLabel)
                }
                if let error {
                    Text(verbatim: error).foregroundStyle(LAAColor.attention)
                        .accessibilityIdentifier("laa.brain.rename.error")
                        .listRowBackground(LAAColor.surface)
                }
            }
            .laaTextStyle(.body)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .navigationTitle(Text(verbatim: target.isFolder ? "フォルダ名を変更" : "ノート名を変更"))
            .navigationBarTitleDisplayMode(.inline)
            .tint(LAAColor.link)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LAACopy.Brain.cancel) { dismiss() }.disabled(busy)
                        .accessibilityIdentifier("laa.brain.rename.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await commit() } } label: { Text(verbatim: "変更") }
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("laa.brain.rename.confirm")
                }
            }
            .interactiveDismissDisabled(busy)
            .task { focused = true }
        }
    }

    @MainActor private func commit() async {
        guard canSubmit else { return }
        busy = true
        error = nil
        let selectedRoot = root
        let sourcePath = target.path
        let newInput = name
        let isFolder = target.isFolder
        do {
            let destination = try await Task.detached(priority: .userInitiated) {
                if isFolder {
                    return try LAABrainFolderStore.renameFolder(root: selectedRoot, path: sourcePath, newName: newInput)
                } else {
                    return try LAABrainFolderStore.renameNote(root: selectedRoot, path: sourcePath, newName: newInput)
                }
            }.value
            busy = false
            dismiss()
            renamed(destination)
        } catch let failure as LAABrainFolderStore.Failure {
            switch failure {
            case .invalidName: error = "使えない名前です。記号や長さを確認してください。"
            case .exists: error = "同じ名前がすでにあります。別の名前にしてください。"
            case .invalidFolder, .coordination: error = "この場所では名前を変更できません。保存先を確認してください。"
            case .uncertain: error = "変更を確認できません。一覧を確認してからやり直してください。"
            default: error = "名前を変更できませんでした。"
            }
            busy = false
        } catch LAABrainSaveCoordinator.SaveError.destinationExists {
            error = "同じ名前がすでにあります。別の名前にしてください。"
            busy = false
        } catch LAABrainSaveCoordinator.SaveError.sourceChanged {
            error = "別の変更があります。読み込み直してからやり直してください。"
            busy = false
        } catch LAABrainSaveCoordinator.SaveError.pendingRecovery {
            error = "未完了の保存履歴があります。先に復元履歴を確認してください。"
            busy = false
        } catch {
            self.error = "名前を変更できませんでした。"
            busy = false
        }
    }
}

/// Enlarged glass back control with parent label for Doc hierarchy and note screens.
struct LAADocBackButton: View {
    let title: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: LAASpace.s4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                Text(verbatim: title)
                    .laaTextStyle(.body)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(LAAColor.link)
            .padding(.horizontal, LAASpace.s12)
            .frame(minWidth: 64, minHeight: 38)
            .laaGlass(in: Capsule(), interactive: !disabled)
            .frame(minWidth: 64, minHeight: LAASpacing.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(Text(verbatim: "Back"))
        .accessibilityIdentifier("laa.brain.back")
    }
}
#endif
