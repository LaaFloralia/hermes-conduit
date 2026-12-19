#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

/// Local mirror and Bridge sync for the owner's decision-board auto-recommend
/// toggle at the top of Chat. The Bridge is authoritative because it answers
/// the items; this device keeps the last known state so the switch renders
/// offline and follows the server on the next read.
enum LAAJudgmentAutoRecommendPersistence {
    static let defaultsKey = "laa.decisions.autoRecommend.enabled"

    static func load(from defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func save(_ enabled: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }
}

struct LAAJudgmentAutoRecommendState: Codable, Equatable {
    let enabled: Bool
    let updatedAt: String?
    let answered: [String]?

    enum CodingKeys: String, CodingKey { case enabled, updatedAt, answered }

    init(enabled: Bool, updatedAt: String? = nil, answered: [String]? = nil) {
        self.enabled = enabled
        self.updatedAt = updatedAt
        self.answered = answered
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        updatedAt = try values.decodeIfPresent(String.self, forKey: .updatedAt)
        answered = try values.decodeIfPresent([String].self, forKey: .answered)
    }
}

enum LAAJudgmentAutoRecommendCopy {
    static let title = "判断ボードを推奨で自動回答"
    static let footer = "社長が忙しい時、推奨のある判断を推奨案で自動回答します。物理操作・本人認証・実口座の売買開始・最終採用、および支払・公開・削除・法務は自動回答しません。"
    static let failure = "自動回答の設定を保存できませんでした。通信を確認して再試行してください。"
    static let accessibilityIdentifier = "laa.chats.autoRecommend"
    static let toggleIdentifier = "laa.chats.autoRecommend.toggle"
}

@MainActor
final class LAAJudgmentAutoRecommendStore: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var saving = false
    @Published private(set) var errorMessage: String?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.enabled = LAAJudgmentAutoRecommendPersistence.load(from: defaults)
    }

    private struct UpdateBody: Encodable { let enabled: Bool }

    func load(bridge: LAABridgeSession) async {
        guard let state: LAAJudgmentAutoRecommendState = try? await bridge.read("/v1/decisions/auto-recommend") else { return }
        apply(state.enabled)
        errorMessage = nil
    }

    func setEnabled(_ next: Bool, bridge: LAABridgeSession) async {
        guard !saving else { return }
        let previous = enabled
        apply(next)
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            let body = try JSONEncoder().encode(UpdateBody(enabled: next))
            let state: LAAJudgmentAutoRecommendState = try await LAAWorkHTTP.write(
                bridge, path: "/v1/decisions/auto-recommend", body: body,
                key: LAABridgeIdempotencyKey(), method: "PUT")
            apply(state.enabled)
        } catch {
            apply(previous)
            errorMessage = LAAJudgmentAutoRecommendCopy.failure
        }
    }

    private func apply(_ value: Bool) {
        enabled = value
        LAAJudgmentAutoRecommendPersistence.save(value, to: defaults)
    }
}

struct LAAJudgmentAutoRecommendButton: View {
    let enabled: Bool
    let saving: Bool
    let errorMessage: String?
    let onChange: (Bool) -> Void
    @State private var showingControl = false

    var body: some View {
        LAAChromeIconButton(icon: enabled ? .requirementDone : .decision,
                            label: LAAJudgmentAutoRecommendCopy.title,
                            identifier: LAAJudgmentAutoRecommendCopy.accessibilityIdentifier,
                            tint: errorMessage == nil ? LAAColor.link : LAAColor.attention) {
            showingControl = true
        }
        .accessibilityValue(Text(verbatim: saving ? "保存中" : (enabled ? "オン" : "オフ")))
        .accessibilityHint(Text(verbatim: errorMessage ?? "自動回答の設定を開きます"))
        .sheet(isPresented: $showingControl) {
            LAAChatHeaderSheet(closeIdentifier: "laa.chats.autoRecommend.close") {
                LAAJudgmentAutoRecommendRow(enabled: enabled, saving: saving, errorMessage: errorMessage, onChange: onChange)
            }
        }
    }
}

struct LAAJudgmentAutoRecommendRow: View {
    let enabled: Bool
    let saving: Bool
    let errorMessage: String?
    let onChange: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Toggle(isOn: Binding(get: { enabled }, set: { onChange($0) })) {
                Text(verbatim: LAAJudgmentAutoRecommendCopy.title)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.laaLiquidGlass)
            .disabled(saving)
            .accessibilityIdentifier(LAAJudgmentAutoRecommendCopy.toggleIdentifier)
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: LAAJudgmentAutoRecommendCopy.footer)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
