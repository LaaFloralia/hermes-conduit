#if LAA_BUILD
import LAAKit
import SwiftUI

private struct BrainNoteLoadKey: Equatable { let reference: LAABrainReference; let revision: Int; let isLocal: Bool }

struct LAABrainNoteView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    let reference: LAABrainReference
    let files: [LAABrainFile]
    @ObservedObject var local: LAABrainLocalVault
    let isLocal: Bool
    let index: LAABrainIndex?
    let isPinned: Bool
    let togglePin: () -> Void
    @Binding var path: [LAABrainRoute]
    @Binding var autoEditPath: String?
    @Binding var editorIsOpen: Bool
    var readingPositions: LAABrainReadingPositions
    /// The Mac detail column has no list to go back to and takes the window
    /// title from the shell.
    var showsBackButton = true
    var usesNavigationTitle = true
    /// Leaves this note once it has moved or gone to the trash: the phone
    /// pops it, the Mac detail column clears its selection.
    var leave: (() -> Void)? = nil
    @State private var note: LAABrainNote?
    @State private var error: LAABridgeError?
    @State private var localError: String?
    @State private var loading = true
    @State private var raw = false
    @State private var showQuickSwitch = false
    @State private var showManage = false
    @State private var managedNote: LAABrainNote?
    @State private var showInfo = false
    @State private var autoFocusRequested = false

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if isLocal, let root = try? local.snapshot(), !LAABrainSaveCoordinator.isConflictCopy(reference.path) {
                    LAABrainSaveEditor(root: root, path: reference.path,
                        autoFocus: autoFocusRequested, inline: true, anchor: reference.anchor,
                        updatedAt: files.first { $0.path == reference.path }.flatMap { MessageTimestampFormatter.date(from: $0.modifiedAt) },
                        showsBackButton: showsBackButton, backTitle: LAABrainHierarchy.backTitle(for: path),
                        isPinned: isPinned, togglePin: togglePin,
                        leave: { if let leave { leave() } else if !path.isEmpty { path.removeLast() } },
                        manage: { editorIsOpen = true; showManage = true },
                        readingPositions: readingPositions,
                        onOpenLink: { target in openLink(target) },
                        attachments: { source in AnyView(attachmentPreviews(source)) },
                        relatedNotes: { open in
                            AnyView(relatedNotes(path: reference.path, open: open))
                        }) {}
                        .id(root.absoluteString + reference.path)
                } else {
            ZStack {
                LAAColor.surface.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.x4) {
                        let breadcrumb = reference.path.split(separator: "/").dropLast().joined(separator: " / ")
                        if !breadcrumb.isEmpty {
                            Text(verbatim: breadcrumb).laaTextStyle(.secondary)
                                .foregroundStyle(LAAColor.secondaryText).lineLimit(1).truncationMode(.head)
                        }
                        LAADocTitle(title: LAADateText.noteTitle(URL(fileURLWithPath: reference.path).deletingPathExtension().lastPathComponent))
                        if let file = files.first(where: { $0.path == reference.path }),
                           let updated = MessageTimestampFormatter.date(from: file.modifiedAt) {
                            Text(verbatim: LAADateText.string(updated, .monthDay) + " 更新")
                                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                        }
                        if LAABrainSaveCoordinator.isConflictCopy(reference.path) {
                            Text(verbatim: "Conflict Copy").foregroundStyle(LAAColor.attention)
                                .accessibilityIdentifier("laa.brain.conflictCopy")
                            if let original = LAABrainSaveCoordinator.conflictOriginalPath(reference.path),
                               let other = files.first(where: { $0.path == original }) {
                                Text(verbatim: "このコピーと元のノートを見比べ、残す内容を選んでください。")
                                    .laaTextStyle(.secondary)
                                Button("元のノートを開く") {
                                    path.append(.note(LAABrainReference(file: other, includeInbox: reference.inbox)))
                                }.accessibilityIdentifier("laa.brain.conflictOriginal")
                            } else {
                                Text(verbatim: "元のノートを一覧から開き、残す内容を見比べてください。")
                                    .laaTextStyle(.secondary)
                            }
                        }
                        if loading { LAALoadingDots() }
                        else if let localError {
                            Text(verbatim: localError).foregroundStyle(LAAColor.attention)
                            Button { Task { await load() } } label: { Text(verbatim: LAACopy.Brain.retry) }
                        } else if let error {
                            Text(verbatim: error == .forbidden ? LAACopy.Brain.ownerPermissionRequired : error.japaneseText).foregroundStyle(LAAColor.attention)
                            Button { Task { await load() } } label: { Text(verbatim: LAACopy.Brain.retry) }
                        } else if let note {
                            if raw {
                                Text(verbatim: note.text).laaTextStyle(.body).monospaced()
                                    .textSelection(.enabled).accessibilityIdentifier("laa.brain.raw")
                            } else {
                                if let anchor = reference.anchor, !anchor.isEmpty, LAABrainDocument(note.text).section(anchor) == nil {
                                    Text(verbatim: "Heading not found: \(anchor)").laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                                }
                                LAABrainRenderedDocument(note: note, files: files, local: local, isLocal: isLocal,
                                                         visited: [note.path], depth: 0, open: { path.append(.note($0)) },
                                                         lookup: LAABrainPathLookup(files: files))
                                if isLocal { relatedNotes(path: note.path, open: openLink) }
                            }
                        }
                    }
                    .laaDocPaper()
                    .foregroundStyle(LAAColor.text)
                    .environment(\.laaRichContentStyle, true)
                }
                .modifier(LAADocPaperTopEdge())
                .modifier(LAABrainReadingPosition(store: readingPositions,
                          key: ((try? local.snapshot())?.absoluteString ?? "bridge") + reference.path,
                          loaded: note != nil, hasAnchor: reference.anchor != nil))
            }
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .laaEdgeSwipeBack(!isLocal || LAABrainSaveCoordinator.isConflictCopy(reference.path))
            .toolbarBackground(LAAColor.surface, for: .navigationBar)
            .toolbarBackground(usesNavigationTitle ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if !isLocal || LAABrainSaveCoordinator.isConflictCopy(reference.path) {
                    if showsBackButton {
                        if #available(iOS 26.0, *) {
                            ToolbarItem(placement: .topBarLeading) {
                                LAADocBackButton(title: LAABrainHierarchy.backTitle(for: path)) {
                                    if !path.isEmpty { path.removeLast() }
                                }
                            }
                            .sharedBackgroundVisibility(.hidden)
                        } else {
                            ToolbarItem(placement: .topBarLeading) {
                                LAADocBackButton(title: LAABrainHierarchy.backTitle(for: path)) {
                                    if !path.isEmpty { path.removeLast() }
                                }
                            }
                        }
                    }
                    LAAChromeToolbarItem {
                        LAAChromeIconMenu(systemName: "ellipsis", label: AppLocalization.string("Note Menu"), identifier: "laa.brain.menu") {
                            Button(String("Find")) { showQuickSwitch = true }
                            if !reference.isRemoteHQ {
                                Button(isPinned ? LAACopy.Brain.unpin : LAACopy.Brain.pin, action: togglePin)
                            }
                            Button(raw ? String("Preview") : String("Markdown")) { raw.toggle() }.accessibilityIdentifier("laa.brain.rawToggle")
                            Button(String("Info")) { showInfo = true }
                        }
                    }
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == "laabrain", url.host == "note",
                   let file = files.first(where: { $0.id == String(url.path.dropFirst()) }) {
                    let anchor = url.fragment?.removingPercentEncoding ?? url.fragment
                    if file.path == reference.path, let anchor, !anchor.isEmpty {
                        proxy.scrollTo(LAABrainDocument.anchorID(path: file.path, title: anchor), anchor: .top)
                    } else {
                        path.append(.note(LAABrainReference(file: file, includeInbox: reference.inbox, anchor: anchor)))
                    }
                    return .handled
                }
                if url.scheme == "laabrain", url.host == "footnote",
                   let file = files.first(where: { $0.id == String(url.path.dropFirst()) }),
                   let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value {
                    proxy.scrollTo(LAABrainDocument.footnoteID(path: file.path, id: id), anchor: .top)
                    return .handled
                }
                if url.scheme == nil,
                   let file = LAABrainPaths.resolve(url.relativeString, currentPath: reference.path, files: files) {
                    path.append(.note(LAABrainReference(file: file, includeInbox: reference.inbox, anchor: url.fragment)))
                    return .handled
                }
                return url.scheme == nil || url.scheme == "laabrain" ? .discarded : .systemAction
            })
            .onChange(of: loading) { _, isLoading in
                if !isLoading, let anchor = reference.anchor, !anchor.isEmpty {
                    DispatchQueue.main.async { proxy.scrollTo(LAABrainDocument.anchorID(path: reference.path, title: anchor), anchor: .top) }
                }
            }
            .sheet(isPresented: $showManage, onDismiss: { editorIsOpen = false; managedNote = nil }) {
                if let managedNote, let root = try? local.snapshot() {
                    LAABrainManageNoteView(root: root, rootName: local.location?.rawValue ?? root.lastPathComponent,
                                           note: managedNote) { destination in
                        showManage = false; editorIsOpen = false
                        if let leave { leave() } else if !path.isEmpty { path.removeLast() }
                        if !destination.hasPrefix(".trash/") {
                            path.append(.note(LAABrainReference(path: destination, includeInbox: true)))
                        }
                    }
                } else if let localError {
                    Text(verbatim: localError).foregroundStyle(LAAColor.attention)
                } else {
                    LAALoadingDots()
                        .task { await load(); managedNote = note }
                }
            }
            .sheet(isPresented: $showQuickSwitch) {
                LAABrainQuickSwitch(files: files) { file in
                    showQuickSwitch = false
                    path.append(.note(LAABrainReference(file: file, includeInbox: reference.inbox)))
                }
            }
            .sheet(isPresented: $showInfo) {
                NavigationStack {
                    List { LabeledContent(String("Location"), value: reference.path)
                        if let metadata = note.map({ LAABrainDocument($0.text).frontmatter }) ?? nil {
                            Text(verbatim: metadata).textSelection(.enabled)
                        }
                    }.navigationTitle(String("Info"))
                        .toolbar { LAAChromeToolbarItem(placement: .confirmationAction) { LAACloseButton { showInfo = false }.accessibilityIdentifier("laa.brain.note.info.close") } }
                }
            }
            .task(id: BrainNoteLoadKey(reference: reference, revision: isLocal ? local.revision : bridge.revision, isLocal: isLocal)) {
                // The inline save editor already reads and validates the same local note.
                // Read metadata for Manage only when the sheet is opened.
                if !isLocal || LAABrainSaveCoordinator.isConflictCopy(reference.path) { await load() }
            }
            .onChange(of: reference.path, initial: true) { _, newPath in
                if autoEditPath == newPath {
                    autoFocusRequested = true
                    autoEditPath = nil
                } else {
                    autoFocusRequested = false
                }
            }
        }
    }

    @ViewBuilder private func attachmentPreviews(_ source: String) -> some View {
        let images = LAABrainDocument(source).parts(currentPath: reference.path, files: files).compactMap { part -> String? in
            if case .image(let value) = part { return value }; return nil
        }
        ForEach(Array(images.enumerated()), id: \.offset) { _, image in
            LAABrainEmbedView(source: image, currentPath: reference.path, files: files, local: local,
                              isLocal: true, visited: [reference.path], depth: 0, maxPixelSize: 1600,
                              open: { path.append(.note($0)) }, lookup: LAABrainPathLookup(files: files))
        }
    }

    private func openLink(_ target: String) {
        let rawTarget = target.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        if let file = LAABrainPaths.resolve(rawTarget, currentPath: reference.path, files: files) {
            let pieces = rawTarget.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            path.append(.note(LAABrainReference(file: file, includeInbox: reference.inbox,
                                              anchor: pieces.count > 1 ? String(pieces[1]) : nil)))
        } else if let url = URL(string: rawTarget), ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            UIApplication.shared.open(url)
        }
    }

    @ViewBuilder private func relatedNotes(path: String, open: @escaping (String) -> Void) -> some View {
        if let index {
            relatedLinks(LAACopy.Brain.links, files: index.outgoing(from: path, files: files), open: open)
            relatedLinks(LAACopy.Brain.backlinks, files: index.backlinks(to: path, files: files), open: open)
        }
    }

    @ViewBuilder private func relatedLinks(_ title: String, files: [LAABrainFile], open: @escaping (String) -> Void) -> some View {
        if !files.isEmpty {
            LAASectionHeader(title).padding(.top, LAASpacing.x4)
            ForEach(files) { file in
                LAAListRow(action: { open(file.path) }) {
                    Label { Text(verbatim: LAADateText.noteTitle(file.title)) } icon: { LAASymbol("doc.text") }
                }
            }
        }
    }

    @MainActor private func load() async {
        if note?.path != reference.path { loading = true; note = nil }
        error = nil; localError = nil
        if isLocal {
            do {
                let root = try local.snapshot()
                let path = reference.path
                let result = try await Task.detached(priority: .userInitiated) { try LAABrainVaultIO.note(root: root, path: path) }.value
                try Task.checkCancellation()
                note = result; loading = false
            } catch is CancellationError { return }
            catch { localError = (error as? LAABrainVaultError)?.message ?? LAABrainVaultError.unreadable.message; loading = false }
            return
        }
        // HQ through the Bridge's read-only HQ reader; Brain through its files.
        var hqRequest = URLComponents()
        hqRequest.path = "/v1/search/doc"
        hqRequest.queryItems = [URLQueryItem(name: "id", value: reference.id)]
        guard let route = reference.isRemoteHQ ? hqRequest.string
                : LAABrainPaths.request("/v1/brain/files/" + reference.id, includeInbox: reference.inbox) else {
            error = .invalidResponse; loading = false; return
        }
        do {
            let result: LAABrainNote = try await LAABrainData.read(route, bridge: bridge)
            try Task.checkCancellation()
            note = result; loading = false
        } catch is CancellationError { return }
        catch let failure as LAABridgeError { error = failure; loading = false }
        catch { self.error = .invalidResponse; loading = false }
    }
}

private struct LAABrainQuickSwitch: View {
    @Environment(\.dismiss) private var dismiss
    let files: [LAABrainFile]
    let open: (LAABrainFile) -> Void
    @State private var query = ""

    private var matches: [LAABrainFile] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return files.filter { term.isEmpty || $0.path.localizedStandardContains(term) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List(matches) { file in
                Button { open(file) } label: {
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Text(verbatim: file.title).foregroundStyle(LAAColor.text)
                        Text(verbatim: file.path).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                }.accessibilityIdentifier("laa.brain.quickSwitch.note")
            }
            .searchable(text: $query, prompt: "ノートを検索")
            .navigationTitle(String("Switch Notes"))
            .toolbar { LAAChromeToolbarItem(placement: .cancellationAction) { LAACloseButton { dismiss() }.accessibilityIdentifier("laa.brain.note.local.close") } }
        }
    }
}
#endif
