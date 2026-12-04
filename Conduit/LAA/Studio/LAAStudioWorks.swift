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
    @State private var kind: LAAStudioWorkKind?
    @State private var showReviewOnly = false
    @State private var page = 0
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
        let projects = (reviewOnly || showReviewOnly) ? reviews : snapshot.projects
        let works = LAAStudioWorksPage(projects: projects, kind: kind, requestedPage: page)
        let kinds = LAAStudioWorkGroup.availableKinds(in: snapshot.projects)
        let awaiting = Set(reviews.map(\.id))
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(top)
                    if !reviewOnly {
                        header
                        if !pending.isEmpty {
                            LAASectionHeader("In Progress").padding(.vertical, LAASpacing.x2)
                            ForEach(pending) { requestRow($0) }
                        }
                    }
                    if kinds.count > 1 || (!reviewOnly && !reviews.isEmpty) { filters(kinds).padding(.vertical, LAASpacing.x2) }
                    if works.projects.isEmpty {
                        Text(verbatim: LAACopy.Studio.emptyWorks).laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
                            .padding(.vertical, LAASpacing.x3)
                    }
                    ForEach(works.projects) { project in
                        projectRow(project, needsReview: awaiting.contains(project.id))
                    }
                    if works.pageCount > 1 {
                        HStack {
                            Button(String("Previous")) { page = works.index - 1 }.disabled(works.index == 0)
                            Spacer()
                            Text(verbatim: "\(works.index + 1) / \(works.pageCount)").monospacedDigit()
                            Spacer()
                            Button(String("Next")) { page = works.index + 1 }.disabled(works.index + 1 == works.pageCount)
                        }
                        .padding(.vertical, LAASpacing.x2)
                    }
                }
                .padding(LAASpacing.horizontal)
            }
            .onChange(of: kind) { _, _ in page = 0 }
            .onChange(of: page) { _, _ in proxy.scrollTo(top, anchor: .top) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(reviewOnly ? "laa.atelier.screen.review" : "laa.atelier.screen.works")
        .modifier(LAAStudioReviewTitle(reviewOnly: reviewOnly))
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

    @ViewBuilder private func requestRow(_ record: LAAStudioRecord) -> some View {
        let project = snapshot.projects.first { $0.id == record.request.projectId }
        let title = LAAStudioPresentation.title(for: record, project: project)
        let status = LAAStudioPresentation.status(record.status)
        Group {
            if desktop {
                LAAStudioDesktopRow(title: title, detail: status, attention: record.status == "approval", symbol: "clock",
                                    isSelected: desktopSelection == .request(record.id)) { onRequest(record) }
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
                                    symbol: symbol, isSelected: desktopSelection == .work(project.id)) { onOpen(project) }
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
        image = nil
        #if DEBUG
        if LAAStudioData.fixture != nil {
            if let path { image = LAAStudioData.fixtureCover(path: path) }
            return
        }
        #endif
        guard LAAStudioData.available(bridge), let path = LAAStudioMedia.bridgePath(path, allowed: ["jpg", "png", "webp"]),
              let suffix = path.split(separator: ".").last,
              let mime = ["jpg": "image/jpeg", "png": "image/png", "webp": "image/webp"][String(suffix)] else { return }
        let revision = bridge.revision
        let work = Task.detached(priority: .userInitiated) { try await Self.thumbnail(path, mime: mime, bridge: bridge) }
        guard let thumb = try? await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() }),
              !Task.isCancelled, revision == bridge.revision, LAAStudioData.available(bridge) else { return }
        image = UIImage(cgImage: thumb)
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
