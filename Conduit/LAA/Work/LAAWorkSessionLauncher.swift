#if LAA_BUILD
import LAAKit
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
/// generous 180pt request canvas). Start floats as a Liquid Glass bar pinned
/// above the bottom edge and the keyboard, so it is reachable without
/// scrolling (owner, 2026-12-10), and a confirmed start closes the sheet by
/// itself; only a failed start keeps it open with the reason beside Start. Every Session is
/// started inside a project (owner, 2026-11-23), always runs in /Users/laa,
/// and defaults to bypass mode unless switched off.
struct LAAWorkSessionLauncher: View {
    private struct Request: Codable {
        let requestId: String
        let profile: String
        let prompt: String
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
    @State private var promptWarning: String?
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
        _options = State(initialValue: options)
        openedFrom = projectID
        _projectID = State(initialValue: projectID)
    }

    private var chosenProject: LAAWorkProject? {
        LAAWorkSessionProjects.choices(projects).first { $0.id == projectID }
    }

    private var favorites: [LAAWorkModelFavorite] { LAAWorkModelPreferences.decode(favoritesRaw) }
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
    private var canStart: Bool {
        device != nil && device == bridge.deviceID && selected != nil && selected?.available != false
            && (chosenProject != nil || (projectID.isEmpty && !projects.isEmpty))
            && !starting && !resolving && !drafts.persistenceFailed
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
            .safeAreaInset(edge: .bottom, spacing: 0) { startBar }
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
                attachments: { EmptyView() },
                dictateButton: { EmptyView() },
                actionButton: {
                    Button(LAAWorkPresentation.japanese("開始")) {
                        fullEditor = false
                        start()
                    }
                    .buttonStyle(.laaPrimary)
                    .disabled(!canStart)
                }
            )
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
                if let key { revision &+= 1; prompt = drafts.draft(for: key).text }
                restoreModel()
            }
            async let refreshed = try? LAAWorkOptionsStore.read(bridge)
            if let loaded: [LAAWorkProject] = try? await LAAWorkPaging.all(bridge, "/v1/projects"),
               !Task.isCancelled, device == paired { projects = loaded }
            let configuration = await refreshed
            guard !Task.isCancelled, device == paired, !starting, !resolving else { return }
            let previous = profile
            let keepPersistent = usesPersistent
            let keepFast = fast
            if let configuration { options = configuration }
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

    /// Start, pinned under the form above the bottom edge (and the keyboard):
    /// one full-width tinted Liquid Glass button, the sheet's single primary
    /// action. Progress and a failed start's reason sit right above it, where
    /// the owner's finger already is, instead of at the top of a scrolled form.
    private var startBar: some View {
        LAAWorkLaunchStartBar(
            error: error,
            phase: activePhase,
            enabled: canStart,
            action: start
        )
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
                        .foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: chosenProject?.name ?? (projectID.isEmpty ? "自動選択" : "選び直してください"))
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: LAASpacing.x2)
                    Image(systemName: "chevron.up.chevron.down")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                .frame(minHeight: LAASpacing.minimumTouchTarget - LAASpacing.x2)
                .contentShape(Rectangle())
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
                    menuKey: [profile, "\(fast)\(bypass)\(usesPersistent)", String(describing: harnesses), running?.id ?? "", chosen?.id ?? ""]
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
                                    label: bypass ? "確認なしで実行" : "操作ごとに確認",
                                    identifier: "work.launch.bypass",
                                    tint: bypass ? LAAColor.link : LAAColor.secondaryText) {
                    choices.bypass.toggle(); saveChoices()
                }
                .accessibilityValue(Text(verbatim: bypass ? "オン" : "オフ"))
                .accessibilityHint(Text(verbatim: bypass ? "操作ごとに確認に切り替えます" : "確認なしで実行に切り替えます"))
            }

            if selected?.supportsPersistent == true {
                Toggle(isOn: Binding(get: { usesPersistent }, set: { enabled in
                    persistent = enabled
                    if enabled { fast = false; remember() }
                })) {
                    Label("Persistent", systemImage: "infinity")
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

    /// Editorial 180pt request editor mirroring `LAAWorkProjectEditor`'s
    /// `共通指示` section while preserving IME-safe input and full-editor controls.
    private var requestSection: some View {
        Section {
            ZStack(alignment: .topLeading) {
                if prompt.isEmpty {
                    Text(verbatim: "Request")
                        .foregroundStyle(LAAColor.secondaryText)
                        .padding(.horizontal, LAASpacing.x1)
                        .padding(.vertical, LAASpacing.x2)
                        .allowsHitTesting(false)
                }
                ComposerPasteTextView(
                    text: $prompt,
                    isFocused: $promptFocused,
                    measuredHeight: $promptHeight,
                    enabled: !starting && !resolving && !drafts.persistenceFailed,
                    onPastedImage: { _ in promptWarning = "この入力欄では画像を添付できません。" },
                    onPastedImageError: { _ in promptWarning = "画像を追加できません。" },
                    editorIdentity: promptEditorIdentity,
                    inputTextSize: ChatTypography.inputSize(rawValue: inputSize),
                    programmaticRevision: revision,
                    returnKeySends: returnKeySends,
                    canSubmitFromReturn: canStart,
                    onSubmitFromReturn: { submitFromReturn() }
                )
                .frame(height: max(180, promptHeight))
                .accessibilityIdentifier("work.launch.composer.field")
            }
            if let promptWarning {
                Text(verbatim: promptWarning)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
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
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: LAACopy.WorkTab.textSize))
                .accessibilityIdentifier("work.launch.composer.textSize")

                Button { fullEditor = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .laaTextStyle(.note).fontWeight(.semibold)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: LAACopy.WorkTab.fullEditor))
                .accessibilityIdentifier("work.launch.composer.expand")
            }
        } footer: {
            Text(verbatim: "/Users/laa で開始 · " + (bypass ? "確認なしで実行" : "操作ごとに確認"))
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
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
                    }
                    .buttonStyle(.plain)
                    .disabled(profileItem == nil)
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
            guard options.profiles.contains(where: model.matches) else {
                profile = ""; fast = false
                error = "前のモデルの利用条件が変わりました。選び直してください。"; return
            }
            profile = model.id; fast = selected?.supportsPersistent != true && model.fast; pickedHarness = model.harness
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
        guard options?.profiles.contains(where: { $0.id == id && $0.available != false && !LAAWorkModelSelection.metered($0) && $0.onHold != true }) == true else {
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
        var items = favorites
        if let index = items.firstIndex(of: current) { items.remove(at: index) } else { items.append(current) }
        favoritesRaw = LAAWorkModelPreferences.encode(items)
    }

    private func removeFavorite(_ item: LAAWorkModelFavorite) {
        favoritesRaw = LAAWorkModelPreferences.encode(favorites.filter { $0 != item })
    }

    private func saveDraft(_ text: String) {
        guard let key else { return }
        if !drafts.save(ComposerDraft(text: text, attachments: []), for: key) { error = "下書きを端末に保存できませんでした。" }
    }

    private struct Suggestion: Decodable { let projectId: String? }

    private func start() {
        guard canStart else { return }
        if let chosenProject { submit(to: chosenProject); return }
        // Resolve once, on Start only. The durable submission includes the
        // resulting ID; retries never ask the classifier a second time.
        let request = prompt
        resolving = true; error = nil
        resolution = Task { @MainActor in
            defer { resolving = false }
            do {
                let body = try JSONEncoder().encode(["prompt": request])
                let reply: LAABridgeResponse<Suggestion> = try await bridge.request(
                    method: "POST", path: "/v1/projects/suggest", jsonBody: body, timeout: 4)
                guard !Task.isCancelled, request == prompt, projectID.isEmpty else { return }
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
        let request = Request(requestId: UUID().uuidString.lowercased(), profile: selected.id, prompt: prompt,
                              projectId: project.id,
                              mode: bypass ? "bypass" : "default", fast: !usesPersistent && fast && selected.fast,
                              persistent: usesPersistent ? true : nil)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        guard let body = try? encoder.encode(request),
              let item = LAAWorkDrafts.reserve(drafts, key: key, text: prompt, body: body, idempotency: LAABridgeIdempotencyKey(),
                                               independentLaunch: true) else {
            error = "開始前に依頼を端末へ保存できませんでした。"; return
        }
        starting = true
        revision &+= 1; prompt = ""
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
                revision &+= 1; prompt = drafts.draft(for: draftKey).text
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

/// The New Session sheet's pinned Start: a full-width tinted Liquid Glass
/// glass (DESIGN.md: a floating control, the screen's one tinted primary;
/// `control.primary` height and label) with the form flowing under it.
/// While a start is in flight it stays at full strength with a spinner and
/// ignores taps; a failed start's reason sits on an opaque card above it.
struct LAAWorkLaunchStartBar: View {
    let error: String?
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
        let size = LAAPlatform.current == .mac ? LAAControl.Mac.primary : LAAControl.IPhone.primary
        let busy = phase != nil
        VStack(spacing: LAASpacing.x2) {
            if let error {
                Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LAASpacing.x3)
                    .padding(.vertical, LAASpacing.x2)
                    .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
                    .accessibilityIdentifier("work.launch.error")
            }
            Button(action: action) {
                HStack(spacing: LAASpacing.x2) {
                    if busy {
                        ProgressView().controlSize(.small).tint(LAAColor.link)
                    }
                    Text(verbatim: Self.title(for: phase))
                }
                .laaFont(size.label, weight: .semibold)
                .lineLimit(1)
                .foregroundStyle(LAAColor.link)
                .padding(.horizontal, size.paddingH)
                .frame(maxWidth: .infinity, minHeight: size.height)
                .contentShape(RoundedRectangle(cornerRadius: size.radius, style: .continuous))
                .laaInteractiveGlass(in: RoundedRectangle(cornerRadius: size.radius, style: .continuous), tinted: true)
            }
            .buttonStyle(LAATactilePressButtonStyle())
            .disabled(!enabled && !busy)
            .allowsHitTesting(!busy)
            .accessibilityLabel(Text(verbatim: Self.title(for: phase)))
            .accessibilityIdentifier("work.launch.composer.send")
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.top, LAASpacing.x2)
        .padding(.bottom, LAASpacing.x3)
    }
}
#endif
