#if LAA_BUILD
import LAAKit
import SwiftUI

/// Shares the authenticated groups connection. Opening this sheet never opens a
/// conversation, switches the active profile or sends a prompt.
struct LAAStaffModelSettings: View {
    enum PendingField: Equatable {
        case model, effort, fast
    }

    struct PendingWrite: Equatable {
        let profile: String
        let field: PendingField
    }

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.pixelLength) private var pixelLength
    @State private var voice = false
    @State private var defaults = false
    @State private var rows: [LAAStaffModelSetting] = []
    @State private var loadedScope = ""
    private var scope: String { (defaults ? "default_" : "") + (voice ? "voice" : "chat") }
    private var regular: [LAAStaffModelSetting] {
        rows.filter { $0.profile != "laa-\(LAAStaff.monetUncensored.rawValue)" }
    }
    private var completeRoster: Bool {
        Set(regular.map(\.profile)) == Set(canonicalProfileOrder.dropLast())
    }
    @State private var pendingWrite: PendingWrite?
    @State private var stale = false
    @State private var failure: String?
    @State private var generation = UUID()

    private var connection: String {
        "\(appState.activeDashboardID?.uuidString ?? "-")|\(appState.isConnected)|\(String(describing: appState.client.map(ObjectIdentifier.init)))"
    }

    private var canonicalProfileOrder: [String] {
        let regular = LAAStaff.members(of: .employee)
        let orderedStaff = [LAAStaff.monet] + regular + [.monetUncensored]
        return orderedStaff.map { "laa-\($0.rawValue)" }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let contentWidth = max(0, geometry.size.width)
                let horizontalInset: CGFloat = laaDesktop ? LAASpace.s24 : (contentWidth < 390 ? LAASpace.s16 : LAASpace.s24)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        VStack(spacing: LAASpace.s12) {
                            Picker(selection: $voice) {
                                Text(verbatim: "チャット").tag(false)
                                Text(verbatim: "電話").tag(true)
                            } label: { Text(verbatim: "対象") }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("laa.staffModels.channel")
                            Picker(selection: $defaults) {
                                Text(verbatim: "現在").tag(false)
                                Text(verbatim: "デフォルト").tag(true)
                            } label: { Text(verbatim: "設定") }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("laa.staffModels.scope")
                            if loadedScope == scope && !rows.isEmpty {
                                bulkControls
                            }
                        }
                        .disabled(pendingWrite != nil)
                        .padding(.horizontal, horizontalInset)
                        .padding(.vertical, LAASpace.s12)
                        if let failure {
                            failureBanner(failure)
                                .padding(.horizontal, horizontalInset)
                                .padding(.top, LAASpace.s12)
                                .padding(.bottom, LAASpace.s12)
                        }
                        if !rows.isEmpty && loadedScope == scope {
                            LAAGlassClusterScope(spacing: LAASpace.s4) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                    LAAStaffModelRow(
                                        row: row,
                                        pendingField: pendingWrite?.profile == row.profile ? pendingWrite?.field : nil,
                                        stale: stale,
                                        locked: pendingWrite != nil || stale,
                                        desktop: laaDesktop,
                                        change: { next, field in save(next, field: field) }
                                    )
                                    .padding(.horizontal, horizontalInset)
                                    if index < rows.count - 1 {
                                        Rectangle()
                                            .fill(LAAColor.separator)
                                            .frame(height: pixelLength)
                                            .padding(.horizontal, horizontalInset)
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                            Text(verbatim: defaults ? "保存しても現在の設定は変わりません。「現在」でデフォルトに戻せます。" : (voice ? "次の通話手番から反映します。履歴やツールを扱えるモデルのみ表示します。" : "次の返信から反映します。一括変更の対象は通常社員のみです。Fastは優先処理のリクエストです。"))
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, horizontalInset)
                                .padding(.top, LAASpace.s16)
                                .padding(.bottom, LAASpace.s24)
                        }
                    }
                    .frame(width: contentWidth, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .overlay {
                if rows.isEmpty && failure == nil {
                    ProgressView()
                }
            }
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: LAACopy.staffModels))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton { dismiss() }
                        .disabled(pendingWrite != nil)
                        .accessibilityIdentifier("laa.staffModels.close")
                }
            }
            .task(id: connection + "|" + scope) { await refresh() }
        }
        .tint(LAAColor.link)
        .interactiveDismissDisabled(pendingWrite != nil)
        .laaSheetSize(.form)
        .presentationBackground(LAAColor.background)
        .accessibilityIdentifier("laa.staffModels")
    }

    private func failureBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Text(verbatim: message)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.attention)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await refresh() }
            } label: {
                Text(verbatim: "再読み込み")
            }
            .laaGlassButton()
            .disabled(pendingWrite != nil)
            .accessibilityIdentifier("laa.staffModels.retry")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, LAASpace.s4)
    }

    private var bulkControls: some View {
        let choices = LAAStaffModelSetting.commonChoices(regular)
        return LAAWrapRow(spacing: LAASpace.s12, lineSpacing: LAASpace.s8) {
            Menu {
                ForEach(choices.indices, id: \.self) { index in
                    let choice = choices[index]
                    Menu {
                        ForEach(choice.efforts, id: \.self) { effort in
                            Button {
                                let targets = regular.compactMap {
                                    $0.applying(model: choice.model, provider: choice.provider, effort: effort)
                                }
                                if targets.count == regular.count { write(targets, field: .model) }
                            } label: { Text(verbatim: effort.capitalized) }
                        }
                    } label: {
                        Text(verbatim: LAAModelCapsule.displayName(model: choice.model, provider: choice.provider) ?? choice.model)
                    }
                }
            } label: {
                Text(verbatim: "全社員を一括変更（\(regular.count)名）")
            }
            .disabled(choices.isEmpty)
            .accessibilityHint(Text(verbatim: choices.isEmpty ? "全員に共通するモデルと推論強度がありません。" : ""))
            .accessibilityIdentifier("laa.staffModels.bulk")
            if !defaults {
                Button { write(regular, field: .model, restore: true) } label: {
                    Text(verbatim: "デフォルトに戻す")
                }
                .accessibilityIdentifier("laa.staffModels.restore")
            }
            if pendingWrite?.profile == "*" { ProgressView() }
        }
        .disabled(stale || !completeRoster)
    }

    private func save(_ requested: LAAStaffModelSetting, field: PendingField) {
        write([requested], field: field)
    }

    private func write(_ targets: [LAAStaffModelSetting], field: PendingField, restore: Bool = false) {
        guard pendingWrite == nil, !stale, loadedScope == scope, !targets.isEmpty,
              let client = appState.client, appState.isConnected, let dashboard = appState.activeDashboardID,
              targets.allSatisfy({ target in target.params != nil && rows.contains { $0.id == target.id && $0.revision == target.revision } }) else { return }
        let token = generation
        let channel = scope
        pendingWrite = PendingWrite(profile: targets.count == 1 ? targets[0].profile : "*", field: field)
        failure = nil
        Task { @MainActor in
            var requested = targets
            do {
                if restore {
                    let source = "default_" + channel
                    let result = try await client.laaGroupsRPC("laa.groups.list", params: ["staff_settings": true, "staff_scope": source])
                    let saved = try LAAStaffModelSetting.decode(result.anyValue)
                    requested = try targets.map { row in
                        guard let saved = saved.first(where: { $0.id == row.id }),
                              saved.revision == source + ":" + (channel == "voice" ? String(row.revision.dropFirst(6)) : row.revision),
                              let next = row.applying(model: saved.model, provider: saved.provider, effort: saved.effort, fast: saved.fast)
                        else { throw LAAGroupsFailure.unreadable }
                        return next
                    }
                }
                // Preflight the entire selection; never replay a write with an ambiguous reply.
                for next in requested where !rows.contains(where: { $0.confirms(next) }) {
                    guard generation == token, client === appState.client, dashboard == appState.activeDashboardID,
                          channel == scope, var params = next.params else { throw LAAGroupsFailure.unreadable }
                    params["staff_scope"] = channel
                    _ = try await client.laaGroupsRPC("laa.groups.set_runtime", params: params)
                }
            } catch {
                if restore && requested == targets {
                    guard generation == token else { return }
                    failure = "デフォルトを確認できません。設定を再読み込みしてください。"
                    stale = true
                    pendingWrite = nil
                    return
                }
            }
            guard generation == token, client === appState.client, channel == scope else { return }
            await refresh(checking: requested)
        }
    }

    @MainActor private func refresh(checking requested: [LAAStaffModelSetting]? = nil) async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_STAFF_MODELS") {
            loadedScope = scope
            rows = LAAStaffModelSetting.ordered(Self.debugFixtureRows(), profileOrder: canonicalProfileOrder)
            stale = false
            failure = nil
            pendingWrite = nil
            return
        }
        #endif
        let token = UUID()
        generation = token
        failure = nil
        if requested == nil {
            rows = []
            stale = false
            pendingWrite = nil
        }
        defer { if generation == token { pendingWrite = nil } }
        guard let client = appState.client, appState.isConnected, let dashboard = appState.activeDashboardID else {
            let message = "接続後に設定を読み込みます。"
            failure = message
            if !rows.isEmpty { stale = true }
            return
        }
        do {
            let channel = scope
            let result = try await client.laaGroupsRPC("laa.groups.list", params: ["staff_settings": true, "staff_scope": channel])
            guard channel == scope else { return }
            guard !Task.isCancelled, generation == token, client === appState.client,
                  dashboard == appState.activeDashboardID else { return }
            let fresh = try LAAStaffModelSetting.decode(result.anyValue)
            guard channel == "chat" || fresh.allSatisfy({ $0.revision.hasPrefix(channel + ":") }) else {
                throw LAAGroupsFailure.unreadable
            }
            loadedScope = channel
            if channel == "chat", let listing = LAAGroupsDecoder.listing(result) {
                LAAGroupsStore.shared.adopt(listing, dashboardID: dashboard)
            }
            rows = LAAStaffModelSetting.ordered(fresh, profileOrder: canonicalProfileOrder)
            stale = false
            guard !rows.isEmpty else { throw LAAGroupsFailure.unreadable }
            for row in rows where channel == "chat" {
                LAAChatRuntimeCache.seed(model: row.model, provider: row.provider, effort: row.effort,
                                         dashboardID: dashboard, profile: row.profile)
            }
            let missing = (requested ?? []).filter { target in !rows.contains { $0.confirms(target) } }
            if !missing.isEmpty {
                let message = "\(missing.count)名の変更を確認できませんでした。保存済みの設定を表示しています。"
                failure = message
                AccessibilityNotification.Announcement(message).post()
            }
        } catch {
            guard !Task.isCancelled, generation == token else { return }
            if requested == nil {
                rows = []
                stale = false
            } else {
                stale = true
            }
            let message = "社員の設定を確認できません。接続とサーバーのバージョンを確認してください。"
            failure = message
            AccessibilityNotification.Announcement(message).post()
        }
    }

    #if DEBUG
    private static func debugFixtureRows() -> [LAAStaffModelSetting] {
        let standardChoices: [[String: Any]] = [
            ["provider": "laa-pi", "model": "gemini-4-neon", "efforts": ["medium", "high", "xhigh"], "supports_fast": false],
            ["provider": "laa-agy", "model": "gemini-4-carbon", "efforts": ["low", "medium", "high"], "supports_fast": false],
            ["provider": "laa-pi", "model": "gpt-6.3-astra", "efforts": ["high", "max"], "supports_fast": true],
        ]
        let designChoices = standardChoices
        let uncensoredChoices: [[String: Any]] = [
            ["provider": "laa-monet-uncensored", "model": "laa-colab-open-llm-qwen4-huihui", "efforts": ["medium", "high"], "supports_fast": false],
            ["provider": "laa-monet-uncensored", "model": "laa-colab-open-llm", "efforts": ["medium", "high"], "supports_fast": false],
        ]
        let raw: [[String: Any]] = [
            ["profile": "laa-monet", "revision": "1", "provider": "laa-pi", "model": "gemini-4-neon", "effort": "xhigh", "fast": false, "choices": standardChoices],
            ["profile": "laa-cto", "revision": "1", "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "high", "fast": true, "choices": standardChoices],
            ["profile": "laa-design", "revision": "1", "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "max", "fast": true, "choices": designChoices],
            ["profile": "laa-argus", "revision": "1", "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "max", "fast": false, "choices": standardChoices],
            ["profile": "laa-monet-uncensored", "revision": "1", "provider": "laa-monet-uncensored", "model": "laa-colab-open-llm-qwen4-huihui", "effort": "high", "fast": false, "choices": uncensoredChoices],
        ]
        return (try? LAAStaffModelSetting.decode(["staff_settings": raw])) ?? []
    }
    #endif
}

private struct LAAStaffModelRow: View {
    let row: LAAStaffModelSetting
    let pendingField: LAAStaffModelSettings.PendingField?
    let stale: Bool
    let locked: Bool
    let desktop: Bool
    let change: (LAAStaffModelSetting, LAAStaffModelSettings.PendingField) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var staff: LAAStaff? { LAAStaff(profile: row.profile) }
    private var name: String { staff?.name ?? row.profile }
    private var role: String { staff?.role ?? "" }
    private var fixedRuntime: LAAChatFixedRuntime? { LAAChatFixedRuntime.of(profile: row.profile) }
    private var baseID: String { "laa.staffModels.\(row.id)" }

    private var harness: LAAHarness {
        if let fixedRuntime { return LAAHarness.chat(provider: fixedRuntime.provider) }
        return LAAHarness.chat(provider: row.provider)
    }

    private var displayedModel: String {
        fixedRuntime?.model ?? row.model
    }

    private var displayedProvider: String {
        fixedRuntime?.provider ?? row.provider
    }

    private var displayedName: String? {
        fixedRuntime?.name
    }

    private var displayedEffort: String? {
        if fixedRuntime != nil { return nil }
        return row.effort.isEmpty ? nil : row.effort
    }

    private var effortPlaceholder: String? {
        if fixedRuntime != nil { return "—" }
        return row.effort.isEmpty ? LAAModelCapsule.unavailable : nil
    }

    private var offeredEfforts: [String] {
        guard fixedRuntime == nil, let current = row.current else { return [] }
        var seen = Set<String>()
        return current.efforts.filter { seen.insert($0).inserted }
    }

    private var modelLockReason: String? {
        if let fixedRuntime { return fixedRuntime.reason }
        if stale { return "最新の設定を確認できないため変更できません。再読み込みしてください。" }
        if locked { return "変更を反映中です。" }
        if row.current != nil && uniqueChoices.count <= 1 { return "この社員のモデルは固定されています。" }
        return nil
    }

    private var effortLockReason: String? {
        if let fixedRuntime { return fixedRuntime.reason }
        if stale { return "最新の設定を確認できないため変更できません。再読み込みしてください。" }
        if locked { return "変更を反映中です。" }
        if offeredEfforts.count < 2 { return "このモデルで選べる推論強度はこれだけです。" }
        return nil
    }

    private var uniqueChoices: [LAAStaffModelSetting.Choice] {
        var result: [LAAStaffModelSetting.Choice] = []
        var byKey: [String: LAAStaffModelSetting.Choice] = [:]
        var ambiguous = Set<String>()
        for choice in row.choices {
            let key = choice.provider + "\u{1F}" + choice.model
            if let existing = byKey[key] {
                if existing != choice { ambiguous.insert(key) }
                continue
            }
            byKey[key] = choice
            result.append(choice)
        }
        return result.filter { !ambiguous.contains($0.provider + "\u{1F}" + $0.model) }
    }

    private var snapshotKey: String {
        let choicesKey = uniqueChoices.map { "\($0.provider):\($0.model):\($0.efforts.joined(separator: ","))" }.joined(separator: "|")
        return [row.profile, row.revision, row.provider, row.model, row.effort, "\(row.fast)",
                "\(stale)", "\(locked)", String(describing: pendingField), choicesKey].joined(separator: "\u{1E}")
    }

    private var avatarSize: CGFloat { desktop ? 42 : 44 }

    var body: some View {
        Group {
            if desktop && !dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    horizontalLayout
                    stackedLayout
                }
            } else {
                stackedLayout
            }
        }
        .padding(.vertical, desktop ? LAASpace.s12 : LAASpace.s12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(baseID + ".row")
    }

    private var horizontalLayout: some View {
        HStack(alignment: .center, spacing: LAASpace.s16) {
            identity
                .frame(width: 172, alignment: .leading)
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                controls
                    .fixedSize(horizontal: true, vertical: false)
                warningNote
            }
            Spacer(minLength: 0)
        }
    }

    private var stackedLayout: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            identity
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                controls
                warningNote
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: LAASpace.s12) {
            LAAChatsAvatar(profile: row.profile, name: name, size: avatarSize)
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: name)
                    .laaTextStyle(.rowTitle)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                if !role.isEmpty {
                    Text(verbatim: role)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var controls: some View {
        LAAWrapRow(spacing: LAASpacing.x2, lineSpacing: LAASpacing.x2) {
            LAAModelEffortPickers(
                harness: harness,
                model: displayedModel,
                provider: displayedProvider,
                effort: displayedEffort,
                name: displayedName,
                current: !stale && (fixedRuntime != nil || row.current != nil),
                changingModel: pendingField == .model,
                changingEffort: pendingField == .effort,
                effortFixed: fixedRuntime != nil || offeredEfforts.count < 2,
                identifier: baseID,
                modelHint: modelLockReason ?? "\(name)のモデルを変更",
                effortHint: effortLockReason ?? "\(name)の推論強度を変更",
                placeholder: effortPlaceholder,
                menuKey: snapshotKey,
                expandHitTargets: true,
                sheetBuilder: .init { modelPickerSnapshot() }
            ) {
                if let reason = effortLockReason {
                    LAAMenuReason(text: reason)
                }
                if let ceiling = LAAChatModelCatalog.effortCeilingNote(model: displayedModel) {
                    LAAMenuReason(text: ceiling)
                }
                Section {
                    ForEach(offeredEfforts, id: \.self) { level in
                        LAAEffortMenu.Row(
                            effort: level,
                            selected: level == row.effort,
                            identifier: "\(baseID).effort.\(level)"
                        ) {
                            var next = row
                            next.effort = level
                            change(next, .effort)
                        }
                        .disabled(locked || level == row.effort)
                    }
                }
            }

            if fixedRuntime == nil && row.current?.supportsFast == true {
                Button {
                    var next = row
                    next.fast.toggle()
                    change(next, .fast)
                } label: {
                    LAAFastCapsuleLabel(
                        on: row.fast,
                        changing: pendingField == .fast,
                        pressable: !locked
                    )
                    .frame(minWidth: max(44, LAASpacing.minimumTouchTarget), minHeight: max(44, LAASpacing.minimumTouchTarget))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(locked)
                .accessibilityLabel(Text(verbatim: "\(name) Fast Mode"))
                .accessibilityValue(Text(verbatim: pendingField == .fast ? "変更中" : (row.fast ? "オン" : "オフ")))
                .accessibilityHint(Text(verbatim: locked ? "変更を反映中です。" : "優先処理のリクエストを切り替えます"))
                .accessibilityAddTraits(row.fast ? .isSelected : [])
                .accessibilityIdentifier(baseID + ".fast")
            }
        }
    }

    @ViewBuilder private var warningNote: some View {
        if staff == .monetUncensored {
            Text(verbatim: "Colab / Refuseless・公開情報のみ")
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modelPickerSnapshot() -> LAAModelPickerSnapshot {
        if let fixedRuntime {
            let item = LAAModelPickerCategory.Item(
                id: "\(harness.id)|\(fixedRuntime.provider)|\(fixedRuntime.model)",
                title: fixedRuntime.name,
                subtitle: harness.name,
                harness: harness,
                model: fixedRuntime.model,
                provider: fixedRuntime.provider,
                isCurrent: true,
                isDisabled: true,
                accessibilityIdentifier: "\(baseID).harness.\(harness.id).\(fixedRuntime.provider).\(fixedRuntime.model)",
                onSelect: {}
            )
            let kind = LAAModelPickerCategorizer.category(
                harness: harness,
                model: fixedRuntime.model,
                provider: fixedRuntime.provider,
                metered: false
            )
            return LAAModelPickerSnapshot(
                title: "\(name) · Model",
                notices: [.init(id: "fixed", text: fixedRuntime.reason, isAttention: false)],
                categories: LAAModelPickerCategorizer.group([(kind: kind, item: item)])
            )
        }

        let allowList = LAAChatModelAllowList.current()
        let deduped = uniqueChoices
        let catalogChoices: [LAAChatModelCatalog.Choice] = deduped.map { choice in
            let isCurrent = choice == row.current
            let title = LAAModelCapsule.displayName(model: choice.model, provider: choice.provider) ?? choice.model
            let routeHarness = LAAHarness.chat(provider: choice.provider)
            let meta = allowList?.meta(for: choice.model, provider: choice.provider)
            let cleanProvider = choice.provider.lowercased().replacingOccurrences(of: "custom:", with: "")
            let isColab = cleanProvider == "laa-monet-uncensored"
                || choice.model.lowercased().hasPrefix("laa-colab-open-llm")
                || choice.model.lowercased().hasPrefix("colab-")
            let sectionTitle = cleanProvider == "laa-monet-uncensored" ? "無検閲（Colab / Refuseless）" : routeHarness.name
            let isNonComm = (meta?.nonCommercial == true)
                || LAAModelFilter.nonCommercialModelKeys.contains(LAAModelFilter.normalizeKey(choice.model))
            return LAAChatModelCatalog.Choice(
                model: choice.model,
                provider: choice.provider,
                providerName: sectionTitle,
                label: title,
                reasoning: !choice.efforts.isEmpty,
                current: isCurrent,
                billing: meta?.billing,
                metered: meta?.metered ?? LAAHarness.metered(chatProvider: choice.provider),
                uncensored: meta?.uncensored ?? LAAModelFilter.isUncensored(model: choice.model, provider: choice.provider, harness: routeHarness),
                nonConfidential: meta?.nonConfidential ?? (cleanProvider == "opencode-go" || isColab),
                nonCommercial: isNonComm,
                onHold: meta?.onHold
            )
        }

        var notices: [LAAModelPickerSnapshot.Notice] = []
        if row.current == nil {
            let reported = LAAModelCapsule.displayName(model: row.model, provider: row.provider) ?? row.model
            notices.append(.init(id: "reported", text: "現在の設定（\(reported)）は候補外です。下の候補から選べます。", isAttention: true))
        }

        let currentChoiceID = row.current.map { $0.provider + "\u{1F}" + $0.model }
        var choicesByKey: [String: LAAStaffModelSetting.Choice] = [:]
        for choice in deduped {
            choicesByKey[choice.provider + "\u{1F}" + choice.model] = choice
        }

        return LAAChatModelCatalog.pickerSnapshot(
            title: "\(name) · Model",
            choices: catalogChoices,
            runningHarness: harness,
            currentChoiceID: currentChoiceID,
            identifier: baseID,
            notices: notices,
            lock: modelLockReason
        ) { picked in
            guard let target = choicesByKey[picked.id], let next = row.selecting(target) else { return }
            change(next, .model)
        }
    }
}
#endif
