#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAUnifiedSearchView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.openURL) private var openSystemURL
    @ObservedObject private var router = LAASearchRouter.shared
    @StateObject private var engine: LAASearchEngine
    @State private var selectedItemID: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let onOpenURL: ((URL) -> Void)?
    private let onSelectTab: ((LAATab) -> Void)?
    private let isFixture: Bool

    init(onOpenURL: ((URL) -> Void)? = nil, onSelectTab: ((LAATab) -> Void)? = nil) {
        self.onOpenURL = onOpenURL
        self.onSelectTab = onSelectTab
        #if DEBUG
        self.isFixture = ProcessInfo.processInfo.arguments.contains("-laa-search-fixture")
        #else
        self.isFixture = false
        #endif
        _engine = StateObject(wrappedValue: LAASearchEngine())
    }

    #if DEBUG
    init(fixtureState: LAASearchViewState, desktop: Bool = false) {
        self.onOpenURL = nil
        self.onSelectTab = nil
        self.isFixture = true
        let engine = LAASearchEngine()
        engine.applyFixture(state: fixtureState)
        _engine = StateObject(wrappedValue: engine)
    }

    static func previewForSnapshot(state: LAASearchViewState, desktop: Bool = false) -> some View {
        LAAUnifiedSearchView(fixtureState: state, desktop: desktop)
            .frame(width: desktop ? 720 : 440, height: 956)
            .background(LAAColor.background)
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x4) {
            HStack(alignment: .center, spacing: LAASpacing.x2) {
                LAAScreenHeader(title: LAASearchCopy.title, identifier: "unifiedSearch.title")
                Spacer(minLength: 0)
                LAACloseButton(label: LAASearchCopy.cancel) { router.isPresented = false }
                    .accessibilityIdentifier("unifiedSearch.close")
            }
            LAASearchField(placeholder: LAASearchCopy.placeholder, text: $engine.query,
                           identifier: "unifiedSearch.field", focus: $searchFocused, glass: true)
                .onSubmit { _ = openSubmitted() }
                .padding(.horizontal, LAASpacing.x1)
            domainChips
            content
        }
        .padding(.horizontal, LAASpacing.x4)
        .padding(.top, LAASpacing.x4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(LAAColor.background)
        .onKeyPress(.downArrow) { moveSelection(by: 1) }
        .onKeyPress(.upArrow) { moveSelection(by: -1) }
        .onKeyPress(.return) { openSelected() }
        .onKeyPress(.escape) { router.isPresented = false; return .handled }
        .sheet(item: hqDocBinding) { doc in
            LAASearchHQDocView(docID: doc.id) { router.pendingHQDocID = nil }
                .environmentObject(bridge)
        }
        .onAppear {
            guard !isFixture else { return }
            searchFocused = true
            Task { @MainActor in
                await Task.yield()
                searchFocused = true
            }
            if engine.query.isEmpty, !router.initialQuery.isEmpty { engine.query = router.initialQuery }
            if engine.selectedDomain == nil { engine.selectedDomain = router.initialDomain }
            engine.search(appState: appState, bridge: bridge)
        }
        .onChange(of: engine.groups) { _, _ in
            if let current = selectedItemID, !allFlatItems.contains(where: { $0.id == current }) {
                selectedItemID = nil
            }
        }
        .onChange(of: engine.query) { _, _ in
            guard !isFixture else { return }
            selectedItemID = nil
            engine.search(appState: appState, bridge: bridge)
        }
        .onChange(of: engine.selectedDomain) { _, _ in
            guard !isFixture else { return }
            selectedItemID = nil
            engine.search(appState: appState, bridge: bridge)
        }
        .onDisappear { engine.cancel() }
    }

    private var hqDocBinding: Binding<LAASearchHQDocTarget?> {
        Binding(
            get: { router.pendingHQDocID.map { LAASearchHQDocTarget(id: $0) } },
            set: { router.pendingHQDocID = $0?.id }
        )
    }

    private var domainChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LAASpacing.x2) {
                chip(title: LAASearchCopy.all, domain: nil, identifier: "unifiedSearch.domain.all")
                ForEach(LAASearchDomain.allCases) { domain in
                    chip(title: domain.displayTitle, domain: domain, identifier: "unifiedSearch.domain.\(domain.rawValue)")
                }
            }
            .padding(.horizontal, LAASpacing.x1)
            .padding(.vertical, LAASpacing.x1)
        }
        .accessibilityIdentifier("unifiedSearch.domains")
    }

    private func chip(title: String, domain: LAASearchDomain?, identifier: String) -> some View {
        let selected = engine.selectedDomain == domain
        return Button {
            engine.selectedDomain = domain
        } label: {
            Text(verbatim: title)
                .laaTextStyle(.secondary)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                .lineLimit(1)
                .padding(.horizontal, LAASpacing.x3)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
                .background(selected ? LAAColor.selectionFill : LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous).stroke(LAAColor.separator, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var content: some View {
        switch engine.state {
        case .empty:
            emptyState
        case .typing:
            statusCard(title: LAASearchCopy.typing, detail: nil, systemImage: "ellipsis")
        case .results, .noResults, .offline, .error:
            resultScroll
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x5) {
                statusCard(title: LAASearchCopy.emptyLead, detail: LAASearchCopy.emptyHint, systemImage: "magnifyingglass")
                Button {
                    engine.selectedDomain = .doc
                    engine.query = "【記入】"
                } label: {
                    HStack(spacing: LAASpacing.x2) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .foregroundStyle(LAAColor.link)
                            .accessibilityHidden(true)
                        Text(verbatim: LAASearchCopy.quickUnfilled)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.link)
                    }
                    .padding(.horizontal, LAASpacing.x3)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                    .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous).stroke(LAAColor.separator, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("unifiedSearch.quickUnfilled")
                if !engine.recents.isEmpty {
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        LAASectionHeader(LAASearchCopy.recents)
                        surface {
                            ForEach(Array(engine.recents.enumerated()), id: \.offset) { index, recent in
                                Button {
                                    engine.query = recent
                                } label: {
                                    rowLabel(title: recent, subtitle: nil, systemImage: "clock")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("unifiedSearch.recent.\(index)")
                                if index + 1 < engine.recents.count { separator }
                            }
                        }
                    }
                }
                alstroemeriaCard
            }
            .padding(.bottom, LAASpacing.x6)
        }
    }

    private var resultScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x5) {
                    if engine.state == .offline {
                        notice(text: "\(LAASearchCopy.offline) — \(LAASearchCopy.offlineHint)", systemImage: "wifi.slash")
                    }
                    if case .error(let message) = engine.state {
                        errorCard(message: message)
                    }
                    if !engine.degradedDomains.isEmpty {
                        notice(text: "\(LAASearchCopy.degraded): \(engine.degradedDomains.joined(separator: ", "))", systemImage: "exclamationmark.circle")
                    }
                    if engine.state == .noResults {
                        statusCard(title: LAASearchCopy.noResults, detail: LAASearchCopy.noResultsHint, systemImage: "magnifyingglass")
                    }
                    ForEach(engine.groups) { group in
                        groupView(group)
                    }
                    alstroemeriaCard
                }
                .padding(.bottom, LAASpacing.x6)
            }
            .onChange(of: selectedItemID) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.15)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
        .accessibilityIdentifier("unifiedSearch.results")
    }

    private func groupView(_ group: LAASearchResultGroup) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            HStack(spacing: LAASpacing.x2) {
                LAASectionHeader(group.domain == .studio ? LAASearchCopy.studio : group.label)
                Spacer(minLength: 0)
                Text(verbatim: "\(group.total)")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .monospacedDigit()
            }
            surface {
                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                    Button { open(item) } label: {
                        resultRow(item)
                    }
                    .buttonStyle(.plain)
                    .id(item.id)
                    .accessibilityIdentifier("unifiedSearch.result.\(item.id)")
                    if index + 1 < group.items.count { separator }
                }
            }
        }
    }

    private func resultRow(_ item: LAASearchResultItem) -> some View {
        HStack(alignment: .top, spacing: LAASpacing.x3) {
            Image(systemName: item.domain.systemImage)
                .foregroundStyle(LAAColor.link)
                .frame(width: 22, height: 22)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                    Text(LAASearchNormalizer.highlighted(item.title, query: engine.query))
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                    if let ref = item.ref {
                        Text(verbatim: ref)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.link)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
                if !item.subtitle.isEmpty {
                    Text(verbatim: item.subtitle)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }
                if !item.snippet.isEmpty {
                    Text(LAASearchNormalizer.highlighted(item.snippet, query: engine.query))
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LAASpacing.x3)
        .padding(.vertical, LAASpacing.x3)
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .background(selectedItemID == item.id ? LAAColor.selectionFill : Color.clear)
        .contentShape(Rectangle())
    }

    private func rowLabel(title: String, subtitle: String?, systemImage: String) -> some View {
        HStack(spacing: LAASpacing.x3) {
            Image(systemName: systemImage).foregroundStyle(LAAColor.secondaryText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).laaTextStyle(.body).foregroundStyle(LAAColor.text).lineLimit(1)
                if let subtitle {
                    Text(verbatim: subtitle).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LAASpacing.x3)
        .padding(.vertical, LAASpacing.x3)
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .contentShape(Rectangle())
    }

    private func statusCard(title: String, detail: String?, systemImage: String) -> some View {
        surface {
            HStack(spacing: LAASpacing.x3) {
                Image(systemName: systemImage).foregroundStyle(LAAColor.link).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    Text(verbatim: title).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                    if let detail {
                        Text(verbatim: detail).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(LAASpacing.x4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func notice(text: String, systemImage: String) -> some View {
        HStack(spacing: LAASpacing.x2) {
            Image(systemName: systemImage).foregroundStyle(LAAColor.attention).accessibilityHidden(true)
            Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LAASpacing.x2)
        .accessibilityIdentifier("unifiedSearch.notice")
    }

    private func surface<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
        return content()
            .background(LAAColor.surface, in: shape)
            .overlay(shape.stroke(LAAColor.separator, lineWidth: 1))
    }

    private var separator: some View {
        Rectangle().fill(LAAColor.separator).frame(height: 1).padding(.leading, LAASpacing.x5)
    }

    private func open(_ item: LAASearchResultItem) {
        guard let url = URL(string: item.link) else { return }
        if let onOpenURL { onOpenURL(url) }
        else { _ = router.handle(url: url, appState: appState, openTab: onSelectTab ?? { _ in }) }
    }

    @ViewBuilder private var alstroemeriaCard: some View {
        if let url = engine.alstroemeriaURL {
            surface {
                Button { openSystemURL(url) } label: {
                    rowLabel(title: LAASearchCopy.alstroemeriaTitle, subtitle: LAASearchCopy.alstroemeriaSubtitle, systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("unifiedSearch.alstroemeria")
            }
        }
    }

    private func errorCard(message: String) -> some View {
        surface {
            HStack(spacing: LAASpacing.x3) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(LAAColor.attention)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    Text(verbatim: LAASearchCopy.errorTitle).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                    Text(verbatim: message).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: 0)
                Button { engine.retry(appState: appState, bridge: bridge) } label: {
                    Text(verbatim: LAASearchCopy.retry)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.link)
                        .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("unifiedSearch.retry")
            }
            .padding(LAASpacing.x4)
        }
    }

    private var allFlatItems: [LAASearchResultItem] {
        engine.groups.flatMap(\.items)
    }

    private func moveSelection(by delta: Int) -> KeyPress.Result {
        guard let next = LAASearchKeyboard.nextSelection(current: selectedItemID, in: allFlatItems, delta: delta) else {
            return .ignored
        }
        selectedItemID = next
        return .handled
    }

    private func openSelected() -> KeyPress.Result {
        guard let item = LAASearchKeyboard.itemToOpen(selectedID: selectedItemID, in: allFlatItems, allowFirstFallback: false) else {
            return .ignored
        }
        open(item)
        return .handled
    }

    private func openSubmitted() -> KeyPress.Result {
        guard let item = LAASearchKeyboard.itemToOpen(selectedID: selectedItemID, in: allFlatItems, allowFirstFallback: true) else {
            return .ignored
        }
        open(item)
        return .handled
    }
}

enum LAASearchKeyboard {
    static func nextSelection(current: String?, in items: [LAASearchResultItem], delta: Int) -> String? {
        guard !items.isEmpty else { return nil }
        guard let current, let idx = items.firstIndex(where: { $0.id == current }) else {
            return delta >= 0 ? items.first?.id : items.last?.id
        }
        let next = max(0, min(items.count - 1, idx + delta))
        return items[next].id
    }

    static func itemToOpen(selectedID: String?, in items: [LAASearchResultItem], allowFirstFallback: Bool) -> LAASearchResultItem? {
        if let selectedID, let selected = items.first(where: { $0.id == selectedID }) {
            return selected
        }
        return allowFirstFallback ? items.first : nil
    }
}

private struct LAASearchHQDocTarget: Identifiable {
    let id: String
}

private struct LAASearchHQDocResponse: Decodable {
    let data: LAASearchHQDocPayload
}

private struct LAASearchHQDocPayload: Decodable {
    let id: String
    let path: String
    let title: String
    let text: String
}

private struct LAASearchHQDocView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    let docID: String
    let onClose: () -> Void
    @State private var doc: LAASearchHQDocPayload?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x3) {
                    if let doc {
                        Text(verbatim: doc.path)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                        Text(verbatim: doc.text)
                            .laaTextStyle(.body)
                            .foregroundStyle(LAAColor.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if failed {
                        Text(verbatim: LAASearchCopy.hqDocError)
                            .laaTextStyle(.body)
                            .foregroundStyle(LAAColor.secondaryText)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .padding(LAASpacing.x4)
            }
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(doc?.title ?? LAASearchCopy.doc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton(label: LAASearchCopy.cancel, action: onClose)
                }
            }
            .task(id: docID) { await load() }
        }
    }

    private func load() async {
        failed = false
        var components = URLComponents()
        components.path = "/v1/search/doc"
        components.queryItems = [URLQueryItem(name: "id", value: docID)]
        do {
            let envelope: LAASearchHQDocResponse = try await bridge.read(components.string ?? "/v1/search/doc")
            doc = envelope.data
        } catch {
            failed = true
        }
    }
}
#endif
