#if LAA_BUILD
import Foundation

@MainActor final class LAASearchEngine: ObservableObject {
    @Published var query: String
    @Published var selectedDomain: LAASearchDomain?
    @Published private(set) var state: LAASearchViewState = .empty
    @Published private(set) var groups: [LAASearchResultGroup] = []
    @Published private(set) var degradedDomains: [String] = []
    @Published private(set) var alstroemeriaURL: URL?
    @Published private(set) var recents: [String] = []

    private var generation: UInt64 = 0
    private var remoteTask: Task<Void, Never>?
    private let recentsKey = "laa.search.recents.v1"

    init(query: String = "", domain: LAASearchDomain? = nil) {
        self.query = query
        self.selectedDomain = domain
        recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        #if DEBUG
        applyLaunchFixtureIfNeeded()
        #endif
    }

    func search(appState: AppState, bridge: LAABridgeSession) {
        generation &+= 1
        let generationAtStart = generation
        remoteTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            groups = []
            degradedDomains = []
            alstroemeriaURL = nil
            state = .empty
            return
        }
        let local = localGroups(query: trimmed, appState: appState)
        groups = local
        state = local.isEmpty ? .typing : .results
        remoteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled, let self, generationAtStart == generation else { return }
            await fetchRemote(trimmed, appState: appState, bridge: bridge, local: local, generation: generationAtStart)
        }
    }

    func retry(appState: AppState, bridge: LAABridgeSession) {
        search(appState: appState, bridge: bridge)
    }

    func cancel() {
        generation &+= 1
        remoteTask?.cancel()
    }

    private func fetchRemote(_ text: String, appState: AppState, bridge: LAABridgeSession, local: [LAASearchResultGroup], generation expected: UInt64) async {
        var components = URLComponents()
        components.path = "/v1/search"
        var queryItems = [URLQueryItem(name: "q", value: text), URLQueryItem(name: "limit", value: "5")]
        if let selectedDomain { queryItems.append(URLQueryItem(name: "domains", value: selectedDomain.wireValue)) }
        components.queryItems = queryItems
        do {
            // `bridge.read` already unwraps the Bridge's `{data, requestId}` envelope.
            let payload: LAASearchPayload = try await bridge.read(components.string ?? "/v1/search")
            guard expected == generation else { return }
            groups = merge(local: local, remote: payload.groups)
            degradedDomains = payload.degradedDomains
            alstroemeriaURL = payload.alstroemeriaUrl.flatMap(URL.init(string:))
            state = groups.isEmpty ? .noResults : .results
            remember(text)
        } catch {
            guard expected == generation else { return }
            if error is CancellationError { return }
            groups = local
            degradedDomains = []
            if isOffline(error) { state = .offline }
            else { state = .error(error.localizedDescription) }
        }
    }

    private func isOffline(_ error: Error) -> Bool {
        if let bridgeError = error as? LAABridgeError, bridgeError == .unauthorized { return false }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain || error is LAABridgeError
    }

    private func merge(local: [LAASearchResultGroup], remote: [LAASearchResultGroup]) -> [LAASearchResultGroup] {
        var byDomain: [LAASearchDomain: LAASearchResultGroup] = [:]
        for group in local + remote {
            if var existing = byDomain[group.domain] {
                var items = existing.items
                for item in group.items where !items.contains(where: { $0.id == item.id }) { items.append(item) }
                items.sort { $0.score > $1.score }
                existing = LAASearchResultGroup(domain: group.domain, label: group.label, total: max(existing.total, group.total), items: items)
                byDomain[group.domain] = existing
            } else {
                byDomain[group.domain] = group
            }
        }
        return LAASearchDomain.allCases.compactMap { byDomain[$0] }
    }

    private func localGroups(query text: String, appState: AppState) -> [LAASearchResultGroup] {
        var staffItems: [LAASearchResultItem] = []
        if selectedDomain == nil || selectedDomain == .staff {
            for bot in appState.botRoster where !bot.isHiddenByMeta && !LAAStaff.isHidden(profile: bot.name) {
                let haystack = [bot.displayLabel, bot.name, bot.profileDescription, bot.lastPreview ?? ""].joined(separator: "\n")
                guard LAASearchNormalizer.matches(text, ref: nil, in: haystack),
                      !LAASearchInternalFilter.isInternalText(haystack) else { continue }
                staffItems.append(LAASearchResultItem(
                    id: "staff:\(bot.name)", domain: .staff, title: bot.displayLabel,
                    subtitle: bot.name, snippet: LAASearchNormalizer.snippet(in: bot.lastPreview ?? bot.profileDescription, query: text),
                    ref: nil, link: "laa://chat/\(bot.name)", updatedAt: nil,
                    localOnly: false, restricted: false, score: 60
                ))
                if staffItems.count >= 5 { break }
            }
        }
        var items: [LAASearchResultItem] = []
        if selectedDomain == nil || selectedDomain == .chat {
            for session in appState.sessions {
                let haystack = [session.title, session.preview ?? "", session.model].joined(separator: "\n")
                guard LAASearchNormalizer.matches(text, ref: nil, in: haystack),
                      !LAASearchInternalFilter.isInternalText(haystack) else { continue }
                items.append(LAASearchResultItem(
                    id: "chat:\(session.id)", domain: .chat, title: session.title,
                    subtitle: session.model, snippet: LAASearchNormalizer.snippet(in: session.preview ?? "", query: text),
                    ref: nil, link: "laa://chat/\(session.id)", updatedAt: nil,
                    localOnly: false, restricted: false, score: session.isActive ? 55 : 35
                ))
                if items.count >= 5 { break }
            }
        }
        var groups: [LAASearchResultGroup] = []
        if !staffItems.isEmpty {
            groups.append(LAASearchResultGroup(domain: .staff, label: LAASearchDomain.staff.displayTitle, total: staffItems.count, items: staffItems))
        }
        if !items.isEmpty {
            groups.append(LAASearchResultGroup(domain: .chat, label: LAASearchDomain.chat.displayTitle, total: items.count, items: items))
        }
        return groups
    }

    private func remember(_ text: String) {
        guard text.count >= 2 else { return }
        var values = recents.filter { $0 != text }
        values.insert(text, at: 0)
        if values.count > 8 { values = Array(values.prefix(8)) }
        recents = values
        UserDefaults.standard.set(values, forKey: recentsKey)
    }

    #if DEBUG
    private func applyLaunchFixtureIfNeeded() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-laa-search-fixture"), index + 1 < arguments.count else { return }
        let fixture = arguments[index + 1]
        switch fixture {
        case "empty": state = .empty
        case "typing": query = "検"; state = .typing
        case "results": query = "検索"; groups = Self.fixtureGroups; state = .results
        #if os(iOS) && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        case "drive-file" where arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE"):
            query = "Sample"
            let file = LAASearchResultItem(
                id: "drive:fixture", domain: .driveUltra, title: "Ultra Sample.pdf", subtitle: "", snippet: "",
                ref: nil, link: "laa://drive?account=ultra&id=ultra_doc_2&kind=file",
                updatedAt: nil, localOnly: false, restricted: false, score: 100
            )
            groups = [LAASearchResultGroup(domain: .driveUltra, label: LAASearchDomain.driveUltra.displayTitle,
                                           total: 1, items: [file])]
            state = .results
        #endif
        case "no-results": query = "存在しない語"; state = .noResults
        case "offline": query = "検索"; groups = Self.fixtureGroups; degradedDomains = ["drive_ultra"]; state = .offline
        case "error": query = "検索"; state = .error("fixture error")
        default: break
        }
    }

    static let fixtureGroups: [LAASearchResultGroup] = [
        LAASearchResultGroup(domain: .session, label: LAASearchDomain.session.displayTitle, total: 1, items: [
            LAASearchResultItem(id: "session:fixture", domain: .session, title: "統合検索の実装", subtitle: "active", snippet: "検索結果の表示を作る", ref: "S4", link: "laa://work/sessions/fixture", updatedAt: nil, localOnly: false, restricted: false, score: 100),
        ]),
        LAASearchResultGroup(domain: .doc, label: LAASearchDomain.doc.displayTitle, total: 1, items: [
            LAASearchResultItem(id: "doc:fixture", domain: .doc, title: "検索設計", subtitle: "Memory/search.md", snippet: "統合検索の設計", ref: nil, link: "laa://brain/fixture", updatedAt: nil, localOnly: false, restricted: false, score: 80),
        ]),
    ]

    func applyFixture(state fixture: LAASearchViewState) {
        switch fixture {
        case .empty: query = ""; groups = []; state = .empty
        case .typing: query = "検"; groups = []; state = .typing
        case .results: query = "検索"; groups = Self.fixtureGroups; state = .results
        case .noResults: query = "存在しない語"; groups = []; state = .noResults
        case .offline: query = "検索"; groups = Self.fixtureGroups; state = .offline
        case .error(let message): query = "検索"; groups = []; state = .error(message)
        }
    }
    #endif
}
#endif
