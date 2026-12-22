#if LAA_BUILD
import LAAKit
import SwiftUI

/// Settings › Auto ME: the persisted Chat opt-in switch and a collapsed
/// preview of the pure policy's request tiers. The toggle writes only the
/// local `laa.chat.autoME.enabled` key; the examples are local policy
/// fixtures, not chat history. On compatible gateways, Chat `prompt.submit`
/// carries this boolean opt-in and the server chooses within the eligible
/// already-approved route per turn; a manual selection always wins.
/// Unsupported gateways keep using the current settings. The composer shows
/// only the local request tier, never a model or effort prediction.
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
                    Text(verbatim: AppLocalization.string("Chat"))
                        .laaTextStyle(.rowTitle)
                        .foregroundStyle(LAAColor.text)
                }
                .tint(LAAColor.link)
                .frame(minHeight: LAASpacing.minimumRowHeight)
                .accessibilityIdentifier("settings.auto-me.enabled")

                Text(verbatim: LAAChatAutoMEPolicy.ComposerPreview.boundaryNote)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: LAAChatAutoMEPolicy.ComposerPreview.scopeNote)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                LAASettingsRule()

                DisclosureGroup(isExpanded: $examplesExpanded) {
                    examplesTable
                        .padding(.top, LAASpace.s8)
                } label: {
                    Text(verbatim: AppLocalization.string("Examples"))
                        .laaTextStyle(.rowTitle)
                        .foregroundStyle(LAAColor.text)
                }
                .tint(LAAColor.link)
                .accessibilityIdentifier("settings.auto-me.examples")
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.vertical, LAASpace.s16)
        }
        .background(LAAColor.background.ignoresSafeArea())
        .navigationTitle(Text(verbatim: AppLocalization.string("Auto ME")))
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
                    Text(verbatim: AppLocalization.string("Request"))
                        .frame(width: 120 * k, alignment: .leading)
                    Text(verbatim: AppLocalization.string("Request tier"))
                        .frame(width: 168 * k, alignment: .leading)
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
            Text(verbatim: rule.requestTier.title)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .frame(width: 168 * k, alignment: .leading)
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
            Text(verbatim: rule.requestTier.title)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .padding(.vertical, LAASpace.s8)
        .frame(maxWidth: .infinity, minHeight: 44 * k, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.auto-me.example.\(rule.category.rawValue)")
    }
}
#endif
