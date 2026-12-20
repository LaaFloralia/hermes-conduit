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
    @State private var showingBulkSheet = false
    @State private var stale = false
    @State private var failure: String?
    @State private var generation = UUID()
    @State private var allowListRevision = 0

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
                        VStack(alignment: .leading, spacing: LAASpace.s12) {
                            Picker(selection: $voice) {
                                Text(verbatim: "チャット").tag(false)
                                Text(verbatim: "電話").tag(true)
                            } label: { Text(verbatim: "対象") }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("laa.staffModels.channel")
                            bulkControls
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
                                        voice: voice,
                                        allowListRevision: allowListRevision,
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
            .task { await LAAChatModelAllowList.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: LAAChatModelAllowList.didChangeNotification)) { _ in
                allowListRevision &+= 1
            }
        }
        .tint(LAAColor.link)
        .interactiveDismissDisabled(pendingWrite != nil)
        .laaSheetSize(.form)
        .presentationBackground(LAAColor.background)
        .sheet(isPresented: $showingBulkSheet) {
            LAAStaffBulkModelSheet(
                regular: regular,
                commonChoices: LAAStaffModelSetting.commonChoices(regular),
                disabledItems: canonicalDisabledBulk,
                voice: voice,
                defaults: defaults
            ) { provider, model, effort, fast in
                let targets = regular.compactMap {
                    $0.applying(model: model, provider: provider, effort: effort, fast: fast)
                }
                if targets.count == regular.count {
                    write(targets, field: .model)
                }
            }
            .environmentObject(appState)
        }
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

    struct DisabledBulkItem: Identifiable {
        let id: String
        let provider: String
        let model: String
        let title: String
        let reason: String
    }

    private var canonicalDisabledBulk: [DisabledBulkItem] {
        _ = allowListRevision
        let common = LAAStaffModelSetting.commonChoices(regular)
        let excluded = LAAStaffModelSetting.excludedFromCommon(regular)
        let present = Set(
            common.map { $0.provider + "\u{1F}" + $0.model }
                + excluded.map { $0.provider + "\u{1F}" + $0.model }
        )
        var items: [DisabledBulkItem] = excluded.compactMap { ex in
            if LAAOnHoldPolicy.isHeldModel(provider: ex.provider, model: ex.model) { return nil }
            let title = LAAModelCapsule.displayName(model: ex.model, provider: ex.provider) ?? ex.model
            return DisabledBulkItem(id: "ex|\(ex.provider)|\(ex.model)", provider: ex.provider, model: ex.model, title: title, reason: ex.reason)
        }
        let entries = LAAChatModelAllowList.current()?.chatEntries ?? []
        let uncensoredProvider = "laa-\(LAAStaff.monetUncensored.rawValue)"
        for entry in entries {
            let cleanProvider = entry.chatProvider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if cleanProvider == uncensoredProvider || entry.uncensored == true || entry.onHold == true { continue }
            if LAAModelFilter.isHiddenByPolicy(model: entry.chatModel, provider: entry.chatProvider) { continue }
            if LAAOnHoldPolicy.isHeldModel(explicitFlag: entry.onHold, provider: entry.chatProvider, model: entry.chatModel) { continue }
            let key = entry.chatProvider + "\u{1F}" + entry.chatModel
            if present.contains(key) { continue }
            let title = LAAModelCapsule.displayName(model: entry.chatModel, provider: entry.chatProvider) ?? entry.label ?? entry.chatModel
            let reason = voice
                ? "現在の通話設定サーバーでは選択できません（共通台帳にのみ登録）。"
                : "現在の社員設定サーバーでは未公開のため一括変更できません（Chat台帳にのみ登録）。"
            items.append(DisabledBulkItem(id: "cat|\(entry.chatProvider)|\(entry.chatModel)", provider: entry.chatProvider, model: entry.chatModel, title: title, reason: reason))
        }
        return items
    }

    private var bulkControls: some View {
        let ready = loadedScope == scope && !rows.isEmpty
        let choices = ready ? LAAStaffModelSetting.commonChoices(regular) : []
        let disabledItems = ready ? canonicalDisabledBulk : []
        let bulkUnavailable = !ready || stale || !completeRoster || (choices.isEmpty && disabledItems.isEmpty)
        return LAAWrapRow(spacing: LAASpace.s8, lineSpacing: LAASpace.s8) {
            Menu {
                Button {
                    defaults = false
                } label: {
                    if !defaults {
                        Label { Text(verbatim: "現在") } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: "現在")
                    }
                }
                .accessibilityIdentifier("laa.staffModels.scope.current")
                Button {
                    defaults = true
                } label: {
                    if defaults {
                        Label { Text(verbatim: "デフォルト") } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: "デフォルト")
                    }
                }
                .accessibilityIdentifier("laa.staffModels.scope.default")
            } label: {
                HStack(spacing: LAASpace.s4) {
                    Text(verbatim: defaults ? "デフォルト" : "現在")
                        .laaTextStyle(.secondary)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.text)
                    Image(systemName: "chevron.up.chevron.down")
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, LAASpace.s12)
                .frame(minHeight: LAAButtonMetrics.chromeIcon.visual)
                .laaGlass(in: Capsule(), interactive: true)
                .frame(minWidth: LAAButtonMetrics.chromeSurfaceHit, minHeight: LAAButtonMetrics.chromeSurfaceHit)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "設定対象"))
            .accessibilityValue(Text(verbatim: defaults ? "デフォルト" : "現在"))
            .accessibilityIdentifier("laa.staffModels.scope")

            Button {
                showingBulkSheet = true
            } label: {
                Text(verbatim: "一括変更")
            }
            .laaGlassButton()
            .disabled(bulkUnavailable)
            .accessibilityHint(Text(verbatim: choices.isEmpty ? "全員に共通するモデルと推論強度がありません。" : "通常社員（\(regular.count)名）のモデルと推論強度を一括変更します。"))
            .accessibilityIdentifier("laa.staffModels.bulk")

            if !defaults {
                Button { write(regular, field: .model, restore: true) } label: {
                    Text(verbatim: "デフォルトに戻す")
                }
                .laaGlassButton()
                .disabled(!ready || stale || !completeRoster)
                .accessibilityIdentifier("laa.staffModels.restore")
            }
            if pendingWrite?.profile == "*" { ProgressView() }
        }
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

    private static func sanitized(_ rows: [LAAStaffModelSetting]) -> [LAAStaffModelSetting] {
        rows.map { row in
            row.filteringChoices {
                !LAAModelFilter.isHiddenByPolicy(model: $0.model, provider: $0.provider)
                    && !LAAOnHoldPolicy.isHeldModel(provider: $0.provider, model: $0.model)
            }
        }
    }

    @MainActor private func refresh(checking requested: [LAAStaffModelSetting]? = nil) async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_STAFF_MODELS") {
            loadedScope = scope
            rows = Self.sanitized(LAAStaffModelSetting.ordered(Self.debugFixtureRows(), profileOrder: canonicalProfileOrder))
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
            rows = Self.sanitized(LAAStaffModelSetting.ordered(fresh, profileOrder: canonicalProfileOrder))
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
            ["provider": "laa-monet-uncensored", "model": "deepseek-v4.1-flash-abliterated", "efforts": ["high"], "supports_fast": false],
            ["provider": "laa-monet-uncensored", "model": "laa-colab-open-llm", "efforts": ["medium", "high"], "supports_fast": false],
        ]
        let raw: [[String: Any]] = [
            ["profile": "laa-monet", "revision": "1", "provider": "laa-pi", "model": "gemini-4-neon", "effort": "xhigh", "fast": false, "choices": standardChoices],
            ["profile": "laa-cto", "revision": "1", "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "high", "fast": true, "choices": standardChoices],
            ["profile": "laa-design", "revision": "1", "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "max", "fast": true, "choices": designChoices],
            ["profile": "laa-argus", "revision": "1", "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "max", "fast": false, "choices": standardChoices],
            ["profile": "laa-monet-uncensored", "revision": "1", "provider": "laa-monet-uncensored", "model": "deepseek-v4.1-flash-abliterated", "effort": "high", "fast": false, "choices": uncensoredChoices],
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
    let voice: Bool
    let allowListRevision: Int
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
                "\(stale)", "\(locked)", "\(voice)", "\(allowListRevision)", String(describing: pendingField), choicesKey].joined(separator: "\u{1E}")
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
                subtitle: nil,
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
        var catalogChoices: [LAAChatModelCatalog.Choice] = deduped.map { choice in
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
        // Surface canonical Chat catalog entries missing from the server's writable list as
        // disabled rows with an explicit constraint reason rather than hiding them silently.
        let writableKeys = Set(deduped.map { $0.provider + "\u{1F}" + $0.model })
        let isUncensoredStaff = staff == .monetUncensored
        let uncensoredProvider = "laa-\(LAAStaff.monetUncensored.rawValue)"
        for entry in allowList?.chatEntries ?? [] {
            let cleanProvider = entry.chatProvider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let entryIsUncensored = cleanProvider == uncensoredProvider || entry.uncensored == true
            if isUncensoredStaff ? (cleanProvider != uncensoredProvider) : entryIsUncensored { continue }
            if entry.onHold == true { continue }
            if LAAModelFilter.isHiddenByPolicy(model: entry.chatModel, provider: entry.chatProvider) { continue }
            if LAAOnHoldPolicy.isHeldModel(explicitFlag: entry.onHold, provider: entry.chatProvider, model: entry.chatModel) { continue }
            let key = entry.chatProvider + "\u{1F}" + entry.chatModel
            if writableKeys.contains(key) { continue }
            let routeHarness = LAAHarness.chat(provider: entry.chatProvider)
            let sectionTitle = cleanProvider == uncensoredProvider ? "無検閲（Colab / Refuseless）" : routeHarness.name
            let title = LAAModelCapsule.displayName(model: entry.chatModel, provider: entry.chatProvider) ?? entry.label ?? entry.chatModel
            let isNonComm = entry.nonCommercial
                || LAAModelFilter.nonCommercialModelKeys.contains(LAAModelFilter.normalizeKey(entry.chatModel))
            let reason = voice
                ? "現在の通話設定サーバーでは選択できません（共通台帳にのみ登録）。"
                : "現在の社員設定サーバーでは未公開のため変更できません（Chat台帳にのみ登録）。"
            catalogChoices.append(LAAChatModelCatalog.Choice(
                model: entry.chatModel,
                provider: entry.chatProvider,
                providerName: sectionTitle,
                label: title,
                reasoning: !(entry.efforts ?? []).isEmpty,
                current: false,
                billing: entry.billing,
                metered: entry.metered,
                uncensored: entry.uncensored,
                nonConfidential: entry.nonConfidential,
                nonCommercial: isNonComm,
                onHold: entry.onHold,
                disabledReason: reason
            ))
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

/// Bulk model & effort sheet opened from the 「一括変更」 button in Staff Model Settings.
/// Uses the exact same `LAAModelEffortPickers` (Model sheet + Effort dropdown menu) as
/// Chat, Session, and individual employee rows (owner 2026-12-20).
private struct LAAStaffBulkModelSheet: View {
    let regular: [LAAStaffModelSetting]
    let commonChoices: [LAAStaffModelSetting.Choice]
    let disabledItems: [LAAStaffModelSettings.DisabledBulkItem]
    let voice: Bool
    let defaults: Bool
    let onApply: (String, String, String, Bool?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedChoice: LAAStaffModelSetting.Choice?
    @State private var selectedEffort: String
    @State private var selectedFast: Bool

    init(
        regular: [LAAStaffModelSetting],
        commonChoices: [LAAStaffModelSetting.Choice],
        disabledItems: [LAAStaffModelSettings.DisabledBulkItem],
        voice: Bool,
        defaults: Bool,
        onApply: @escaping (String, String, String, Bool?) -> Void
    ) {
        self.regular = regular
        self.commonChoices = commonChoices
        self.disabledItems = disabledItems
        self.voice = voice
        self.defaults = defaults
        self.onApply = onApply

        let initialChoice: LAAStaffModelSetting.Choice? = {
            var counts: [String: Int] = [:]
            for row in regular {
                counts[row.provider + "\u{1F}" + row.model, default: 0] += 1
            }
            let byPopularity = commonChoices.sorted { lhs, rhs in
                let lc = counts[lhs.provider + "\u{1F}" + lhs.model, default: 0]
                let rc = counts[rhs.provider + "\u{1F}" + rhs.model, default: 0]
                return lc > rc
            }
            return byPopularity.first ?? commonChoices.first
        }()
        let initialEffort: String = {
            guard let choice = initialChoice else { return "" }
            let matchingEfforts = regular
                .filter { $0.provider == choice.provider && $0.model == choice.model }
                .map(\.effort)
            var effortCounts: [String: Int] = [:]
            for e in matchingEfforts where choice.efforts.contains(e) {
                effortCounts[e, default: 0] += 1
            }
            if let top = effortCounts.max(by: { $0.value < $1.value })?.key {
                return top
            }
            return LAAEffort.carried(nil, into: choice.efforts) ?? choice.efforts.first ?? ""
        }()
        let initialFast: Bool = {
            guard let choice = initialChoice, choice.supportsFast else { return false }
            let matching = regular.filter { $0.provider == choice.provider && $0.model == choice.model }
            return !matching.isEmpty && matching.allSatisfy(\.fast)
        }()
        _selectedChoice = State(initialValue: initialChoice)
        _selectedEffort = State(initialValue: initialEffort)
        _selectedFast = State(initialValue: initialFast)
    }

    private var offeredEfforts: [String] {
        guard let selectedChoice else { return [] }
        var seen = Set<String>()
        return selectedChoice.efforts.filter { seen.insert($0).inserted }
    }

    private var scopeDescription: String {
        let channelText = voice ? "電話" : "チャット"
        let scopeText = defaults ? "デフォルト" : "現在"
        return "対象：通常社員（\(regular.count)名） · \(channelText)（\(scopeText)）"
    }

    private var pickerKey: String {
        let choiceKey = selectedChoice.map { "\($0.provider)|\($0.model)|\($0.efforts.joined(separator: ","))" } ?? "-"
        return [choiceKey, selectedEffort, "\(selectedFast)", "\(commonChoices.count)", "\(disabledItems.count)"].joined(separator: "\u{1E}")
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: LAASpace.s16) {
                Text(verbatim: scopeDescription)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if let choice = selectedChoice {
                    LAAGlassClusterScope(spacing: LAASpace.s8) {
                        LAAWrapRow(spacing: LAASpacing.x2, lineSpacing: LAASpacing.x2) {
                            LAAModelEffortPickers(
                                harness: LAAHarness.chat(provider: choice.provider),
                                model: choice.model,
                                provider: choice.provider,
                                effort: selectedEffort.isEmpty ? nil : selectedEffort,
                                current: true,
                                effortFixed: offeredEfforts.count < 2,
                                identifier: "laa.staffModels.bulk.picker",
                                modelHint: "一括適用するモデルを選択",
                                effortHint: "一括適用する推論強度を選択",
                                menuKey: pickerKey,
                                expandHitTargets: true,
                                sheetBuilder: .init { bulkPickerSnapshot(current: choice) }
                            ) {
                                if let ceiling = LAAChatModelCatalog.effortCeilingNote(model: choice.model) {
                                    LAAMenuReason(text: ceiling)
                                }
                                Section {
                                    ForEach(offeredEfforts, id: \.self) { level in
                                        LAAEffortMenu.Row(
                                            effort: level,
                                            selected: level == selectedEffort,
                                            identifier: "laa.staffModels.bulk.picker.effort.\(level)"
                                        ) {
                                            selectedEffort = level
                                        }
                                        .disabled(level == selectedEffort)
                                    }
                                }
                            }

                            if choice.supportsFast {
                                Button {
                                    selectedFast.toggle()
                                } label: {
                                    LAAFastCapsuleLabel(on: selectedFast, changing: false, pressable: true)
                                        .frame(minWidth: max(44, LAASpacing.minimumTouchTarget), minHeight: max(44, LAASpacing.minimumTouchTarget))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim: "一括 Fast Mode"))
                                .accessibilityValue(Text(verbatim: selectedFast ? "オン" : "オフ"))
                                .accessibilityIdentifier("laa.staffModels.bulk.picker.fast")
                            }
                        }
                    }
                } else {
                    Text(verbatim: "全員に共通するモデルと推論強度がありません。")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                }

                Spacer(minLength: 0)

                Button {
                    guard let choice = selectedChoice, !selectedEffort.isEmpty else { return }
                    onApply(choice.provider, choice.model, selectedEffort, choice.supportsFast ? selectedFast : nil)
                    dismiss()
                } label: {
                    Text(verbatim: "全社員に適用（\(regular.count)名）")
                        .frame(maxWidth: .infinity)
                }
                .laaGlassButton(prominent: true)
                .disabled(selectedChoice == nil || selectedEffort.isEmpty)
                .accessibilityIdentifier("laa.staffModels.bulk.apply")
            }
            .padding(LAASpace.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: "一括変更"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton { dismiss() }
                        .accessibilityIdentifier("laa.staffModels.bulk.close")
                }
            }
        }
        .tint(LAAColor.link)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .presentationBackground(LAAColor.background)
        .accessibilityIdentifier("laa.staffModels.bulk.sheet")
    }

    private func bulkPickerSnapshot(current: LAAStaffModelSetting.Choice) -> LAAModelPickerSnapshot {
        let allowList = LAAChatModelAllowList.current()
        var catalogChoices: [LAAChatModelCatalog.Choice] = commonChoices.map { choice in
            let isCurrent = choice.provider == current.provider && choice.model == current.model
            let title = LAAModelCapsule.displayName(model: choice.model, provider: choice.provider) ?? choice.model
            let routeHarness = LAAHarness.chat(provider: choice.provider)
            let meta = allowList?.meta(for: choice.model, provider: choice.provider)
            let isNonComm = (meta?.nonCommercial == true)
                || LAAModelFilter.nonCommercialModelKeys.contains(LAAModelFilter.normalizeKey(choice.model))
            return LAAChatModelCatalog.Choice(
                model: choice.model,
                provider: choice.provider,
                providerName: routeHarness.name,
                label: title,
                reasoning: !choice.efforts.isEmpty,
                current: isCurrent,
                billing: meta?.billing,
                metered: meta?.metered ?? LAAHarness.metered(chatProvider: choice.provider),
                uncensored: meta?.uncensored ?? LAAModelFilter.isUncensored(model: choice.model, provider: choice.provider, harness: routeHarness),
                nonConfidential: meta?.nonConfidential ?? false,
                nonCommercial: isNonComm,
                onHold: meta?.onHold
            )
        }
        for item in disabledItems {
            let routeHarness = LAAHarness.chat(provider: item.provider)
            let meta = allowList?.meta(for: item.model, provider: item.provider)
            catalogChoices.append(LAAChatModelCatalog.Choice(
                model: item.model,
                provider: item.provider,
                providerName: routeHarness.name,
                label: item.title,
                reasoning: true,
                current: false,
                billing: meta?.billing,
                metered: meta?.metered ?? LAAHarness.metered(chatProvider: item.provider),
                uncensored: meta?.uncensored,
                nonConfidential: meta?.nonConfidential ?? false,
                nonCommercial: meta?.nonCommercial ?? false,
                onHold: meta?.onHold,
                disabledReason: item.reason
            ))
        }
        var choicesByKey: [String: LAAStaffModelSetting.Choice] = [:]
        for choice in commonChoices {
            choicesByKey[choice.provider + "\u{1F}" + choice.model] = choice
        }
        return LAAChatModelCatalog.pickerSnapshot(
            title: "一括変更 · Model",
            choices: catalogChoices,
            runningHarness: LAAHarness.chat(provider: current.provider),
            currentChoiceID: current.provider + "\u{1F}" + current.model,
            identifier: "laa.staffModels.bulk.picker"
        ) { picked in
            guard let next = choicesByKey[picked.id] else { return }
            selectedChoice = next
            selectedEffort = LAAEffort.carried(selectedEffort, into: next.efforts) ?? next.efforts.first ?? ""
            if !next.supportsFast { selectedFast = false }
        }
    }
}
#endif
