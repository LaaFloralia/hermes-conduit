#if LAA_BUILD
import LAAKit
import PhotosUI
import SwiftUI

/// A saved model setting the owner reuses ("Opus High Fast").
struct LAAWorkModelFavorite: Codable, Hashable, Identifiable {
    let profile: String
    let fast: Bool
    var id: String { "\(profile)|\(fast)" }
}

enum LAAWorkModelPreferences {
    static let favoritesKey = "laa.work.modelFavorites"
    static let lastKey = "laa.work.lastModel"

    static func decode(_ raw: String) -> [LAAWorkModelFavorite] {
        (try? JSONDecoder().decode([LAAWorkModelFavorite].self, from: Data(raw.utf8))) ?? []
    }
    static func encode(_ items: [LAAWorkModelFavorite]) -> String {
        (try? JSONEncoder().encode(items)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

/// New session: structured with the same editorial Form grammar as
/// `LAAWorkProjectEditor` (grouped sections, surface rows, clean dividers,
/// generous request canvas). The composer owns the pictures, the round
/// start button and any failure notice. A confirmed start closes the sheet. Every Session is
/// started inside a project (owner, 2026-11-23), always runs in /Users/laa,
/// and defaults to bypass mode unless switched off.
struct LAAWorkSessionLauncher: View {
    private struct Request: Codable {
        let requestId: String
        let profile: String
        let prompt: String
        let images: [LAAWorkImagePayload]?
        let projectId: String?
        let mode: String
        let fast: Bool
        let persistent: Bool?
    }
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var projects: [LAAWorkProject]
    @ObservedObject var drafts: ComposerDraftStore
    @ObservedObject private var submissions = LAAWorkSessionSubmissionCoordinator.shared
    let onCreated: (LAAWorkSession) -> Void

    @State private var options: LAAWorkSessionOptions?
    @State private var projectID: String
    @State private var profile = ""
    @State private var fast = false
    // Per creation only: never restore Persistent from favorites or the last launch.
    @State private var persistent = false
    private var usesPersistent: Bool { persistent && selected?.supportsPersistent == true }
    /// The section the model was picked in, where two hold the same profile
    /// (DSH's Orchestrator and Worker, D-33); nil: the first that holds it.
    @State private var pickedHarness: String?
    private let openedFrom: String
    @State private var device: String?
    @State private var choices = LAAWorkLaunchChoices()
    @State private var resolving = false
    @State private var resolution: Task<Void, Never>?
    private var bypass: Bool { choices.bypass }
    @State private var prompt = ""
    @State private var revision: UInt64 = 0
    @State private var promptFocused = false
    @State private var promptHeight = ComposerPasteTextView.minimumHeight
    @State private var promptEditorIdentity = UUID()
    @State private var fullEditor = false
    @State private var attachments: [Attachment] = []
    @State private var photos: [PhotosPickerItem] = []
    @State private var preview: LAAWorkImagePreview.Request?
    @State private var starting = false
    @State private var error: String?
    @State private var creatingProject = false
    @State private var closing = LAAWorkLauncherClosing()
    /// A confirmed session held until the full editor has finished closing.
    @State private var createdWhileEditorClosing: LAAWorkSession?
    @AppStorage(LAAWorkSessionProjects.lastKey) private var lastProject = ""
    @AppStorage(LAAWorkModelPreferences.favoritesKey) private var favoritesRaw = "[]"
    @AppStorage(LAAWorkModelPreferences.lastKey) private var lastRaw = ""
    @AppStorage(ChatTypography.inputPreferenceKey) private var inputSize = ChatTypography.defaultInputSize.rawValue
    @AppStorage(ComposerReturnKey.preferenceKey) private var returnKeySends = ComposerReturnKey.sendsByDefault

    init(projects: [LAAWorkProject], options: LAAWorkSessionOptions?, drafts: ComposerDraftStore,
         projectID: String = "", onCreated: @escaping (LAAWorkSession) -> Void) {
        self.drafts = drafts; self.onCreated = onCreated
        _projects = State(initialValue: projects)
        _options = State(initialValue: options?.parentOptions())
        openedFrom = projectID
        _projectID = State(initialValue: projectID)
    }

    private var chosenProject: LAAWorkProject? {
        LAAWorkSessionProjects.choices(projects).first { $0.id == projectID }
    }

    private var favorites: [LAAWorkModelFavorite] {
        let ids = Set(options?.profiles.map(\.id) ?? [])
        return LAAWorkModelPreferences.decode(favoritesRaw).filter { ids.contains($0.profile) }
    }
    private var selected: LAAWorkSessionOptions.Profile? { options?.profiles.first { $0.id == profile } }
    private var current: LAAWorkModelFavorite { LAAWorkModelFavorite(profile: profile, fast: fast && selected?.fast == true) }
    private var key: ComposerDraftKey? { bridge.deviceID.map { LAAWorkDrafts.key(deviceID: $0, target: "launch-session") } }
    private var pendingRequests: [ComposerDraftStore.Submission] {
        guard let key else { return [] }
        return LAAWorkDrafts.unknownPendingAll(drafts, key: key)
    }
    private var activeRequests: [ComposerDraftStore.Submission] {
        guard let key else { return [] }
        return LAAWorkDrafts.activePendingAll(drafts, key: key)
    }
    private var activePhase: LAAWorkSubmissionPhase? {
        submissions.hasActivePhase(for: activeRequests.map(\.id)) ?? (starting || resolving ? .submitting : nil)
    }
    private var textOnly: Bool {
        selected?.provider == "pi-refuseless"
    }
    private var requestText: String {
        if !attachments.isEmpty && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "添付画像を確認してください。" }
        return prompt
    }
    private var canStart: Bool {
        device != nil && device == bridge.deviceID && selected != nil && selected?.available != false
            && (chosenProject != nil || (projectID.isEmpty && !projects.isEmpty))
            && !starting && !resolving && !drafts.persistenceFailed
            && photos.isEmpty && (attachments.isEmpty || !textOnly)
            && !requestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if !pendingRequests.isEmpty {
                    pendingSection.listRowBackground(LAAColor.surface)
                }
                projectSection.listRowBackground(LAAColor.surface)
                modelSection.listRowBackground(LAAColor.surface)
                requestSection.listRowBackground(LAAColor.surface)
            }
            .disabled(starting || resolving || device == nil)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .laaTextStyle(.body)
            .foregroundStyle(LAAColor.text)
            .tint(LAAColor.link)
            .navigationTitle(Text(verbatim: "New Session"))
            .toolbar {
                LAAChromeToolbarItem {
                    LAACloseButton { resolution?.cancel(); dismiss() }.accessibilityIdentifier("work.session.launcher.close")
                }
            }
        }
        .onChange(of: prompt) { _, value in saveDraft(value) }
        .laaImagePreview($preview)
        .task(id: photos) { await loadPhotos() }
        .sheet(isPresented: $creatingProject, onDismiss: { Task { await adoptCreatedProject() } }) {
            LAAWorkProjectEditor(project: nil, canEditInstructions: true, drafts: drafts).environmentObject(bridge)
        }
        .onChange(of: fullEditor) { _, open in if open { closing.editorOpened() } }
        .sheet(isPresented: $fullEditor, onDismiss: fullEditorDismissed) {
            ComposerFullEditor(
                text: $prompt,
                placeholder: "Request",
                programmaticRevision: revision,
                fieldIdentifier: "work.launch.composer.fullEditor.field",
                enabled: !starting && !resolving && !drafts.persistenceFailed,
                onUserEdit: { _ in },
                onCollapse: { fullEditor = false },
                canSubmitFromReturn: canStart,
                onSubmitFromReturn: { submitFromReturn(closingEditor: true) },
                attachments: { picturesAndNotice.padding(.horizontal, LAASpace.s16) },
                dictateButton: { photoButton },
                actionButton: { startButton }
            )
            .laaImagePreview($preview)
            .tint(LAAColor.link)
        }
        .tint(LAAColor.link)
        .interactiveDismissDisabled(starting || resolving)
        .onDisappear { resolution?.cancel() }
        .task(id: bridge.revision) {
            guard let paired = bridge.deviceID else { device = nil; return }
            if device != paired {
                if device != nil { projects = []; options = nil }
                device = paired
                persistent = false
                choices = .load(paired)
                projectID = choices.projectID(openedFrom: openedFrom)
                photos = []; preview = nil
                if let key { restoreDraft(key) }
                restoreModel()
            }
            // A connector may have recovered since the Work tab prefetched its catalog.
            let refreshAvailability = options?.profiles.contains { $0.provider == "pi-colab-llm" && $0.available == false } == true
            async let refreshed = try? LAAWorkOptionsStore.read(bridge, force: refreshAvailability)
            if let loaded: [LAAWorkProject] = try? await LAAWorkPaging.all(bridge, "/v1/projects"),
               !Task.isCancelled, device == paired { projects = loaded }
            let configuration = await refreshed
            guard !Task.isCancelled, device == paired, !starting, !resolving else { return }
            let previous = profile
            let keepPersistent = usesPersistent
            let keepFast = fast
            if let configuration { options = configuration.parentOptions() }
            // Revalidate the latest manual pick, including any changed billing or data constraints.
            restoreModel()
            if previous == profile, selected?.supportsPersistent == true {
                persistent = keepPersistent
                fast = !keepPersistent && keepFast && selected?.fast == true
            }
            if let key, !LAAWorkDrafts.unknownPendingAll(drafts, key: key).isEmpty {
                _ = await submissions.reconcilePersistedLaunches(key: key, drafts: drafts, transport: .live(bridge))
            }
        }
    }

    private var startButton: some View {
        LAAWorkLaunchStartBar(phase: activePhase, enabled: canStart) {
            _ = submitFromReturn(closingEditor: fullEditor)
        }
    }

    /// Project selector row styled to match `LAAWorkProjectEditor`'s top section.
    private var projectSection: some View {
        Section {
            Menu {
                Toggle(isOn: Binding(get: { projectID.isEmpty }, set: { if $0 { chooseProject("") } })) {
                    Text(verbatim: "自動選択")
                }
                .accessibilityIdentifier("work.launch.project.auto")
                ForEach(LAAWorkSessionProjects.choices(projects)) { item in
                    Toggle(isOn: Binding(get: { item.id == projectID }, set: { if $0 { chooseProject(item.id) } })) {
                        Text(verbatim: item.name)
                    }
                    .accessibilityIdentifier("work.launch.project.\(item.id)")
                }
                Section {
                    Button { creatingProject = true } label: {
                        Label { Text(verbatim: "New Project") } icon: { Image(systemName: "folder.badge.plus") }
                    }
                    .accessibilityIdentifier("work.launch.project.new")
                }
            } label: {
                HStack(spacing: LAASpacing.x2) {
                    Image(systemName: projectID.isEmpty ? "wand.and.stars" : "folder")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.regular)
                        .frame(width: LAAIconSize.inline * LAAType.platformScale,
                               height: LAAIconSize.inline * LAAType.platformScale)
                        .foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: chosenProject?.name ?? (projectID.isEmpty ? "自動選択" : "選び直してください"))
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: LAASpacing.x2)
                    Image(systemName: "chevron.up.chevron.down")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.regular)
                        .frame(width: LAAIconSize.inline * LAAType.platformScale,
                               height: LAAIconSize.inline * LAAType.platformScale)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                .frame(minHeight: LAASpacing.minimumTouchTarget - LAASpacing.x2)
                .contentShape(Rectangle().inset(by: -LAASpace.s4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "Project"))
            .accessibilityValue(Text(verbatim: chosenProject?.name ?? (projectID.isEmpty ? "自動選択" : "未選択")))
            .accessibilityIdentifier("work.launch.project")
        } header: {
            Text(verbatim: "Project")
        } footer: {
            if chosenProject == nil && !projectID.isEmpty {
                Text(verbatim: "前の案件を選べません。別のプロジェクトを選んでください。")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("work.launch.project.required")
            }
        }
    }

    /// Model, effort, Fast, favorite, and execution-confirmation rows unified
    /// inside one Form section (matching `LAAWorkProjectEditor.defaultModelSection`).
    private var modelSection: some View {
        Section(LAAWorkPresentation.japanese("モデル")) {
            HStack(spacing: LAASpacing.x2) {
                let all = LAAWorkModelSelection.models(options)
                let harnesses = LAAWorkModelSelection.harnesses(all, picker: options)
                let running = harnesses.first { group in
                    group.id == pickedHarness && group.models.contains { $0.profiles.contains { $0.id == profile } }
                } ?? LAAWorkModelSelection.group(of: profile, fast: fast, in: harnesses)
                let chosen = LAAWorkModelSelection.model(of: profile, in: options)
                LAAModelEffortPickers(
                    harness: running?.harness,
                    model: selected?.model, provider: selected?.provider, effort: usesPersistent ? nil : selected?.effort,
                    name: chosen?.label ?? "Model",
                    effortFixed: usesPersistent || (chosen?.profiles.count ?? 0) == 1,
                    identifier: "work.launch",
                    placeholder: usesPersistent ? "∞" : nil,
                    menuKey: [profile, "\(fast)\(bypass)\(usesPersistent)", LAAWorkModelSelection.menuDigest(harnesses), running?.id ?? "", chosen?.id ?? ""]
                        .joined(separator: "\u{1E}"),
                    sheetBuilder: .init {
                        let notices = options == nil
                            ? [LAAModelPickerSnapshot.Notice(id: "loading", text: "モデルの一覧を準備中です。", isAttention: false)]
                            : []
                        return LAAWorkModelSelection.pickerSnapshot(
                            groups: harnesses,
                            current: running,
                            chosen: chosen,
                            identifier: "work.launch.harness",
                            notices: notices,
                            pick: { group, model in chooseModel(model, in: group) }
                        )
                    }
                ) {
                    if let chosen {
                        Section {
                            ForEach(chosen.profiles) { item in
                                LAAEffortMenu.Row(effort: item.effort, selected: item.id == profile,
                                                  identifier: "work.launch.effort.\(item.effort)") { choose(item.id) }
                            }
                        }
                    } else {
                        LAAMenuReason(text: options == nil ? "モデルの一覧を準備中です。" : "先にモデルを選んでください。")
                    }
                }

                Spacer(minLength: 0)

                let fastActive = !usesPersistent && fast && selected?.fast == true
                LAAChromeIconButton(systemName: fastActive ? "bolt.fill" : "bolt", label: "Fast Mode", identifier: "work.launch.fast",
                                    tint: fastActive ? LAAColor.link : LAAColor.secondaryText) { fast.toggle(); remember() }
                    .disabled(usesPersistent || selected?.fast != true)
                    .accessibilityValue(Text(verbatim: fastActive ? "On" : "Off"))

                let saved = favorites.contains(current)
                LAAChromeIconButton(icon: saved ? nil : .favorite, systemName: saved ? "star.fill" : "",
                                    label: saved ? "お気に入りから外す" : "お気に入りに登録", identifier: "work.launch.favorite",
                                    tint: saved ? LAAColor.decorativeTan : LAAColor.secondaryText, action: toggleFavorite)
                    .disabled(selected == nil)
                LAAChromeIconButton(systemName: bypass ? "lock.open.fill" : "lock.fill",
                                    label: "実行前の確認",
                                    identifier: "work.launch.bypass",
                                    tint: bypass ? LAAColor.link : LAAColor.secondaryText) {
                    choices.bypass.toggle(); saveChoices()
                }
                .accessibilityValue(Text(verbatim: bypass ? "オフ" : "オン"))
            }

            if selected?.supportsPersistent == true {
                Toggle(isOn: Binding(get: { usesPersistent }, set: { enabled in
                    persistent = enabled
                    if enabled { fast = false; remember() }
                })) {
                    Label { Text(verbatim: "Persistent") } icon: { Image(systemName: "infinity") }
                }
                .accessibilityIdentifier("work.launch.persistent")
            }

            if !favorites.isEmpty {
                favoriteChips
            }

            if let note = options?.profiles.first(where: { $0.provider == "muse" })?.usageNote {
                Text(verbatim: note)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("work.launch.muse.note")
            }
        }
    }

    private var requestEditor: some View {
        ZStack(alignment: .topLeading) {
            if prompt.isEmpty {
                Text(verbatim: "Request")
                    .font(Font(ChatTypography.inputFont(for: nil, size: ChatTypography.inputSize(rawValue: inputSize))))
                    .foregroundStyle(LAAColor.secondaryText)
                    .padding(.horizontal, ComposerPasteTextView.sideInset)
                    .padding(.vertical, ComposerPasteTextView.lineInset(for: nil, size: ChatTypography.inputSize(rawValue: inputSize)))
                    .allowsHitTesting(false)
            }
            ComposerPasteTextView(
                text: $prompt,
                isFocused: $promptFocused,
                measuredHeight: $promptHeight,
                enabled: !starting && !resolving && !drafts.persistenceFailed,
                onPastedImage: { addPicture($0.data) },
                onPastedImageError: { _ in error = "画像を追加できません。" },
                editorIdentity: promptEditorIdentity,
                inputTextSize: ChatTypography.inputSize(rawValue: inputSize),
                programmaticRevision: revision,
                returnKeySends: returnKeySends,
                canSubmitFromReturn: canStart,
                onSubmitFromReturn: { submitFromReturn() }
            )
            .frame(height: max(2 * LAASpacing.minimumTouchTarget, promptHeight))
            .accessibilityIdentifier("work.launch.composer.field")
        }
    }

    /// Keep input and actions in one Form cell. A separate row below a 180pt
    /// editor was not even materialised in a default Catalyst sheet.
    private var requestSection: some View {
        Section {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                requestEditor
                picturesAndNotice
                HStack(spacing: LAASpace.s8) {
                    photoButton
                    Spacer()
                    startButton
                }
            }
        } header: {
            HStack(spacing: LAASpacing.x1) {
                Text(verbatim: LAAWorkPresentation.japanese("依頼"))
                Spacer(minLength: LAASpacing.x2)
                Menu {
                    Picker(LAACopy.WorkTab.textSize, selection: $inputSize) {
                        ForEach(ChatTextSize.allCases, id: \.rawValue) { size in
                            Text(verbatim: size.displayName).tag(size.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "textformat.size")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.regular)
                        .frame(width: LAAIconSize.inline * LAAType.platformScale,
                               height: LAAIconSize.inline * LAAType.platformScale)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: 28)
                        // The section header stays one line high; the touch is 44 pt.
                        .contentShape(Rectangle().inset(by: -LAASpace.s8))
                }
                .accessibilityLabel(Text(verbatim: LAACopy.WorkTab.textSize))
                .accessibilityIdentifier("work.launch.composer.textSize")

                Button { fullEditor = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.semibold)
                        .frame(width: LAAIconSize.inline * LAAType.platformScale,
                               height: LAAIconSize.inline * LAAType.platformScale)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: 28)
                        // The section header stays one line high; the touch is 44 pt.
                        .contentShape(Rectangle().inset(by: -LAASpace.s8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: LAACopy.WorkTab.fullEditor))
                .accessibilityIdentifier("work.launch.composer.expand")
            }
        }
    }

    @ViewBuilder private var picturesAndNotice: some View {
        if !attachments.isEmpty {
            LAAWorkAttachmentStrip(attachments: attachments, preview: $preview, identifier: "work.launch.composer") { picture in
                attachments.removeAll { $0.id == picture.id }
                error = nil
                saveDraft(prompt)
            }
        }
        if textOnly {
            Text(verbatim: attachments.isEmpty ? "このモデルはテキスト専用です。" : "画像対応モデルに切り替えるか、画像を外してください。")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
        }
        if let error {
            Text(verbatim: error).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                .accessibilityIdentifier("work.launch.error")
        }
    }

    private var photoButton: some View {
        let enabled = !textOnly && attachments.count < 4 && photos.isEmpty && !starting && !resolving
        return PhotosPicker(selection: $photos, maxSelectionCount: max(1, 4 - attachments.count), selectionBehavior: .ordered, matching: .images) {
            LAAGlassActionFace(systemImage: "photo", enabled: enabled)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: "画像を添付"))
        .accessibilityIdentifier("work.launch.composer.attach")
    }

    @MainActor private func loadPhotos() async {
        guard !photos.isEmpty else { return }
        let destination = key
        for item in photos {
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, destination == key, device == bridge.deviceID else { return }
            addPicture(data)
        }
        photos = []
    }

    private func addPicture(_ data: Data?) {
        guard !starting, !resolving, !textOnly, device == bridge.deviceID else { return }
        guard attachments.count < 4 else { error = "画像は4枚までです。"; return }
        guard let data, let image = UIImage(data: data),
              let picture = LAAWorkMessageForm.picture(image, number: attachments.count + 1) else {
            error = "画像を追加できません。"; return
        }
        attachments.append(picture)
        saveDraft(prompt)
    }

    private var pendingSection: some View {
        Section(LAAWorkPresentation.japanese("開始結果は未確認")) {
            Text(verbatim: "前の開始要求は保存しています。新しい依頼は別のセッションとして開始します。")
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            ForEach(pendingRequests) { item in
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    Label { Text(verbatim: "開始結果を確認できていません") } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                    Text(verbatim: "Macの記録を調べ、見つからなければ同じIDで再試行します。")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: item.draft.text)
                        .laaTextStyle(.secondary)
                        .lineLimit(3)
                    HStack(spacing: LAASpacing.x3) {
                        Button(LAAWorkPresentation.japanese("確認・同じ依頼を再試行")) {
                            Task { await reconcile(item) }
                        }
                        .accessibilityIdentifier("work.launch.reconcile.\(item.id)")
                        Spacer(minLength: 0)
                        Button(LAAWorkPresentation.japanese("破棄"), role: .destructive) {
                            discard(item)
                        }
                        .accessibilityIdentifier("work.launch.discard.\(item.id)")
                    }
                    .buttonStyle(.borderless)
                    .disabled(starting)
                }
                .padding(.vertical, LAASpacing.x1)
            }
        }
    }

    /// After the new-project sheet closes, the project it made is chosen.
    @MainActor private func adoptCreatedProject() async {
        guard let loaded: [LAAWorkProject] = try? await LAAWorkPaging.all(bridge, "/v1/projects") else { return }
        let made = LAAWorkSessionProjects.created(before: projects, after: loaded)
        projects = loaded
        if let made { chooseProject(made.id) }
    }

    private var favoriteChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LAASpacing.x2) {
                ForEach(favorites) { item in
                    let profileItem = options?.profiles.first { $0.id == item.profile }
                    Button {
                        persistent = false
                        profile = item.profile; fast = item.fast && profileItem?.fast == true; pickedHarness = nil; remember()
                    } label: {
                        Text(verbatim: profileItem.map { LAAWorkSessionStyle.profileLabel($0, fast: item.fast) } ?? item.profile)
                            .laaTextStyle(.secondary).fontWeight(item == current ? .semibold : .regular)
                            .foregroundStyle(item == current ? LAAColor.filledButtonText : LAAColor.text)
                            .padding(.horizontal, LAASpacing.x3).frame(minHeight: 32)
                            .background(item == current ? LAAColor.filledButton : LAAColor.subtleSurface,
                                        in: RoundedRectangle(cornerRadius: LAARadius.selectionChip, style: .continuous))
                            .laaControlHitTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(profileItem == nil || profileItem?.effort.lowercased() == "max")
                    .contextMenu {
                        Button(role: .destructive) { removeFavorite(item) } label: {
                            Label { Text(verbatim: "お気に入りから外す") } icon: { Image(systemName: "star.slash") }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("work.launch.favorites")
    }

    private func submitFromReturn(closingEditor: Bool = false) -> Bool {
        guard canStart else { return false }
        if closingEditor { fullEditor = false }
        start()
        return true
    }

    private func chooseProject(_ id: String) {
        projectID = id; choices.project = id; error = nil
        saveChoices()
        if choices.model == nil { restoreModel() }
    }

    private func saveChoices() {
        guard let device, bridge.deviceID == device else { return }
        choices.save(device)
    }

    private func restoreModel() {
        persistent = false
        guard let options else { profile = ""; return }
        if let model = choices.model {
            guard let matched = options.profiles.first(where: model.matches),
                  matched.uncensored != true, matched.effort.lowercased() != "max" else {
                profile = ""; fast = false
                error = "前のモデルの利用条件が変わりました。選び直してください。"; return
            }
            profile = matched.id; fast = selected?.supportsPersistent != true && model.fast; pickedHarness = model.harness
            return
        }
        if applyProjectDefault() { return }
        let last = LAAWorkModelPreferences.decode("[\(lastRaw)]").first
        // DeepSeek, On Hold, and API/metered seats are chosen by hand each time:
        // they never become New Session's starting default (owner, 2026-11-29 / 2026-12-05).
        let initial = LAAWorkModelSelection.initialDefaultProfile(in: options, last: last)
        profile = initial.profile
        fast = selected?.supportsPersistent != true && initial.fast
    }

    @discardableResult private func applyProjectDefault() -> Bool {
        guard !starting, let id = projects.first(where: { $0.id == projectID })?.defaultProfile else { return false }
        guard options?.profiles.contains(where: { $0.id == id && $0.available != false && $0.effort.lowercased() != "max" && !LAAWorkModelSelection.metered($0) && $0.onHold != true && $0.uncensored != true && !LAAModelFilter.isHiddenByPolicy(model: $0.model, provider: $0.provider) }) == true else {
            profile = ""; fast = false
            error = "プロジェクトの既定モデルは現在選べません。別のモデルを選んでください。"
            return true
        }
        profile = id; fast = false
        return true
    }

    /// Another model keeps the effort when it has it, else High, else the
    /// nearest (LAAEffort.carried).
    private func chooseModel(_ model: LAAWorkModelSelection.Model, in group: LAAWorkModelSelection.HarnessGroup? = nil) {
        guard let next = LAAWorkModelSelection.profile(switchingTo: model, from: selected) else { return }
        pickedHarness = group?.id
        if let group, next.fastHarness != nil { fast = group.fast && next.fast }
        choose(next.id)
    }

    private func choose(_ id: String) {
        if options?.profiles.first(where: { $0.id == id })?.effort.lowercased() == "max" { return }
        let enteringAstra = selected?.supportsPersistent != true
        profile = id
        if selected?.supportsPersistent != true { persistent = false }
        if enteringAstra && selected?.supportsPersistent == true { fast = false }
        if options?.profiles.first(where: { $0.id == id })?.fast != true { fast = false }
        remember()
    }

    private func remember() {
        guard let selected else { return }
        error = nil
        choices.model = .init(selected, fast: fast, harness: pickedHarness)
        saveChoices()
        guard LAAWorkModelSelection.isAllowedInitialDefault(selected) else { return }
        let text = LAAWorkModelPreferences.encode([current])
        lastRaw = String(text.dropFirst().dropLast())
    }

    private func toggleFavorite() {
        var items = LAAWorkModelPreferences.decode(favoritesRaw)
        if let index = items.firstIndex(of: current) { items.remove(at: index) } else { items.append(current) }
        favoritesRaw = LAAWorkModelPreferences.encode(items)
    }

    private func removeFavorite(_ item: LAAWorkModelFavorite) {
        favoritesRaw = LAAWorkModelPreferences.encode(LAAWorkModelPreferences.decode(favoritesRaw).filter { $0 != item })
    }

    private func restoreDraft(_ key: ComposerDraftKey) {
        let draft = drafts.draft(for: key)
        revision &+= 1
        prompt = draft.text
        attachments = draft.attachments
    }

    private func saveDraft(_ text: String) {
        guard let key, device == bridge.deviceID else { return }
        if !drafts.save(ComposerDraft(text: text, attachments: attachments), for: key) { error = "下書きを端末に保存できませんでした。" }
    }

    private struct Suggestion: Decodable { let projectId: String? }

    private func start() {
        guard canStart else { return }
        if let chosenProject { submit(to: chosenProject); return }
        // Resolve once, on Start only. The durable submission includes the
        // resulting ID; retries never ask the classifier a second time.
        let request = requestText
        resolving = true; error = nil
        resolution = Task { @MainActor in
            defer { resolving = false }
            do {
                let body = try JSONEncoder().encode(["prompt": request])
                let reply: LAABridgeResponse<Suggestion> = try await bridge.request(
                    method: "POST", path: "/v1/projects/suggest", jsonBody: body, timeout: 4)
                guard !Task.isCancelled, request == requestText, projectID.isEmpty else { return }
                guard let id = reply.data.projectId, let match = projects.first(where: { $0.id == id && !$0.isArchived }) else {
                    error = "案件を特定できません。プロジェクトを選んでください。"; return
                }
                resolving = false
                submit(to: match)
            } catch {
                if !Task.isCancelled { self.error = "自動選択できません。プロジェクトを選んでください。" }
            }
        }
    }

    private func submit(to project: LAAWorkProject) {
        guard canStart, let key, let selected else { return }
        error = nil
        lastProject = project.id
        let images = attachments.compactMap(LAAWorkImagePayload.picture)
        guard images.count == attachments.count else { error = "画像を読み込めません。追加し直してください。"; return }
        let request = Request(requestId: UUID().uuidString.lowercased(), profile: selected.id, prompt: requestText,
                              images: images.isEmpty ? nil : images,
                              projectId: project.id,
                              mode: bypass ? "bypass" : "default", fast: !usesPersistent && fast && selected.fast,
                              persistent: usesPersistent ? true : nil)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let body = try? encoder.encode(request),
              let item = LAAWorkDrafts.reserve(drafts, key: key, text: prompt, body: body, idempotency: LAABridgeIdempotencyKey(),
                                               attachments: attachments, independentLaunch: true) else {
            error = "開始前に依頼を端末へ保存できませんでした。"; return
        }
        starting = true
        revision &+= 1; prompt = ""; attachments = []
        LAASendEffect.trigger(id: item.id, reduceMotion: reduceMotion)
        Task { await perform(item) }
    }

    @MainActor private func perform(_ item: ComposerDraftStore.Submission) async {
        starting = true
        defer { starting = false }
        let outcome = await submissions.submitCreate(item, drafts: drafts, transport: .live(bridge))
        if case .confirmed = outcome, let device, bridge.deviceID == device { choices.consume(device) }
        applyCreateOutcome(outcome)
    }

    @MainActor private func reconcile(_ item: ComposerDraftStore.Submission) async {
        starting = true
        defer { starting = false }
        let outcome = await submissions.reconcileCreate(item, drafts: drafts, transport: .live(bridge))
        applyCreateOutcome(outcome)
    }

    /// The sheet closes itself, then the presenter opens the new session; both
    /// wait while the full editor is still closing, because UIKit drops a
    /// dismissal asked for mid-transition and the launcher stayed open.
    @MainActor private func finishCreated(_ result: LAAWorkSession) {
        if fullEditor { closing.editorOpened(); fullEditor = false }
        if closing.requestClose() {
            dismiss()
            onCreated(result)
        } else {
            createdWhileEditorClosing = result
        }
    }

    private func fullEditorDismissed() {
        revision &+= 1
        guard closing.editorDismissed() else { return }
        dismiss()
        if let created = createdWhileEditorClosing {
            createdWhileEditorClosing = nil
            onCreated(created)
        }
    }

    @MainActor private func discard(_ item: ComposerDraftStore.Submission) {
        if !submissions.discardLaunch(item, drafts: drafts) { error = "開始要求を破棄できませんでした。" }
    }

    @MainActor private func applyCreateOutcome(_ outcome: LAAWorkSessionSubmissionCoordinator.CreateOutcome) {
        switch outcome {
        case .confirmed(let result, _):
            error = nil
            finishCreated(result)
        case .rejected(_, let message, let restoredDraft):
            if restoredDraft, let draftKey = self.key {
                restoreDraft(draftKey)
            }
            error = message
        case .unconfirmed(_, let message):
            error = message
        case .localFailure(let message):
            error = message
        }
    }
}

/// When the New Session sheet may close itself after a confirmed start. The
/// full editor is a sheet on top of it; asking UIKit to close the launcher
/// while that sheet is still animating away is dropped, which left the
/// launcher open after a start from the full editor. So a close requested
/// then waits for the editor's `onDismiss`, and the sheet closes only once.
struct LAAWorkLauncherClosing: Equatable {
    private(set) var editorOnScreen = false
    private(set) var waitingForEditor = false
    private(set) var closed = false

    mutating func editorOpened() { editorOnScreen = true }

    /// True: dismiss the launcher now.
    mutating func requestClose() -> Bool {
        guard !closed else { return false }
        if editorOnScreen { waitingForEditor = true; return false }
        closed = true
        return true
    }

    /// The full editor finished closing. True: dismiss the launcher now.
    mutating func editorDismissed() -> Bool {
        editorOnScreen = false
        guard waitingForEditor else { return false }
        waitingForEditor = false
        return requestClose()
    }
}

/// The same round action as a Session, with distinct accessible busy states.
struct LAAWorkLaunchStartBar: View {
    let phase: LAAWorkSubmissionPhase?
    let enabled: Bool
    let action: () -> Void

    static func title(for phase: LAAWorkSubmissionPhase?) -> String {
        switch phase {
        case .submitting: "開始しています…"
        case .reconciling: "Macの記録を確認しています…"
        case nil: LAAWorkPresentation.japanese("開始")
        }
    }

    var body: some View {
        if let phase {
            ProgressView().controlSize(.small)
                .frame(width: LAAGlassActionButton.touch, height: LAAGlassActionButton.touch)
                .accessibilityLabel(Text(verbatim: Self.title(for: phase)))
        } else {
            LAAGlassActionButton(systemImage: "arrow.up", label: Self.title(for: nil), enabled: enabled,
                                 identifier: "work.launch.composer.send", action: action)
        }
    }
}
#endif
