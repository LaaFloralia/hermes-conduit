#if LAA_BUILD
import CoreSpotlight
import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor final class LAASearchRouter: ObservableObject {
    static let shared = LAASearchRouter()
    @Published var isPresented = false
    @Published var initialQuery = ""
    @Published var initialDomain: LAASearchDomain?
    @Published var pendingBrainPath: String?
    @Published var pendingTaskID: String?
    @Published var pendingStudioID: String?
    @Published var pendingHQDocID: String?
    @Published var pendingTab: LAATab?
    /// Incremented when a specific `laa://chat/<target>` deep link is chosen so
    /// the Mac shell reveals the detail column even if that session was closed.
    @Published var pendingChatReveal = 0
    /// A Brain/HQ note a chat link named; validated by `LAAChatDocLinks` and forwarded to Freesia (`laanotes://`).
    @Published var pendingDocTarget: LAADocTarget?
    /// A `laanotes://` URL waiting to be forwarded to the standalone Notes app by the active shell.
    @Published var pendingNotesHandoffURL: URL?

    /// Forwards `target` (Chat's file links) to Freesia. Validated by `LAAChatDocLinks`.
    func openDoc(_ target: LAADocTarget) {
        isPresented = false
        pendingDocTarget = target
    }

    func present(query: String = "", domain: LAASearchDomain? = nil) {
        initialQuery = query
        initialDomain = domain
        isPresented = true
    }

    func toggle() {
        if isPresented {
            pendingHQDocID = nil
            isPresented = false
        } else {
            present()
        }
    }

    @discardableResult
    func handle(url: URL, appState: AppState? = nil, openTab: (LAATab) -> Void) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "laa" || scheme == "hortensia",
              let host = url.host?.lowercased() else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch host {
        case "search":
            if parts.count == 2, parts[0] == "doc", !parts[1].isEmpty {
                pendingHQDocID = parts[1]
                if !isPresented { isPresented = true }
                return true
            }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let query = components?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            let domainRaw = components?.queryItems?.first(where: { $0.name == "domain" })?.value
            let domain = LAASearchDomain.allCases.first { $0.rawValue == domainRaw || $0.wireValue == domainRaw }
            present(query: query, domain: domain)
            return true
        case "doc":
            if let handoff = LAANotesHandoff.url(for: url) {
                pendingNotesHandoffURL = handoff
                isPresented = false
                return true
            }
            return false
        case "brain":
            if let first = parts.first {
                pendingBrainPath = brainPath(from: first)
                isPresented = false
                return true
            }
            if let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value {
                pendingBrainPath = path
                isPresented = false
                return true
            }
            pendingNotesHandoffURL = LAANotesHandoff.rootURL
            isPresented = false
            return true
        case "tasks":
            if let handoff = LAANotesHandoff.url(for: url) {
                pendingNotesHandoffURL = handoff
                isPresented = false
                return true
            }
            return false
        case "work":
            if let handoff = LAANotesHandoff.url(for: url) {
                pendingNotesHandoffURL = handoff
                isPresented = false
                return true
            }
            guard LAAWorkLinkRequest.shared.open(url) else { return false }
            openTab(.work)
            isPresented = false
            return true
        case "chat":
            pendingTab = .chats
            openTab(.chats)
            isPresented = false
            if let target = parts.first, !target.isEmpty {
                pendingChatReveal &+= 1
                if let appState {
                    if target.hasPrefix("laa-") {
                        let dashboardID = appState.activeDashboardID
                            ?? appState.savedDashboardRegistry.dashboards.first?.id
                            ?? LAAEmployeeWidgetLinks.unresolvedDashboard
                        let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: target)
                        if let link = WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil) {
                            _ = appState.routeWidgetLaunchURL(link.url)
                        }
                    } else {
                        Task { @MainActor in _ = await appState.openSession(target) }
                    }
                }
            }
            return true
        case "today", "focus":
            guard LAAWorkLinkRequest.shared.open(url) else { return false }
            openTab(LAAFocusSection.destinationTab(for: url) ?? .today)
            isPresented = false
            return true
        case "assets":
            guard LAAWorkLinkRequest.shared.open(url) else { return false }
            // Callers map `.source` to `.studio` on iPhone and `.drive` on Mac.
            pendingTab = .source
            openTab(.source)
            isPresented = false
            return true
        case "studio":
            guard let id = parts.first, !id.isEmpty else { return false }
            pendingStudioID = id
            pendingTab = .studio
            openTab(.studio)
            isPresented = false
            return true
        case "drive":
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.host = "assets"
            if let mapped = components?.url { _ = LAAWorkLinkRequest.shared.open(mapped) }
            // Callers map `.source` to `.studio` on iPhone and `.drive` on Mac.
            pendingTab = .source
            openTab(.source)
            isPresented = false
            return true
        default:
            return false
        }
    }

    private func brainPath(from identifier: String) -> String {
        guard identifier.hasPrefix("bf_") else { return identifier }
        var base64 = String(identifier.dropFirst(3))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: base64), let path = String(data: data, encoding: .utf8) else { return identifier }
        return path
    }

    @discardableResult
    func handleSpotlightActivity(_ activity: NSUserActivity, appState: AppState, openTab: (LAATab) -> Void) -> Bool {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let url = URL(string: identifier) else { return false }
        return handle(url: url, appState: appState, openTab: openTab)
    }
}

/// Forwards retired Hortensia Doc/Brain/Daily/Task links to the standalone Notes app (`laanotes://`).
/// Keeps `LAAChatDocLinks` parsing and `LAABrainPendingStore` frozen Keychain identifiers intact.
enum LAANotesHandoff {
    static let scheme = "laanotes"
    static let dailyURL = URL(string: "laanotes://daily")!
    static let rootURL = URL(string: "laanotes://doc")!
    static let tasksURL = URL(string: "laanotes://tasks")!
    static let unavailableTitle = "Freesia を開けませんでした"
    static let unavailableMessage = "Freesia（メモ・タスクアプリ）が見つかりませんでした。TestFlightまたはMac版をインストールしてから開いてください。"

    private static func isValidTaskIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 200 &&
            value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_:".unicodeScalars.contains($0) }
    }

    static func url(forTaskID id: String) -> URL {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidTaskIdentifier(trimmed) else { return tasksURL }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "tasks"
        components.path = "/\(trimmed)"
        return components.url ?? tasksURL
    }

    private static func tasksRootURL(preservingQueryFrom incoming: URL) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "tasks"
        if let queryItems = URLComponents(url: incoming, resolvingAgainstBaseURL: false)?.queryItems,
           !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url ?? tasksURL
    }

    static func url(for target: LAADocTarget) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "doc"
        components.queryItems = [
            URLQueryItem(name: "root", value: target.root.rawValue),
            URLQueryItem(name: "path", value: target.path),
        ]
        components.fragment = target.anchor
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    static func url(for incoming: URL) -> URL? {
        if let target = LAAChatDocLinks.target(for: incoming) {
            return url(for: target)
        }
        guard let rawScheme = incoming.scheme?.lowercased(),
              rawScheme == "laa" || rawScheme == "hortensia",
              let host = incoming.host?.lowercased() else {
            return nil
        }
        if host == "tasks" {
            let parts = incoming.pathComponents.filter { $0 != "/" }
            if parts.isEmpty { return tasksRootURL(preservingQueryFrom: incoming) }
            guard parts.count == 1, isValidTaskIdentifier(parts[0]) else { return nil }
            return url(forTaskID: parts[0])
        }
        if host == "work" {
            let parts = incoming.pathComponents.filter { $0 != "/" }
            guard parts.first == "tasks" else { return nil }
            if parts.count == 1 { return tasksRootURL(preservingQueryFrom: incoming) }
            guard parts.count == 2, isValidTaskIdentifier(parts[1]) else { return nil }
            return url(forTaskID: parts[1])
        }
        guard host == "doc" || host == "brain" || host == "daily" else {
            return nil
        }
        if host == "brain" {
            let parts = incoming.pathComponents.filter { $0 != "/" }
            if parts.count > 1 {
                var components = URLComponents()
                components.scheme = scheme
                components.host = "doc"
                components.queryItems = [
                    URLQueryItem(name: "root", value: "brain"),
                    URLQueryItem(name: "path", value: parts.joined(separator: "/")),
                ]
                components.fragment = incoming.fragment?.removingPercentEncoding ?? incoming.fragment
                components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
                return components.url
            }
        }
        var components = URLComponents(url: incoming, resolvingAgainstBaseURL: false)
        components?.scheme = scheme
        return components?.url
    }

    static func url(forBrainPath path: String) -> URL {
        if let target = LAAChatDocLinks.target(forPath: path) ?? LAAChatDocLinks.target(forPath: "Brain/\(path)"),
           let mapped = url(for: target) {
            return mapped
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "doc"
        components.queryItems = [
            URLQueryItem(name: "root", value: "brain"),
            URLQueryItem(name: "path", value: path),
        ]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url ?? rootURL
    }

    @MainActor
    static func open(_ url: URL, onUnavailable: @escaping @MainActor () -> Void) {
        #if canImport(UIKit) && !os(watchOS)
        UIApplication.shared.open(url, options: [:]) { accepted in
            guard !accepted else { return }
            Task { @MainActor in onUnavailable() }
        }
        #else
        onUnavailable()
        #endif
    }
}
#endif
