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
    /// A Brain/HQ note a chat link named; the shell shows Doc and Doc opens it.
    @Published var pendingDocTarget: LAADocTarget?

    /// Doc opens `target` (Chat's file links). Validated by `LAAChatDocLinks`.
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
        guard url.scheme == "laa", let host = url.host else { return false }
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
        case "brain":
            if let first = parts.first {
                pendingBrainPath = brainPath(from: first)
                _ = LAAWorkLinkRequest.shared.open(url)
                openTab(.brain)
                isPresented = false
                return true
            }
            if let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value {
                pendingBrainPath = path
                _ = LAAWorkLinkRequest.shared.open(url)
                openTab(.brain)
                isPresented = false
                return true
            }
            guard LAAWorkLinkRequest.shared.open(url) else { return false }
            openTab(.brain)
            isPresented = false
            return true
        case "work":
            if parts.count == 2, parts[0] == "tasks" { pendingTaskID = parts[1] }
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
        case "today":
            guard LAAWorkLinkRequest.shared.open(url) else { return false }
            openTab(.today)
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
#endif
