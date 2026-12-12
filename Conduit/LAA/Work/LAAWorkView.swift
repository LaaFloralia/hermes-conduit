#if LAA_BUILD
import SwiftUI
import LAAKit

struct LAAWorkView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Namespace private var workSegmentGlass
    let onRequestSettings: () -> Void
    let embeddedSection: Int?
    /// The Work hub's search on the phone.
    let query: String

    private var effectiveReduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    init(embeddedSection: Int? = nil, onRequestSettings: @escaping () -> Void, query: String = "") {
        self.embeddedSection = embeddedSection
        self.onRequestSettings = onRequestSettings
        self.query = query
        _section = State(initialValue: embeddedSection ?? 0)
    }

    @StateObject private var drafts = LAAWorkDrafts.makeStore(asyncLoad: true)
    @State private var section = 0
    @State private var projects: [LAAWorkProject] = []
    private let workspaces: [LAAWorkWorkspace] = []
    @State private var projectInstructionsAvailable = false
    @State private var failure: String?
    @State private var isLoading = false
    @State private var showPairing = false
    @State private var showNewProject = false
    @State private var refreshID = 0
    @State private var loadID = UUID()

    var body: some View {
        ZStack {
            LAAColor.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x6) {
                    if embeddedSection == nil {
                        header
                        segmentPicker
                    }
                    if section == 2 {
                        LAAOwnerTasksView(drafts: drafts, refreshID: refreshID).environmentObject(bridge)
                    } else if bridge.status != .paired {
                        connection
                    } else {
                        content
                    }
                }
                .padding(.horizontal, LAASpacing.horizontal)
                .padding(.top, LAASpacing.x2)
                .padding(.bottom, LAASpacing.x8)
                .laaPageWidth()
                .laaTextStyle(.body).foregroundStyle(LAAColor.text)
            }
            .refreshable { refreshID += 1 }
        }
        .navigationTitle(Text(verbatim: embeddedSection == nil ? "" : "Work"))
        .navigationBarTitleDisplayMode(embeddedSection == nil ? .inline : .large)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if embeddedSection == nil { LAASettingsToolbar(action: onRequestSettings) }
            else if section == 1 {
                LAAChromeToolbarItem {
                    LAAChromeIconButton(systemName: "plus", label: "Add Project") { showNewProject = true }
                        .disabled(bridge.status != .paired)
                }
            }
        }
        .tint(LAAColor.link)
        .sheet(isPresented: $showPairing) { LAAPairingView().environmentObject(bridge) }
        .sheet(isPresented: $showNewProject, onDismiss: { refreshID += 1 }) {
            LAAWorkProjectEditor(project: nil, canEditInstructions: true, drafts: drafts).environmentObject(bridge)
                .laaSheetSize(.form)
        }
        .onChange(of: embeddedSection) { _, value in if let value { section = value } }
        .task(id: "\(bridge.revision)-\(section)-\(refreshID)") { await load() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: LAASpacing.x4) {
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                Text(verbatim: "LAA").laaTextStyle(.section).fontWeight(.semibold).foregroundStyle(LAAColor.link)
                Text(verbatim: LAACopy.WorkTab.title).font(LAAType.screenTitle).foregroundStyle(LAAColor.text)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("laa.work.title")
                Text(verbatim: LAACopy.WorkTab.subtitle).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
            Spacer(minLength: LAASpacing.x2)
            if section == 1 {
                LAAChromeIconButton(systemName: "plus", label: LAACopy.WorkTab.newProject) { showNewProject = true }
                .accessibilityHint(Text(verbatim: bridge.status != .paired ? "Macへの接続が必要です。" : ""))
                .disabled(bridge.status != .paired)
            }
        }
    }

    private var segmentPicker: some View {
        LAAGlassClusterScope(spacing: LAASpace.s4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LAASpacing.x1) {
                    ForEach(LAACopy.WorkTab.segments.indices, id: \.self) { index in
                        let selected = section == index
                        Button {
                            LAAGlassMotion.perform(.snappy, reduceMotion: effectiveReduceMotion) {
                                section = index
                            }
                        } label: {
                            Text(verbatim: LAACopy.WorkTab.segments[index])
                                .laaTextStyle(.secondary).fontWeight(selected ? .semibold : .regular)
                                .foregroundStyle(selected ? LAAColor.text : LAAColor.secondaryText)
                                .padding(.horizontal, LAASpacing.x3)
                                .padding(.vertical, LAASpacing.x2)
                                .background {
                                    if selected {
                                        LAAGlassTravelingLens(id: "work.segment.active", in: workSegmentGlass)
                                    }
                                }
                                .frame(minHeight: LAASpacing.minimumTouchTarget)
                        }
                        .buttonStyle(LAATactilePressButtonStyle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(LAASpace.s4)
                // laa-design:allow pill Work hub segment bar uses shared iOS 26 Liquid Glass capsule container.
                .laaInteractiveGlass(in: Capsule(), interactive: true)
            }
        }
        .animation(LAAGlassMotion.spring(.snappy, reduceMotion: effectiveReduceMotion), value: section)
        .accessibilityIdentifier("work.segment")
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            if bridge.status == .keychainError {
                Label(LAAWorkPresentation.japanese("接続情報を読み取れません"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(LAAColor.attention)
                Text(verbatim: "右上の設定 > Mac で接続し直します。")
            } else {
                Label { Text(verbatim: "Disconnected") } icon: { Image(systemName: "circle") }
                    .foregroundStyle(LAAColor.secondaryText)
                Text(verbatim: bridge.status == .revoked || bridge.status == .unauthorized
                     ? "この端末の接続が無効です。新しいコードで接続してください。"
                     : LAACopy.bridgeNotPairedBody)
                Button(LAACopy.WorkTab.connect) { showPairing = true }
                    .buttonStyle(.laaPrimary)
            }
        }
        .workCard()
    }

    @ViewBuilder private var content: some View {
        if let failure {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                Label(LAAWorkPresentation.japanese("作業情報が応答しません。Macとの接続を確認してください。"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(LAAColor.attention)
                Text(verbatim: failure).foregroundStyle(LAAColor.text)
                Text(verbatim: "残っている一覧は前回取得した内容です。")
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                Button(LAACopy.WorkTab.retry) { Task { await load() } }
            }.workCard()
        }
        if isLoading { LAALoadingDots() }
        switch section {
        case 0: sessionList
        case 1: projectList
        default: EmptyView()
        }
    }

    private var sessionList: some View {
        LAAWorkSessionsSection(drafts: drafts, refreshID: refreshID, query: query).environmentObject(bridge)
    }

    private var projectList: some View {
        LAAWorkProjectsSection(drafts: drafts, refreshID: refreshID, query: query).environmentObject(bridge)
    }

    @MainActor private func load() async {
        let id = UUID()
        loadID = id
        let selected = section
        guard bridge.status == .paired, selected != 2 else { isLoading = false; failure = nil; return }
        isLoading = true
        failure = nil
        defer { if loadID == id { isLoading = false } }
        do {
            if selected == 0 || selected == 1 {
                let projectPage: [LAAWorkProject] = try await loadItems("/v1/projects")
                guard !Task.isCancelled, loadID == id else { return }
                projects = projectPage
                if let first = projectPage.first {
                    let detail: LAAWorkProject? = try? await bridge.read("/v1/projects/\(first.id)")
                    guard !Task.isCancelled, loadID == id else { return }
                    projectInstructionsAvailable = detail?.hasInstructionBody == true && detail?.instructionError == nil
                } else { projectInstructionsAvailable = false }
            }
        } catch is CancellationError {
            return
        } catch let error as LAABridgeError {
            if !Task.isCancelled && loadID == id { failure = error.japaneseText }
        } catch {
            if !Task.isCancelled && loadID == id { failure = "Macからの応答を読み取れませんでした。" }
        }
    }

    @MainActor private func loadItems<T: Decodable>(_ path: String) async throws -> [T] {
        var all: [T] = []
        var cursor: String?
        var seen = Set<String>()
        repeat {
            let query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
            let page: LAAWorkPage<T> = try await bridge.read(LAAWorkPresentation.path(path, query: query))
            all.append(contentsOf: page.items)
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw LAABridgeError.invalidResponse }
        } while cursor != nil && seen.count < 50
        guard cursor == nil else { throw LAABridgeError.invalidResponse }
        return all
    }
}

private struct LAAWorkCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(LAASpacing.x4).frame(maxWidth: .infinity, alignment: .leading)
            .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
            .laaTextStyle(.body).foregroundStyle(LAAColor.text)
    }
}
private struct LAAWorkListRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.vertical, LAASpacing.x4)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .overlay(alignment: .bottom) { Divider().overlay(LAAColor.separator) }
            .contentShape(Rectangle())
    }
}
/// A block on the paper under a 1pt rule: the ruled alternative to a card,
/// for detail screens that stack several blocks (at most two cards a screen).
private struct LAAWorkRuled: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.top, LAASpacing.x4).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .laaTextStyle(.body).foregroundStyle(LAAColor.text)
    }
}
extension View {
    func workCard() -> some View { modifier(LAAWorkCard()) }
    func workRuled() -> some View { modifier(LAAWorkRuled()) }
    func workListRow() -> some View { modifier(LAAWorkListRow()) }
}
#endif
