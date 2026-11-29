#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit
import ImageIO

struct LAAStudioPollKey: Equatable {
    let revision: Int
    let active: Bool
    var shouldPoll: Bool { active }
}

struct LAAStudioHomeView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot: LAAStudioSnapshot?
    @State private var loading = false
    @State private var error: String?
    @State private var pairing = false
    @State private var submitted: LAAStudioRecord?
    @State private var allWorks = false
    @State private var showingLibrary = false
    @State private var showingRules = false
    @State private var selectedKind: LAAStudioWorkKind?
    @State private var scope = ""
    @State private var reviewed: [String: Int] = [:]
    @State private var reviewChecks: [String: Date] = [:]

    init(initialSection: Int = 0) {
        _allWorks = State(initialValue: initialSection == 2)
    }

    nonisolated static func macCommands(available: Bool, loading: Bool,
                                        reload: @escaping () -> Void) -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: LAACopy.Studio.newRequest,
            canCreate: false,
            canSearch: false,
            canReload: available && !loading,
            reload: reload
        )
    }

    var body: some View {
        let pollKey = LAAStudioPollKey(revision: bridge.revision, active: scenePhase == .active)
        Group {
            if desktop {
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.section) {
                        HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                            LAADocTitle(title: LAACopy.tabTitle(.studio))
                            Spacer(minLength: 0)
                            if LAAStudioData.available(bridge) {
                                Button { Task { await load(refreshReviews: true) } } label: {
                                    Image(systemName: "arrow.clockwise")
                                        .frame(minWidth: LAASpacing.minimumTouchTarget,
                                               minHeight: LAASpacing.minimumTouchTarget)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(LAAColor.link)
                                .disabled(loading)
                                .help("Reload (⌘R)")
                                .accessibilityLabel(Text(verbatim: LAACopy.Studio.refresh))
                                .accessibilityIdentifier("laa.studio.refresh")
                            }
                        }
                        contents
                    }
                    .laaDocPaper()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LAAColor.background.ignoresSafeArea())
            } else {
                contents
            }
        }
        .tint(LAAColor.link)
        .navigationDestination(isPresented: $showingRules) { LAADriveOperatingRulesView(surface: .studio) }
        .onReceive(NotificationCenter.default.publisher(for: .laaStudioChanged)) { notice in
            if let record = notice.object as? LAAStudioRecord { submitted = record }
            Task { await load(refreshReviews: true) }
        }
        .sheet(isPresented: $pairing) {
            LAAPairingView().environmentObject(bridge).laaSheetSize(.form)
        }
        .sheet(isPresented: $showingLibrary) {
            NavigationStack {
                if let snapshot {
                    ScrollView {
                        LAAStudioCatalogView(snapshot: snapshot, showsPrinciples: false)
                            .padding(LAASpacing.horizontal)
                    }
                    .background(LAAColor.background.ignoresSafeArea())
                    .navigationTitle("Library")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showingLibrary = false } } }
                } else {
                    LAALoadingDots()
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showingLibrary = false } } }
                }
            }
            .environmentObject(bridge)
            .laaSheetSize(.page)
        }
        .sheet(isPresented: $allWorks) {
            NavigationStack {
                if let snapshot {
                    LAAStudioAllWorksView(snapshot: snapshot, submitted: submitted, reviewed: reviewed, desktop: desktop)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { allWorks = false } } }
                } else {
                    LAALoadingDots()
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { allWorks = false } } }
                }
            }
            .environmentObject(bridge)
            .laaSheetSize(.page)
        }
        .onChange(of: allWorks) { _, open in
            if open { Task { await load(refreshReviews: true) } }
        }
        .onChange(of: snapshot?.projects) { _, projects in
            if let selectedKind, let projects, !LAAStudioWorkGroup.availableKinds(in: projects).contains(selectedKind) {
                self.selectedKind = nil
            }
        }
        .refreshable { await load(refreshReviews: true) }
        .laaMacSectionCommands(Self.macCommands(
            available: LAAStudioData.available(bridge),
            loading: loading
        ) { Task { await load(refreshReviews: true) } })
        .task(id: pollKey) {
            let next = LAAStudioCache.scope(bridge)
            if next != scope {
                snapshot = nil; submitted = nil; scope = next; reviewChecks = [:]; selectedKind = nil
                reviewed = LAAStudioCache.load([String: Int].self, scope: next, item: "reviewed") ?? [:]
            }
            if snapshot == nil { snapshot = LAAStudioCache.loadSnapshot(scope: scope) }
            guard pollKey.shouldPoll else {
                if snapshot == nil { await load() }
                return
            }
            await load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(8)) } catch { break }
                await load()
            }
        }
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: LAASpacing.section) {
            if !LAAStudioData.available(bridge) {
                Text(verbatim: "Macに接続してください").foregroundStyle(LAAColor.secondaryText)
                Button("Connect") { pairing = true }.laaGlassButton()
                    .accessibilityIdentifier("laa.studio.pair")
            } else {
                if let error {
                    LAAStudioConnectionLine(message: error) { Task { await load() } }
                } else if let snapshot, !snapshot.online {
                    LAAStudioConnectionLine(message: "Studioに接続できません") { Task { await load() } }
                }
                if let snapshot {
                    LAAStudioProgressSection(snapshot: snapshot, submitted: submitted)
                    worksSection(snapshot)
                    if snapshot.supportsV2 {
                        LAAStudioCatalogView(snapshot: snapshot)
                    } else {
                        VStack(alignment: .leading, spacing: LAASpacing.x2) {
                            LAASectionHeader("Design Principles")
                            ForEach(snapshot.principles) { principle in
                                Text(verbatim: principle.name).laaTextStyle(.body)
                            }
                        }
                    }
                } else if loading {
                    LAALoadingDots()
                }
            }
        }
    }

    @ViewBuilder private func worksSection(_ snapshot: LAAStudioSnapshot) -> some View {
        let touchTarget = (desktop ? LAACanvas.mac : .iphone).touchTarget
        let availableKinds = LAAStudioWorkGroup.availableKinds(in: snapshot.projects)
        let groups = LAAStudioWorkGroup.grouped(projects: snapshot.projects, kind: selectedKind)
        let awaitingReview = Set(LAAStudioPresentation.awaitingReview(snapshot).filter { reviewed[$0.id] != $0.revision }.map(\.id))

        VStack(alignment: .leading, spacing: LAASpacing.x4) {
            HStack(spacing: LAASpacing.x2) {
                LAASectionHeader("Works")
                Spacer(minLength: 0)
                NavigationLink {
                    LAAStudioCreateView(snapshot: snapshot)
                } label: {
                    Image(systemName: "plus")
                        .frame(minWidth: touchTarget, minHeight: touchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(LAAColor.link)
                .accessibilityLabel("New")
                .accessibilityIdentifier("laa.studio.new")
                Menu {
                    if snapshot.supportsV2 {
                        Button("Library", systemImage: "books.vertical") { showingLibrary = true }
                            .accessibilityIdentifier("laa.studio.library.open")
                    }
                    Button("Rules", systemImage: "doc.text") { showingRules = true }
                        .accessibilityIdentifier("laa.studio.rules")
                    Button("All Works", systemImage: "square.grid.2x2") { allWorks = true }
                        .accessibilityIdentifier("laa.studio.allWorks")
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: touchTarget, minHeight: touchTarget)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(LAAColor.link)
                .accessibilityLabel("Works Menu")
                .accessibilityIdentifier("laa.studio.menu")
            }

            if availableKinds.count > 1 {
                LAAStudioKindFilterBar(available: availableKinds, selection: $selectedKind, desktop: desktop)
            }

            if groups.isEmpty {
                Text(verbatim: LAACopy.Studio.emptyWorks).laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
            } else {
                ForEach(groups) { group in
                    let visible = selectedKind == nil ? Array(group.projects.prefix(6)) : group.projects
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        Text(verbatim: "\(group.kind.rawValue) · \(group.projects.count)")
                            .laaTextStyle(.section)
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("laa.studio.kind.\(group.kind.rawValue)")
                        VStack(spacing: 0) {
                            ForEach(visible) { project in
                                NavigationLink { LAAStudioWorkView(project: project, snapshot: snapshot) } label: {
                                    LAAStudioWorkRow(project: project, needsReview: awaitingReview.contains(project.id), desktop: desktop)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("laa.studio.work.\(project.id)")
                            }
                            if selectedKind == nil && group.projects.count > 6 {
                                Button { selectedKind = group.kind } label: {
                                    Text(verbatim: "Show All (\(group.projects.count))")
                                        .laaTextStyle(.secondary)
                                        .foregroundStyle(LAAColor.link)
                                        .frame(maxWidth: .infinity, minHeight: touchTarget, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("laa.studio.showAll.\(group.kind.rawValue)")
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor private func load(refreshReviews: Bool = false) async {
        guard !loading, LAAStudioData.available(bridge) else { return }
        loading = true; defer { loading = false }
        let revision = bridge.revision
        do {
            let result = try await LAAStudioData.snapshot(bridge)
            guard revision == bridge.revision, !Task.isCancelled else { return }
            snapshot = result; error = nil
            if let submitted, result.requests.contains(where: { $0.id == submitted.id }) { self.submitted = nil }
            LAAStudioCache.saveSnapshot(result, scope: LAAStudioCache.scope(bridge))
            if result.supportsV2 {
                for project in LAAStudioPresentation.awaitingReview(result) {
                    let key = project.id + "-" + String(project.revision)
                    if !refreshReviews, let checked = reviewChecks[key], Date().timeIntervalSince(checked) < 60 { continue }
                    guard revision == bridge.revision, !Task.isCancelled else { return }
                    if let detail = try? await LAAStudioData.project(project.id, bridge: bridge) {
                        guard revision == bridge.revision else { return }
                        reviewChecks[key] = Date()
                        if detail.reviews.contains(where: { $0.target == .project && $0.revision == project.revision && $0.verdict != nil }) {
                            reviewed[project.id] = project.revision
                        } else { reviewed.removeValue(forKey: project.id) }
                    }
                }
                LAAStudioCache.save(reviewed, scope: scope, item: "reviewed")
            }
        } catch is CancellationError { }
        catch {
            guard revision == bridge.revision else { return }
            if LAAStudioData.isAuthorizationFailure(error) { snapshot = nil }
            self.error = LAAStudioData.isAuthorizationFailure(error) ? LAAStudioData.message(error) : "Studioに接続できません"
        }
    }
}

struct LAAStudioConnectionLine: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        HStack(spacing: LAASpacing.x2) {
            Text(verbatim: message).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: 0)
            Button(String("Retry"), action: retry).frame(minHeight: 44)
        }
    }
}

private struct LAAStudioProgressSection: View {
    let snapshot: LAAStudioSnapshot
    let submitted: LAAStudioRecord?
    private var records: [LAAStudioRecord] {
        let pending = snapshot.requests.filter(\.active)
        guard let submitted, submitted.active, !pending.contains(where: { $0.id == submitted.id }) else { return pending }
        return [submitted] + pending
    }
    var body: some View {
        if !records.isEmpty {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                LAASectionHeader("In Progress")
                VStack(spacing: 0) {
                    ForEach(records) { record in
                        NavigationLink {
                            LAAStudioRequestView(initial: record, initialProject: snapshot.projects.first { $0.id == record.request.projectId })
                        } label: {
                            LAAStudioProgressRow(record: record, title: LAAStudioPresentation.title(for: record, project: snapshot.projects.first { $0.id == record.request.projectId }))
                        }.buttonStyle(.plain).accessibilityIdentifier("laa.studio.request.\(record.id)")
                    }
                }
            }
        }
    }
}

private struct LAAStudioProgressRow: View {
    let record: LAAStudioRecord
    let title: String
    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: title).laaTextStyle(.body).fontWeight(.semibold).foregroundStyle(LAAColor.text).lineLimit(2)
            Text(verbatim: LAAStudioPresentation.status(record.status))
                .laaTextStyle(.secondary)
                .foregroundStyle(record.status == "approval" ? LAAColor.attention : LAAColor.secondaryText)
        }.padding(.vertical, LAASpacing.x2).frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .contentShape(Rectangle())
    }
}

private struct LAAStudioKindFilterBar: View {
    let available: [LAAStudioWorkKind]
    @Binding var selection: LAAStudioWorkKind?
    let desktop: Bool

    private var options: [LAAStudioWorkKind?] { [nil] + available.map { Optional($0) } }

    var body: some View {
        Group {
            if desktop {
                LAAMacFlowLayout(spacing: LAASpacing.x2) { filterButtons }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: LAASpacing.x2) { filterButtons }
                }
            }
        }
    }

    @ViewBuilder private var filterButtons: some View {
        ForEach(options, id: \.self) { option in
            let isSelected = option == selection
            Button { selection = option } label: {
                Text(verbatim: option?.rawValue ?? "All")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(isSelected ? LAAColor.link : LAAColor.secondaryText)
                    .padding(.horizontal, LAASpacing.x2)
                    .frame(minHeight: (desktop ? LAACanvas.mac : .iphone).touchTarget)
                    .overlay(alignment: .bottom) {
                        if isSelected { Rectangle().fill(LAAColor.link).frame(height: LAAStroke.rule) }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("laa.studio.filter.\(option?.rawValue ?? "all")")
        }
    }
}

private struct LAAStudioWorkRow: View {
    let project: LAAStudioProject
    let needsReview: Bool
    let desktop: Bool

    var body: some View {
        let canvas = desktop ? LAACanvas.mac : .iphone
        let thumbSize: CGFloat = desktop ? 36 : 40
        HStack(spacing: LAASpacing.x3) {
            LAAStudioThumbnail(
                path: LAAStudioPresentation.thumbnail(project),
                symbol: LAAStudioPresentation.symbol(project),
                cornerRadius: LAASpacing.x2
            )
            .frame(width: thumbSize, height: thumbSize)
            .accessibilityHidden(true)
            Text(verbatim: project.title)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: LAASpacing.x2)
            if needsReview {
                Text("Review")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
            } else {
                Text(verbatim: LAAStudioPresentation.relativeDate(project.syncedAt))
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .padding(.vertical, LAASpacing.x1)
        .frame(minHeight: canvas.rowMinHeight)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
        .contentShape(Rectangle())
    }
}

private struct LAAStudioAllWorksView: View {
    private enum Panel: Hashable { case library, rules }

    let snapshot: LAAStudioSnapshot
    let submitted: LAAStudioRecord?
    let reviewed: [String: Int]
    let desktop: Bool
    @State private var kind: LAAStudioWorkKind?
    @State private var page = 0
    @State private var panel: Panel?
    private let top = "worksTop"

    var body: some View {
        let works = LAAStudioWorksPage(projects: snapshot.projects, kind: kind, requestedPage: page)
        let availableKinds = LAAStudioWorkGroup.availableKinds(in: snapshot.projects)
        let awaitingReview = Set(LAAStudioPresentation.awaitingReview(snapshot).filter { reviewed[$0.id] != $0.revision }.map(\.id))
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(top)
                    LAAStudioProgressSection(snapshot: snapshot, submitted: submitted)
                    if availableKinds.count > 1 {
                        LAAStudioKindFilterBar(available: availableKinds, selection: $kind, desktop: desktop)
                            .padding(.vertical, LAASpacing.x2)
                    }
                    if works.projects.isEmpty {
                        Text("No Works").laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
                    }
                    ForEach(works.projects) { project in
                        NavigationLink { LAAStudioWorkView(project: project, snapshot: snapshot) } label: {
                            LAAStudioWorkRow(project: project, needsReview: awaitingReview.contains(project.id), desktop: desktop)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("laa.studio.work.\(project.id)")
                    }
                    if works.pageCount > 1 {
                        HStack {
                            Button("Previous") { page = works.index - 1 }.disabled(works.index == 0)
                            Spacer()
                            Text(verbatim: "\(works.index + 1) / \(works.pageCount)").monospacedDigit()
                            Spacer()
                            Button("Next") { page = works.index + 1 }.disabled(works.index + 1 == works.pageCount)
                        }
                        .padding(.vertical, LAASpacing.x2)
                    }
                }
                .padding(LAASpacing.horizontal)
            }
            .onChange(of: kind) { _, _ in page = 0 }
            .onChange(of: page) { _, _ in proxy.scrollTo(top, anchor: .top) }
        }
        .navigationTitle("All Works")
        .navigationDestination(item: $panel) { panel in
            switch panel {
            case .library:
                ScrollView { LAAStudioCatalogView(snapshot: snapshot, showsPrinciples: false).padding(LAASpacing.horizontal) }
                    .navigationTitle("Library")
            case .rules:
                LAADriveOperatingRulesView(surface: .studio)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    LAAStudioCreateView(snapshot: snapshot)
                } label: {
                    Label("New", systemImage: "plus")
                }
                .accessibilityIdentifier("laa.studio.new")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if snapshot.supportsV2 {
                        Button("Library") { panel = .library }
                            .accessibilityIdentifier("laa.studio.library.open")
                    }
                    Button("Rules") { panel = .rules }
                        .accessibilityIdentifier("laa.studio.rules")
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("Works Menu")
                .accessibilityIdentifier("laa.studio.menu")
            }
        }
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
        }.task(id: path) { await load() }
    }
    @MainActor private func load(refreshReviews: Bool = false) async {
        image = nil
        #if DEBUG
        if LAAStudioData.fixture != nil, let path, let cover = LAAStudioData.fixtureCover(path: path) {
            image = cover
            return
        }
        #endif
        guard let path = LAAStudioMedia.bridgePath(path, allowed: ["jpg", "png", "webp"]),
              let suffix = path.split(separator: ".").last,
              let mime = ["jpg": "image/jpeg", "png": "image/png", "webp": "image/webp"][String(suffix)] else { return }
        do {
            var data = Data(); var total: Int64?
            repeat {
                let part = try await bridge.driveRange(path: path, offset: Int64(data.count), length: LAADriveContent.chunkSize)
                try Task.checkCancellation()
                guard part.total > 0, part.total <= 16 * 1024 * 1024, total == nil || total == part.total,
                      part.mimeType?.lowercased() == mime,
                      !part.data.isEmpty, Int64(part.data.count) <= part.total - Int64(data.count) else { return }
                total = part.total; data.append(part.data)
            } while Int64(data.count) < (total ?? 0)
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { return }
            try Task.checkCancellation()
            image = UIImage(cgImage: thumb)
        } catch { image = nil }
    }
}
#endif
