#if LAA_BUILD
import LAAKit
import SwiftUI
import ImageIO
import UIKit

struct LAAStudioConnectionLine: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        HStack(spacing: LAASpacing.x2) {
            Text(verbatim: message).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: 0)
            Button(action: retry) { Text(verbatim: "Retry") }.laaButton(.text)
        }
    }
}

struct LAAStudioAllWorksView: View {
    let snapshot: LAAStudioSnapshot
    let submitted: LAAStudioRecord?
    let reviewed: [String: Int]
    let desktop: Bool
    var reviewOnly = false
    var desktopSelection: LAAStudioDesktopSelection? = nil
    var onOpen: (LAAStudioProject) -> Void = { _ in }
    var onRequest: (LAAStudioRecord) -> Void = { _ in }
    var onNew: () -> Void = {}
    var onRules: () -> Void = {}
    var onLibrary: () -> Void = {}
    var onOpenLibraryKind: (String) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var kind: LAAStudioWorkKind?
    @State private var showReviewOnly = false
    @State private var page = 0
    @FocusState private var listFocused: Bool
    private let top = "worksTop"

    private var reviews: [LAAStudioProject] {
        LAAStudioPresentation.awaitingReview(snapshot).filter { reviewed[$0.id] != $0.revision }
    }
    private var pending: [LAAStudioRecord] {
        let records = snapshot.requests.filter { $0.active || $0.awaitingAtelierRecovery }
        guard let submitted, submitted.active, !records.contains(where: { $0.id == submitted.id }) else { return records }
        return [submitted] + records
    }

    var body: some View {
        let pendingRecords = reviewOnly ? [] : pending
        let projects = (reviewOnly || showReviewOnly) ? reviews : snapshot.projects
        let works = LAAStudioWorksPage(projects: projects, kind: kind, requestedPage: page)
        let kinds = LAAStudioWorkGroup.availableKinds(in: snapshot.projects)
        let awaiting = Set(reviews.map(\.id))
        let projectsByID = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let navigable = LAAStudioDesktopNavigation.worksSelections(
            pendingIDs: pendingRecords.map(\.id),
            projectIDs: works.projects.map(\.id)
        )
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(top)
                    if !reviewOnly {
                        header
                        if !pendingRecords.isEmpty {
                            LAASectionHeader("In Progress").padding(.vertical, LAASpacing.x2)
                            ForEach(pendingRecords) { record in
                                requestRow(record, project: projectsByID[record.request.projectId])
                                    .id(LAAStudioDesktopNavigation.scrollID(for: .request(record.id)))
                            }
                        }
                    }
                    if kinds.count > 1 || (!reviewOnly && !reviews.isEmpty) { filters(kinds).padding(.vertical, LAASpacing.x2) }
                    if works.projects.isEmpty {
                        Text(verbatim: LAACopy.Studio.emptyWorks).laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
                            .padding(.vertical, LAASpacing.x3)
                    }
                    ForEach(works.projects) { project in
                        projectRow(project, needsReview: awaiting.contains(project.id))
                            .id(LAAStudioDesktopNavigation.scrollID(for: .work(project.id)))
                    }
                    if works.pageCount > 1 {
                        HStack {
                            Button { page = works.index - 1 } label: {
                                Text(verbatim: "Previous").laaControlHitTarget()
                            }
                            .disabled(works.index == 0)
                            .accessibilityIdentifier("laa.studio.works.previous")
                            Spacer()
                            Text(verbatim: "\(works.index + 1) / \(works.pageCount)").monospacedDigit()
                            Spacer()
                            Button { page = works.index + 1 } label: {
                                Text(verbatim: "Next").laaControlHitTarget()
                            }
                            .disabled(works.index + 1 == works.pageCount)
                            .accessibilityIdentifier("laa.studio.works.next")
                        }
                        .padding(.vertical, LAASpacing.x2)
                    }
                }
                .padding(LAASpacing.horizontal)
            }
            .onChange(of: kind) { _, _ in page = 0 }
            .onChange(of: page) { _, _ in proxy.scrollTo(top, anchor: .top) }
            .onChange(of: desktopSelection) { _, selection in
                guard let target = LAAStudioDesktopNavigation.scrollTargetID(
                    desktop: desktop && !reviewOnly,
                    selection: selection,
                    in: navigable
                ) else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    proxy.scrollTo(target)
                }
            }
        }
        .modifier(LAAStudioWorksDesktopKeyboardModifier(
            enabled: desktop && !reviewOnly,
            listFocused: $listFocused,
            onStep: { delta in
                stepDesktopSelection(delta: delta, pendingRecords: pendingRecords, projects: works.projects, ordered: navigable)
            },
            onReturn: {
                openDesktopReturnSelection(pendingRecords: pendingRecords, projects: works.projects, ordered: navigable)
            }
        ))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(reviewOnly ? "laa.atelier.screen.review" : "laa.atelier.screen.works")
        .modifier(LAAStudioReviewTitle(reviewOnly: reviewOnly))
    }

    private func stepDesktopSelection(
        delta: Int,
        pendingRecords: [LAAStudioRecord],
        projects: [LAAStudioProject],
        ordered: [LAAStudioDesktopSelection]
    ) -> KeyPress.Result {
        guard let next = LAAStudioDesktopNavigation.stepWorks(current: desktopSelection, in: ordered, delta: delta) else {
            return .ignored
        }
        activateDesktopSelection(next, pendingRecords: pendingRecords, projects: projects)
        return .handled
    }

    private func openDesktopReturnSelection(
        pendingRecords: [LAAStudioRecord],
        projects: [LAAStudioProject],
        ordered: [LAAStudioDesktopSelection]
    ) -> KeyPress.Result {
        guard let first = LAAStudioDesktopNavigation.returnWorksSelection(current: desktopSelection, in: ordered) else {
            return .ignored
        }
        activateDesktopSelection(first, pendingRecords: pendingRecords, projects: projects)
        return .handled
    }

    private func activateDesktopSelection(
        _ selection: LAAStudioDesktopSelection,
        pendingRecords: [LAAStudioRecord],
        projects: [LAAStudioProject]
    ) {
        switch selection {
        case .request(let id):
            if let record = pendingRecords.first(where: { $0.id == id }) { onRequest(record) }
        case .work(let id):
            if let project = projects.first(where: { $0.id == id }) { onOpen(project) }
        }
    }

    private var header: some View {
        HStack(spacing: LAASpacing.x2) {
            Button { kind = nil; page = 0 } label: {
                LAASectionHeader("All Works").laaControlHitTarget()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.studio.openAllWorks")
            Spacer(minLength: 0)
            LAAChromeIconButton(systemName: "plus", label: "New", identifier: "laa.studio.new", action: onNew)
            LAAChromeIconMenu(systemName: "ellipsis", label: "Works Menu", identifier: "laa.studio.menu") {
                if snapshot.supportsV2 {
                    Button(String("Catalog"), action: onLibrary).accessibilityIdentifier("laa.studio.library.open")
                    Button(String("Principles")) { onOpenLibraryKind("principles") }.accessibilityIdentifier("laa.studio.principles.open")
                    Button(String("References")) { onOpenLibraryKind("references") }.accessibilityIdentifier("laa.studio.references.open")
                    Button(String("Review")) { onOpenLibraryKind("review") }.accessibilityIdentifier("laa.studio.review.open")
                }
                Button(String("Rules"), action: onRules)
                    .accessibilityIdentifier("laa.studio.rules")
                Button(String("All Works")) { kind = nil; showReviewOnly = false; page = 0 }
                    .accessibilityIdentifier("laa.studio.allWorks")
            }
        }
    }

    @ViewBuilder private func requestRow(_ record: LAAStudioRecord, project: LAAStudioProject?) -> some View {
        let title = LAAStudioPresentation.title(for: record, project: project)
        let status = LAAStudioPresentation.status(record.status)
        Group {
            if desktop {
                LAAStudioDesktopRow(title: title, detail: status, attention: record.status == "approval", symbol: "clock",
                                    isSelected: desktopSelection == .request(record.id)) {
                    listFocused = true
                    onRequest(record)
                }
            } else {
                Button { onRequest(record) } label: {
                    rowLabel(title: title, subtitle: status, attention: record.status == "approval")
                }.buttonStyle(.plain)
            }
        }.accessibilityIdentifier("laa.studio.request.\(record.id)")
    }

    @ViewBuilder private func projectRow(_ project: LAAStudioProject, needsReview: Bool) -> some View {
        let subtitle = needsReview ? "Review" : LAAStudioPresentation.relativeDate(project.syncedAt)
        let path = LAAStudioPresentation.thumbnail(project), symbol = LAAStudioPresentation.symbol(project)
        Group {
            if desktop {
                LAAStudioDesktopRow(title: project.title, detail: subtitle, attention: needsReview, thumbnail: path,
                                    symbol: symbol, isSelected: desktopSelection == .work(project.id)) {
                    listFocused = true
                    onOpen(project)
                }
            } else if reviewOnly {
                NavigationLink { LAAStudioWorkView(project: project, snapshot: snapshot) } label: {
                    projectLabel(project.title, subtitle: subtitle, attention: needsReview, path: path, symbol: symbol)
                }.buttonStyle(.plain)
            } else {
                Button { onOpen(project) } label: {
                    projectLabel(project.title, subtitle: subtitle, attention: needsReview, path: path, symbol: symbol)
                }.buttonStyle(.plain)
            }
        }.accessibilityIdentifier("laa.studio.work.\(project.id)")
    }

    private func projectLabel(_ title: String, subtitle: String, attention: Bool, path: String?, symbol: String) -> some View {
        HStack(spacing: LAASpacing.x3) {
            LAAStudioThumbnail(path: path, symbol: symbol, cornerRadius: LAARadius.small)
                .frame(width: 40, height: 40).accessibilityHidden(true)
            rowLabel(title: title, subtitle: subtitle, attention: attention)
        }
        .padding(.vertical, LAASpacing.x1)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
        .contentShape(Rectangle())
    }

    private func rowLabel(title: String, subtitle: String, attention: Bool) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            Text(verbatim: title).laaTextStyle(.body).foregroundStyle(LAAColor.text).lineLimit(2)
            if !subtitle.isEmpty {
                Text(verbatim: subtitle).laaTextStyle(.secondary).foregroundStyle(attention ? LAAColor.attention : LAAColor.secondaryText)
            }
        }
        .padding(.vertical, LAASpacing.x1)
        .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func filters(_ available: [LAAStudioWorkKind]) -> some View {
        LAAMacFlowLayout(spacing: LAASpacing.x2) {
            ForEach([nil] + available.map(Optional.some), id: \.self) { option in
                let selected = !showReviewOnly && kind == option
                Button { showReviewOnly = false; kind = option } label: {
                    Text(verbatim: option?.rawValue ?? "All").studioFilterChip(selected: selected)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("laa.studio.filter.\(option?.rawValue ?? "all")")
            }
            if !reviewOnly && !reviews.isEmpty {
                Button { showReviewOnly = true; kind = nil; page = 0 } label: {
                    Text(verbatim: "Review (\(reviews.count))").studioFilterChip(selected: showReviewOnly)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(showReviewOnly ? .isSelected : [])
                .accessibilityIdentifier("laa.studio.filter.review")
            }
        }
    }
}

private struct LAAStudioReviewTitle: ViewModifier {
    let reviewOnly: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if reviewOnly { content.navigationTitle(Text(verbatim: "Review")) }
        else { content }
    }
}

private struct LAAStudioWorksDesktopKeyboardModifier: ViewModifier {
    let enabled: Bool
    var listFocused: FocusState<Bool>.Binding
    let onStep: (Int) -> KeyPress.Result
    let onReturn: () -> KeyPress.Result

    @ViewBuilder func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        if enabled {
            content
                .focusable()
                .focusEffectDisabled()
                .focused(listFocused)
                .onAppear { listFocused.wrappedValue = true }
                .onKeyPress(.upArrow) { onStep(-1) }
                .onKeyPress(.downArrow) { onStep(1) }
                .onKeyPress(.return) { onReturn() }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Bounded in-memory thumbnail cache scoped by pairing scope and Bridge revision.
/// Prevents redundant multi-megabyte `driveRange` downloads and re-decodes when
/// scrolling Works or switching between Atelier, Works, and Drive.
@MainActor
final class LAAStudioThumbnailCache {
    static let shared = LAAStudioThumbnailCache()
    private let storage = NSCache<NSString, UIImage>()

    init(countLimit: Int = 96, totalCostLimit: Int = 32 * 1024 * 1024) {
        storage.countLimit = countLimit
        storage.totalCostLimit = totalCostLimit
    }

    nonisolated static func key(scope: String, revision: Int, path: String) -> String {
        "\(scope)|\(revision)|\(path)"
    }

    func image(scope: String, revision: Int, path: String) -> UIImage? {
        storage.object(forKey: Self.key(scope: scope, revision: revision, path: path) as NSString)
    }

    func store(_ image: UIImage, scope: String, revision: Int, path: String) {
        let pixels = Int(image.size.width * image.scale) * Int(image.size.height * image.scale)
        let cost = max(1, pixels * 4)
        storage.setObject(image, forKey: Self.key(scope: scope, revision: revision, path: path) as NSString, cost: cost)
    }

    func clear() {
        storage.removeAllObjects()
    }
}

struct LAAStudioThumbnail: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    let path: String?
    let symbol: String
    var cornerRadius: CGFloat = LAARadius.card
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius).fill(LAAColor.subtleSurface)
            if let image { Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: cornerRadius)) }
            else { Image(systemName: symbol).foregroundStyle(LAAColor.link) }
        }.task(id: "\(path ?? "")|\(bridge.revision)") { await load() }
    }
    @MainActor private func load() async {
        #if DEBUG
        if LAAStudioData.fixture != nil {
            image = path.flatMap { LAAStudioData.fixtureCover(path: $0) }
            return
        }
        #endif
        guard LAAStudioData.available(bridge), let path = LAAStudioMedia.bridgePath(path, allowed: ["jpg", "png", "webp"]),
              let suffix = path.split(separator: ".").last,
              let mime = ["jpg": "image/jpeg", "png": "image/png", "webp": "image/webp"][String(suffix)] else {
            image = nil
            return
        }
        let scope = LAAStudioCache.scope(bridge)
        let revision = bridge.revision
        if let cached = LAAStudioThumbnailCache.shared.image(scope: scope, revision: revision, path: path) {
            image = cached
            return
        }
        image = nil
        let work = Task.detached(priority: .userInitiated) { try await Self.thumbnail(path, mime: mime, bridge: bridge) }
        guard let thumb = try? await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() }),
              !Task.isCancelled, revision == bridge.revision, LAAStudioData.available(bridge),
              scope == LAAStudioCache.scope(bridge) else { return }
        let rendered = UIImage(cgImage: thumb)
        LAAStudioThumbnailCache.shared.store(rendered, scope: scope, revision: revision, path: path)
        image = rendered
    }

    private nonisolated static func thumbnail(_ path: String, mime: String, bridge: LAABridgeSession) async throws -> CGImage? {
        var data = Data(); var total: Int64?
        repeat {
            try Task.checkCancellation()
            let part = try await bridge.driveRange(path: path, offset: Int64(data.count), length: LAADriveContent.chunkSize)
            guard part.total > 0, part.total <= 16 * 1024 * 1024, total == nil || total == part.total,
                  part.mimeType?.lowercased() == mime,
                  !part.data.isEmpty, Int64(part.data.count) <= part.total - Int64(data.count) else { return nil }
            total = part.total; data.append(part.data)
        } while Int64(data.count) < (total ?? 0)
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
#endif
