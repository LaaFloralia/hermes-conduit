#if LAA_BUILD
import LAAKit
import SwiftUI

/// A single value for each tap. Auto does not discard the last manual route.
struct LAAProjectSelection: Equatable, Sendable {
    enum Mode: String, CaseIterable { case chat = "Chat", task = "Task", auto = "Auto" }

    var mode: Mode {
        get { automatic ? .auto : (surface == .task ? .task : .chat) }
        set {
            automatic = newValue == .auto
            if !automatic { surface = newValue == .task ? .task : .chat }
        }
    }

    var surface: LAAChatProject.Surface
    var model: LAAChatProject.Model
    var thinking: LAAChatProject.ThinkingLevel
    var automatic: Bool

    static let unconfirmed = "選択が反映されませんでした。Bridge の接続とバージョンをご確認ください。"
    var wireEffort: LAAChatProject.ThinkingLevel? { surface == .chat ? thinking : nil }
    var modeTitle: String { automatic ? "Auto" : surface.shortLabel }

    init(_ project: LAAChatProject? = nil) {
        surface = project?.surface ?? .chat
        model = project?.model ?? .carbon
        thinking = project?.thinking ?? (model == .carbon ? .high : .standard)
        automatic = project?.autoRoute == true
    }

    func matches(_ project: LAAChatProject) -> Bool {
        surface == project.surface && model == project.model && wireEffort == project.thinking
            && automatic == (project.autoRoute == true)
    }
}

extension LAAChatProject.ThinkingLevel {
    /// Visual grades only; Medium still travels as `standard` on the wire.
    var visualStep: LAASelectionStep {
        switch self {
        case .low: .plain
        case .standard: .xhigh
        case .high: .max
        }
    }
}

struct LAAChatProjectControls: View {
    @Binding var selection: LAAProjectSelection

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: LAASpace.s8) { modes; options }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) { modes; options }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modes: some View {
        Picker(selection: $selection.mode) {
            ForEach(LAAProjectSelection.Mode.allCases, id: \.self) { option in
                Text(verbatim: option.rawValue).tag(option)
            }
        } label: { Text(verbatim: "Surface") }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: 3 * (LAASpacing.minimumTouchTarget + LAASpace.s16))
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .accessibilityValue(Text(verbatim: selection.modeTitle))
        .accessibilityIdentifier("laa.chatProject.surface")
    }

    private var options: some View {
        LAAGlassClusterScope(spacing: LAASpace.s8) {
            LAAWrapRow {
                if selection.automatic {
                    Text(verbatim: "メッセージごとに自動選択")
                        .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                } else {
                    control("Model", value: selection.model.title, id: "model") {
                        LAAModelCapsule(model: selection.model.markIdentifier, provider: "gemini", name: selection.model.title)
                    } choices: {
                        ForEach(LAAChatProject.Model.allCases, id: \.self) { model in
                            Button { choose { $0.model = model } } label: {
                                if model == selection.model { Label(model.title, systemImage: "checkmark") }
                                else { Text(verbatim: model.title) }
                            }
                        }
                    }
                    if selection.surface == .chat {
                        control("Effort", value: selection.thinking.title, id: "effort") {
                            LAAEffortCapsule(effort: selection.thinking.effort,
                                             tone: LAAModelRank.of(selection.model.markIdentifier).tone,
                                             visualStep: selection.thinking.visualStep)
                        } choices: {
                            if let note = LAAChatModelCatalog.effortCeilingNote(model: selection.model.markIdentifier) {
                                LAAMenuReason(text: note)
                            }
                            ForEach(LAAChatProject.ThinkingLevel.allCases, id: \.self) { level in
                                Button { choose { $0.thinking = level } } label: {
                                    if selection.thinking == level { Label(level.title, systemImage: "checkmark") }
                                    else { Text(verbatim: level.title) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Visual sizes are the shared model and effort capsules. Do not let one
    /// Menu adopt Form's bordered style or stretch to fill the available row.
    private func control(_ label: String, value: String, id: String,
                         @ViewBuilder face: () -> some View, @ViewBuilder choices: () -> some View) -> some View {
        Menu { choices() } label: {
            face()
                .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityIdentifier("laa.chatProject." + id)
    }

    private func choose(_ change: (inout LAAProjectSelection) -> Void) {
        var next = selection
        change(&next)
        Haptics.selection()
        guard next != selection else { return }
        selection = next
    }
}

struct LAAChatProjectUsage: View {
    let status: LAAUltraAccountStatus

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: LAASpace.s16) { windows }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: LAASpace.s8) { windows }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.chatProject.ultra1Meter")
    }

    @ViewBuilder private var windows: some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: status.fresh ? "Usage" : "Usage · 前回").laaTextStyle(.note)
            if let priority = status.queuePriority {
                HStack(spacing: LAASpace.s4) {
                    ForEach(1...2, id: \.self) { level in
                        Rectangle().fill(priority >= level ? LAAColor.link : LAAColor.separator)
                            .frame(width: LAASpace.s8, height: LAAComponentToken.Meter.barHeight)
                    }
                    Text(verbatim: priority == 2 ? "優先" : "通常").laaTextStyle(.note)
                }
            }
        }
        .foregroundStyle(LAAColor.secondaryText)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.chatProject.priority")
        meter("5h", status.fiveHour?.usedPercent)
        meter("週", status.weekly?.usedPercent)
    }

    private func meter(_ label: String, _ value: Int?) -> some View {
        let pct = value.flatMap { (0...100).contains($0) ? $0 : nil }
        let ink = (pct ?? -1) >= status.budgetPct ? LAAColor.caution : LAAColor.link
        return VStack(alignment: .leading, spacing: LAASpace.s4) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: label).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                Spacer(minLength: 0)
                Text(verbatim: pct.map { "\($0)%" } ?? "—")
                    .laaTextStyle(.rowTitle).fontWeight(.semibold).monospacedDigit()
                    .foregroundStyle((pct ?? -1) >= status.budgetPct ? LAAColor.caution : LAAColor.text)
            }
            // These are USED percentages. The Kit's remaining-capacity meter
            // would invert both the direction and the warning threshold.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(LAAColor.separator).frame(height: LAAComponentToken.Meter.track)
                    if let pct {
                        let x = proxy.size.width * CGFloat(pct) / 100
                        Rectangle().fill(ink).frame(width: x, height: LAAComponentToken.Meter.line)
                        let dot = LAAComponentToken.Meter.dot
                        Circle().fill(ink).frame(width: dot, height: dot)
                            .offset(x: min(proxy.size.width - dot, max(0, x - dot / 2)))
                    }
                }.frame(height: LAAComponentToken.Meter.dot)
            }
            .frame(height: LAAComponentToken.Meter.dot)
            .accessibilityHidden(true)
        }
        .frame(minWidth: LAASpacing.minimumTouchTarget * 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label == "5h" ? "5時間の使用率" : "週間使用率"))
        .accessibilityValue(Text(verbatim: pct.map { "\($0)%" } ?? "未取得"))
    }
}
#endif
