#if LAA_BUILD
import Foundation
#if LAA_WIDGET_TEST
@testable import Conduit
#endif

/// Static identities are independent of the last widget snapshot. Profiles are
/// validated by the app against the selected dashboard when a link is opened.
enum LAAWidgetEmployee: String, CaseIterable, Sendable {
    case monet, monetUncensored = "monet-uncensored", cmo, cfo, cpo, cto, clo, cso, design, researcher, reviewer, argus, cro

    static let defaultEmployee: Self = .monet

    var name: String {
        switch self {
        case .monet: "Monet"
        case .monetUncensored: "Monet（無検閲）"
        case .cmo: "Flora"
        case .cfo: "Morgan"
        case .cpo: "Kepler"
        case .cto: "Ada"
        case .clo: "Solon"
        case .cso: "Talos"
        case .design: "Iris"
        case .researcher: "Fermi"
        case .reviewer: "Veritas"
        case .argus: "Argus"
        case .cro: "Shannon"
        }
    }

    var profile: String { "laa-\(rawValue)" }
    /// Monet（無検閲） is text-only, so its widget keeps Chat only.
    var showsCallAction: Bool { self != .monetUncensored }
    var heroImage: String { "LAAEmployee-\(rawValue)-hero" }

    static func forProfile(_ profile: String) -> Self? {
        allCases.first { $0.profile == profile }
    }
}

enum LAAEmployeeWidgetLinks {
    /// A widget can be added before the app has published a dashboard. The
    /// app resolves this sentinel to its current dashboard at delivery time.
    static let unresolvedDashboard = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    static let missingDashboardMessage = "Macの接続先がありません。アプリで接続してください。"
    static let missingProfileMessage = "社員のプロフィールが見つかりません。Macの設定を確認してください。"
    static let offlineMessage = "Macに接続できません。接続を確認してからお試しください。"

    /// Owner, 2026-12-04: whichever employee the widget shows, its Chat
    /// opens All Staff and its Call calls Monet. Monet's chat link without a
    /// reference is the app's All Staff route (`laaEmployeeChatReference`).
    static let chatTarget: LAAWidgetEmployee = .monet
    static let callTarget: LAAWidgetEmployee = .monet
    static let chatTargetName = "All Staff"
    static let callTargetName = "Monet"

    /// The widget's Chat button: All Staff, for every displayed employee.
    static func chat(snapshot: WidgetSnapshot?) -> WidgetLaunchLink {
        link(employee: chatTarget, action: .employeeChat, snapshot: snapshot)
    }

    /// The widget's Call button: a call to Monet, for every displayed employee.
    static func call(snapshot: WidgetSnapshot?) -> WidgetLaunchLink {
        link(employee: callTarget, action: .talk, snapshot: snapshot)
    }

    static func link(employee: LAAWidgetEmployee, action: WidgetLaunchAction, snapshot: WidgetSnapshot?) -> WidgetLaunchLink {
        precondition(action == .employeeChat || action == .talk)
        let workspace = WidgetWorkspaceID(
            dashboardID: snapshot?.currentWorkspaceID?.dashboardID ?? unresolvedDashboard,
            profile: employee.profile
        )
        guard let link = WidgetLaunchLink(action: action, workspace: workspace, reference: nil) else {
            preconditionFailure("Static employee widget target must be valid")
        }
        return link
    }
}
#endif
