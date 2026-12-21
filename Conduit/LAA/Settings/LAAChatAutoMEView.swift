#if LAA_BUILD
import LAAKit
import SwiftUI

/// Settings › Auto ME: the persisted Chat auto model/effort switch and a
/// collapsed preview of the pure policy rules. The toggle writes the single
/// `laa.chat.autoME.enabled` key; the examples are local policy fixtures, not
/// chat history. Chat per-message auto-switch preflight is recommendation-only
/// until it is wired to the Hermes runtime.
struct LAAChatAutoMEView: View {
    @State private var store = LAAChatAutoMEStore.shared
    @State private var examplesExpanded = false
    @Environment(\.pixelLength) private var pixelLength
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var k: CGFloat { LAAType.platformScale }
    private var stacksExamples: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s16) {
                Toggle(isOn: Binding(
                    get: { store.enabled },
                    set: { store.setEnabled($0) }
                )) {
                    Text(verbatim: "Chat")
                        .laaTextStyle(.rowTitle)
                        .foregroundStyle(LAAColor.text)
                }
                .tint(LAAColor.link)
                .frame(minHeight: LAASpacing.minimumRowHeight)
                .accessibilityIdentifier("settings.auto-me.enabled")

                Text(verbatim: "依頼に合わせてモデルと推論の強さを選びます。手動の指定を優先します。")
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: "現在は推奨の表示のみで、Chat の送信ごとの自動切替は Hermes ランタイム接続後に有効になります。")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                LAASettingsRule()

                DisclosureGroup(isExpanded: $examplesExpanded) {
                    examplesTable
                        .padding(.top, LAASpace.s8)
                } label: {
                    Text(verbatim: "Examples")
                        .laaTextStyle(.rowTitle)
                        .foregroundStyle(LAAColor.text)
                }
                .tint(LAAColor.link)
                .accessibilityIdentifier("settings.auto-me.examples")

                Text(verbatim: LAAChatAutoMEPolicy.manualOverrideNote)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.vertical, LAASpace.s16)
        }
        .background(LAAColor.background.ignoresSafeArea())
        .navigationTitle(Text(verbatim: "Auto ME"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.auto-me.detail")
    }

    @ViewBuilder
    private var examplesTable: some View {
        if stacksExamples {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(LAAChatAutoMEPolicy.policyRules, id: \.category) { rule in
                    stackedExample(rule)
                    LAASettingsRule()
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                    Text(verbatim: "Request")
                        .frame(width: 120 * k, alignment: .leading)
                    Text(verbatim: "Model")
                        .frame(width: 168 * k, alignment: .leading)
                    Text(verbatim: "Effort")
                        .frame(width: 80 * k, alignment: .leading)
                }
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .frame(minHeight: 32 * k, alignment: .leading)
                LAASettingsRule()
                ForEach(LAAChatAutoMEPolicy.policyRules, id: \.category) { rule in
                    exampleRow(rule)
                    LAASettingsRule()
                }
            }
        }
    }

    private func exampleRow(_ rule: LAAChatAutoMEPolicy.Recommendation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
            Text(verbatim: rule.category.title)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .frame(width: 120 * k, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: modelName(rule))
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .frame(width: 168 * k, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: effortName(rule.effort))
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .frame(width: 80 * k, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, LAASpace.s8)
        .frame(minHeight: 44 * k, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.auto-me.example.\(rule.category.rawValue)")
    }

    private func stackedExample(_ rule: LAAChatAutoMEPolicy.Recommendation) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: rule.category.title)
                .laaTextStyle(.rowTitle)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: "\(modelName(rule)) · \(effortName(rule.effort))")
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .padding(.vertical, LAASpace.s8)
        .frame(maxWidth: .infinity, minHeight: 44 * k, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.auto-me.example.\(rule.category.rawValue)")
    }

    private func modelName(_ rule: LAAChatAutoMEPolicy.Recommendation) -> String {
        LAAModelCapsule.displayName(model: rule.model, provider: rule.provider) ?? rule.model
    }

    private func effortName(_ effort: String) -> String {
        switch effort {
        case "xhigh": return "XHigh"
        case "high": return "High"
        case "medium": return "Medium"
        case "max": return "Max"
        default: return effort
        }
    }
}
#endif
