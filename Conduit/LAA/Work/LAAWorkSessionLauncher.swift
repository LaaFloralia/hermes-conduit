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

/// New session: the request, its project and the model. Every Session is
/// started inside a project (owner, 2026-11-23): the one it was opened from,
/// else the last one used, else the owner chooses one (or creates one here).
/// Always runs in /Users/laa (no worktree choice) and, unless switched off,
/// without permission prompts.
struct LAAWorkSessionLauncher: View {
    private struct Request: Codable {
        let requestId: String
        let profile: String
        let prompt: String
        let projectId: String?
        let mode: String
        let fast: Bool
    }
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    @State private var projects: [LAAWorkProject]
    @ObservedObject var drafts: ComposerDraftStore
    let onCreated: (LAAWorkSession) -> Void

    @State private var options: LAAWorkSessionOptions?
    @State private var projectID: String
    @State private var profile = ""
    @State private var fast = false
    /// The section the model was picked in, where two hold the same profile
    /// (DSH's Orchestrator and Worker, D-33); nil: the first that holds it.
    @State private var pickedHarness: String?
    @State private var bypass = true
    @State private var prompt = ""
    @State private var revision: UInt64 = 0
    @State private var starting = false
    @State private var error: String?
    @State private var creatingProject = false
    @AppStorage(LAAWorkSessionProjects.lastKey) private var lastProject = ""
    @AppStorage(LAAWorkModelPreferences.favoritesKey) private var favoritesRaw = "[]"
    @AppStorage(LAAWorkModelPreferences.lastKey) private var lastRaw = ""

    init(projects: [LAAWorkProject], options: LAAWorkSessionOptions?, drafts: ComposerDraftStore,
         projectID: String = "", onCreated: @escaping (LAAWorkSession) -> Void) {
        self.drafts = drafts; self.onCreated = onCreated
        _projects = State(initialValue: projects)
        _options = State(initialValue: options)
        _projectID = State(initialValue: LAAWorkSessionProjects.initialID(
            given: projectID, last: UserDefaults.standard.string(forKey: LAAWorkSessionProjects.lastKey) ?? "", in: projects))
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
        return drafts.submissions.filter { $0.key == key }
    }
    private var canStart: Bool {
        selected != nil && selected?.available != false && chosenProject != nil && !starting && !drafts.persistenceFailed
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x4) {
                    if let error {
                        Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                            .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                    }
                    projectPicker
                    modelBar
                    if let note = options?.profiles.first(where: { $0.provider == "muse" })?.usageNote {
                        Text(verbatim: note).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                            .accessibilityIdentifier("work.launch.muse.note")
                    }
                    if !favorites.isEmpty { favoriteChips }
                    LAAWorkComposer(text: $prompt, revision: $revision, placeholder: "Request",
                                    enabled: !starting && !drafts.persistenceFailed,
                                    canSend: selected != nil && selected?.available != false && chosenProject != nil,
                                    onChange: saveDraft, onSubmit: start, submitLabel: "開始",
                                    accessibilityPrefix: "work.launch.composer")
                    Text(verbatim: "/Users/laa で開始 · " + (bypass ? "確認なしで実行" : "操作ごとに確認"))
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    if !pendingRequests.isEmpty {
                        Text(verbatim: "前の開始要求は保存しています。新しい依頼は別のセッションとして開始します。")
                            .laaTextStyle(.secondary)
                        ForEach(pendingRequests) { item in unknown(item) }
                    }
                }
                .padding(.horizontal, LAASpacing.horizontal).padding(.vertical, LAASpacing.x4)
                .laaPageWidth()
            }
            .background(LAAColor.background)
            .laaTextStyle(.body).foregroundStyle(LAAColor.text)
            .navigationTitle(Text(verbatim: "New Session"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    LAACloseButton { dismiss() }.accessibilityIdentifier("work.session.launcher.close")
                }
            }
        }
        .onChange(of: projectID) { _, _ in applyProjectDefault() }
        .sheet(isPresented: $creatingProject, onDismiss: { Task { await adoptCreatedProject() } }) {
            LAAWorkProjectEditor(project: nil, canEditInstructions: true, drafts: drafts).environmentObject(bridge)
        }
        .tint(LAAColor.link)
        .laaSheetSize(.form)
        .task(id: bridge.revision) {
            if let key { revision &+= 1; prompt = drafts.draft(for: key).text }
            if let refreshed = try? await LAAWorkOptionsStore.read(bridge) { options = refreshed }
            applyInitialModel()
            // Opened before the list had its projects: read them here, so the
            // required choice is never empty for want of a read.
            if LAAWorkSessionProjects.choices(projects).isEmpty,
               let loaded: [LAAWorkProject] = try? await LAAWorkPaging.all(bridge, "/v1/projects") {
                projects = loaded
                if chosenProject == nil {
                    projectID = LAAWorkSessionProjects.initialID(given: projectID, last: lastProject, in: loaded)
                }
            }
        }
    }

    /// The project is required: until one is chosen the capsule says so in
    /// the attention colour and 開始 stays off.
    private var projectPicker: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            Menu {
                ForEach(LAAWorkSessionProjects.choices(projects)) { item in
                    Toggle(isOn: Binding(get: { item.id == projectID }, set: { if $0 { projectID = item.id } })) {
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
                    Image(systemName: "folder")
                    Text(verbatim: chosenProject?.name ?? "Choose Project")
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down").laaTextStyle(.note)
                }
                .laaTextStyle(.secondary).foregroundStyle(chosenProject == nil ? LAAColor.attention : LAAColor.text)
                .padding(.horizontal, LAASpacing.x3).frame(minHeight: LAAControl.IPhone.secondary.height)
                .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.selectionChip, style: .continuous))
            }
            .accessibilityLabel(Text(verbatim: "Project"))
            .accessibilityValue(Text(verbatim: chosenProject?.name ?? "None"))
            .accessibilityIdentifier("work.launch.project")
            if chosenProject == nil {
                Text(verbatim: "セッションはプロジェクトの中に作ります。プロジェクトを選んでください。")
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("work.launch.project.required")
            }
        }
    }

    /// After the new-project sheet closes, the project it made is chosen.
    @MainActor private func adoptCreatedProject() async {
        guard let loaded: [LAAWorkProject] = try? await LAAWorkPaging.all(bridge, "/v1/projects") else { return }
        let made = LAAWorkSessionProjects.created(before: projects, after: loaded)
        projects = loaded
        if let made { projectID = made.id }
    }

    /// The control layer of the sheet: the model and the effort, each its
    /// own capsule and menu (LAAModelEffortPickers), then Fast and the
    /// favourite star, all 36pt Liquid Glass (HIG: glass for controls, not
    /// content).
    private var modelBar: some View {
        HStack(spacing: LAASpacing.x2) {
            let all = LAAWorkModelSelection.models(options)
            let harnesses = LAAWorkModelSelection.harnesses(all, picker: options)
            let running = harnesses.first { group in
                group.id == pickedHarness && group.models.contains { $0.profiles.contains { $0.id == profile } }
            } ?? LAAWorkModelSelection.group(of: profile, fast: fast, in: harnesses)
            let chosen = LAAWorkModelSelection.model(of: profile, in: options)
            LAAModelEffortPickers(
                harness: running?.harness,
                model: selected?.model, provider: selected?.provider, effort: selected?.effort,
                name: chosen?.label ?? "Model",
                effortFixed: (chosen?.profiles.count ?? 0) == 1,
                identifier: "work.launch",
                menuKey: [profile, "\(fast)\(bypass)", String(describing: harnesses), running?.id ?? "", chosen?.id ?? ""]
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
                        toggle: .init(title: "確認なしで実行", isOn: $bypass, accessibilityIdentifier: "work.launch.bypass"),
                        pick: { group, model in chooseModel(model, in: group) }
                    )
                }
            ) {
                if let chosen {
                    Section {
                        ForEach(chosen.profiles) { item in
                            // XHigh and Max carry the deep-effort mark here
                            // too, as in a running session's menu.
                            LAAEffortMenu.Row(effort: item.effort, selected: item.id == profile,
                                              identifier: "work.launch.effort.\(item.effort)") { choose(item.id) }
                        }
                    }
                } else {
                    LAAMenuReason(text: options == nil ? "モデルの一覧を準備中です。" : "先にモデルを選んでください。")
                }
            }

            let visual = LAAType.iconButton.visual * LAAType.platformScale
            let iconSize = LAAIconSize.inline * LAAType.platformScale
            Button { fast.toggle(); remember() } label: {
                Image(systemName: fast && selected?.fast == true ? "bolt.fill" : "bolt")
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(fast && selected?.fast == true ? LAAColor.link : LAAColor.secondaryText)
                    .frame(width: visual, height: visual)
                    .conduitGlassControl(cornerRadius: visual / 2)
                    .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(selected?.fast != true)
            .opacity(selected?.fast == true ? 1 : 0.4)
            .accessibilityLabel(Text(verbatim: "Fast Mode"))
            .accessibilityValue(Text(verbatim: fast ? "On" : "Off"))
            .accessibilityIdentifier("work.launch.fast")

            let saved = favorites.contains(current)
            Button { toggleFavorite() } label: {
                LAAIconImage(.favorite, size: iconSize, selected: saved)
                    .foregroundStyle(saved ? LAAColor.decorativeTan : LAAColor.secondaryText)
                    .frame(width: visual, height: visual)
                    .conduitGlassControl(cornerRadius: visual / 2)
                    .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(selected == nil)
            .accessibilityLabel(Text(verbatim: saved ? "お気に入りから外す" : "お気に入りに登録"))
            .accessibilityIdentifier("work.launch.favorite")
        }
    }

    private var favoriteChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LAASpacing.x2) {
                ForEach(favorites) { item in
                    let profileItem = options?.profiles.first { $0.id == item.profile }
                    Button {
                        profile = item.profile; fast = item.fast; remember()
                    } label: {
                        Text(verbatim: profileItem.map { LAAWorkSessionStyle.profileLabel($0, fast: item.fast) } ?? item.profile)
                            .laaTextStyle(.secondary).fontWeight(item == current ? .semibold : .regular)
                            .foregroundStyle(item == current ? LAAColor.filledButtonText : LAAColor.text)
                            .padding(.horizontal, LAASpacing.x3).frame(minHeight: 32)
                            .background(item == current ? LAAColor.filledButton : LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.selectionChip, style: .continuous))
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

    private func applyInitialModel() {
        guard profile.isEmpty, let options else { return }
        if applyProjectDefault() {
            bypass = options.defaultMode != "default"
            return
        }
        let last = LAAWorkModelPreferences.decode("[\(lastRaw)]").first
        // DeepSeek and API/metered seats are chosen by hand each time: they
        // never become New Session's starting default (owner, 2026-11-29).
        let initial = LAAWorkModelSelection.initialDefaultProfile(in: options, last: last)
        profile = initial.profile
        fast = initial.fast
        bypass = options.defaultMode != "default"
    }

    @discardableResult private func applyProjectDefault() -> Bool {
        guard !starting, let id = projects.first(where: { $0.id == projectID })?.defaultProfile else { return false }
        guard options?.switchingOptions.profiles.contains(where: { $0.id == id }) == true else {
            profile = ""; fast = false
            error = "プロジェクトの既定モデルは現在選べません。別のモデルを選んでください。"
            return true
        }
        profile = id; fast = false
        return true
    }

    /// Another model keeps the effort when it has it, else High, else the
    /// nearest (LAAEffort.carried).
    /// A model picked under a harness also sets Fast where the harness
    /// depends on it: on for the one only Fast reaches (Codex), off for the
    /// one a Fast-capable model moved to (Pi).
    private func chooseModel(_ model: LAAWorkModelSelection.Model, in group: LAAWorkModelSelection.HarnessGroup? = nil) {
        guard let next = LAAWorkModelSelection.profile(switchingTo: model, from: selected) else { return }
        choose(next.id)
        pickedHarness = group?.id
        if let group, next.fastHarness != nil {
            fast = group.fast && next.fast
            remember()
        }
    }

    private func choose(_ id: String) {
        profile = id
        if options?.profiles.first(where: { $0.id == id })?.fast != true { fast = false }
        remember()
    }

    private func remember() {
        guard let selected, LAAWorkModelSelection.isAllowedInitialDefault(selected) else { return }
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

    private func unknown(_ item: ComposerDraftStore.Submission) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Label { Text(verbatim: "開始結果を確認できていません") } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                .foregroundStyle(LAAColor.attention)
            Text(verbatim: "Macの記録を調べ、見つからなければ同じIDで再試行します。").laaTextStyle(.secondary)
            Text(verbatim: item.draft.text).laaTextStyle(.secondary).lineLimit(3)
            Button { Task { await reconcile(item) } } label: { Text(verbatim: "確認・同じ依頼を再試行") }
                .disabled(starting).accessibilityIdentifier("work.launch.reconcile.\(item.id)")
        }
        .workCard()
    }

    private func saveDraft(_ text: String) {
        guard let key else { return }
        if !drafts.save(ComposerDraft(text: text, attachments: []), for: key) { error = "下書きを端末に保存できませんでした。" }
    }

    private func start() {
        guard canStart, let key, let selected, let project = chosenProject else { return }
        lastProject = project.id
        let request = Request(requestId: UUID().uuidString.lowercased(), profile: selected.id, prompt: prompt,
                              projectId: project.id,
                              mode: bypass ? "bypass" : "default", fast: fast && selected.fast)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        guard let body = try? encoder.encode(request),
              let item = LAAWorkDrafts.reserve(drafts, key: key, text: prompt, body: body, idempotency: LAABridgeIdempotencyKey(),
                                              independentLaunch: true) else {
            error = "開始前に依頼を端末へ保存できませんでした。"; return
        }
        remember()
        revision &+= 1; prompt = ""
        Task { await perform(item) }
    }

    @MainActor private func perform(_ item: ComposerDraftStore.Submission) async {
        guard LAAWorkDrafts.canRepeat(item) else { error = LAAWorkDrafts.expiredMessage; return }
        guard let (body, key) = LAAWorkDrafts.request(item) else { error = "開始要求の記録を読み取れません。"; return }
        starting = true
        defer { starting = false }
        do {
            let result: LAAWorkSession = try await LAAWorkHTTP.write(bridge, path: "/v1/sessions", body: body, key: key)
            guard drafts.finishSubmission(item.id, restoring: false) else {
                error = "開始結果を端末に保存できません。"; return
            }
            error = nil
            onCreated(result)
        } catch let failure as LAABridgeHTTPError {
            if LAAWorkHTTP.outcomeUnknown(failure) { drafts.markSubmissionUnknown(item.id) }
            else if drafts.finishSubmission(item.id, restoring: true), let draftKey = self.key {
                revision &+= 1; prompt = drafts.draft(for: draftKey).text
            }
            error = LAAWorkHTTP.message(failure)
        } catch let failure as LAABridgeError {
            drafts.markSubmissionUnknown(item.id); error = failure.japaneseText
        } catch {
            drafts.markSubmissionUnknown(item.id); self.error = "開始結果を確認できませんでした。"
        }
    }

    @MainActor private func reconcile(_ item: ComposerDraftStore.Submission) async {
        guard let (body, _) = LAAWorkDrafts.request(item),
              let request = try? JSONDecoder().decode(Request.self, from: body) else {
            error = "開始要求の記録を読み取れません。"; return
        }
        starting = true; defer { starting = false }
        do {
            let path = LAAWorkPresentation.path("/v1/sessions", query: [URLQueryItem(name: "requestId", value: request.requestId)])
            let page: LAAWorkPage<LAAWorkSession> = try await bridge.read(path)
            guard page.items.count == 1, page.items[0].requestId == request.requestId else {
                // Not on the Mac yet: send the same request and key again; the Bridge deduplicates.
                await perform(item); return
            }
            guard drafts.finishSubmission(item.id, restoring: false) else { error = "開始結果を端末に保存できません。"; return }
            error = nil
            onCreated(page.items[0])
        } catch let failure as LAABridgeError { error = failure.japaneseText }
        catch { self.error = "開始結果を確認できませんでした。" }
    }
}
#endif
