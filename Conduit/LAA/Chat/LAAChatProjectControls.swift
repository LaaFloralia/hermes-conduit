#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAChatProjectControls: View {
    @Binding var surface: LAAChatProject.Surface
    @Binding var model: LAAChatProject.Model
    @Binding var thinking: LAAChatProject.ThinkingLevel
    @Binding var automatic: Bool
    var changed: () -> Void = {}

    var body: some View {
        LAAGlassClusterScope(spacing: LAASpace.s8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: LAASpace.s8) { mode; manual }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: LAASpace.s4) { mode; manual }
            }
        }
    }

    private var mode: some View {
        Menu {
            Button {
                automatic = true
                changed()
            } label: {
                Label { Text(verbatim: "Auto（実験）") } icon: {
                    Image(systemName: automatic ? "checkmark" : "sparkles")
                }
            }
            ForEach(LAAChatProject.Surface.allCases, id: \.self) { option in
                Button {
                    automatic = false
                    surface = option
                    changed()
                } label: {
                    Label(option.title, systemImage: !automatic && surface == option ? "checkmark" : option.symbol)
                }
            }
        } label: {
            LAAModelCapsule(model: nil, provider: nil, name: automatic ? "Auto" : surface.shortLabel)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "Surface"))
        .accessibilityValue(Text(verbatim: automatic ? "Auto" : surface.title))
        .accessibilityIdentifier("laa.chatProject.surface")
    }

    @ViewBuilder private var manual: some View {
        if automatic {
            Text(verbatim: "メッセージごとに自動選択")
                .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
        } else if surface == .chat {
            LAAModelEffortPickers(model: model.markIdentifier, provider: "gemini", effort: thinking.effort,
                                  name: model.title, identifier: "laa.chatProject", expandHitTargets: true) {
                modelChoices
            } effortMenu: {
                ForEach(LAAChatProject.ThinkingLevel.allCases, id: \.self) { level in
                    Button {
                        thinking = level
                        changed()
                    } label: {
                        if thinking == level { Label(level.title, systemImage: "checkmark") }
                        else { Text(verbatim: level.title) }
                    }
                }
            }
        } else {
            // Task/VM exposes the model, but no thinking-level control.
            Menu { modelChoices } label: {
                LAAModelCapsule(model: model.markIdentifier, provider: "gemini", name: model.title)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden).buttonStyle(.plain)
            .accessibilityIdentifier("laa.chatProject.model")
        }
    }

    private var modelChoices: some View {
        ForEach(LAAChatProject.Model.allCases, id: \.self) { choice in
            Button {
                model = choice
                changed()
            } label: {
                if model == choice { Label(choice.title, systemImage: "checkmark") }
                else { Text(verbatim: choice.title) }
            }
        }
    }
}

struct LAAChatProjectUsage: View {
    let status: LAAUltraAccountStatus

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: LAASpace.s16) { windows }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: LAASpace.s4) { windows }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.chatProject.ultra1Meter")
    }

    @ViewBuilder private var windows: some View {
        Text(verbatim: status.fresh ? "Usage" : "Usage · 前回")
            .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
        meter("5h", status.fiveHour?.usedPercent)
        meter("週", status.weekly?.usedPercent)
    }

    private func meter(_ label: String, _ value: Int?) -> some View {
        let ink = (value ?? -1) >= status.budgetPct ? LAAColor.caution : LAAColor.link
        return HStack(spacing: LAASpace.s4) {
            ZStack {
                Circle().stroke(LAAColor.separator, lineWidth: LAAStroke.rule)
                if let value {
                    Circle().trim(from: 0, to: CGFloat(min(100, max(0, value))) / 100)
                        .stroke(ink, lineWidth: 2).rotationEffect(.degrees(-90))
                }
            }
            .frame(width: LAASpace.s16, height: LAASpace.s16)
            .accessibilityHidden(true)
            Text(verbatim: label).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: value.map { "\($0)%" } ?? "—")
                .laaTextStyle(.rowTitle).fontWeight(.semibold).monospacedDigit()
                .foregroundStyle((value ?? -1) >= status.budgetPct ? LAAColor.caution : LAAColor.text)
        }
    }
}
#endif
