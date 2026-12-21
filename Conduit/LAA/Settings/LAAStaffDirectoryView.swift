#if LAA_BUILD
import LAAKit
import SwiftUI

/// Settings › Directory: the 12 regular C-Suite staff plus the isolated
/// `monetUncensored` channel, read-only. Tapping a row opens the existing
/// staff introduction sheet; nothing here starts a chat, connects, prewarms
/// or changes the active profile.
struct LAAStaffDirectoryView: View {
    @Environment(\.pixelLength) private var pixelLength
    @State private var selectedProfile: LAAStaffCharacterProfile?

    private var k: CGFloat { LAAType.platformScale }
    private var stillSize: CGFloat { (LAAPlatform.current == .mac ? 28 : 36) * k }
    private var textInset: CGFloat { stillSize + LAASpace.s12 * k }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(LAAStaffCharacterCatalog.regularStaff) { item in
                    row(item)
                    LAASettingsRule()
                        .padding(.leading, textInset)
                }
                Color.clear.frame(height: LAASpace.s24 * k)
                LAASettingsRule()
                Color.clear.frame(height: LAASpace.s12 * k)
                Text(verbatim: "Isolated")
                    .laaTextStyle(.section)
                    .foregroundStyle(LAAColor.text)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, LAASpace.s8)
                ForEach(LAAStaffCharacterCatalog.isolatedStaff) { item in
                    row(item)
                }
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.vertical, LAASpace.s16)
        }
        .background(LAAColor.background.ignoresSafeArea())
        .navigationTitle(Text(verbatim: "Directory"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.directory")
        .sheet(item: $selectedProfile) { item in
            LAAStaffIntroView(
                profile: item.profileID,
                name: item.name,
                voiceSetting: nil,
                information: nil,
                onClose: { selectedProfile = nil }
            )
        }
    }

    private func row(_ item: LAAStaffCharacterProfile) -> some View {
        Button {
            selectedProfile = item
        } label: {
            HStack(alignment: .top, spacing: LAASpace.s12 * k) {
                LAAStaffStill(staff: item.staff, size: stillSize)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    nameLine(item)
                    Text(verbatim: item.motto)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                    archetypeLine(item)
                    voiceLine(item)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, LAASpace.s12 * k)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityText(item)))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings.directory.\(item.staff.rawValue)")
    }

    @ViewBuilder
    private func nameLine(_ item: LAAStaffCharacterProfile) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            Text(verbatim: item.name)
                .laaTextStyle(.rowTitle)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: item.role)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: 0)
            Text(verbatim: item.dedicatedApp ?? "—")
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
    }

    private func archetypeLine(_ item: LAAStaffCharacterProfile) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: item.voiceArchetype)
                .laaTextStyle(.body)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: " · ")
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: item.toneSummary)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func voiceLine(_ item: LAAStaffCharacterProfile) -> some View {
        if item.isIsolatedChannel {
            Text(verbatim: "通常の社員とは別の会話です。")
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: "Local Live · \(item.localLiveSlot)")
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                if let voice = item.geminiDefaultVoice {
                    Text(verbatim: "Gemini Live · \(voice)")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                Text(verbatim: "Local Live · \(item.localLiveSlot)")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func accessibilityText(_ item: LAAStaffCharacterProfile) -> String {
        var parts: [String] = [item.name, item.role, item.dedicatedApp ?? "—", item.motto, item.voiceArchetype, item.toneSummary]
        if item.isIsolatedChannel {
            parts.append("通常の社員とは別の会話です。")
            parts.append("Local Live · \(item.localLiveSlot)")
        } else {
            if let voice = item.geminiDefaultVoice {
                parts.append("Gemini Live · \(voice)")
            }
            parts.append("Local Live · \(item.localLiveSlot)")
        }
        return parts.joined(separator: "、")
    }
}
#endif
