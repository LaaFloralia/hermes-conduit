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

    @State private var draft = ""
    @State private var composerRevision: UInt64 = 0
    @State private var dismissFocusRequest = 0
    @State private var sending = false
    @State private var bannerError: String?
    @State private var instructionsOpen = false
    @State private var instructionsDraft = ""
    @State private var instructionsSaving = false
    @State private var editing = false
    @State private var confirmDelete = false

    @State private var selectedSurface: LAAChatProject.Surface = .chat
    @State private var selectedModel: LAAChatProject.Model = .carbon
    @State private var selectedThinking: LAAChatProject.ThinkingLevel = .high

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
            if let fresh = await store.refreshProject(id: projectID) {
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
                    Button {
                        editing = true
                    } label: {
                        Label(LAAChatProjectCopy.editProject, systemImage: "slider.horizontal.3")
                    }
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
                .accessibilityIdentifier("laa.chatProject.menu")
            }
        }
    }

    private func content(_ project: LAAChatProject) -> some View {
        VStack(spacing: 0) {
            modeBar(project)
            Divider().overlay(LAAColor.separator)
            guardStrip
            instructionsBar(project)
            Divider().overlay(LAAColor.separator)
            transcript(project)
            if let bannerError {
                errorBanner(bannerError)
            }
            Divider().overlay(LAAColor.separator)
            composer(project)
        }
    }

    private func modeBar(_ project: LAAChatProject) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LAASpace.s8) {
                Menu {
                    ForEach(LAAChatProject.Surface.allCases, id: \.self) { surface in
                        Button {
                            selectedSurface = surface
                            persistModeChange(project)
                        } label: {
                            Label(surface.title, systemImage: surface.symbol)
                        }
                    }
                } label: {
                    modePill(icon: selectedSurface.symbol, text: selectedSurface.title)
                }
                .disabled(project.pendingTurn?.isActive == true)
                .accessibilityIdentifier("laa.chatProject.surface")

                Menu {
                    ForEach(LAAChatProject.Model.allCases, id: \.self) { model in
                        Button {
                            selectedModel = model
                            if selectedSurface == .chat && model == .carbon {
                                selectedThinking = .high
                            }
                            persistModeChange(project)
                        } label: {
                            Text(verbatim: model.title)
                        }
                    }
                } label: {
                    modePill(icon: "sparkles", text: selectedModel.title)
                }
                .disabled(project.pendingTurn?.isActive == true)
                .accessibilityIdentifier("laa.chatProject.model")

                if selectedSurface == .chat {
                    Menu {
                        ForEach(LAAChatProject.ThinkingLevel.allCases, id: \.self) { level in
                            Button {
                                selectedThinking = level
                                persistModeChange(project)
                            } label: {
                                Text(verbatim: level.title)
                            }
                        }
                    } label: {
                        modePill(icon: "brain.head.profile", text: selectedThinking.shortLabel)
                    }
                    .disabled(project.pendingTurn?.isActive == true)
                    .accessibilityIdentifier("laa.chatProject.thinking")
                }

                Spacer(minLength: LAASpace.s8)

                if let ultra1 = store.ultra1, let label = ultra1.compactBadgeText {
                    HStack(spacing: LAASpace.s4) {
                        Circle()
                            .fill(ultra1.preLimitReached ? LAAColor.caution : LAAColor.positive)
                            .frame(width: 6, height: 6)
                        Text(verbatim: label)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(ultra1.preLimitReached ? LAAColor.caution : LAAColor.secondaryText)
                    }
                    .padding(.horizontal, LAASpace.s8)
                    .padding(.vertical, LAASpace.s4)
                    .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.medium))
                    .accessibilityIdentifier("laa.chatProject.ultra1Meter")
                }
            }
            .padding(.horizontal, LAASpace.s16)
            .padding(.vertical, LAASpace.s8)
        }
        .background(LAAColor.surface)
    }

    private func modePill(icon: String, text: String) -> some View {
        HStack(spacing: LAASpace.s4) {
            Image(systemName: icon)
                .font(.caption.weight(.medium))
            Text(verbatim: text)
                .laaTextStyle(.note)
            Image(systemName: "chevron.down")
                .font(.caption)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .foregroundStyle(LAAColor.text)
        .padding(.horizontal, LAASpace.s12)
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.medium))
        .overlay(RoundedRectangle(cornerRadius: LAARadius.medium).strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
        .contentShape(RoundedRectangle(cornerRadius: LAARadius.medium))
    }

    private var guardStrip: some View {
        HStack(spacing: LAASpace.s8) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.caption)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: LAAChatProjectCopy.guardBanner)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LAASpace.s16)
        .padding(.vertical, LAASpace.s8)
        .background(LAAColor.subtleSurface)
        .accessibilityIdentifier("laa.chatProject.guardBanner")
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
                        emptyState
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

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            HStack(spacing: LAASpace.s8) {
                LAAModelMark(model: selectedModel.markIdentifier, provider: "gemini", size: 28)
                Text(verbatim: LAAChatProjectCopy.emptyTitle)
                    .laaTextStyle(.rowTitle)
                    .foregroundStyle(LAAColor.text)
            }
            Text(verbatim: LAAChatProjectCopy.emptyBody)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .padding(LAASpace.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
        .overlay(RoundedRectangle(cornerRadius: LAARadius.card).strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
    }

    @ViewBuilder
    private func messageRow(_ message: LAAChatProject.Message) -> some View {
        if message.role == .user {
            LAAOwnerMessageRow {
                Text(verbatim: message.text)
                    .laaTextStyle(.body)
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
            if pending.isActive {
                HStack(spacing: LAASpace.s8) {
                    LAALoadingDots()
                    Text(verbatim: pending.status == "queued"
                         ? "Ultra1 単一キューで待機中（画面を閉じても継続）"
                         : "Gemini Web で生成中（画面を閉じても継続）")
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
            return "非機密ガードにより送信を停止しました"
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
        let locked = sending || project.pendingTurn != nil
        return LAAWorkComposer(
            text: $draft,
            revision: $composerRevision,
            placeholder: LAAChatProjectCopy.composerPlaceholder,
            enabled: !locked,
            canSend: !locked,
            onChange: { _ in },
            onSubmit: { Task { await submitMessage(project) } },
            submitLabel: LAACopy.WorkTab.send,
            accessibilityPrefix: "laa.chatProject.composer",
            showsTextSize: false,
            compact: false,
            dismissFocusRequest: dismissFocusRequest
        )
        .padding(.horizontal, LAASpace.s12)
        .padding(.vertical, LAASpace.s8)
        .background(LAAColor.surface)
    }

    // MARK: - Actions

    private func syncControls(from project: LAAChatProject) {
        selectedSurface = project.surface
        selectedModel = project.model
        selectedThinking = project.thinking ?? (project.model == .carbon ? .high : .standard)
    }

    private func persistModeChange(_ project: LAAChatProject) {
        Task {
            do {
                _ = try await store.update(
                    id: project.id,
                    surface: selectedSurface,
                    model: selectedModel,
                    thinking: selectedSurface == .chat ? selectedThinking : nil
                )
                bannerError = nil
            } catch {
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
        guard !trimmed.isEmpty, !sending else { return }
        sending = true
        bannerError = nil
        defer { sending = false }
        do {
            _ = try await store.sendMessage(
                id: project.id,
                text: trimmed,
                surface: selectedSurface,
                model: selectedModel,
                thinking: selectedSurface == .chat ? selectedThinking : nil
            )
            draft = ""
            composerRevision &+= 1
            dismissFocusRequest &+= 1
        } catch {
            // Preserve draft on confidentiality block or Ultra1 pre-limit stop!
            bannerError = error.localizedDescription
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
                draft = text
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
    @State private var surface: LAAChatProject.Surface
    @State private var model: LAAChatProject.Model
    @State private var thinking: LAAChatProject.ThinkingLevel
    @State private var saving = false
    @State private var errorMessage: String?

    init(project: LAAChatProject? = nil, store: LAAChatProjectStore, onSaved: ((LAAChatProject) -> Void)? = nil) {
        self.project = project
        self.store = store
        self.onSaved = onSaved
        _name = State(initialValue: project?.name ?? "")
        _instructions = State(initialValue: project?.instructions ?? "")
        _surface = State(initialValue: project?.surface ?? .chat)
        _model = State(initialValue: project?.model ?? .carbon)
        _thinking = State(initialValue: project?.thinking ?? .high)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("プロジェクト名（例: 公開リサーチ）", text: $name)
                        .accessibilityIdentifier("laa.chatProject.editor.name")
                } header: {
                    Text(verbatim: "名称")
                } footer: {
                    Text(verbatim: LAAChatProjectCopy.guardBanner)
                }

                Section("Gemini Web（Ultra1 固定）") {
                    Picker("モード", selection: $surface) {
                        ForEach(LAAChatProject.Surface.allCases, id: \.self) { s in
                            Text(verbatim: s.title).tag(s)
                        }
                    }
                    Picker("モデル", selection: $model) {
                        ForEach(LAAChatProject.Model.allCases, id: \.self) { m in
                            Text(verbatim: m.title).tag(m)
                        }
                    }
                    if surface == .chat {
                        Picker("思考レベル", selection: $thinking) {
                            ForEach(LAAChatProject.ThinkingLevel.allCases, id: \.self) { t in
                                Text(verbatim: t.title).tag(t)
                            }
                        }
                    }
                }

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
                    surface: surface,
                    model: model,
                    thinking: surface == .chat ? thinking : nil
                )
            } else {
                saved = try await store.create(
                    name: trimmed,
                    instructions: instructions,
                    surface: surface,
                    model: model,
                    thinking: surface == .chat ? thinking : nil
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
