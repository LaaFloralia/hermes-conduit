#if LAA_BUILD
import LAAKit
import SwiftUI

/// Local, opt-in Auto ME suggestion shown under the composer field while the
/// owner types in a normal 1:1 Chat. It only displays the pure policy's
/// recommended model and effort; it never changes the manual selection, the
/// draft, or what is sent, and it performs no I/O, timers, logging or
/// telemetry.
struct LAAChatAutoMEComposerPreview: View {
    let text: String
    let isComposerEnabled: Bool
    let isGroup: Bool
    let isVoice: Bool
    let isSessionCurrent: Bool

    @State private var store = LAAChatAutoMEStore.shared

    private var context: LAAChatAutoMEPolicy.ComposerPreview.Context {
        LAAChatAutoMEPolicy.ComposerPreview.Context(
            isEnabled: store.enabled,
            isComposerEnabled: isComposerEnabled,
            isGroup: isGroup,
            isVoice: isVoice,
            isSessionCurrent: isSessionCurrent
        )
    }

    var body: some View {
        if let recommendation = LAAChatAutoMEPolicy.ComposerPreview.recommendation(for: text, context: context) {
            let model = LAAModelCapsule.displayName(model: recommendation.model, provider: recommendation.provider)
                ?? recommendation.model
            let effort = recommendation.effort
            Text(verbatim: LAAChatAutoMEPolicy.ComposerPreview.previewText(modelName: model, effort: effort))
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LAASpace.s12)
                .accessibilityLabel(Text(verbatim: LAAChatAutoMEPolicy.ComposerPreview.accessibilityLabel(
                    modelName: model,
                    effort: effort
                )))
                .accessibilityIdentifier("composer.auto-me.preview")
        }
    }
}
#endif
