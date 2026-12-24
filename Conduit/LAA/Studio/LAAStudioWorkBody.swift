#if LAA_BUILD
import LAAKit
import SwiftUI

private struct LAAStudioWorkItem: Identifiable {
    let id: String
    let name: String
    let kind: String
    let media: String?
    let poster: String?
    let usdz: String?
    let preparing: Bool
    let unavailable: String?
    let previewOnly: Bool
    let target: LAAStudioReview.Target?
    let revision: Int
    let bytes: Int64?
    let createdAt: String?
    var symbol: String {
        switch kind {
        case "page", "pdf": return "doc.richtext"
        case "image": return "photo"
        case "video": return "play.rectangle"
        case "audio": return "waveform"
        case "model": return "cube"
        default: return "doc"
        }
    }
    var thumbnail: String? { poster ?? (["page", "image"].contains(kind) ? media : nil) }
}

private enum LAAStudioFilter: String, CaseIterable, Identifiable {
    // The raw value is the label on screen (D-21: short English words).
    case all = "All", pages = "Pages", images = "Images", video = "Video", model = "3D", audio = "Audio"
    var id: String { rawValue }
    func includes(_ item: LAAStudioWorkItem) -> Bool {
        switch self {
        case .all: return true
        case .pages: return item.kind == "page"
        case .images: return item.kind == "image"
        case .video: return item.kind == "video"
        case .model: return item.kind == "model"
        case .audio: return item.kind == "audio"
        }
    }
}

struct LAAStudioWorkBody: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.dismiss) private var dismiss
    let project: LAAStudioProject
    let snapshot: LAAStudioSnapshot?
    @State private var fetchedSnapshot: LAAStudioSnapshot?
    @State private var detail: LAAStudioProjectDetail?
    @State private var loading = false
    @State private var error: String?
    @State private var search = ""
    @State private var filter = LAAStudioFilter.all
    @State private var displacedDrafts: [LAAStudioReviewStore.DisplacedDraft] = []
    @State private var draftStorageError = false
    private var activeSnapshot: LAAStudioSnapshot? { snapshot ?? fetchedSnapshot }
    private var current: LAAStudioProject { detail?.project ?? project }
    private var driveURL: String? { detail == nil ? current.driveUrl : detail?.delivery?.driveUrl }
    private var deliveredRevision: Int? { detail == nil ? current.deliveredRevision : detail?.delivery?.revision }
    private var items: [LAAStudioWorkItem] {
        allItems.filter { filter.includes($0) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }
    private var versions: [LAAStudioWorkItem] {
        (detail?.versions ?? []).map { version in
            LAAStudioWorkItem(id: "version:\(version.id)", name: version.name, kind: version.kind, media: version.media,
                              poster: version.poster, usdz: version.usdz, preparing: version.preparing == true,
                              unavailable: version.unavailable, previewOnly: version.previewOnly == true,
                              target: .version(version.id), revision: version.revision,
                              bytes: version.bytes, createdAt: version.createdAt)
        }
    }
    @State private var selectedItem = ""
    var body: some View {
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x6) {
                if !gallery.isEmpty {
                    LAAStudioGallery(items: gallery, selection: $selectedItem, driveURL: driveURL,
                                     height: laaDesktop ? 420 : 533).id("gallery")
                }
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    if laaDesktop {
                        Text(verbatim: current.title).laaTextStyle(.heading)
                            .foregroundStyle(LAAColor.text)
                        Text(verbatim: summary).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                    if let note = activeSnapshot?.requests.first(where: { $0.request.projectId == current.id && $0.request.generate == nil })?.report?.text,
                       !note.isEmpty {
                        Text(verbatim: note).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText).lineLimit(2)
                    }
                }
                if let error { LAAStudioConnectionLine(message: error) { Task { await load() } } }
                if let snapshot = activeSnapshot, snapshot.supportsV2,
                   current.id.wholeMatch(of: #/^atelier-[0-9]{6}$/#) == nil {
                    LAAStudioCreateView(snapshot: snapshot, initialProject: current, draftID: current.id,
                        inline: true, adoption: LAAStudioAdoptButton(project: current, reviews: detail?.reviews ?? []),
                        onSubmitted: { Task { await load() } })
                        .id(current.id)
                }
                if !versions.isEmpty || LAAStudioMedia.driveURL(driveURL) != nil {
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        Text(verbatim: "Delivery").laaTextStyle(.section).fontWeight(.semibold).foregroundStyle(LAAColor.secondaryText)
                        ForEach(versions) { item in
                            NavigationLink { LAAStudioItemView(items: versions, startIndex: versions.firstIndex { $0.id == item.id } ?? 0,
                                project: current, snapshot: activeSnapshot, reviews: detail?.reviews ?? [], driveURL: driveURL, allowsReview: detail != nil) } label: {
                                Label { Text(verbatim: item.name) } icon: { LAASymbol(item.symbol) }.frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                            }
                        }
                        if let url = LAAStudioMedia.driveURL(driveURL) {
                            ShareLink(String("Share"), item: url).frame(minHeight: 44)
                            Button {
                                if !LAAWorkLinkRequest.shared.open(url) {
                                    UIApplication.shared.open(url)
                                }
                            } label: {
                                Label { Text(verbatim: String("Open in Drive")) } icon: { LAASymbol("folder") }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            .buttonStyle(LAATactilePressButtonStyle())
                            .accessibilityIdentifier("laa.studio.work.openInDrive")
                        }
                    }
                }
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        HStack {
                            Text(verbatim: "Pages & Assets").laaTextStyle(.section).fontWeight(.semibold).foregroundStyle(LAAColor.secondaryText)
                            Spacer()
                            if Set(allItems.map(\.kind)).count > 1 {
                                LAAChromeIconMenu(icon: .filter, label: "Type") {
                                    Picker(String("Type"), selection: $filter) {
                                        ForEach(LAAStudioFilter.allCases) { Text(verbatim: $0.rawValue).tag($0) }
                                    }
                                }
                            }
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: LAASpacing.x2), count: 3), spacing: LAASpacing.x3) {
                            ForEach(items) { item in
                                Group {
                                    if gallery.contains(where: { $0.id == item.id }) {
                                        Button { selectedItem = item.id; scroll.scrollTo("gallery", anchor: .top) } label: { itemLabel(item) }
                                    } else {
                                        NavigationLink { LAAStudioItemView(items: items, startIndex: items.firstIndex { $0.id == item.id } ?? 0,
                                            project: current, snapshot: activeSnapshot, reviews: detail?.reviews ?? [], driveURL: driveURL, allowsReview: detail != nil) } label: { itemLabel(item) }
                                    }
                                }.buttonStyle(.plain).accessibilityIdentifier("laa.studio.item.\(item.id)")

                            }
                        }
                    }
                }
                if !displacedDrafts.isEmpty, let snapshot = activeSnapshot {
                    ForEach(displacedDrafts) { draft in
                        NavigationLink(String("保存した講評の下書き")) {
                            LAAStudioReviewView(snapshot: snapshot, project: current, target: draft.target,
                                targetName: draft.targetName ?? "Saved Version", revision: draft.revision ?? current.revision,
                                reviews: detail?.reviews ?? [], unavailableInListing: true)
                        }.frame(minHeight: 44).accessibilityIdentifier("laa.studio.displaced.\(draft.id)")
                    }
                }
            }.padding(LAASpacing.horizontal).laaPageWidth()
        }.background(LAAColor.background.ignoresSafeArea())
            .tint(LAAColor.link).navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(!laaDesktop)
            .laaEdgeSwipeBack(!laaDesktop)
            .toolbar {
                if !laaDesktop {
                    LAABackToolbar(action: { dismiss() })
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 2) {
                            Text(verbatim: current.title).laaTextStyle(.heading).lineLimit(1)
                            Text(verbatim: summary).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText).lineLimit(1)
                        }
                    }
                }
            }
            .task(id: bridge.revision) { await load() }.refreshable { await load() }

        }
    }
    private func itemLabel(_ item: LAAStudioWorkItem) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            LAAStudioThumbnail(path: item.thumbnail, symbol: item.symbol).aspectRatio(1, contentMode: .fit)
            Text(verbatim: item.name).laaTextStyle(.secondary).lineLimit(2).foregroundStyle(LAAColor.text)
        }
    }
    private var summary: String {
        let count = current.pages.isEmpty ? "\(current.assets?.count ?? 0)点" : "\(current.pages.count)ページ"
        let time = LAAStudioPresentation.relativeDate(current.syncedAt)
        return time.isEmpty ? count : count + " · " + time
    }
    private var allItems: [LAAStudioWorkItem] {
        return current.pages.map { page in
            LAAStudioWorkItem(id: "page:\(page.id)", name: page.name, kind: "page", media: page.preview,
                poster: nil, usdz: nil, preparing: false, unavailable: nil, previewOnly: false,
                target: .page(page.id), revision: current.revision, bytes: nil, createdAt: nil)
        } + (current.assets ?? []).map { asset in
            LAAStudioWorkItem(id: "asset:\(asset.id)", name: asset.name, kind: asset.kind, media: asset.url,
                poster: asset.poster, usdz: asset.usdz, preparing: asset.preparing == true,
                unavailable: asset.unavailable, previewOnly: asset.previewOnly == true, target: nil,
                revision: current.revision, bytes: nil, createdAt: nil)
        }
    }
    private var gallery: [LAAStudioWorkItem] {
        let content = allItems + versions.filter { $0.revision == current.revision }
        return content.filter { ["page", "image", "video", "pdf"].contains($0.kind) }
    }
    @MainActor private func load() async {
        guard !loading, LAAStudioData.available(bridge) else { return }
        loading = true; error = nil
        defer { loading = false }
        let revision = bridge.revision
        do {
            if snapshot == nil {
                let result = try await LAAStudioData.snapshot(bridge)
                guard revision == bridge.revision else { return }; fetchedSnapshot = result
            }
            guard activeSnapshot?.supportsV2 == true else { detail = nil; return }
            let result = try await LAAStudioData.project(project.id, bridge: bridge)
            guard revision == bridge.revision else { return }; detail = result
            LAAStudioCache.save(result, scope: LAAStudioCache.scope(bridge), item: project.id)
            refreshDisplacedDrafts()
        } catch is CancellationError { }
        catch {
            if revision == bridge.revision {
                if !LAAStudioData.isTransportInterruption(error) { detail = nil; fetchedSnapshot = nil; displacedDrafts = [] }
                self.error = LAAStudioData.message(error)
            }
        }
    }
    @MainActor private func refreshDisplacedDrafts() {
        guard let detail, let deviceID = bridge.deviceID else { displacedDrafts = []; return }
        draftStorageError = false
        for version in detail.versions {
            if !LAAStudioReviewStore.upgradeLegacy(deviceID: deviceID, projectID: project.id, target: .version(version.id),
                                                   targetName: version.name, revision: version.revision) { draftStorageError = true }
        }
        displacedDrafts = LAAStudioReviewStore.displaced(deviceID: deviceID, projectID: project.id,
                                                        listedVersionIDs: Set(detail.versions.map(\.id)))
    }
}

private struct LAAStudioGallery: View {
    let items: [LAAStudioWorkItem]
    @Binding var selection: String
    let driveURL: String?
    let height: CGFloat
    var body: some View {
        VStack(spacing: LAASpacing.x2) {
        TabView(selection: $selection) {
            ForEach(items) { item in
                Group {
                    if item.kind == "video", item.id == selection,
                       let path = LAAStudioMedia.bridgePath(item.media, allowed: ["mp4"]) {
                        LAAStudioPlayerView(asset: .init(id: item.id, name: item.name, kind: "video", url: item.media,
                            poster: item.poster, unavailable: item.unavailable, previewOnly: item.previewOnly), path: path)
                    } else if item.preparing {
                        Text(verbatim: "Preparing Preview").foregroundStyle(LAAColor.secondaryText)
                    } else if let unavailable = item.unavailable {
                        Text(verbatim: unavailable).foregroundStyle(LAAColor.secondaryText)
                    } else if item.kind == "pdf" {
                        LAAStudioFilePreview(path: item.media, driveURL: driveURL)
                    } else {
                        LAAStudioThumbnail(path: item.thumbnail, symbol: item.symbol)
                    }
                }.tag(item.id)
                    .accessibilityLabel(item.name)
            }
        }.tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: height).background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.photo))
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
            .accessibilityIdentifier("laa.studio.gallery")
            if let index = items.firstIndex(where: { $0.id == selection }) {
                HStack {
                    Text(verbatim: items[index].name).laaTextStyle(.secondary).fontWeight(.semibold).lineLimit(2)
                    // The count alone says where the gallery is; page dots repeated it.
                    Spacer(minLength: LAASpacing.x2)
                    Text(verbatim: "\(index + 1) / \(items.count)").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
            }
        }
            .onAppear { if selection.isEmpty { selection = items.first?.id ?? "" } }
            .onChange(of: items.map(\.id)) { _, ids in if !ids.contains(selection) { selection = ids.first ?? "" } }
    }
}

private struct LAAStudioItemView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    let items: [LAAStudioWorkItem]
    let project: LAAStudioProject
    let snapshot: LAAStudioSnapshot?
    let driveURL: String?
    let allowsReview: Bool
    @State private var index: Int
    @State private var reviews: [LAAStudioReview]
    init(items: [LAAStudioWorkItem], startIndex: Int, project: LAAStudioProject,
         snapshot: LAAStudioSnapshot?, reviews: [LAAStudioReview], driveURL: String?, allowsReview: Bool) {
        self.items = items; self.project = project; self.snapshot = snapshot
        self.driveURL = driveURL; self.allowsReview = allowsReview; _index = State(initialValue: startIndex)
        _reviews = State(initialValue: reviews)
    }
    private var item: LAAStudioWorkItem { items[index] }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x4) {
                HStack {
                    Button { index -= 1 } label: { Label { Text(verbatim: "Back") } icon: { Image(systemName: "chevron.left") }.frame(minHeight: LAASpacing.minimumTouchTarget) }.disabled(index == 0)
                    Spacer()
                    Text(verbatim: "\(index + 1) / \(items.count)").laaTextStyle(.secondary)
                    Spacer()
                    Button { index += 1 } label: { Label { Text(verbatim: "Next") } icon: { Image(systemName: "chevron.right") }.frame(minHeight: LAASpacing.minimumTouchTarget) }.disabled(index + 1 == items.count)
                }
                Text(verbatim: item.name).font(LAAType.title(item.name)).foregroundStyle(LAAColor.text)
                Text(verbatim: "\(item.kind.capitalized) · Revision \(item.revision)").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                if let bytes = item.bytes {
                    Text(verbatim: "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) · \(LAAWorkPresentation.date(item.createdAt))")
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
                if item.previewOnly { Text(verbatim: "Preview Copy").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText) }
                if item.preparing { Text(verbatim: "閲覧用コピーを準備中です。時間をおいて作品を更新してください。").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText) }
                content.id(item.id)
                if allowsReview, let snapshot, snapshot.supportsV2, project.id.wholeMatch(of: #/^atelier-[0-9]{6}$/#) == nil {
                    LAAStudioCreateView(snapshot: snapshot, initialProject: project,
                        initialPrompt: "「" + item.name + "」の直し: ", draftID: project.id, inline: true)
                }
            }.padding(LAASpacing.horizontal).laaPageWidth()
        }.background(LAAColor.background.ignoresSafeArea()).navigationTitle(Text(verbatim: "Preview"))
            .navigationBarTitleDisplayMode(.inline).tint(LAAColor.link)
            .onAppear {
                guard allowsReview else { return }
                Task { if let detail = try? await LAAStudioData.project(project.id, bridge: bridge) { reviews = detail.reviews } }
            }
    }
    @ViewBuilder private var content: some View {
        if item.unavailable == nil && ["page", "image", "pdf"].contains(item.kind),
           LAAStudioMedia.bridgePath(item.media, allowed: item.kind == "pdf" ? ["pdf"] : ["jpg", "png", "webp"]) != nil {
            LAAStudioFilePreview(path: item.media, driveURL: driveURL)
        } else if item.unavailable == nil && item.kind == "model", LAAStudioMedia.bridgePath(item.usdz, allowed: ["usdz"]) != nil {
            LAAStudioFilePreview(path: item.usdz, driveURL: driveURL)
        } else if item.unavailable == nil && ["video", "audio"].contains(item.kind),
                  let path = LAAStudioMedia.bridgePath(item.media, allowed: item.kind == "video" ? ["mp4"] : ["mp3"]) {
            LAAStudioPlayerView(asset: .init(id: item.id, name: item.name, kind: item.kind, url: item.media,
                                             poster: item.poster, unavailable: nil, previewOnly: item.previewOnly), path: path)
        } else {
            Text(verbatim: reason).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            if let url = LAAStudioMedia.driveURL(driveURL) {
                Link(destination: url) { Label { Text(verbatim: "Open in Drive") } icon: { Image(systemName: "arrow.up.right.square") }.frame(minHeight: LAASpacing.minimumTouchTarget) }
            }
        }
    }
    private var reason: String {
        if item.preparing { return "閲覧用コピーができるまでお待ちください。" }
        switch item.unavailable {
        case "too_large": return "サイズまたは長さが上限を超えています。"
        case "unsupported_format": return "この形式はアプリで閲覧できません。"
        case "conversion_failed": return "閲覧用コピーを作成できませんでした。"
        case "source_unreadable": return "元のファイルを読み取れませんでした。"
        default: return item.kind == "model" ? "この3Dはアプリで閲覧できません。" : LAACopy.Studio.unsupported
        }
    }
}
#endif
