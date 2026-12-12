#if LAA_BUILD
import SwiftUI

/// Shares the authenticated groups connection. Opening this sheet never opens a
/// conversation, switches the active profile or sends a prompt.
struct LAAStaffModelSettings: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [LAAStaffModelSetting] = []
    @State private var saving: String?
    @State private var failure: String?
    @State private var generation = UUID()

    private var connection: String {
        "\(appState.activeDashboardID?.uuidString ?? "-")|\(appState.isConnected)|\(String(describing: appState.client.map(ObjectIdentifier.init)))"
    }

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Section {
                        Text(verbatim: failure).laaTextStyle(.secondary)
                        Button { Task { await refresh() } } label: { Text(verbatim: "再読み込み") }
                    }
                }
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { row in
                            LAAStaffModelRow(row: row, saving: saving == row.profile, change: save)
                                .disabled(saving != nil)
                        }
                    } footer: {
                        Text(verbatim: "次の返信から反映します。グループでは推論強度を自動調整する場合があります。Fastは優先処理のリクエストです。")
                    }
                    .listRowBackground(LAAColor.surface)
                }
            }
            .overlay { if rows.isEmpty && failure == nil { ProgressView() } }
            .scrollContentBackground(.hidden)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: LAACopy.staffModels))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton { dismiss() }.disabled(saving != nil)
                }
            }
            .task(id: connection) { await refresh() }
        }
        .tint(LAAColor.link)
        .interactiveDismissDisabled(saving != nil)
        .laaSheetSize(.form)
        .presentationBackground(LAAColor.background)
        .accessibilityIdentifier("laa.staffModels")
    }

    private func save(_ requested: LAAStaffModelSetting) {
        guard saving == nil, let params = requested.params, let client = appState.client,
              appState.isConnected, let row = rows.first(where: { $0.id == requested.id }),
              row.revision == requested.revision, !row.confirms(requested) else { return }
        let token = generation
        saving = requested.profile
        failure = nil
        Task { @MainActor in
            // A lost reply is ambiguous. Always read back; never resend the mutation.
            _ = try? await client.laaGroupsRPC("laa.groups.set_runtime", params: params)
            guard generation == token, client === appState.client else { return }
            await refresh(checking: requested)
        }
    }

    @MainActor private func refresh(checking requested: LAAStaffModelSetting? = nil) async {
        let token = UUID()
        generation = token
        failure = nil
        if requested == nil { rows = []; saving = nil }
        defer { if generation == token { saving = nil } }
        guard let client = appState.client, appState.isConnected, let dashboard = appState.activeDashboardID else {
            failure = "接続後に設定を読み込みます。"
            return
        }
        do {
            let result = try await client.laaGroupsRPC("laa.groups.list", params: ["staff_settings": true])
            guard !Task.isCancelled, generation == token, client === appState.client,
                  dashboard == appState.activeDashboardID else { return }
            let fresh = try LAAStaffModelSetting.decode(result.anyValue)
            if let listing = LAAGroupsDecoder.listing(result) {
                LAAGroupsStore.shared.adopt(listing, dashboardID: dashboard)
            }
            rows = fresh.filter { LAAStaff(profile: $0.profile) != nil }
            guard !rows.isEmpty else { throw LAAGroupsFailure.unreadable }
            for row in rows {
                LAAChatRuntimeCache.seed(model: row.model, provider: row.provider, effort: row.effort,
                                         dashboardID: dashboard, profile: row.profile)
            }
            if let requested, !rows.contains(where: { $0.confirms(requested) }) {
                failure = "変更を確認できませんでした。現在の設定を表示しています。"
            }
        } catch {
            guard !Task.isCancelled, generation == token else { return }
            rows = []
            failure = "社員の設定を確認できません。接続とサーバーのバージョンを確認してください。"
        }
    }
}

private struct LAAStaffModelRow: View {
    let row: LAAStaffModelSetting
    let saving: Bool
    let change: (LAAStaffModelSetting) -> Void
    private var name: String { LAAStaff(profile: row.profile)?.name ?? row.profile }

    private func title(_ model: String) -> String {
        switch model {
        case "gemini-4-neon": "Gemini 4 Neon"
        case "gpt-6.3-astra": "GPT-6.3 Astra"
        case "laa-colab-open-llm-qwen4-huihui": "Huihui Qwen 4"
        case "laa-colab-open-llm": "Gemma 4"
        default: model
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            HStack {
                Text(verbatim: name).laaTextStyle(.rowTitle).foregroundStyle(LAAColor.text)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                if row.current?.supportsFast == true {
                    Toggle(isOn: Binding(get: { row.fast }, set: { enabled in
                        var next = row
                        next.fast = enabled
                        change(next)
                    })) { Text(verbatim: "Fast").laaTextStyle(.secondary) }
                    .toggleStyle(.switch).fixedSize()
                    .accessibilityLabel(Text(verbatim: "\(name) Fast"))
                    .accessibilityIdentifier("laa.staffModels.fast.\(row.id)")
                }
            }
            LAAWrapRow(spacing: LAASpacing.x3, lineSpacing: LAASpacing.x1) {
                if row.choices.count == 1 && row.current != nil {
                    Text(verbatim: title(row.model))
                } else {
                    Menu {
                        ForEach(row.choices, id: \.model) { choice in
                            Button {
                                if let next = row.selecting(choice) { change(next) }
                            } label: { Text(verbatim: title(choice.model)) }
                            .disabled(choice == row.current)
                        }
                    } label: { menuLabel(title(row.model)) }
                    .menuIndicator(.hidden)
                    .accessibilityLabel(Text(verbatim: "\(name) モデル、\(title(row.model))"))
                    .accessibilityIdentifier("laa.staffModels.model.\(row.id)")
                }
                if let choice = row.current, choice.efforts.count > 1 {
                    Menu {
                        ForEach(choice.efforts, id: \.self) { effort in
                            Button {
                                var next = row
                                next.effort = effort
                                change(next)
                            } label: { Text(verbatim: LAAEffort.name(effort) ?? effort) }
                            .disabled(effort == row.effort)
                        }
                    } label: { menuLabel(LAAEffort.name(row.effort) ?? row.effort) }
                    .menuIndicator(.hidden)
                    .accessibilityLabel(Text(verbatim: "\(name) 推論強度、\(row.effort)"))
                    .accessibilityIdentifier("laa.staffModels.effort.\(row.id)")
                } else {
                    Text(verbatim: LAAEffort.name(row.effort) ?? row.effort)
                }
            }
            .laaTextStyle(.secondary)
            .foregroundStyle(LAAColor.secondaryText)
            if LAAStaff(profile: row.profile) == .monetUncensored {
                Text(verbatim: "Colab・公開情報のみ").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
            }
        }
        .padding(.vertical, LAASpacing.x1)
    }

    private func menuLabel(_ label: String) -> some View {
        HStack(spacing: LAASpacing.x1) {
            Text(verbatim: label)
            Image(systemName: "chevron.down").imageScale(.small)
        }
        .foregroundStyle(LAAColor.link)
        .frame(minHeight: LAASpacing.minimumRowHeight)
        .contentShape(Rectangle())
    }
}
#endif
