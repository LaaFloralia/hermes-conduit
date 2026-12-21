#if LAA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import AppIntents
import LAAKit
import SwiftUI
import WidgetKit
#if LAA_WIDGET_TEST
@testable import Conduit
#endif

// MARK: - SkyDive Live Activity Step Payload & Throttle

/// Extended step metadata carried alongside `LAAPhoneUseAttributes.ContentState`
/// (additive optional JSON fields from Bridge `bridge/src/phone-use/` so existing payloads stay valid).
struct LAASkyDiveStepState: Codable, Hashable, Sendable {
    var phase: String
    var since: Double?
    var endedAt: Double?
    /// 1-based current step index (e.g. `2`).
    var stepIndex: Int?
    /// Total planned steps (e.g. `4`).
    var stepTotal: Int?
    /// Concise live action verb (e.g. `"Cropping photo"`).
    var actionVerb: String?
    /// Normalized voice / activity intensity (`0...1`) driving the 5-bar waveform.
    var activityLevel: Double?

    var usePhase: LAAPhoneUsePhase { LAAPhoneUsePhase(rawValue: phase) ?? .ended }

    init(
        phase: String,
        since: Double? = nil,
        endedAt: Double? = nil,
        stepIndex: Int? = nil,
        stepTotal: Int? = nil,
        actionVerb: String? = nil,
        activityLevel: Double? = nil
    ) {
        self.phase = phase
        self.since = since
        self.endedAt = endedAt
        self.stepIndex = stepIndex
        self.stepTotal = stepTotal
        self.actionVerb = actionVerb
        self.activityLevel = activityLevel
    }

    init(contentState: LAAPhoneUseAttributes.ContentState) {
        self.phase = contentState.phase
        self.since = contentState.since
        self.endedAt = contentState.endedAt
        self.stepIndex = contentState.stepIndex
        self.stepTotal = contentState.stepTotal
        self.actionVerb = contentState.actionVerb
        self.activityLevel = contentState.activityLevel
    }

    var stepRatio: Double {
        guard let stepIndex, let stepTotal, stepTotal > 0 else { return 0 }
        return min(1, max(0, Double(stepIndex) / Double(stepTotal)))
    }

    var formattedProgressLine: String? {
        var parts: [String] = []
        if let stepIndex, let stepTotal, stepTotal > 0 {
            parts.append("\(stepIndex)/\(stepTotal)")
        }
        if let actionVerb, !actionVerb.isEmpty {
            parts.append(actionVerb)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// ActivityKit-sanctioned update throttle for SkyDive phone-use step updates,
/// mirroring `LiveActivityUpdateThrottle` (`2.0s` cadence, immediate bypass on urgent phase transitions,
/// overdue drop after `2 * interval`, strictly `<` comparisons on `Date` per PROJECT-RULES.md rule 22).
struct LAASkyDiveActivityThrottle: Sendable {
    static let interval: TimeInterval = 2.0
    static let overdueAfter: TimeInterval = 4.0

    enum Decision: Equatable, Sendable {
        case now
        case at(Date)
    }

    private var sent: [String: (state: LAASkyDiveStepState, at: Date)] = [:]
    private var held: [String: LAASkyDiveStepState] = [:]

    mutating func started(_ id: String, showing state: LAASkyDiveStepState, at now: Date) {
        sent[id] = (state, now)
        held[id] = nil
    }

    mutating func offer(_ state: LAASkyDiveStepState, for id: String, at now: Date) -> Decision {
        guard let last = sent[id] else {
            sent[id] = (state, now)
            return .now
        }
        let next = last.at.addingTimeInterval(Self.interval)
        if !(now < next) || Self.isUrgent(from: last.state, to: state) {
            sent[id] = (state, now)
            held[id] = nil
            return .now
        }
        held[id] = state
        return .at(next)
    }

    mutating func due(for id: String, at now: Date) -> LAASkyDiveStepState? {
        guard let state = held.removeValue(forKey: id) else { return nil }
        if let last = sent[id], now.timeIntervalSince(last.at) > Self.interval + Self.overdueAfter {
            return nil
        }
        sent[id] = (state, now)
        return state
    }

    mutating func forget(_ id: String) {
        sent[id] = nil
        held[id] = nil
    }

    static func isUrgent(from shown: LAASkyDiveStepState, to state: LAASkyDiveStepState) -> Bool {
        shown.usePhase != state.usePhase || state.usePhase.isFinished
    }
}

// MARK: - Enhanced SkyDive Dynamic Island & Lock Screen Layout

/// Enhanced `LAAPhoneUseLiveActivity` drop-in layout inspired by `@_inside` (`2134300652394164416`)
/// and `@iRaMzi7` (`2133958311833632896`).
///
/// Safety & HIG guarantees:
/// - 100% Apple ActivityKit-sanctioned (`DynamicIsland` + Lock Screen banner), zero private overlays.
/// - Compact leading agent disc + compact trailing 5-bar voice/action waveform.
/// - Expanded live step progress (`"2/4 · Cropping photo"`) + hairline step rail.
/// - Spatially separated `Stop` action in `.trailing` (never overlaps `Allow` / `Deny` in `.bottom`).
/// - Strictly built from `LAAThemeSets.laa.dark`, `LAASpace`, `LAARadius`, and `LAAStroke` tokens
///   (zero drop shadows, zero gradients, zero `.caption2`, zero `Capsule()` fills).
struct LAASkyDiveDynamicIslandContent {
    static let dynamicIslandMaxScale: CGFloat = 1.15
    static let lockScreenMaxScale: CGFloat = 1.35

    static var darkTokens: LAAThemeColors { LAAThemeSets.laa.dark }

    static func clampedFontSize(scaled: CGFloat, base: CGFloat, maxScale: CGFloat) -> CGFloat {
        guard base.isFinite, base > 0 else { return 12 }
        let cap = base * max(1.0, maxScale)
        guard scaled.isFinite, scaled > 0 else { return base }
        return min(cap, max(base, scaled))
    }

    static func phaseTint(_ phase: LAAPhoneUsePhase) -> Color {
        switch phase {
        case .ask: Color(laa: darkTokens.second)
        case .operating: Color(laa: darkTokens.accent)
        default: Color(laa: darkTokens.textMuted)
        }
    }

    static func effective(_ state: LAASkyDiveStepState, isStale: Bool) -> LAASkyDiveStepState {
        guard isStale, state.usePhase == .ask else { return state }
        return LAASkyDiveStepState(phase: LAAPhoneUsePhase.expired.rawValue)
    }
}

/// Drop-in Lock Screen & Notification Banner view for `LAAPhoneUseLiveActivity`.
struct LAASkyDiveLockScreenBannerView: View {
    let attributes: LAAPhoneUseAttributes
    let state: LAASkyDiveStepState

    private var tokens: LAAThemeColors { LAASkyDiveDynamicIslandContent.darkTokens }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: LAATokens.LAARadius.card, style: .continuous)

        VStack(alignment: .leading, spacing: LAASpace.s12) {
            HStack(alignment: .center, spacing: LAASpace.s12) {
                LAASkyDiveAgentDisc(phase: state.usePhase, size: 40)

                LAASkyDiveHeadlineView(
                    attributes: attributes,
                    state: state,
                    maxFontScale: LAASkyDiveDynamicIslandContent.lockScreenMaxScale
                )
                    .layoutPriority(1)

                Spacer(minLength: LAASpace.s8)

                // Spatially separated trailing slot holds Stop (never placed in the Allow row)
                LAASkyDiveTrailingControlView(
                    attributes: attributes,
                    state: state,
                    maxFontScale: LAASkyDiveDynamicIslandContent.lockScreenMaxScale
                )
                    .frame(maxWidth: 88, alignment: .trailing)
            }

            if state.usePhase == .operating {
                LAASkyDiveStepProgressBar(state: state)
            } else if state.usePhase == .ask {
                LAASkyDivePermissionRow(
                    attributes: attributes,
                    maxFontScale: LAASkyDiveDynamicIslandContent.lockScreenMaxScale
                )
            }
        }
        .padding(LAASpace.s16)
        .background(cardShape.fill(Color(laa: tokens.surface)))
        .overlay {
            cardShape.strokeBorder(Color(laa: tokens.rule), lineWidth: LAAStroke.rule)
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.skydive.lockscreen")
    }
}

/// Compact Leading: agent disc with crisp phase arc ring (`24pt`).
struct LAASkyDiveCompactLeadingView: View {
    let phase: LAAPhoneUsePhase

    var body: some View {
        LAASkyDiveAgentDisc(phase: phase, size: LAASpace.s24)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: LAAPhoneUseView.status(phase)))
    }
}

/// Compact Trailing: 5-bar live voice/action waveform while operating, or countdown timer while asking.
struct LAASkyDiveCompactTrailingView: View {
    let attributes: LAAPhoneUseAttributes
    let state: LAASkyDiveStepState

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @ScaledMetric(relativeTo: .caption) private var labelSize: CGFloat = CGFloat(LAACanvas.iphone.label)

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private var labelFontSize: CGFloat {
        LAASkyDiveDynamicIslandContent.clampedFontSize(
            scaled: labelSize,
            base: CGFloat(LAACanvas.iphone.label),
            maxScale: LAASkyDiveDynamicIslandContent.dynamicIslandMaxScale
        )
    }

    var body: some View {
        switch state.usePhase {
        case .operating:
            LAASkyDiveWaveformView(
                level: state.activityLevel ?? 0.65,
                stepIndex: state.stepIndex ?? 1,
                tint: LAASkyDiveDynamicIslandContent.phaseTint(.operating),
                reduceMotion: reduceMotion
            )
            .frame(maxWidth: LAASpace.s48, alignment: .trailing)
        case .ask:
            LAASkyDiveClockView(attributes: attributes, state: state)
                .font(.system(size: labelFontSize, weight: .semibold))
                .monospacedDigit()
                .frame(maxWidth: LAASpace.s48, alignment: .trailing)
        default:
            Image(systemName: LAAPhoneUseView.symbol(state.usePhase))
                .font(.system(size: labelFontSize, weight: .semibold))
                .foregroundStyle(LAASkyDiveDynamicIslandContent.phaseTint(state.usePhase))
                .accessibilityHidden(true)
        }
    }
}

/// Expanded Dynamic Island Center: agent name, live step progress (`2/4 · Cropping photo`), and purpose.
struct LAASkyDiveHeadlineView: View {
    let attributes: LAAPhoneUseAttributes
    let state: LAASkyDiveStepState
    var maxFontScale: CGFloat = LAASkyDiveDynamicIslandContent.dynamicIslandMaxScale

    @ScaledMetric(relativeTo: .caption) private var labelSize: CGFloat = CGFloat(LAACanvas.iphone.label)
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = CGFloat(LAACanvas.iphone.body)

    private var tokens: LAAThemeColors { LAASkyDiveDynamicIslandContent.darkTokens }

    private var labelFontSize: CGFloat {
        LAASkyDiveDynamicIslandContent.clampedFontSize(
            scaled: labelSize,
            base: CGFloat(LAACanvas.iphone.label),
            maxScale: maxFontScale
        )
    }

    private var bodyFontSize: CGFloat {
        LAASkyDiveDynamicIslandContent.clampedFontSize(
            scaled: bodySize,
            base: CGFloat(LAACanvas.iphone.body),
            maxScale: maxFontScale
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: attributes.who)
                .font(.system(size: labelFontSize, weight: .semibold))
                .foregroundStyle(Color(laa: tokens.textMuted))
                .lineLimit(1)

            Text(verbatim: primaryLine)
                .font(.system(size: bodyFontSize, weight: .semibold))
                .foregroundStyle(Color(laa: tokens.text))
                .lineLimit(1)
                .truncationMode(.tail)

            Text(verbatim: attributes.purpose)
                .font(.system(size: labelFontSize, weight: .regular))
                .foregroundStyle(Color(laa: tokens.textMuted))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
    }

    private var primaryLine: String {
        if state.usePhase == .operating, let progress = state.formattedProgressLine {
            return progress
        }
        return LAAPhoneUseView.status(state.usePhase)
    }
}

/// Expanded Dynamic Island Trailing: spatially isolated `Stop` control + elapsed/countdown clock.
struct LAASkyDiveTrailingControlView: View {
    let attributes: LAAPhoneUseAttributes
    let state: LAASkyDiveStepState
    var maxFontScale: CGFloat = LAASkyDiveDynamicIslandContent.dynamicIslandMaxScale

    @ScaledMetric(relativeTo: .caption) private var labelSize: CGFloat = CGFloat(LAACanvas.iphone.label)
    @ScaledMetric(relativeTo: .footnote) private var smallSize: CGFloat = CGFloat(LAACanvas.iphone.small)

    private var tokens: LAAThemeColors { LAASkyDiveDynamicIslandContent.darkTokens }

    private var labelFontSize: CGFloat {
        LAASkyDiveDynamicIslandContent.clampedFontSize(
            scaled: labelSize,
            base: CGFloat(LAACanvas.iphone.label),
            maxScale: maxFontScale
        )
    }

    private var smallFontSize: CGFloat {
        LAASkyDiveDynamicIslandContent.clampedFontSize(
            scaled: smallSize,
            base: CGFloat(LAACanvas.iphone.small),
            maxScale: maxFontScale
        )
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: state.usePhase == .operating ? 0 : LAASpace.s4) {
            if state.usePhase == .operating {
                Button(intent: LAAPhoneUseAnswerIntent(requestID: attributes.requestID, answer: .stop)) {
                    Text(verbatim: LAACopy.phoneUseStop)
                        .font(Font.system(size: labelFontSize, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(Color(laa: tokens.text))
                        .padding(.horizontal, LAASpace.s12)
                        .padding(.vertical, LAASpace.s8)
                        .background(
                            RoundedRectangle(cornerRadius: LAATokens.LAARadius.button, style: .continuous)
                                .fill(Color(laa: tokens.wash))
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: LAATokens.LAARadius.button, style: .continuous)
                                .strokeBorder(Color(laa: LAASemantic.dark.critical), lineWidth: LAAStroke.rule)
                        }
                        .frame(minWidth: LAAControl.IPhone.hitArea, minHeight: LAAControl.IPhone.hitArea, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.phoneUse.stop")
            }

            LAASkyDiveClockView(attributes: attributes, state: state)
                .font(.system(size: smallFontSize, weight: .semibold))
                .monospacedDigit()
        }
    }
}

/// Expanded Dynamic Island Bottom (`.ask` phase): `Deny` + `Allow` pair.
/// Never shares layout coordinates with `Stop`.
struct LAASkyDivePermissionRow: View {
    let attributes: LAAPhoneUseAttributes
    var maxFontScale: CGFloat = LAASkyDiveDynamicIslandContent.dynamicIslandMaxScale

    @ScaledMetric(relativeTo: .footnote) private var smallSize: CGFloat = CGFloat(LAACanvas.iphone.small)

    private var tokens: LAAThemeColors { LAASkyDiveDynamicIslandContent.darkTokens }

    private var smallFontSize: CGFloat {
        LAASkyDiveDynamicIslandContent.clampedFontSize(
            scaled: smallSize,
            base: CGFloat(LAACanvas.iphone.small),
            maxScale: maxFontScale
        )
    }

    var body: some View {
        HStack(spacing: LAASpace.s8) {
            actionButton(title: LAACopy.phoneUseDeny, answer: .deny, prominent: false)
            actionButton(title: LAACopy.phoneUseAllow, answer: .allow, prominent: true)
        }
        .accessibilityElement(children: .contain)
    }

    private func actionButton(title: String, answer: LAAPhoneUseAnswer, prominent: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: LAATokens.LAARadius.button, style: .continuous)
        return Button(intent: LAAPhoneUseAnswerIntent(requestID: attributes.requestID, answer: answer)) {
            Text(verbatim: title)
                .font(.system(size: smallFontSize, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(prominent ? Color(laa: tokens.onAccent) : Color(laa: tokens.text))
                .frame(maxWidth: .infinity)
                .frame(minHeight: LAAControl.IPhone.secondary.height)
                .background(shape.fill(prominent ? Color(laa: tokens.accentFill) : Color(laa: tokens.wash)))
                .overlay {
                    shape.strokeBorder(
                        prominent ? Color(laa: tokens.accent) : Color(laa: tokens.rule),
                        lineWidth: LAAStroke.rule
                    )
                }
                .frame(minWidth: LAAControl.IPhone.hitArea, minHeight: LAAControl.IPhone.hitArea)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("laa.phoneUse.\(answer.rawValue)")
    }
}

/// Expanded Dynamic Island Bottom (`.operating` phase): hairline step rail + 5-bar waveform meter.
struct LAASkyDiveStepProgressBar: View {
    let state: LAASkyDiveStepState

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var tokens: LAAThemeColors { LAASkyDiveDynamicIslandContent.darkTokens }

    var body: some View {
        HStack(spacing: LAASpace.s12) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let filled = width * CGFloat(max(0.08, state.stepRatio))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: LAATokens.LAARadius.small, style: .continuous)
                        .fill(Color(laa: tokens.wash))
                        .frame(height: LAASpace.s4)

                    RoundedRectangle(cornerRadius: LAATokens.LAARadius.small, style: .continuous)
                        .fill(Color(laa: tokens.accent))
                        .frame(width: filled, height: LAASpace.s4)
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: LAASpace.s16)

            LAASkyDiveWaveformView(
                level: state.activityLevel ?? 0.65,
                stepIndex: state.stepIndex ?? 1,
                tint: Color(laa: tokens.accent),
                reduceMotion: reduceMotion
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: state.formattedProgressLine ?? LAACopy.phoneUseOperating))
    }
}

// MARK: - Subcomponents (Agent Disc, 5-Bar Waveform, Clock)

struct LAASkyDiveAgentDisc: View {
    let phase: LAAPhoneUsePhase
    let size: CGFloat

    private var tokens: LAAThemeColors { LAASkyDiveDynamicIslandContent.darkTokens }

    var body: some View {
        let tint = LAASkyDiveDynamicIslandContent.phaseTint(phase)
        ZStack {
            Circle()
                .fill(Color(laa: tokens.bg))

            // LAA Logos Arc + phase indicator stroke (1.5pt)
            LAASkyDiveArcGlyph()
                .stroke(tint, style: StrokeStyle(lineWidth: LAAStroke.icon, lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.56, height: size * 0.56)

            Circle()
                .strokeBorder(tint.opacity(0.65), lineWidth: LAAStroke.rule)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 5-bar voice/action waveform meter rendered deterministically from `level` and `stepIndex`
/// so ActivityKit widget snapshots stay crisp and zero-flicker (and completely calm under Reduce Motion).
struct LAASkyDiveWaveformView: View {
    let level: Double
    let stepIndex: Int
    let tint: Color
    let reduceMotion: Bool

    private static let baseProfile: [CGFloat] = [0.42, 0.78, 1.0, 0.72, 0.46]

    var body: some View {
        let clamped = CGFloat(min(1.0, max(0.2, level)))
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<5, id: \.self) { idx in
                let shiftedIndex = reduceMotion ? idx : (idx + max(0, stepIndex)) % 5
                let weight = Self.baseProfile[shiftedIndex]
                let barHeight = max(LAASpace.s4, LAASpace.s16 * weight * clamped)
                Rectangle()
                    .fill(tint)
                    .frame(width: 2.5, height: barHeight)
            }
        }
        .frame(height: LAASpace.s16)
        .accessibilityHidden(true)
    }
}

private struct LAASkyDiveClockView: View {
    let attributes: LAAPhoneUseAttributes
    let state: LAASkyDiveStepState

    private var tokens: LAAThemeColors { LAASkyDiveDynamicIslandContent.darkTokens }

    var body: some View {
        let now = Date.now
        switch state.usePhase {
        case .ask where attributes.answerBy.isFinite && now < attributes.answerDate && attributes.answerDate < Date.distantFuture:
            Text(timerInterval: now...attributes.answerDate, countsDown: true)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(Color(laa: LAASemantic.dark.caution))
        case .operating where now < Date.distantFuture:
            let start = operatingStart(now: now)
            Text(timerInterval: start...Date.distantFuture, countsDown: false)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(Color(laa: tokens.accent))
        default:
            EmptyView()
        }
    }

    private func operatingStart(now: Date) -> Date {
        // Only past Unix seconds can start an elapsed timer; reject millisecond payloads too.
        guard let since = state.since, since.isFinite, 0 < since, since < now.timeIntervalSince1970 else { return now }
        return Date(timeIntervalSince1970: since)
    }
}

private struct LAASkyDiveArcGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) * 0.44
        var p = Path()
        p.addArc(center: center, radius: r, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.midY + r * 0.35))
        p.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.28, y: rect.midY + r * 0.35))
        return p
    }
}
#endif
