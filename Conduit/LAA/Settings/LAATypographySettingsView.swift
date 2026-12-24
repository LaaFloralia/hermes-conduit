#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// Typography settings shared by the LAA Settings sheet: the composer's input
/// text size and the transcript's display text size, each with a live preview.
/// Both sliders write the existing `ChatTypography` keys, so every transcript
/// and composer reads the same stored value.
struct LAATypographySettingsView: View {
    @AppStorage(ChatTypography.inputPreferenceKey) private var inputTextSizeRaw = ChatTypography.defaultInputSize.rawValue
    @AppStorage(ChatTypography.preferenceKey) private var displayTextSizeRaw = ChatTypography.defaultSize.rawValue
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var inputSize: ChatTextSize { ChatTypography.inputSize(rawValue: inputTextSizeRaw) }
    private var displaySize: ChatTextSize { ChatTypography.resolve(rawValue: displayTextSizeRaw) }

    private var stacksLabel: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            block(
                title: "Input Size",
                accessibilityLabel: "Input text size",
                selection: inputSize,
                set: { inputTextSizeRaw = $0 },
                identifier: "settings.input-text-size",
                blockIdentifier: "settings.typography.input"
            ) {
                LAAInputTextSizePreviewRow(size: inputSize)
            }
            LAASettingsRule()
                .padding(.top, LAASpace.s12)
            block(
                title: "Display Size",
                accessibilityLabel: "Chat text size",
                selection: displaySize,
                set: { displayTextSizeRaw = $0 },
                identifier: "settings.chat-text-size",
                blockIdentifier: "settings.typography.display"
            ) {
                LAAChatTextSizePreviewRow(size: displaySize)
            }
            .padding(.top, LAASpace.s12)
        }
    }

    private func block<Preview: View>(
        title: String,
        accessibilityLabel: String,
        selection: ChatTextSize,
        set: @escaping (Int) -> Void,
        identifier: String,
        blockIdentifier: String,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            labelRow(title: title, value: selection.displayName, identifier: blockIdentifier)
                .padding(.bottom, LAASpace.s4)
            Slider(
                value: Binding(
                    get: { Double(selection.rawValue) },
                    set: { set(min(max(Int($0.rounded()), 0), ChatTextSize.allCases.count - 1)) }
                ),
                in: 0...Double(ChatTextSize.allCases.count - 1),
                step: 1
            )
            // Keep the smallest setting's thumb clear of the sheet's back-swipe edge.
            .padding(.horizontal, LAASpace.s16)
            .frame(minHeight: LAAPlatform.current == .mac ? 28 : 44)
            .tint(LAAColor.link)
            .accessibilityLabel(Text(verbatim: accessibilityLabel))
            .accessibilityIdentifier(identifier)
            .accessibilityValue(Text(verbatim: selection.displayName))
            preview()
                .padding(.top, LAASpace.s4)
        }
    }

    @ViewBuilder
    private func labelRow(title: String, value: String, identifier: String) -> some View {
        if stacksLabel {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: title)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .accessibilityIdentifier(identifier)
                Text(verbatim: value)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: title)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .accessibilityIdentifier(identifier)
                Spacer(minLength: 0)
                Text(verbatim: value)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
    }
}

/// Live composer preview in the input face at the selected input size.
struct LAAInputTextSizePreviewRow: View {
    let size: ChatTextSize
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @Environment(\.pixelLength) private var pixelLength

    private var sample: String {
        appLanguage.resolvedLocale.language.languageCode?.identifier == "ja"
            ? "明日の予定をまとめて。"
            : "Summarize tomorrow's schedule."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: sample)
                .font(Font(ChatTypography.inputFont(for: nil, size: size)))
                .foregroundStyle(LAAColor.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, LAASpace.s12)
                .padding(.vertical, LAASpace.s8)
                .accessibilityIdentifier("settings.input-text-size.preview")
            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: pixelLength)
                .accessibilityHidden(true)
        }
    }
}

/// Live transcript preview in the reading face at the selected display size.
struct LAAChatTextSizePreviewRow: View {
    let size: ChatTextSize
    @ObservedObject private var appLanguage = AppLanguageStore.shared

    private var sample: String {
        appLanguage.resolvedLocale.language.languageCode?.identifier == "ja"
            ? "午前は企画会議、午後は Studio の確認です。"
            : "Morning is the planning meeting; afternoon is Studio review."
    }

    var body: some View {
        Text(verbatim: sample)
            .font(Font(ChatTypography.font(
                for: .body,
                appearance: LAAReadingStyle.reading(ChatTextAppearance(size: size))
            )))
            .foregroundStyle(LAAColor.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.chat-text-size.preview")
    }
}

extension View {
    /// Sets an editable field in the composer's input face at the owner's
    /// input text size. `compactClamped` keeps a fixed-height single-line
    /// control inside its capsule by limiting the step to ±12%.
    /// `monospaced` keeps a code-like field in the system monospaced face at
    /// the same size step, based on `monospacedTextStyle`.
    func laaInputTextFont(
        compactClamped: Bool = false,
        monospaced: Bool = false,
        monospacedTextStyle: UIFont.TextStyle = .body
    ) -> some View {
        modifier(LAAInputTextFont(
            compactClamped: compactClamped,
            monospaced: monospaced,
            monospacedTextStyle: monospacedTextStyle
        ))
    }
}

extension View {
    /// The words shown in an empty multi-line field, on the line the typing starts on. The field sizes its line for
    /// the Latin serif and cuts the tops off Japanese, both in its own prompt and in what is typed, so its lines
    /// get the room here. (An empty field reports no usable baseline: align to its top.)
    func laaInputPlaceholder(_ words: String, shown: Bool) -> some View {
        laaInputLineRoom().overlay(alignment: .topLeading) {
            if shown {
                Text(verbatim: words)
                    .laaInputTextFont()
                    .laaInputLineRoom()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func laaInputLineRoom() -> some View {
        if #available(iOS 26, *) { lineHeight(.multiple(factor: 1.28)) } else { self }
    }
}

private struct LAAInputTextFont: ViewModifier {
    let compactClamped: Bool
    var monospaced: Bool = false
    var monospacedTextStyle: UIFont.TextStyle = .body
    @AppStorage(ChatTypography.inputPreferenceKey) private var inputTextSizeRaw = ChatTypography.defaultInputSize.rawValue

    func body(content: Content) -> some View {
        let size = ChatTypography.inputSize(rawValue: inputTextSizeRaw)
        if monospaced {
            let base = UIFont.preferredFont(forTextStyle: monospacedTextStyle)
            let scale = compactClamped ? min(1.12, max(0.88, size.scale)) : size.scale
            content.font(Font(UIFont.monospacedSystemFont(ofSize: base.pointSize * scale, weight: .regular)))
        } else if compactClamped {
            let base = ChatTypography.inputFont(for: nil, size: .default)
            let scale = min(1.12, max(0.88, size.scale))
            content.font(Font(base.withSize(base.pointSize * scale)))
        } else {
            content.font(Font(ChatTypography.inputFont(for: nil, size: size)))
        }
    }
}
#endif
