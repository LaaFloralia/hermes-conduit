#if LAA_BUILD
import LAAKit
import SwiftUI

/// Non-confidential Chat Project detail workspace connected to Gemini Web
/// (Ultra1 static partition: Carbon max-thinking Chat or Task/VM) over Bridge.
struct LAAChatProjectView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var laaForceReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive

    let projectID: String
    var store: LAAChatProjectStore

    private var draft: String { store.draft(for: projectID) }
    @State private var selection = LAAProjectSelection()
    @State private var savingMode = false
    @State private var controlsEdited = false
    @State private var composerRevision: UInt64 = 0
    @State private var dismissFocusRequest = 0
    @State private var sending = false
    @State private var bannerError: String?
    @State private var instructionsOpen = false
    @State private var instructionsDraft = ""
    @State private var instructionsSaving = false
    @State private var editing = false
    @State private var confirmDelete = false

    @Environment(\.sizeCategory) private var sizeCategory
    @AppStorage(ChatTypography.preferenceKey) private var responseSize = ChatTypography.defaultSize.rawValue
    @AppStorage(ChatTypography.inputPreferenceKey) private var inputSize = ChatTypography.defaultInputSize.rawValue

    private var reading: ChatTextAppearance {
        LAAReadingStyle.reading(ChatTextAppearance(size: ChatTypography.resolve(rawValue: responseSize), style: .standard))
    }

    private var bodyFont: Font {
        Font(ChatTypography.font(for: .body, appearance: reading, environmentCategory: sizeCategory))
    }

    private var project: LAAChatProject? { store.project(id: projectID) }
    private var activePending: LAAChatProject.PendingTurn? { project?.pendingTurn }
    private var effectiveReduceMotion: Bool { reduceMotion || laaForceReduceMotion }

    private var shouldPoll: Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive,
            covered: editing
        )
    }

    private var pendingPollTaskID: String {
        let jobID = activePending?.isActive == true ? (activePending?.jobId ?? "") : ""
        return "\(projectID)|\(jobID)|\(shouldPoll)"
    }

    var body: some View {
        Group {
            if let project {
                content(project)
            } else {
                ContentUnavailableView("Project が見つかりません", systemImage: "folder")
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .background(LAAColor.background)
        .navigationTitle(project?.name ?? LAAChatProjectCopy.sectionTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarItems }
        .sheet(isPresented: $editing) {
            if let project {
                LAAChatProjectEditor(project: project, store: store) { updated in
                    controlsEdited = true
                    syncControls(from: updated)
                }
            }
        }
        .confirmationDialog(
            LAAChatProjectCopy.deleteProject,
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(LAAChatProjectCopy.deleteProject, role: .destructive) {
                Task { await deleteCurrentProject() }
            }
            Button(LAACopy.cancel, role: .cancel) {}
        }
        .task(id: projectID) {
            store.attach(bridge: bridge)
            if let p = project { syncControls(from: p) }
            if let fresh = await store.refreshProject(id: projectID), !controlsEdited, !Task.isCancelled {
                syncControls(from: fresh)
            }
        }
        .task(id: pendingPollTaskID) {
            guard shouldPoll, activePending?.isActive == true else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard !Task.isCancelled else { return }
                let updated = await store.refreshProject(id: projectID)
                if updated?.pendingTurn?.isActive != true { break }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        if let project {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Menu {
                        Picker(selection: $responseSize) {
                            ForEach(ChatTextSize.allCases, id: \.rawValue) { size in
                                Text(verbatim: size.displayName).tag(size.rawValue)
                            }
                        } label: { Text(verbatim: "メッセージ") }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("laa.chatProject.textSize")
                        Picker(selection: $inputSize) {
                            ForEach(ChatTextSize.allCases, id: \.rawValue) { size in
                                Text(verbatim: size.displayName).tag(size.rawValue)
                            }
                        } label: { Text(verbatim: "入力欄") }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("laa.chatProject.inputSize")
                    } label: {
                        Label { Text(verbatim: "文字サイズ") } icon: { Image(systemName: "textformat.size") }
                    }
                    Button {
                        editing = true
                    } label: {
                        Label(LAAChatProjectCopy.editProject, systemImage: "slider.horizontal.3")
                    }
                    .disabled(project.pendingTurn?.isActive == true)
                    Button {
                        Task { await resetThread(clearMessages: false) }
                    } label: {
                        Label(LAAChatProjectCopy.newThread, systemImage: "arrow.trianglehead.2.counterclockwise")
                    }
                    .disabled(project.pendingTurn?.isActive == true)
                    Button {
                        Task { await resetThread(clearMessages: true) }
                    } label: {
                        Label(LAAChatProjectCopy.clearAndNewThread, systemImage: "trash.slash")
                    }
                    .disabled(project.pendingTurn?.isActive == true)
                    if let urlString = project.geminiThreadUrl, let url = URL(string: urlString) {
                        Button {
                            openURL(url)
                        } label: {
                            Label(LAAChatProjectCopy.openInGemini, systemImage: "arrow.up.right.square")
                        }
                    }
                    if !project.isDefault {
                        Divider()
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label(LAAChatProjectCopy.deleteProject, systemImage: "trash")
                        }
                        .disabled(project.pendingTurn?.isActive == true)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(LAAColor.text)
                }
                .accessibilityLabel(Text(verbatim: LAAChatProjectCopy.editProject))
                .disabled(savingMode || sending || instructionsSaving)
                .accessibilityIdentifier("laa.chatProject.menu")
            }
        }
    }

    private func content(_ project: LAAChatProject) -> some View {
        VStack(spacing: 0) {
            if let status = store.ultra1 {
                LAAChatProjectUsage(status: status)
                    .padding(.horizontal, LAASpace.s16)
                    .padding(.top, LAASpace.s8)
            }
            instructionsBar(project)
                .disabled(project.pendingTurn?.isActive == true || sending || savingMode)
            Divider().overlay(LAAColor.separator)
            transcript(project)
            if let bannerError {
                errorBanner(bannerError)
            }
            LAAChatProjectControls(selection: $selection) { next in
                persistModeChange(next, for: project)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LAASpace.s12)
            .disabled(savingMode || sending || instructionsSaving || project.pendingTurn?.isActive == true)
            composer(project)
        }
    }

    private func instructionsBar(_ project: LAAChatProject) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                instructionsDraft = project.instructions
                withAnimation(effectiveReduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    instructionsOpen.toggle()
                }
            } label: {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: LAAChatProjectCopy.contextLabel)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                    if !instructionsOpen {
                        Text(verbatim: project.instructions.isEmpty ? "未設定" : project.instructions)
                            .laaTextStyle(.note)
                            .foregroundStyle(project.instructions.isEmpty ? LAAColor.secondaryText : LAAColor.text)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: instructionsOpen ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                .padding(.horizontal, LAASpace.s16)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.chatProject.instructionsToggle")

            if instructionsOpen {
                VStack(alignment: .trailing, spacing: LAASpace.s8) {
                    TextField(LAAChatProjectCopy.contextPlaceholder, text: $instructionsDraft, axis: .vertical)
                        .lineLimit(2...6)
                        .laaTextStyle(.secondary)
                        .padding(LAASpace.s8)
                        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.medium))
                        .overlay(RoundedRectangle(cornerRadius: LAARadius.medium).strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
                    HStack(spacing: LAASpace.s8) {
                        Button(LAACopy.cancel) {
                            instructionsDraft = project.instructions
                            instructionsOpen = false
                        }
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)

                        Button(instructionsSaving ? AppLocalization.string("保存中…") : AppLocalization.string("保存")) {
                            Task { await saveInstructions(project) }
                        }
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.link)
                        .disabled(instructionsSaving)
                    }
                }
                .padding(.horizontal, LAASpace.s16)
                .padding(.bottom, LAASpace.s12)
            }
        }
        .background(LAAColor.background)
    }

    private func transcript(_ project: LAAChatProject) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: LAASpace.s16) {
                    if project.messages.isEmpty && project.pendingTurn == nil {
                        Text(verbatim: "Gemini Web")
                            .font(bodyFont).fontWeight(.semibold)
                            .foregroundStyle(LAAColor.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, LAASpace.s16)
                    } else {
                        ForEach(project.messages) { msg in
                            messageRow(msg)
                                .id(msg.id)
                        }
                        if let pending = project.pendingTurn {
                            pendingTurnRow(pending, project: project)
                                .id("pending-\(pending.turnId)")
                        }
                    }
                }
                .padding(.horizontal, LAASpace.s16)
                .padding(.vertical, LAASpace.s16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: project.messages.count) { _, _ in
                if let last = project.messages.last {
                    withAnimation(effectiveReduceMotion ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .onChange(of: project.pendingTurn?.turnId) { _, turnId in
                if let turnId {
                    proxy.scrollTo("pending-\(turnId)", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ message: LAAChatProject.Message) -> some View {
        if message.role == .user {
            LAAOwnerMessageRow {
                Text(verbatim: message.text)
                    .font(bodyFont)
                    .foregroundStyle(LAAColor.ownBubbleText)
                    .textSelection(.enabled)
                    .padding(.horizontal, LAASpace.s12)
                    .padding(.vertical, LAASpace.s8)
                    .background(LAAColor.ownBubble, in: RoundedRectangle(cornerRadius: LAARadius.bubble))
            }
        } else {
            LAAAgentMessageRow(
                name: message.senderTitle,
                avatar: {
                    LAAModelMark(model: (message.model ?? .carbon).markIdentifier, provider: "gemini", size: 30)
                },
                content: {
                    VStack(alignment: .leading, spacing: LAASpace.s8) {
                        MarkdownText(source: message.text)
                            .environment(\.chatTextSize, reading)
                            .textSelection(.enabled)
                        HStack(spacing: LAASpace.s12) {
                            Text(verbatim: LAAChatProjectCopy.unverifiedBadge)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                            if let urlString = message.threadUrl, let url = URL(string: urlString) {
                                Button {
                                    openURL(url)
                                } label: {
                                    Label(LAAChatProjectCopy.openInGemini, systemImage: "arrow.up.right")
                                        .laaTextStyle(.note)
                                        .foregroundStyle(LAAColor.link)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(LAASpace.s12)
                    .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
                    .overlay(RoundedRectangle(cornerRadius: LAARadius.card).strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
                }
            )
        }
    }

    private func pendingTurnRow(_ pending: LAAChatProject.PendingTurn, project: LAAChatProject) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Text(verbatim: pending.routeLabel)
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.text)
            if pending.isActive {
                HStack(spacing: LAASpace.s8) {
                    LAALoadingDots()
                    Text(verbatim: pending.status == "queued"
                         ? "待機中" : "生成中")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.text)
                    Spacer(minLength: 0)
                    Button(LAAChatProjectCopy.refreshStatus) {
                        Task { _ = await store.refreshProject(id: project.id) }
                    }
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.link)
                }
            } else {
                HStack(alignment: .top, spacing: LAASpace.s8) {
                    Image(systemName: pending.status == "limit_reached" ? "clock.badge.exclamationmark" : "exclamationmark.triangle")
                        .foregroundStyle(LAAColor.caution)
                    VStack(alignment: .leading, spacing: LAASpace.s4) {
                        Text(verbatim: pendingFailureHeadline(pending))
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.text)
                        if let detail = pending.message, !detail.isEmpty {
                            Text(verbatim: detail)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: LAASpace.s12) {
                    Button(LAAChatProjectCopy.restoreDraft) {
                        Task { await restorePendingDraft(project) }
                    }
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.link)
                    if let urlString = pending.threadUrl, let url = URL(string: urlString) {
                        Button(LAAChatProjectCopy.openInGemini) {
                            openURL(url)
                        }
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.link)
                    }
                }
            }
        }
        .padding(LAASpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.card))
        .overlay(RoundedRectangle(cornerRadius: LAARadius.card).strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
        .accessibilityIdentifier("laa.chatProject.pendingTurn")
    }

    private func pendingFailureHeadline(_ pending: LAAChatProject.PendingTurn) -> String {
        switch pending.status {
        case "limit_reached":
            return "Ultra1 の上限保護（90%）に達しました（Ultra2 への自動切替なし）"
        case "needs_attention":
            return "Gemini Web 側で確認操作が必要です"
        case "refused":
            return "送信できない情報が含まれています"
        case "timeout":
            return "Gemini Web の応答がタイムアウトしました"
        default:
            return "Gemini Web の実行に失敗しました"
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: LAASpace.s8) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(LAAColor.attention)
            Text(verbatim: message)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.text)
            Spacer(minLength: 0)
            Button {
                bannerError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "閉じる"))
        }
        .padding(.horizontal, LAASpace.s16)
        .padding(.vertical, LAASpace.s8)
        .background(LAAColor.subtleSurface)
        .accessibilityIdentifier("laa.chatProject.errorBanner")
    }

    private func composer(_ project: LAAChatProject) -> some View {
        let locked = sending || store.isSending(projectID) || savingMode || instructionsSaving || project.pendingTurn != nil
        let submit = { Task { await submitMessage(project) } }
        return HStack(alignment: .bottom, spacing: LAASpace.s8) {
            LAAWorkComposer(
                text: Binding(get: { draft }, set: { store.setDraft($0, for: projectID) }),
                revision: $composerRevision,
                placeholder: LAAChatProjectCopy.composerPlaceholder,
                enabled: !locked,
                canSend: !locked,
                onChange: { _ in },
                onSubmit: { _ = submit() },
                submitLabel: LAACopy.WorkTab.send,
                accessibilityPrefix: "laa.chatProject.composer",
                showsTextSize: false,
                compact: true,
                dismissFocusRequest: dismissFocusRequest
            )
            LAAGlassActionButton(systemImage: "arrow.up", label: LAACopy.WorkTab.send,
                                 enabled: !locked && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                 identifier: "laa.chatProject.composer.send") { _ = submit() }
        }
        .padding(.horizontal, LAASpace.s12)
        .padding(.vertical, LAASpace.s8)
        .background(LAAColor.surface)
    }

    // MARK: - Actions

    private func syncControls(from project: LAAChatProject) {
        selection = LAAProjectSelection(project)
    }

    private func persistModeChange(_ next: LAAProjectSelection, for project: LAAChatProject) {
        controlsEdited = true
        savingMode = true
        Task {
            defer { savingMode = false }
            do {
                let saved = try await store.update(
                    id: project.id,
                    surface: next.surface,
                    model: next.model,
                    thinking: next.wireEffort,
                    autoRoute: next.automatic
                )
                // An older Bridge may ACK a PATCH but omit autoRoute. Never
                // present a silent revert or send under an unconfirmed route.
                if next.matches(saved) {
                    selection = next
                    bannerError = nil
                } else {
                    syncControls(from: saved)
                    bannerError = LAAProjectSelection.unconfirmed
                }
            } catch {
                syncControls(from: project)
                bannerError = error.localizedDescription
            }
        }
    }

    private func saveInstructions(_ project: LAAChatProject) async {
        instructionsSaving = true
        defer { instructionsSaving = false }
        do {
            _ = try await store.update(id: project.id, instructions: instructionsDraft)
            bannerError = nil
            instructionsOpen = false
        } catch {
            bannerError = error.localizedDescription
        }
    }

    private func submitMessage(_ project: LAAChatProject) async {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sending, !savingMode, !instructionsSaving else { return }
        sending = true
        bannerError = nil
        defer { sending = false }
        do {
            _ = try await store.sendMessage(
                id: project.id,
                text: trimmed,
                surface: selection.surface,
                model: selection.model,
                thinking: selection.wireEffort,
                autoRoute: selection.automatic
            )
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
                store.setDraft("", for: project.id)
            }
            composerRevision &+= 1
            dismissFocusRequest &+= 1
        } catch {
            // A dropped acknowledgement can still mean the job was enqueued.
            bannerError = error.localizedDescription
            _ = await store.refreshProject(id: project.id)
        }
    }

    private func resetThread(clearMessages: Bool) async {
        do {
            _ = try await store.resetThread(id: projectID, clearMessages: clearMessages)
            bannerError = nil
        } catch {
            bannerError = error.localizedDescription
        }
    }

    private func restorePendingDraft(_ project: LAAChatProject) async {
        do {
            let result = try await store.dismissPending(id: project.id)
            if let text = result.draftText, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                store.setDraft(text, for: project.id)
                composerRevision &+= 1
            }
            bannerError = nil
        } catch {
            bannerError = error.localizedDescription
        }
    }

    private func deleteCurrentProject() async {
        do {
            try await store.delete(id: projectID)
            dismiss()
        } catch {
            bannerError = error.localizedDescription
        }
    }
}

/// Sheet for creating or editing a non-confidential Gemini Web Chat Project.
struct LAAChatProjectEditor: View {
    @Environment(\.dismiss) private var dismiss

    let project: LAAChatProject?
    var store: LAAChatProjectStore
    var onSaved: ((LAAChatProject) -> Void)?

    @State private var name: String
    @State private var instructions: String
    @State private var selection: LAAProjectSelection
    @State private var saving = false
    @State private var errorMessage: String?

    init(project: LAAChatProject? = nil, store: LAAChatProjectStore, onSaved: ((LAAChatProject) -> Void)? = nil) {
        self.project = project
        self.store = store
        self.onSaved = onSaved
        _name = State(initialValue: project?.name ?? "")
        _instructions = State(initialValue: project?.instructions ?? "")
        _selection = State(initialValue: LAAProjectSelection(project))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("プロジェクト名（例: 公開リサーチ）", text: $name)
                        .accessibilityIdentifier("laa.chatProject.editor.name")
                } header: {
                    Text(verbatim: "名称")
                }

                Section {
                    LAAChatProjectControls(selection: $selection)
                        .disabled(saving)
                } header: { Text(verbatim: "Gemini Web") }

                Section(LAAChatProjectCopy.contextLabel) {
                    TextField(LAAChatProjectCopy.contextPlaceholder, text: $instructions, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("laa.chatProject.editor.instructions")
                }

                if let errorMessage {
                    Section {
                        Text(verbatim: errorMessage)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.attention)
                    }
                }
            }
            .navigationTitle(project == nil ? LAAChatProjectCopy.newProject : LAAChatProjectCopy.editProject)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LAACopy.cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? AppLocalization.string("保存中…") : AppLocalization.string("保存")) {
                        Task { await save() }
                    }
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("laa.chatProject.editor.save")
                }
            }
        }
    }

    private func save() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            let saved: LAAChatProject
            if let project {
                saved = try await store.update(
                    id: project.id,
                    name: trimmed,
                    instructions: instructions,
                    surface: selection.surface,
                    model: selection.model,
                    thinking: selection.wireEffort, autoRoute: selection.automatic
                )
            } else {
                saved = try await store.create(
                    name: trimmed,
                    instructions: instructions,
                    surface: selection.surface,
                    model: selection.model,
                    thinking: selection.wireEffort, autoRoute: selection.automatic
                )
            }
            onSaved?(saved)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
#endif
