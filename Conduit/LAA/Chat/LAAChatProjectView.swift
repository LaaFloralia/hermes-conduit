#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAChatProjectDetail: View {
    let store: LAAChatProjectStore
    let id: UUID
    let runtime: any LAAChatProjectRuntime
    var appState: AppState? = nil
    var showsGlassTabBar = false
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @State private var draftRevision: UInt64 = 0
    @State private var live = ""
    private var running: Bool { store.inFlight.contains(id) }
    @State private var issue: LAAChatProjectFailure?
    @State private var showEdit = false
    @State private var showDelete = false
    @State private var tail = "tail"
    @State private var availableProviders: [ProviderInfo] = []
    @State private var draftContext = ""
    @State private var instructionsExpanded = false

    /// Providers that Hermes `laa.projects` routes directly without tools.
    private static let supportedInstantProviders: Set<String> = [
        "laa-agy", "laa-pi", "laa-dsh", "claude-subscription-directsdk-experimental",
    ]

    var body: some View {
        if let project = store.project(id) {
            VStack(spacing: 0) {
                header(project)
                transcript(project)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: LAASpacing.x2) {
                    if let issue { notice(issue, model: project.model) }
                    if !running, project.pending != nil { recovery }
                    composer(project)
                }
                .background(LAAColor.background)
            }
            .laaTabBarClearance(showsGlassTabBar)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(project.name)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showEdit) {
                LAAChatProjectEditor(store: store, project: project) { _ in }
            }
            .confirmationDialog(LAACopy.ChatProjects.deleteTitle, isPresented: $showDelete, titleVisibility: .visible) {
                Button(LAACopy.ChatProjects.delete, role: .destructive) {
                    do {
                        try store.delete(id)
                        if let onClose { onClose() } else { dismiss() }
                    } catch { issue = .init(.localStorage) }
                }
            } message: { Text(verbatim: LAACopy.ChatProjects.deleteHistory) }
            .onAppear {
                draftContext = project.context
                if project.pending != nil, !running, issue == nil { issue = .init(.unknownDelivery) }
            }
            .onChange(of: project.context) { _, updated in
                if updated != draftContext { draftContext = updated }
            }
            .task(id: "\(id.uuidString)|\(appState?.isConnected ?? false)") {
                await loadModelCatalog()
            }
            .accessibilityIdentifier("laa.chatProject.detail")
        }
    }

    private func header(_ project: LAAChatProject) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            HStack(spacing: LAASpacing.x2) {
                modelPicker(for: project)
                    .disabled(running || project.pending != nil)
                Spacer(minLength: 0)
                LAAChromeIconMenu(icon: .more, label: LAACopy.ChatProjects.edit, identifier: "laa.chatProject.edit") {
                    Button(LAACopy.ChatProjects.edit) { showEdit = true }
                    Button(LAACopy.ChatProjects.delete, role: .destructive) { showDelete = true }
                }
                .disabled(running || project.pending != nil)
            }
            if hasConversation(project) {
                compactInstructionsBar(for: project)
            }
        }
        .padding(.horizontal, LAASpacing.x4)
        .padding(.bottom, LAASpacing.x2)
    }

    private func hasConversation(_ project: LAAChatProject) -> Bool {
        !project.history.isEmpty || project.pending != nil || !live.isEmpty
    }

    /// Reuses the shared staff Chat model picker (`LAAModelEffortPickers`,
    /// `LAAChatModelCatalog.pickerSnapshot`, `LAAChatModelAllowList`, and
    /// `LAAEffortMenu.Row`) rather than maintaining a separate dropdown.
    private func modelPicker(for project: LAAChatProject) -> some View {
        let activeProvider = project.effectiveProvider ?? "laa-agy"
        let activeEffort = project.effectiveEffort
        let choices = pickerChoices(for: project)
        let currentChoice = choices.first { $0.model == project.model.rawValue && $0.provider == activeProvider }
        let runningHarness = LAAHarness.chat(provider: activeProvider)
        let efforts = LAAChatModelCatalog.efforts(current: activeEffort, model: project.model.rawValue,
                                                  provider: activeProvider, table: LAAChatModelAllowList.current())
        return LAAModelEffortPickers(
            harness: .hermes,
            model: project.model.rawValue,
            provider: activeProvider,
            effort: activeEffort,
            name: currentChoice?.label ?? project.model.name,
            current: true,
            effortFixed: efforts.count <= 1,
            identifier: "laa.chatProject",
            modelHint: "このInstantで使うモデルを変更",
            effortHint: "このInstantの推論の強さを変更",
            menuKey: "\(project.model.rawValue)|\(activeProvider)|\(activeEffort)|\(choices.count)|\(efforts.joined(separator: ","))",
            sheetBuilder: .init {
                LAAChatModelCatalog.pickerSnapshot(
                    choices: choices,
                    runningHarness: runningHarness,
                    currentChoiceID: currentChoice?.id,
                    identifier: "laa.chatProject",
                    lock: running || project.pending != nil ? "返信中はモデルを変更できません" : nil
                ) { choice in
                    selectChoice(choice, in: project)
                }
            },
            effortMenu: {
                Section {
                    ForEach(efforts, id: \.self) { effort in
                        LAAEffortMenu.Row(effort: effort, selected: effort == activeEffort,
                                          identifier: "laa.chatProject.effort.\(effort)") {
                            selectEffort(effort)
                        }
                        .disabled(running || project.pending != nil || effort == activeEffort || !LAAEffort.order.contains(effort))
                    }
                }
            }
        )
    }

    private func pickerChoices(for project: LAAChatProject) -> [LAAChatModelCatalog.Choice] {
        let activeProvider = project.effectiveProvider ?? "laa-agy"
        let allowList = LAAChatModelAllowList.current()
        let providers = (!availableProviders.isEmpty ? availableProviders : LAAChatModelCatalog.cachedProviders)
            .filter { provider in
                Self.supportedInstantProviders.contains { provider.matches($0) }
            }
        var items = LAAChatModelCatalog.choices(
            providers,
            visibility: appState?.modelVisibility ?? ModelVisibility(),
            runningModel: project.model.rawValue,
            runningProvider: activeProvider,
            allowed: allowList,
            profile: LAAChatProjectCreate.profile
        )
        if items.isEmpty {
            items = Self.fallbackChoices(runningModel: project.model.rawValue,
                                         runningProvider: activeProvider,
                                         allowList: allowList)
        }
        if !items.contains(where: { $0.model == project.model.rawValue && $0.provider == activeProvider }) {
            let meta = allowList?.meta(for: project.model.rawValue, provider: activeProvider)
            items.insert(
                LAAChatModelCatalog.Choice(
                    model: project.model.rawValue,
                    provider: activeProvider,
                    providerName: LAAChatModelCatalog.routeNames[activeProvider] ?? activeProvider,
                    label: project.model.name,
                    reasoning: true,
                    current: true,
                    billing: meta?.billing,
                    metered: meta?.metered ?? false,
                    nonConfidential: meta?.nonConfidential ?? false
                ),
                at: 0
            )
        }
        return items
    }

    private static func fallbackChoices(runningModel: String, runningProvider: String,
                                        allowList: LAAChatModelAllowList?) -> [LAAChatModelCatalog.Choice] {
        let defaults: [(provider: String, model: String)] = [
            ("laa-agy", "gemini-4-hydrogen"),
            ("laa-agy", "gemini-4-neon"),
            ("laa-agy", "claude-opus-5-5"),
        ]
        return defaults.map { entry in
            let meta = allowList?.meta(for: entry.model, provider: entry.provider)
            return LAAChatModelCatalog.Choice(
                model: entry.model,
                provider: entry.provider,
                providerName: LAAChatModelCatalog.routeNames[entry.provider] ?? entry.provider,
                label: LAAModelCapsule.readableName(entry.model) ?? entry.model,
                reasoning: true,
                current: entry.model == runningModel && entry.provider == runningProvider,
                billing: meta?.billing,
                metered: meta?.metered ?? false,
                nonConfidential: meta?.nonConfidential ?? false
            )
        }
    }

    @MainActor private func loadModelCatalog() async {
        Task { await LAAChatModelAllowList.refresh() }
        if !LAAChatModelCatalog.cachedProviders.isEmpty {
            availableProviders = LAAChatModelCatalog.cachedProviders
        }
        guard let appState, let ops = appState.laaChatModelOperations,
              let sessionID = appState.activeSessionId ?? appState.sessions.first?.id else { return }
        if let result = try? await ops.options(sessionID), !result.providers.isEmpty {
            LAAChatModelCatalog.recordProviders(result.providers)
            availableProviders = result.providers
        }
    }

    private func selectChoice(_ choice: LAAChatModelCatalog.Choice, in project: LAAChatProject) {
        let providerSlug = choice.provider.replacingOccurrences(of: "custom:", with: "")
        let efforts = LAAChatModelCatalog.efforts(current: nil, model: choice.model,
                                                  provider: providerSlug, table: LAAChatModelAllowList.current())
        let chosenEffort: String
        if efforts.contains(project.effectiveEffort) {
            chosenEffort = project.effectiveEffort
        } else if choice.model == LAAChatProject.Model.hydrogen.rawValue {
            chosenEffort = "low"
        } else if efforts.contains("high") {
            chosenEffort = "high"
        } else {
            chosenEffort = efforts.first ?? "high"
        }
        do {
            try store.selectRoute(model: choice.model, provider: providerSlug, effort: chosenEffort, in: id)
            issue = nil
        } catch {
            issue = .init(.localStorage)
        }
    }

    private func selectEffort(_ effort: String) {
        do {
            try store.selectEffort(effort, in: id)
            issue = nil
        } catch {
            issue = .init(.localStorage)
        }
    }

    private func persistInlineContext() {
        guard let project = store.project(id), project.context != draftContext else { return }
        do { try store.updateContext(draftContext, in: id) }
        catch { issue = .init(.localStorage) }
    }

    private func compactInstructionsBar(for project: LAAChatProject) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                    instructionsExpanded.toggle()
                }
            } label: {
                HStack(spacing: LAASpacing.x2) {
                    Text(verbatim: LAACopy.ChatProjects.context)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                    if !draftContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(verbatim: draftContext.replacingOccurrences(of: "\n", with: " "))
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.text)
                            .lineLimit(1)
                    } else {
                        Text(verbatim: "未設定")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LAAColor.secondaryText)
                        .rotationEffect(.degrees(instructionsExpanded ? 180 : 0))
                }
                .padding(.vertical, LAASpacing.x1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.chatProject.instructions.toggle")

            if instructionsExpanded {
                LAAChatProjectInstructionsEditor(text: $draftContext, minHeight: 88, disabled: running || project.pending != nil) {
                    persistInlineContext()
                }
            }
            Divider().overlay(LAAColor.separator)
        }
    }

    private func transcript(_ project: LAAChatProject) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: LAASpacing.x6) {
                    if !hasConversation(project) {
                        VStack(alignment: .leading, spacing: LAASpacing.x2) {
                            Text(verbatim: LAACopy.ChatProjects.context)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                            LAAChatProjectInstructionsEditor(
                                text: $draftContext,
                                minHeight: 132,
                                disabled: running || project.pending != nil
                            ) {
                                persistInlineContext()
                            }
                        }
                        .padding(.top, LAASpacing.x2)
                    }
                    ForEach(project.history) { message in row(message, model: project.model) }
                    if let pending = project.pending { row(pending, model: project.model) }
                    if !live.isEmpty { reply(live, model: project.model) }
                    if running && live.isEmpty {
                        LAALoadingDots().accessibilityLabel(LAACopy.ChatProjects.running)
                    }
                    Color.clear.frame(height: LAASpacing.x1).id(tail)
                }
                .laaPageWidth()
                .padding(.horizontal, LAASpacing.x6)
                .padding(.vertical, LAASpacing.x3)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: project.pending?.id) { _, _ in proxy.scrollTo(tail, anchor: .bottom) }
            .onChange(of: live.isEmpty) { _, empty in
                if !empty { proxy.scrollTo(tail, anchor: .bottom) }
            }
            .onChange(of: project.history.count) { _, _ in proxy.scrollTo(tail, anchor: .bottom) }
            .accessibilityIdentifier("laa.chatProject.transcript")
        }
    }

    @ViewBuilder private func row(_ message: LAAChatProject.Message, model: LAAChatProject.Model) -> some View {
        if message.role == .user {
            LAAOwnerMessageRow {
                HugsIdealWidth { Text(verbatim: message.text).laaTextStyle(.body) }
                    .padding(.vertical, LAASpacing.x3).padding(.horizontal, LAASpacing.x4)
                    .foregroundStyle(LAAColor.text)
                    .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.bubble))
                    .textSelection(.enabled)
            }
        } else {
            reply(message.text, model: message.model ?? model)
        }
    }

    private func reply(_ source: String, model: LAAChatProject.Model) -> some View {
        LAAAgentMessageRow(name: model.name) {
            LAAHarnessMark(harness: .hermes, size: LAASender.avatarSize)
        } content: {
            MarkdownText(source: source, foregroundStyle: LAAColor.text)
        }
    }

    private func notice(_ issue: LAAChatProjectFailure, model: LAAChatProject.Model) -> some View {
        let description = switch (issue.code, issue.retryAt) {
        case (.quotaExhausted, .some(let date)):
            LAACopy.ChatProjects.quota(model.name, at: date.formatted(.dateTime.month().day().hour().minute().timeZone()))
        case (.unknownDelivery, _): LAACopy.ChatProjects.unknownDelivery
        case (.localStorage, _): LAACopy.ChatProjects.storageError
        case (.contextOverflow, _): LAACopy.ChatProjects.longInput
        default: LAACopy.ChatProjects.unavailable(model.name)
        }
        return Text(verbatim: description).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LAASpacing.x6)
            .accessibilityIdentifier("laa.chatProject.issue")
    }

    private var recovery: some View {
        HStack {
            Button(LAACopy.ChatProjects.check) { check() }.accessibilityIdentifier("laa.chatProject.check")
            Spacer(minLength: 0)
            Button(LAACopy.ChatProjects.keepDraft) {
                guard let pending = store.project(id)?.pending else { return }
                do { try store.release(id); setDraft(pending.text); issue = nil }
                catch { issue = .init(.localStorage) }
            }
        }
        .laaTextStyle(.body)
        .buttonStyle(.borderless)
        .foregroundStyle(LAAColor.link)
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .padding(.horizontal, LAASpacing.x6)
    }

    private func composer(_ project: LAAChatProject) -> some View {
        let enabled = !running && project.pending == nil
        return HStack(alignment: .bottom, spacing: LAASpacing.x2) {
            LAAWorkComposer(text: $text, revision: $draftRevision, placeholder: LAACopy.ChatProjects.question,
                            enabled: enabled, onChange: { _ in }, onSubmit: send,
                            accessibilityPrefix: "laa.chatProject.composer", showsTextSize: false, compact: true)
            LAAGlassActionButton(systemImage: "arrow.up", label: LAACopy.WorkTab.send, role: .send,
                                 enabled: enabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                 identifier: "laa.chatProject.send", action: send)
        }
        .laaComposerGlassGroup()
        .laaPageWidth()
        .padding(.horizontal, LAASpacing.x4)
        .padding(.vertical, LAASpacing.x2)
        .frame(maxWidth: .infinity)
    }

    private func setDraft(_ draft: String) { text = draft; draftRevision &+= 1 }

    private func guidance(_ input: String, project: LAAChatProject) -> LAAChatPokemon.Guidance? {
        guard project.kind == .pokemon else { return nil }
        return LAAChatPokemon.bundled?.guidance(input, route: .init(context: project.context))
            ?? .local(LAACopy.ChatProjects.pokemonDataUnavailable)
    }

    private func send() {
        persistInlineContext()
        guard !running, let project = store.project(id), project.pending == nil else { return }
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        let question = LAAChatProject.Message(role: .user, text: input)
        let lookup = guidance(input, project: project)
        issue = nil
        do {
            if case .local(let answer) = lookup {
                try store.complete(question, answer: answer, in: id, localOnly: true)
                setDraft("")
                LAASendEffect.trigger(id: question.id, reduceMotion: reduceMotion)
                return
            }
            try store.reserve(question, in: id)
        } catch { issue = .init(.localStorage); return }
        setDraft("")
        LAASendEffect.trigger(id: question.id, reduceMotion: reduceMotion)
        store.startTurn(in: id)
        Task { @MainActor in
            defer { store.endTurn(in: id); live = "" }
            do {
                let answer: String? = if case .reference(let reference) = lookup { reference } else { nil }
                let reply = try await LAAChatProjectRunner.run(runtime: runtime, project: project, question: question,
                                                               referenceAnswer: answer) { live = $0 }
                do { try store.complete(question, answer: reply, in: id) }
                catch { issue = .init(.localStorage) }
            } catch let error as LAAChatProjectFailure {
                issue = error
                if error.code != .unknownDelivery { restore(question) }
            } catch { issue = .init(.unknownDelivery) }
        }
    }

    private func restore(_ question: LAAChatProject.Message) {
        do { try store.release(id); setDraft(question.text) }
        catch { issue = .init(.localStorage) }
    }

    private func check() {
        guard !running, let project = store.project(id), let pending = project.pending else { return }
        store.startTurn(in: id)
        Task { @MainActor in
            defer { store.endTurn(in: id) }
            do {
                let pin = try project.pendingRoute()
                let events = try await runtime.replay(conversationID: project.pendingConversationID, turnID: pending.id)
                if case .failed(let error) = events.last { issue = error; restore(pending); return }
                guard events.first == .started(pin), case .completed(let output) = events.last else {
                    issue = .init(.unknownDelivery); return
                }
                let answer = switch guidance(pending.text, project: project) {
                case .reference(let reference), .local(let reference): reference
                case nil: output
                }
                guard !answer.isEmpty else { issue = .init(.internalError); return }
                try store.complete(pending, answer: answer, in: id)
                issue = nil
            } catch is LAAChatProjectStore.Failure { issue = .init(.localStorage) }
            catch { issue = .init(.unknownDelivery) }
        }
    }
}

/// Shared custom-instruction prompt editor reused by Instant inline and the
/// project editor sheet.
struct LAAChatProjectInstructionsEditor: View {
    @Binding var text: String
    var minHeight: CGFloat = 128
    var disabled = false
    var onCommit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(verbatim: "回答の前提・口調・形式など（任意）")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .padding(.horizontal, LAASpacing.x3)
                    .padding(.vertical, LAASpacing.x3)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, LAASpacing.x2)
                .padding(.vertical, LAASpacing.x2)
                .frame(minHeight: minHeight)
                .disabled(disabled)
                .focused($focused)
                .accessibilityLabel(LAACopy.ChatProjects.context)
                .accessibilityIdentifier("laa.chatProject.context")
        }
        .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: 1)
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { onCommit() }
        }
        .onDisappear { onCommit() }
    }
}

struct LAAChatProjectEditor: View {
    let store: LAAChatProjectStore
    var project: LAAChatProject?
    var onSave: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var context = ""
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                TextField(LAACopy.ChatProjects.name, text: $name).accessibilityIdentifier("laa.chatProject.name")
                Section(LAACopy.ChatProjects.context) {
                    LAAChatProjectInstructionsEditor(text: $context, minHeight: LAASpacing.x8 * 4)
                        .listRowInsets(EdgeInsets(top: LAASpacing.x2, leading: 0, bottom: LAASpacing.x2, trailing: 0))
                        .listRowBackground(Color.clear)
                }
                if failed { Text(verbatim: LAACopy.ChatProjects.storageError).foregroundStyle(LAAColor.attention) }
            }
            .navigationTitle(project == nil ? LAACopy.ChatProjects.new : LAACopy.ChatProjects.edit)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LAACopy.ChatProjects.save, action: save)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("laa.chatProject.save")
                }
            }
            .onAppear {
                if let project { name = project.name; context = project.context }
            }
        }
        .tint(LAAColor.link)
        .laaSheetSize(.form)
    }

    private func save() {
        do {
            let id: UUID
            if let project { try store.edit(project.id, name: name, context: context); id = project.id }
            else { id = try store.create(name: name, context: context, model: .hydrogen) }
            onSave(id)
            dismiss()
        } catch { failed = true }
    }
}
#endif
