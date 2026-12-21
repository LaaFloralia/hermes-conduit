#if LAA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import AppIntents
import LAAKit
import SwiftUI
import WidgetKit
#if LAA_WIDGET_TEST
@testable import Conduit
#endif

/// An agent's request to operate the iPhone while it is in use, in the
/// Dynamic Island and on the Lock Screen: who asks and why, with Allow and
/// Deny; once allowed, live step progress with a 5-bar activity waveform
/// and a spatially separated Stop control until the agent ends.
struct LAAPhoneUseLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LAAPhoneUseAttributes.self) { context in
            let stepState = LAASkyDiveDynamicIslandContent.effective(
                LAASkyDiveStepState(contentState: context.state),
                isStale: context.isStale
            )
            LAASkyDiveLockScreenBannerView(attributes: context.attributes, state: stepState)
                .activityBackgroundTint(Color(laa: LAASkyDiveDynamicIslandContent.darkTokens.surface))
                .activitySystemActionForegroundColor(Color(laa: LAASkyDiveDynamicIslandContent.darkTokens.accent))
        } dynamicIsland: { context in
            let attributes = context.attributes
            let stepState = LAASkyDiveDynamicIslandContent.effective(
                LAASkyDiveStepState(contentState: context.state),
                isStale: context.isStale
            )
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LAASkyDiveAgentDisc(phase: stepState.usePhase, size: 40)
                        .padding(.leading, LAASpace.s4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    LAASkyDiveTrailingControlView(attributes: attributes, state: stepState)
                        .frame(minWidth: 56, maxWidth: 88, alignment: .trailing)
                        .padding(.trailing, LAASpace.s4)
                        .environment(\.colorScheme, .dark)
                }
                DynamicIslandExpandedRegion(.center) {
                    LAASkyDiveHeadlineView(attributes: attributes, state: stepState)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .environment(\.colorScheme, .dark)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if stepState.usePhase == .ask {
                        LAASkyDivePermissionRow(attributes: attributes)
                            .padding(.horizontal, LAASpace.s4)
                            .environment(\.colorScheme, .dark)
                    } else if stepState.usePhase == .operating {
                        LAASkyDiveStepProgressBar(state: stepState)
                            .padding(.horizontal, LAASpace.s4)
                            .padding(.top, LAASpace.s4)
                            .environment(\.colorScheme, .dark)
                    }
                }
            } compactLeading: {
                LAASkyDiveCompactLeadingView(phase: stepState.usePhase)
            } compactTrailing: {
                LAASkyDiveCompactTrailingView(attributes: attributes, state: stepState)
            } minimal: {
                LAASkyDiveCompactLeadingView(phase: stepState.usePhase)
            }
            .keylineTint(LAASkyDiveDynamicIslandContent.phaseTint(stepState.usePhase))
        }
    }
}

enum LAAPhoneUseView {
    static func status(_ phase: LAAPhoneUsePhase) -> String {
        switch phase {
        case .ask: LAACopy.phoneUseAsk
        case .operating: LAACopy.phoneUseOperating
        default: LAACopy.phoneUseFinished(phase)
        }
    }

    static func symbol(_ phase: LAAPhoneUsePhase) -> String {
        switch phase {
        case .ask: "hand.raised.fill"
        case .operating: "iphone.gen3.radiowaves.left.and.right"
        case .denied, .stopped: "xmark"
        case .expired: "clock"
        case .ended: "checkmark"
        }
    }
}
#endif
