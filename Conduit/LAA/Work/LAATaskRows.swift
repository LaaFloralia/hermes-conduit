#if LAA_BUILD
import SwiftUI
import LAAKit

/// The box a task starts with. It only picks the task for the 完了 button
/// under the list's controls and writes nothing: completing takes that
/// button (owner, 2026-11-12, after a tap on the old circle completed two
/// tasks by mistake). Several can be picked. A task whose session is still
/// running draws it dashed and cannot be picked.
struct LAATaskSelectBox: View {
    let state: State
    let priority: Int
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var scaled: CGFloat = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Grows with the text up to 24 pt: past that the box outgrew its 44 pt
    /// target, crossed the screen margin and covered the task number.
    private var size: CGFloat { min(scaled, 24) }

    enum State: Equatable { case open, picked, blocked }

    var body: some View {
        Button(action: action) {
            ZStack {
                let shape = Circle()
                switch state {
                case .picked:
                    shape.fill(LAAColor.filledButton)
                    Image(systemName: "checkmark")
                        .font(.system(size: size * 0.52, weight: .bold))
                        .foregroundStyle(LAAColor.filledButtonText)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
                case .open:
                    shape.strokeBorder(priority == 1 ? LAAColor.attention : LAAColor.secondaryText.opacity(0.6),
                                       lineWidth: 1.5)
                case .blocked:
                    shape.strokeBorder(LAAColor.secondaryText.opacity(0.45),
                                       style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2.5]))
                }
            }
            .frame(width: size, height: size)
            // The circle is crisp and minimal (work-good); the target stays 44 pt.
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: state)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "Select"))
        .accessibilityValue(Text(verbatim: state == .picked ? "Selected" : ""))
        .accessibilityAddTraits(state == .picked ? .isSelected : [])
        .accessibilityHint(Text(verbatim: state == .blocked ? LAATaskRunCopy.runningReason : ""))
    }
}

/// What the picked boxes do, under the list's controls: how many are picked,
/// a way to clear them, and the one button that completes them all. Drawn
/// only while something is picked. No key presses it: on the Mac the list
/// takes focus with its first row open, so a stray key must not complete.
struct LAATaskBatchBar: View {
    let count: Int
    /// While the completions are being sent: how many are done of how many.
    let progress: LAATaskBatchProgress?
    let enabled: Bool
    let clear: () -> Void
    let complete: () -> Void
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 32

    var body: some View {
        HStack(spacing: LAASpacing.x1) {
            LAAChromeIconButton(icon: .close, label: "Clear Selection", identifier: "work.tasks.clearSelection",
                                tint: LAAColor.secondaryText, action: clear)
                .disabled(progress != nil)
                .padding(.leading, -6)
            Text(verbatim: "\(count)件を選択中")
                .laaTextStyle(.secondary).monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(1)
                .accessibilityIdentifier("work.tasks.selectionCount")
            Spacer(minLength: LAASpacing.x2)
            Button(action: complete) {
                HStack(spacing: 6) {
                    if progress != nil {
                        ProgressView().controlSize(.mini).tint(LAAColor.filledButtonText)
                    } else {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                    }
                    Text(verbatim: progress.map { LAATaskRunCopy.batchProgress(done: $0.done, total: $0.total) }
                         ?? LAATaskRunCopy.batchButton(count: count))
                        .lineLimit(1).monospacedDigit()
                }
                .laaTextStyle(.secondary).fontWeight(.semibold)
                .foregroundStyle(LAAColor.filledButtonText)
                .padding(.horizontal, LAASpacing.x4)
                .frame(minHeight: height)
                .background(LAAColor.filledButton.opacity(enabled || progress != nil ? 1 : 0.45),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(minHeight: LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled || progress != nil)
            .accessibilityIdentifier("work.tasks.completeSelected")
        }
    }
}

struct LAATaskBatchProgress: Equatable {
    var done: Int
    let total: Int
}

/// One task. Number, title, then a quiet line of what matters: who has it,
/// how far the AI got, when it is due and how urgent it is. Nothing is drawn
/// for an empty value, so most of the owner's own rows stay one line.
struct LAATaskRow: View, Equatable {
    let row: LAATaskRowModel
    /// The genre's dot in the meta line, when the sections are not genres.
    let showsGenre: Bool
    /// Its box is ticked: picked for the 完了 button, not completed.
    let picked: Bool
    /// Open in the Mac's detail column.
    let selected: Bool
    let desktop: Bool
    var toggle: () -> Void = {}
    var open: () -> Void = {}

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.showsGenre == rhs.showsGenre && lhs.picked == rhs.picked
            && lhs.selected == rhs.selected && lhs.desktop == rhs.desktop
    }

    @State private var hovered = false

    private var boxState: LAATaskSelectBox.State {
        picked ? .picked : row.completionBlocked ? .blocked : .open
    }

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            if !row.task.isArchived {
                LAATaskSelectBox(state: boxState, priority: row.task.priority, action: toggle)
                    .padding(.leading, desktop ? -8 : -12)
                    .accessibilityIdentifier("work.task.select.\(row.id)")
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                    LAATaskNumberLabel(task: row.task)
                    Button(action: open) {
                        Text(verbatim: row.title)
                            .laaTextStyle(.body).fontWeight(.regular)
                            .foregroundStyle(LAAColor.text)
                            .lineLimit(desktop ? 2 : 3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(LAATaskFullTitleLabel(full: row.task.title, shown: row.title))
                    .accessibilityIdentifier(desktop ? "work.task.\(row.id)" : "work.task.title.\(row.id)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if hasMeta { meta.padding(.leading, numberIndent) }
            }
            .padding(.vertical, desktop ? 10 : 12)
        }
        .padding(.horizontal, desktop ? LAASpacing.x3 : 0)
        .background {
            if desktop {
                // The open row keeps the selection fill; a picked one takes a
                // lighter teal, so both read at once.
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? LAAColor.selectionFill : picked ? LAAColor.link.opacity(0.10)
                          : hovered ? LAAColor.subtleSurface.opacity(0.7) : .clear)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { if desktop { hovered = $0 } }
    }

    /// The meta line starts under the title, not under the number: the
    /// number column's width (`LAATaskNumberLabel`) and the gap after it.
    @ScaledMetric(relativeTo: .footnote) private var numberWidth: CGFloat = 34
    private var numberIndent: CGFloat { row.number == nil ? 0 : numberWidth + LAASpacing.x2 }

    private var hasMeta: Bool {
        showsGenre || row.staffName != nil || row.status != nil || row.due != nil || row.task.priority != 0
    }

    private var meta: some View {
        // Wraps rather than truncating when Dynamic Type grows.
        LAATaskMetaFlow(spacing: LAASpacing.x3, lineSpacing: LAASpacing.x1) {
            if showsGenre {
                HStack(spacing: 4) {
                    Circle().fill(row.genre.tint).frame(width: 7, height: 7)
                    Text(verbatim: row.genre.title).foregroundStyle(LAAColor.secondaryText)
                }
            }
            if let name = row.staffName {
                HStack(spacing: 4) {
                    if let staff = row.staff { LAAStaffStill(staff: staff, size: 17) }
                    Text(verbatim: name).foregroundStyle(LAAColor.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: "担当 \(name)"))
            }
            if let status = row.status { LAATaskStatusBadge(status: status, taskID: row.id) }
            if let due = row.due { LAATaskDueLabel(due: due) }
            if row.task.priority != 0 { LAATaskPriorityMark(value: row.task.priority) }
        }
        .laaTextStyle(.secondary)
        .lineLimit(1)
    }
}

/// A run's status: minimal geometric indicator + plain text in the meta line
/// matching LAA `work-good` specimen (no chip or pill background).
struct LAATaskStatusBadge: View {
    let status: LAATaskRunStatus
    let taskID: String

    var body: some View {
        let label = HStack(spacing: 5) {
            if status.tone == .attention {
                Image(systemName: "arrowtriangle.up.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 7, height: 7)
                    .foregroundStyle(status.color)
            } else {
                Circle()
                    .fill(status.color)
                    .frame(width: 6, height: 6)
            }
            Text(verbatim: status.label).lineLimit(1)
                .fontWeight(status.tone == .quiet ? .regular : .medium)
                .foregroundStyle(status.tone == .quiet ? LAAColor.secondaryText : status.color)
        }
        if let session = status.sessionID {
            // The same handler the deep link uses.
            Button {
                guard let url = URL(string: "laa://work/sessions/\(session)") else { return }
                LAAWorkLinkRequest.shared.open(url)
            } label: { label }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isLink)
                .accessibilityLabel(Text(verbatim: "状態 \(status.label)。会話を開く"))
                .accessibilityIdentifier("work.task.status.\(taskID)")
        } else {
            label.accessibilityIdentifier("work.task.status.\(taskID)")
        }
    }
}

struct LAATaskDueLabel: View {
    let due: LAATaskDue

    var body: some View {
        let color: Color = switch due.tone {
        case .overdue, .today: LAAColor.attention
        case .soon: LAAColor.link
        case .later: LAAColor.secondaryText
        }
        HStack(spacing: 3) {
            Image(systemName: due.tone == .overdue ? "exclamationmark.circle" : "calendar")
                .imageScale(.small)
            Text(verbatim: due.label)
        }
        .fontWeight(due.tone == .overdue || due.tone == .today ? .semibold : .regular)
        .foregroundStyle(color)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "期限 \(due.label)\(due.tone == .overdue ? "、期限切れ" : "")"))
    }
}

/// Linear's bars: three steps for 高・中・低, a filled mark for 緊急.
struct LAATaskPriorityMark: View {
    let value: Int

    var body: some View {
        Group {
            if value == 1 {
                Image(systemName: "exclamationmark.square.fill").foregroundStyle(LAAColor.attention)
            } else {
                Image(systemName: "cellularbars", variableValue: LAATaskPriorityGlyph.level(value))
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .imageScale(.small)
        .accessibilityLabel(Text(verbatim: "優先度 \(LAALinearTask.priorityLabel(value))"))
    }
}

/// A section's header: tracked editorial label + count with hairline bottom
/// rule matching LAA `work-good` specimen (no filled header bar or tile).
struct LAATaskSectionHeader: View {
    let section: LAATaskSection
    let folded: Bool
    let toggle: () -> Void
    @ScaledMetric(relativeTo: .footnote) private var mark: CGFloat = 18

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 0) {
                HStack(spacing: LAASpacing.x2) {
                    if let staff = section.staff {
                        LAAStaffStill(staff: staff, size: mark)
                    } else if let symbol = section.symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    Text(verbatim: section.title)
                        .laaTextStyle(.note)
                        .fontWeight(.medium)
                        .tracking(0.8)
                        .foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: "\(section.rows.count)")
                        .laaTextStyle(.note).monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText.opacity(0.75))
                    Spacer(minLength: LAASpacing.x2)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LAAColor.secondaryText.opacity(0.8))
                        .rotationEffect(.degrees(folded ? -90 : 0))
                }
                .padding(.top, LAASpacing.x4)
                .padding(.bottom, LAASpacing.x2)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .accessibilityLabel(Text(verbatim: "\(section.title)、\(section.rows.count)件"))
        .accessibilityValue(Text(verbatim: folded ? "Collapsed" : "Expanded"))
        .accessibilityHint(Text(verbatim: folded ? "Expand" : "Collapse"))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("work.tasks.section.\(section.id)")
    }
}

/// The list's controls on one line (owner, 2026-11-14): the range as two
/// glass toggles, 自分が作成 and 自分が担当, then, beside the grouping, one
/// glass menu with the rows' count that holds the quick filters and the
/// archive. The quick filters used to take a second line of chips, which
/// pushed the rows down. The capsules never truncate: when the line does not
/// fit at full width (a 402 pt phone), the grouping keeps only its icon.
struct LAATaskControls: View {
    @Binding var filter: LAALinearTaskFilter
    @Binding var grouping: LAATaskGrouping
    @Binding var quick: LAATaskQuickFilter
    @Binding var archived: Bool
    /// Rows before the quick filter, by quick filter.
    let counts: [LAATaskQuickFilter: Int]
    /// The rows on screen, which the menu shows for the archive.
    let shown: Int
    let allFolded: Bool
    let foldAll: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(groupingTitle: true)
            line(groupingTitle: false)
            // Large text: the range on one line, the view and grouping on the next.
            VStack(alignment: .leading, spacing: 0) {
                if !archived {
                    HStack(spacing: LAASpacing.x3) {
                        ForEach(LAALinearTaskFilter.toggles) { option in toggle(option) }
                    }
                }
                HStack(spacing: LAASpacing.x3) {
                    viewMenu
                    Spacer(minLength: LAASpacing.x2)
                    groupingMenu(title: false)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: filter)
    }

    private func line(groupingTitle: Bool) -> some View {
        HStack(spacing: LAASpacing.x3) {
            // The archive is not cut by the range, so the toggles step aside.
            if !archived {
                ForEach(LAALinearTaskFilter.toggles) { option in toggle(option) }
            }
            Spacer(minLength: LAASpacing.x2)
            viewMenu
            groupingMenu(title: groupingTitle)
        }
    }

    private func change(_ body: () -> Void) {
        if reduceMotion { body() } else { withAnimation(.snappy(duration: 0.22), body) }
    }

    private func toggle(_ option: LAALinearTaskFilter) -> some View {
        let lit = filter == option
        return Button {
            change { filter = filter.toggling(option) }
        } label: {
            Text(verbatim: option.title)
                .laaTextStyle(.secondary).fontWeight(lit ? .semibold : .regular)
                .foregroundStyle(lit ? LAAColor.link : LAAColor.secondaryText)
                .fixedSize()
                .modifier(LAATaskControlFace(selected: lit))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(lit ? .isSelected : [])
        .accessibilityValue(Text(verbatim: lit ? "On" : "Off"))
        .accessibilityIdentifier("work.tasks.filter.\(option.rawValue)")
    }

    private var viewTitle: String { archived ? LAACopy.WorkTab.archived : quick.title }
    private var viewCount: Int { archived ? shown : counts[quick] ?? 0 }

    /// What is shown, with how many: すべて, the quick filters that have rows,
    /// and the archive under a divider.
    private var viewMenu: some View {
        Menu {
            ForEach(LAATaskQuickFilter.allCases) { option in
                let count = counts[option] ?? 0
                if option == .all || count > 0 || (!archived && option == quick) {
                    LAAWorkPickerItem(title: "\(option.title)　\(count)", selected: !archived && option == quick,
                                      identifier: "work.tasks.quick.\(option.rawValue)") {
                        change { archived = false; quick = option }
                    }
                }
            }
            Divider()
            LAAWorkPickerItem(title: LAACopy.WorkTab.archived, selected: archived,
                              identifier: "work.linear.archive") {
                change { archived = true }
            }
        } label: {
            HStack(spacing: LAASpacing.x1) {
                Text(verbatim: viewTitle)
                Text(verbatim: "\(viewCount)").monospacedDigit()
                    .foregroundStyle(archived || quick != .all ? LAAColor.link : LAAColor.secondaryText)
            }
            .laaTextStyle(.secondary)
            .foregroundStyle(archived || quick != .all ? LAAColor.link : LAAColor.text)
            .fixedSize()
            .modifier(LAATaskControlFace(selected: archived || quick != .all))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "View, \(viewTitle), \(viewCount)"))
        .accessibilityIdentifier("work.tasks.quick")
    }

    private func groupingMenu(title: Bool) -> some View {
        Menu {
            // Plain items: inside a menu Section their identifiers do not reach UI tests.
            ForEach(LAATaskGrouping.allCases) { option in
                LAAWorkPickerItem(title: option.title, selected: option == grouping,
                                  identifier: "work.tasks.grouping.\(option.rawValue)") { grouping = option }
            }
            Divider()
            Button { foldAll(!allFolded) } label: {
                Label { Text(verbatim: allFolded ? "Expand all" : "Collapse all") }
                icon: { Image(systemName: allFolded ? "rectangle.expand.vertical" : "rectangle.compress.vertical") }
            }
            .accessibilityIdentifier("work.tasks.foldAll")
        } label: {
            HStack(spacing: LAASpacing.x1) {
                Image(systemName: grouping.symbol).font(.system(size: LAAIconSize.inline))
                if title { Text(verbatim: grouping.title).laaTextStyle(.secondary) }
            }
            .foregroundStyle(LAAColor.link)
            .fixedSize()
            .modifier(LAATaskControlFace(selected: false))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "まとめ方、\(grouping.title)"))
        .accessibilityIdentifier("work.tasks.grouping")
    }
}

/// One text control of the list's line: no capsule and no glass, the same
/// height for every control, a 44pt target. Selection reads from the accent
/// colour and the weight the caller sets.
private struct LAATaskControlFace: ViewModifier {
    let selected: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, LAASpacing.x1)
            .frame(minHeight: LAASpacing.minimumTouchTarget)
            .contentShape(Rectangle())
    }
}

/// A wrapping row for the meta line: items flow onto a second line rather
/// than squeezing the badge or the date, and each line is centred so the
/// mascot, the capsule and the text sit on one axis.
struct LAATaskMetaFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func lines(_ subviews: Subviews, width: CGFloat) -> [[(Int, CGSize)]] {
        var result: [[(Int, CGSize)]] = [[]]
        var x: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { result.append([]); x = 0 }
            result[result.count - 1].append((index, size))
            x += size.width + spacing
        }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let all = lines(subviews, width: width)
        let height = all.reduce(0) { $0 + ($1.map(\.1.height).max() ?? 0) } + lineSpacing * CGFloat(max(all.count - 1, 0))
        let widest = all.map { line in line.reduce(0) { $0 + $1.1.width } + spacing * CGFloat(max(line.count - 1, 0)) }.max() ?? 0
        return CGSize(width: min(widest, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            let height = line.map(\.1.height).max() ?? 0
            var x = bounds.minX
            for (index, size) in line {
                subviews[index].place(at: CGPoint(x: x, y: y + (height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += height + lineSpacing
        }
    }
}

/// A row that dropped its genre prefix still speaks the whole title.
private struct LAATaskFullTitleLabel: ViewModifier {
    let full: String
    let shown: String
    @ViewBuilder func body(content: Content) -> some View {
        if full == shown { content } else { content.accessibilityLabel(Text(verbatim: full)) }
    }
}
#endif
