#if LAA_BUILD
import SwiftUI

/// Which of the Mac's own notifications reach the owner, and how loudly: one
/// set on the Bridge, so the iPhone, the Macs and the Apple Watch agree.
struct LAAWorkNotificationPreferences: Codable, Equatable {
    enum Level: String, Codable, CaseIterable, Identifiable {
        case alert, quiet, off
        var id: String { rawValue }
        /// The LAA build shows Japanese only, like LAACopy.
        private static let titles: [Level: String] = [.alert: "知らせる", .quiet: "静かに", .off: "届けない"]
        var title: String { Self.titles[self] ?? rawValue }
    }
    struct Kind: Identifiable, Equatable {
        let id: String
        let title: String
        let detail: String
        /// What the owner has to answer is never switched off.
        let canTurnOff: Bool
        /// Shown and sent only when the Mac lists this kind: an older Bridge
        /// rejects a kind it does not know, so the row would only fail.
        var needsMacSupport = false
        var levels: [Level] { canTurnOff ? Level.allCases : [.alert, .quiet] }
    }
    /// The order the settings show, and the Bridge's keys.
    static let kinds: [Kind] = [
        .init(id: "decision", title: "判断", detail: "判断ボードに届いた判断。通知のボタンで回答できます", canTurnOff: false),
        .init(id: "question", title: "質問", detail: "会話が質問の回答を待っている時", canTurnOff: false),
        .init(id: "approval", title: "承認", detail: "会話が操作の許可を待っている時", canTurnOff: false),
        .init(id: "error", title: "Error", detail: "会話がエラーで止まった時", canTurnOff: true),
        .init(id: "report", title: "Monetの報告", detail: "依頼ごとに1回、Monetが確かめた完了の報告", canTurnOff: true, needsMacSupport: true),
        .init(id: "proactive", title: "Monetの能動通知", detail: "Monetが監視から気づいた重要な連絡", canTurnOff: true, needsMacSupport: true),
        .init(id: "staff", title: "社員からのメッセージ", detail: "AI社員のChatに新しいメッセージが届いた時", canTurnOff: true, needsMacSupport: true),
        .init(id: "finished", title: "手番の終了", detail: "エージェントの手番が終わった時", canTurnOff: true),
        .init(id: "task", title: "タスク", detail: "タスクの通知", canTurnOff: true),
        .init(id: "calendar", title: "予定", detail: "予定のリマインダー", canTurnOff: true),
    ]

    var kinds: [String: Level]
    var updatedAt: String?

    init(kinds: [String: Level], updatedAt: String? = nil) { self.kinds = kinds; self.updatedAt = updatedAt }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A level this build does not know reads as the loud default, never as off.
        let raw = try values.decode([String: String].self, forKey: .kinds)
        kinds = raw.mapValues { Level(rawValue: $0) ?? .alert }
        updatedAt = try values.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    func level(_ kind: String) -> Level { kinds[kind] ?? .alert }

    /// The rows this Mac can save: every kind it lists, plus the long-standing
    /// ones an older Bridge always had. The level shown is always the Mac's.
    var shownKinds: [Kind] { Self.kinds.filter { !$0.needsMacSupport || kinds[$0.id] != nil } }
    func canChange(_ kind: String, to level: Level) -> Bool {
        shownKinds.first { $0.id == kind }?.levels.contains(level) == true
    }
}

@MainActor final class LAAWorkNotificationSettingsModel: ObservableObject {
    enum Phase: Equatable { case loading, loaded, unsupported, unpaired, failed(String) }
    @Published private(set) var phase: Phase = .loading
    @Published private(set) var preferences = LAAWorkNotificationPreferences(kinds: [:])
    @Published private(set) var saving: String?

    static let path = "/v1/notifications/preferences"

    func load(_ bridge: LAABridgeSession) async {
        guard bridge.status == .paired else { phase = .unpaired; return }
        do {
            preferences = try await bridge.read(Self.path)
            phase = .loaded
        } catch is CancellationError {
        } catch let error as LAABridgeError {
            if case .other(status: 404, code: _) = error { phase = .unsupported }
            else { phase = .failed(error.japaneseText) }
        } catch { phase = .failed(LAABridgeError.invalidResponse.japaneseText) }
    }

    /// The body for one change: only the kind that changed.
    static func body(kind: String, level: LAAWorkNotificationPreferences.Level) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["kinds": [kind: level.rawValue]], options: [.sortedKeys])) ?? Data()
    }

    func set(_ kind: String, to level: LAAWorkNotificationPreferences.Level, bridge: LAABridgeSession) async {
        guard saving == nil, preferences.canChange(kind, to: level), preferences.level(kind) != level else { return }
        saving = kind
        defer { saving = nil }
        do {
            let response: LAABridgeResponse<LAAWorkNotificationPreferences> = try await bridge.request(
                method: "PUT", path: Self.path, jsonBody: Self.body(kind: kind, level: level),
                idempotencyKey: LAABridgeIdempotencyKey(), timeout: 20)
            preferences = response.data
            phase = .loaded
        } catch let error as LAABridgeHTTPError {
            phase = .failed(error.legacyError.japaneseText)
            await load(bridge)
        } catch {
            // The change may or may not have been saved: show what the Mac holds.
            await load(bridge)
        }
    }

    #if DEBUG
    func setForTesting(_ preferences: LAAWorkNotificationPreferences, phase: Phase = .loaded) {
        self.preferences = preferences; self.phase = phase
    }
    #endif
}

/// Settings > Notifications: the Mac's own notifications, kind by kind.
struct LAAWorkNotificationSettingsSection: View {
    @StateObject private var bridge = LAABridgeSession()
    @StateObject private var model = LAAWorkNotificationSettingsModel()

    var body: some View {
        LAAWorkNotificationSettingsRows(model: model) { kind, level in
            Task { await model.set(kind, to: level, bridge: bridge) }
        }
        .task { await model.load(bridge) }
    }
}

struct LAAWorkNotificationSettingsRows: View {
    private static let sectionTitle = "Categories"
    @ObservedObject var model: LAAWorkNotificationSettingsModel
    let onSelect: (String, LAAWorkNotificationPreferences.Level) -> Void
    @State private var rememberedOnLevel: [String: LAAWorkNotificationPreferences.Level] = [:]

    var body: some View {
        ConduitSettingsSection(title: Self.sectionTitle, symbol: "bell.badge", tint: .conduitAccent) {
            switch model.phase {
            case .loading:
                LAALoadingDots()
            case .unpaired:
                caption("Macと接続すると、種類ごとの通知ON/OFFを選べます。")
            case .unsupported:
                caption("Macのアップデート待ちです。")
            case .failed(let message):
                caption(message)
            case .loaded:
                ForEach(model.preferences.shownKinds) { kind in
                    kindRow(kind)
                }
                if model.preferences.shownKinds.count < LAAWorkNotificationPreferences.kinds.count {
                    caption("一部の通知項目は、Macのアップデート後に選べます。")
                }
                caption("種類ごとの設定はiPhone・Mac・Apple Watchで共通です。「静かに」は音なしで通知センターに入ります。")
            }
        }
    }

    @ViewBuilder
    private func kindRow(_ kind: LAAWorkNotificationPreferences.Kind) -> some View {
        let level = model.preferences.level(kind.id)
        let isOn = level != .off
        VStack(alignment: .leading, spacing: 6) {
            if kind.canTurnOff {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: kind.title)
                            .laaTextStyle(.body)
                            .foregroundStyle(.primary)
                        Text(verbatim: kind.detail)
                            .laaTextStyle(.note)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if isOn {
                        deliveryMenu(kind: kind, level: level)
                    }
                    Toggle(kind.title, isOn: Binding(
                        get: { isOn },
                        set: { enabled in
                            Haptics.selection()
                            if enabled {
                                let restored = rememberedOnLevel[kind.id] ?? .alert
                                onSelect(kind.id, restored == .off ? .alert : restored)
                            } else {
                                if level != .off { rememberedOnLevel[kind.id] = level }
                                onSelect(kind.id, .off)
                            }
                        }
                    ))
                    .labelsHidden()
                    .tint(.conduitAccent)
                    .disabled(model.saving != nil)
                    .accessibilityIdentifier("notifications.work.\(kind.id)")
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(verbatim: kind.title)
                                .laaTextStyle(.body)
                                .foregroundStyle(.primary)
                            Text(verbatim: "Required")
                                .laaTextStyle(.note)
                                .foregroundStyle(.secondary)
                        }
                        Text(verbatim: kind.detail)
                            .laaTextStyle(.note)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    deliveryMenu(kind: kind, level: level)
                        .accessibilityIdentifier("notifications.work.\(kind.id)")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func deliveryMenu(kind: LAAWorkNotificationPreferences.Kind, level: LAAWorkNotificationPreferences.Level) -> some View {
        Menu {
            ForEach([LAAWorkNotificationPreferences.Level.alert, .quiet]) { choice in
                Button {
                    guard choice != level else { return }
                    Haptics.selection()
                    rememberedOnLevel[kind.id] = choice
                    onSelect(kind.id, choice)
                } label: {
                    if choice == level {
                        Label(choice.title, systemImage: "checkmark")
                    } else {
                        Text(verbatim: choice.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: level.title)
                    .laaTextStyle(.note)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .laaTextStyle(.note)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .disabled(model.saving != nil)
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(.secondary)
    }
}
#endif
