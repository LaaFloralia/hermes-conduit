#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// Compact always-current 「仕様」 section shown inside `LAAWorkProjectPage`
/// on both iPhone and Mac. Synthesizes all communicated requirements (including
/// uncompleted ones) and opens the full searchable specification page in one tap.
struct LAAWorkProjectSpecificationSection: View {
    let specification: LAAWorkProjectSpecification?
    let phase: LAAWorkProjectPhase
    let canChange: Bool
    let openSpecification: () -> Void
    let editSpecification: () -> Void
    let openRequirement: (String) -> Void

    private static let previewLimit = 3

    private var previewItems: [LAAWorkProjectSpecification.Item] {
        guard let specification else { return [] }
        if !specification.openItems.isEmpty {
            return Array(specification.openItems.prefix(Self.previewLimit))
        }
        return Array(specification.implementedItems.prefix(Self.previewLimit))
    }

    private var remainingCount: Int {
        guard let specification else { return 0 }
        return max(0, specification.counts.total - previewItems.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            heading
            content
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.work.project.specification")
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            Text(verbatim: LAACopy.WorkProject.specification)
                .font(.system(size: LAAType.canvas.label, weight: .semibold))
                .tracking(LAAType.canvas.label * 0.11)
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            if let total = specification?.counts.total, total > 0 {
                Text(verbatim: "\(total)")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }
            Spacer(minLength: LAASpace.s8)
            if specification != nil {
                Button(action: openSpecification) {
                    Text(verbatim: LAACopy.WorkProject.openSpecification)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.link)
                        .laaControlHitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.work.project.specification.open")
            } else if canChange, phase == .ready {
                Button(action: editSpecification) {
                    Text(verbatim: LAACopy.WorkProject.editSpecification)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.link)
                        .laaControlHitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.work.project.specification.edit")
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let specification {
            let counts = specification.counts
            let hasContent = specification.body != nil || specification.overview != nil || counts.total > 0
            if !hasContent {
                Text(verbatim: LAACopy.WorkProject.specificationEmpty)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("laa.work.project.specification.empty")
            } else {
                VStack(alignment: .leading, spacing: LAASpace.s12) {
                    if counts.total > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                            Text(verbatim: LAACopy.WorkProject.specificationCounts(counts.total, open: counts.open, completed: counts.completed))
                                .laaTextStyle(.note)
                                .monospacedDigit()
                                .foregroundStyle(LAAColor.secondaryText)
                            Spacer(minLength: 0)
                            if let updated = LAAWorkRequirementDetail<EmptyView>.updated(specification.updatedAt) {
                                Text(verbatim: updated)
                                    .laaTextStyle(.note)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.secondaryText)
                            }
                        }
                        .accessibilityIdentifier("laa.work.project.specification.counts")
                    }

                    if let overview = specification.overview {
                        Button(action: openSpecification) {
                            Text(verbatim: overview)
                                .laaTextStyle(.body)
                                .foregroundStyle(LAAColor.text)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, LAASpace.s12)
                                .overlay(alignment: .leading) {
                                    Rectangle().fill(LAAColor.link).frame(width: LAAStroke.ruleStrong)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("laa.work.project.specification.overview")
                    }

                    if !previewItems.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(previewItems) { item in
                                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                                    .accessibilityHidden(true)
                                Button { openRequirement(item.requirementId) } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                                        LAAWorkStatusMark(status: item.status.mark)
                                        VStack(alignment: .leading, spacing: LAASpace.s4) {
                                            if let area = item.area {
                                                Text(verbatim: area)
                                                    .laaTextStyle(.note)
                                                    .fontWeight(.semibold)
                                                    .foregroundStyle(LAAColor.link)
                                            }
                                            Text(verbatim: item.summary)
                                                .laaTextStyle(.secondary)
                                                .foregroundStyle(item.implemented ? LAAColor.secondaryText : LAAColor.text)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, LAASpace.s8)
                                    .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("laa.work.project.specification.preview.\(item.requirementId)")
                            }
                        }
                    }

                    if remainingCount > 0 || specification.body != nil {
                        Button(action: openSpecification) {
                            Text(verbatim: remainingCount > 0
                                 ? LAACopy.WorkProject.specificationMore(remainingCount)
                                 : LAACopy.WorkProject.openSpecification)
                            .laaTextStyle(.secondary)
                            .fontWeight(.medium)
                            .foregroundStyle(LAAColor.link)
                            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("laa.work.project.specification.more")
                    }
                }
            }
        } else if phase == .loading {
            LAALoadingDots()
        } else {
            Text(verbatim: LAACopy.WorkProject.requirementsUnread)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
    }
}

/// Full searchable 「仕様」 view for one Project (iPhone & Mac parity).
struct LAAWorkProjectSpecificationDetail<RequirementView: View>: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all
        case open
        case implemented
        var id: String { rawValue }
    }

    @Environment(\.laaDesktop) private var laaDesktop
    let project: LAAWorkProject
    let specification: LAAWorkProjectSpecification
    let canChange: Bool
    let editSpecification: () -> Void
    @ViewBuilder let requirementDestination: (String) -> RequirementView

    @State private var query = ""
    @State private var filter: Filter = .all
    @State private var copied = false
    @State private var openedRequirement: String?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredSections: [LAAWorkProjectSpecification.Section] {
        specification.sections.compactMap { section in
            switch filter {
            case .all: break
            case .open: if !section.isOpenSection { return nil }
            case .implemented: if section.isOpenSection { return nil }
            }
            let matching: [LAAWorkProjectSpecification.Item]
            if trimmedQuery.isEmpty {
                matching = section.items
            } else {
                matching = section.items.filter { item in
                    item.summary.lowercased().contains(trimmedQuery)
                        || (item.area?.lowercased().contains(trimmedQuery) == true)
                        || (item.detailExcerpt?.lowercased().contains(trimmedQuery) == true)
                }
            }
            guard !matching.isEmpty else { return nil }
            return LAAWorkProjectSpecification.Section(
                id: section.id,
                kind: section.kind,
                title: section.title,
                count: matching.count,
                items: matching
            )
        }
    }

    var body: some View {
        ZStack {
            LAAColor.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s24) {
                    header
                    overviewBlock
                    controls
                    sectionsList
                }
                .padding(.horizontal, laaDesktop ? LAACanvas.mac.margin : LAASpacing.horizontal)
                .padding(.vertical, LAASpace.s16)
                .frame(maxWidth: laaDesktop ? LAACanvas.mac.readingMeasureMax : 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: laaDesktop ? .center : .leading)
            }
            .scrollIndicators(laaDesktop ? .automatic : .hidden)
        }
        .navigationTitle(Text(verbatim: ""))
        .navigationBarTitleDisplayMode(.inline)
        .tint(LAAColor.link)
        .laaHidesTabBar()
        .accessibilityIdentifier("laa.work.project.specification.detail")
        .navigationDestination(item: $openedRequirement) { id in
            requirementDestination(id)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { copyMarkdown() } label: {
                    Label {
                        Text(verbatim: copied ? LAACopy.WorkProject.copiedMarkdown : LAACopy.WorkProject.copyMarkdown)
                    } icon: {
                        LAAIconImage(copied ? .check : .copy, size: LAAIconSize.inline * LAAType.platformScale)
                    }
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.link)
                }
                .accessibilityIdentifier("laa.work.project.specification.copy")
            }
            if canChange {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: editSpecification) {
                        Text(verbatim: LAACopy.WorkProject.editSpecification)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.link)
                    }
                    .accessibilityIdentifier("laa.work.project.specification.edit")
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            let kicker = [project.ref, LAACopy.WorkProject.specification].compactMap { $0 }.joined(separator: " · ")
            Text(verbatim: kicker)
                .font(.system(size: LAAType.canvas.label, weight: .semibold))
                .tracking(LAAType.canvas.label * 0.11)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: project.name)
                .font(LAAType.title(project.name))
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                Text(verbatim: LAACopy.WorkProject.specificationCounts(
                    specification.counts.total,
                    open: specification.counts.open,
                    completed: specification.counts.completed
                ))
                .laaTextStyle(.secondary)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                Spacer(minLength: 0)
                if let updated = LAAWorkRequirementDetail<EmptyView>.updated(specification.updatedAt) {
                    Text(verbatim: updated)
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                }
            }
        }
    }

    @ViewBuilder private var overviewBlock: some View {
        let displayText = specification.body ?? specification.overview
        if let displayText, !displayText.isEmpty {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                Text(verbatim: LAACopy.WorkProject.specificationOverviewHeading)
                    .font(.system(size: LAAType.canvas.label, weight: .semibold))
                    .tracking(LAAType.canvas.label * 0.11)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: displayText)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, LAASpace.s12)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(LAAColor.link).frame(width: LAAStroke.ruleStrong)
                            .accessibilityHidden(true)
                    }
                    .accessibilityIdentifier("laa.work.project.specification.body")
                if specification.newRequirementsSinceBody > 0 {
                    Text(verbatim: LAACopy.WorkProject.specificationNewSinceBody(specification.newRequirementsSinceBody))
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            LAASearchField(
                placeholder: LAACopy.WorkProject.specificationSearchPrompt,
                text: $query,
                identifier: "laa.work.project.specification.search",
                glass: false
            )
            HStack(spacing: LAASpace.s8) {
                filterButton(.all, label: LAACopy.WorkProject.specificationFilterAll, count: specification.counts.total)
                filterButton(.open, label: LAACopy.WorkProject.specificationFilterOpen, count: specification.counts.open)
                filterButton(.implemented, label: LAACopy.WorkProject.specificationFilterImplemented, count: specification.counts.completed)
                Spacer(minLength: 0)
            }
        }
    }

    private func filterButton(_ target: Filter, label: String, count: Int) -> some View {
        let selected = filter == target
        let shape = RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)
        return Button { filter = target } label: {
            HStack(spacing: LAASpace.s4) {
                Text(verbatim: label)
                    .laaTextStyle(.secondary)
                    .fontWeight(selected ? .semibold : .regular)
                Text(verbatim: "\(count)")
                    .laaTextStyle(.note)
                    .monospacedDigit()
            }
            .foregroundStyle(selected ? LAAColor.link : LAAColor.secondaryText)
            .padding(.horizontal, LAASpace.s12)
            .frame(minHeight: LAASpacing.minimumTouchTarget)
            .background(selected ? LAAColor.selectionFill : LAAColor.surface, in: shape)
            .overlay(
                shape.strokeBorder(selected ? LAAColor.link.opacity(0.45) : LAAColor.separator, lineWidth: LAAStroke.rule)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("laa.work.project.specification.filter.\(target.rawValue)")
    }

    @ViewBuilder private var sectionsList: some View {
        if specification.counts.total == 0 {
            Text(verbatim: LAACopy.WorkProject.specificationEmpty)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } else if filteredSections.isEmpty {
            Text(verbatim: LAACopy.WorkProject.specificationNoMatches)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityIdentifier("laa.work.project.specification.noMatches")
        } else {
            LazyVStack(alignment: .leading, spacing: LAASpace.s24) {
                ForEach(filteredSections) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                            Text(verbatim: section.title)
                                .font(.system(size: LAAType.canvas.label, weight: .semibold))
                                .tracking(LAAType.canvas.label * 0.11)
                                .foregroundStyle(section.isOpenSection ? LAAColor.link : LAAColor.secondaryText)
                                .accessibilityAddTraits(.isHeader)
                            Text(verbatim: "\(section.count)")
                                .laaTextStyle(.note)
                                .monospacedDigit()
                                .foregroundStyle(LAAColor.secondaryText)
                            Spacer(minLength: 0)
                        }
                        .padding(.bottom, LAASpace.s8)

                        ForEach(section.items) { item in
                            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                                .accessibilityHidden(true)
                            specRow(item)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("laa.work.project.specification.section.\(section.id)")
                }
            }
        }
    }

    private func specRow(_ item: LAAWorkProjectSpecification.Item) -> some View {
        Button { openedRequirement = item.requirementId } label: {
            HStack(alignment: .top, spacing: LAASpace.s12) {
                LAAWorkStatusMark(status: item.status.mark)
                    .padding(.top, LAASpace.s4)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    if let area = item.area {
                        Text(verbatim: area)
                            .laaTextStyle(.note)
                            .fontWeight(.semibold)
                            .foregroundStyle(LAAColor.link)
                    }
                    Text(verbatim: item.summary)
                        .laaTextStyle(.body)
                        .fontWeight(item.implemented ? .regular : .medium)
                        .foregroundStyle(item.implemented ? LAAColor.secondaryText : LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    if let excerpt = item.detailExcerpt {
                        Text(verbatim: excerpt)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, LAASpace.s12)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: [item.area, item.summary, item.status.label].compactMap { $0 }.joined(separator: "、")))
        .accessibilityIdentifier("laa.work.project.specification.item.\(item.requirementId)")
    }

    private func copyMarkdown() {
        UIPasteboard.general.string = specification.renderedMarkdown(projectName: project.name)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// Sheet to edit or clear a project's curated specification overview body.
struct LAAWorkProjectSpecificationEditor: View {
    @Environment(\.dismiss) private var dismiss
    let projectName: String
    let initialBody: String
    let submit: (String?, LAABridgeIdempotencyKey) async throws -> Void

    @State private var text: String
    @State private var key = LAABridgeIdempotencyKey()
    @State private var sent: String?
    @State private var busy = false
    @State private var error: String?

    init(projectName: String, initialBody: String?,
         submit: @escaping (String?, LAABridgeIdempotencyKey) async throws -> Void) {
        self.projectName = projectName
        self.initialBody = initialBody ?? ""
        self.submit = submit
        _text = State(initialValue: initialBody ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Text(verbatim: error)
                        .foregroundStyle(LAAColor.attention)
                        .accessibilityIdentifier("laa.work.project.specification.editor.error")
                }
                Section {
                    TextEditor(text: $text)
                        .laaInputTextFont()
                        .frame(minHeight: 220)
                        .scrollContentBackground(.hidden)
                        .background(LAAColor.surface)
                        .accessibilityIdentifier("laa.work.project.specification.editor.text")
                } header: {
                    Text(verbatim: LAACopy.WorkProject.specificationOverviewHeading)
                } footer: {
                    Text(verbatim: LAACopy.WorkProject.specificationBodyPrompt)
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        Button(role: .destructive) { text = "" } label: {
                            Text(verbatim: LAACopy.WorkProject.specificationClear)
                        }
                        .accessibilityIdentifier("laa.work.project.specification.editor.clear")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .laaTextStyle(.body)
            .foregroundStyle(LAAColor.text)
            .tint(LAAColor.link)
            .disabled(busy)
            .navigationTitle(Text(verbatim: LAACopy.WorkProject.specificationEditTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Text(verbatim: LAACopy.WorkTab.cancel) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await save() } } label: { Text(verbatim: LAACopy.WorkTab.save).fontWeight(.semibold) }
                        .disabled(busy)
                        .accessibilityIdentifier("laa.work.project.specification.editor.save")
                }
            }
        }
    }

    @MainActor private func save() async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextValue = trimmed.isEmpty ? nil : trimmed
        if sent != nextValue { key = LAABridgeIdempotencyKey() }
        sent = nextValue
        busy = true
        defer { busy = false }
        do {
            try await submit(nextValue, key)
            dismiss()
        } catch let failure as LAABridgeHTTPError {
            if !LAAWorkHTTP.outcomeUnknown(failure) { key = LAABridgeIdempotencyKey(); sent = nil }
            error = LAAWorkRequirementAPI.message(failure)
        } catch {
            self.error = LAAWorkRequirementAPI.message(error)
        }
    }
}
#endif
