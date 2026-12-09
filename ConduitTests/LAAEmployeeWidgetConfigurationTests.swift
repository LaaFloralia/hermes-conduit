#if LAA_BUILD && LAA_WIDGET_TEST
import UIKit
import WidgetKit
import XCTest
@testable import Conduit

@MainActor
final class LAAEmployeeWidgetConfigurationTests: XCTestCase {
    func testDefaultConfigurationAndSupportedFamilies() {
        let configuration = LAAEmployeeWidgetIntent()
        XCTAssertEqual(configuration.employee, .monet)
        XCTAssertEqual(LAAEmployeeWidget.supportedFamilies, [.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }

    func testTimelineKeepsEachSelectedEmployeeAndBothDeepLinks() throws {
        let dashboard = UUID(uuidString: "8D516B21-6B3C-4F5A-A0D6-6F6E8B73A901")!
        let workspace = WidgetWorkspaceID(dashboardID: dashboard, profile: "default")
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: workspace, workspaces: [])

        for employee in LAAWidgetEmployee.allCases {
            var configuration = LAAEmployeeWidgetIntent()
            configuration.employee = employee
            let timeline = LAAEmployeeTimelineProvider.makeTimeline(configuration: configuration, snapshot: snapshot)
            let entry = try XCTUnwrap(timeline.entries.first)
            XCTAssertGreaterThan(timeline.entries.count, 1)
            XCTAssertEqual(timeline.policy, .after(entry.date.addingTimeInterval(900)))
            XCTAssertEqual(entry.employee, employee)
            XCTAssertEqual(entry.employee.heroImage, "LAAEmployee-\(employee.rawValue)-hero")
            XCTAssertEqual(entry.defaultLink(for: .systemSmall).url, entry.chat.url)
            XCTAssertEqual(entry.defaultLink(for: .systemMedium).action, .usage)
            XCTAssertEqual(WidgetLaunchLink(url: entry.usageLink.url)?.action, .usage)
            XCTAssertNil(WidgetLaunchLink(action: .usage, workspace: workspace, reference: nil))
            let accessory = employee == .monetUncensored ? entry.chat : entry.call
            XCTAssertEqual(entry.defaultLink(for: .accessoryRectangular).url, accessory.url)
            XCTAssertEqual(entry.defaultLink(for: .accessoryCircular).url, accessory.url)
            // Owner, 2026-12-04: the employee is only the face. Chat is All
            // Staff (Monet's chat with no reference) and Call is Monet.
            for (link, action) in [(entry.call, WidgetLaunchAction.talk), (entry.chat, .employeeChat)] {
                let decoded = try XCTUnwrap(WidgetLaunchLink(url: link.url))
                XCTAssertEqual(decoded.action, action, employee.rawValue)
                XCTAssertEqual(decoded.workspace?.dashboardID, dashboard)
                XCTAssertEqual(decoded.workspace?.profile, "laa-monet", employee.rawValue)
                XCTAssertNil(decoded.reference, employee.rawValue)
            }
        }
    }

    /// Owner, 2026-12-04: whichever employee is selected, Chat goes to All
    /// Staff and Call to Monet, with or without a published dashboard.
    func testEverySelectedEmployeeChatsInAllStaffAndCallsMonet() throws {
        let dashboard = UUID(uuidString: "8D516B21-6B3C-4F5A-A0D6-6F6E8B73A901")!
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: WidgetWorkspaceID(dashboardID: dashboard, profile: "laa-argus"), workspaces: [])
        let monetChat = try XCTUnwrap(LAAEmployeeTimelineProvider.makeTimeline(configuration: LAAEmployeeWidgetIntent(), snapshot: snapshot).entries.first).chat
        let monetCall = try XCTUnwrap(LAAEmployeeTimelineProvider.makeTimeline(configuration: LAAEmployeeWidgetIntent(), snapshot: snapshot).entries.first).call
        for snap in [snapshot, nil] as [WidgetSnapshot?] {
            for employee in LAAWidgetEmployee.allCases {
                var configuration = LAAEmployeeWidgetIntent()
                configuration.employee = employee
                let entries = LAAEmployeeTimelineProvider.makeTimeline(configuration: configuration, snapshot: snap).entries
                for entry in entries {
                    XCTAssertEqual(entry.employee, employee, "the widget still shows the selected employee")
                    XCTAssertEqual(entry.chat, LAAEmployeeWidgetLinks.chat(snapshot: snap), employee.rawValue)
                    XCTAssertEqual(entry.call, LAAEmployeeWidgetLinks.call(snapshot: snap), employee.rawValue)
                    XCTAssertEqual(entry.chat.action, .employeeChat)
                    XCTAssertEqual(entry.call.action, .talk)
                    XCTAssertEqual(entry.chat.workspace?.profile, LAAGroup.monet)
                    XCTAssertEqual(entry.call.workspace?.profile, LAAGroup.monet)
                    XCTAssertEqual(entry.chat.workspace?.dashboardID, snap == nil ? LAAEmployeeWidgetLinks.unresolvedDashboard : dashboard)
                    if snap != nil {
                        XCTAssertEqual(entry.chat.url, monetChat.url, "\(employee.rawValue) Chat is Monet's widget Chat (All Staff)")
                        XCTAssertEqual(entry.call.url, monetCall.url, "\(employee.rawValue) Call is Monet's widget Call")
                    }
                }
            }
        }
    }

    /// Direction B draws each hero trimmed to its figure (the eye-line
    /// anchor assumes it) and no company icon.
    func testPeekAssetsAreBundled() throws {
        let bundle = Bundle(for: Self.self)
        for employee in LAAWidgetEmployee.allCases {
            let image = try XCTUnwrap(UIImage(named: employee.heroImage, in: bundle, with: nil), employee.rawValue)
            let cg = try XCTUnwrap(image.cgImage, employee.rawValue)
            XCTAssertLessThanOrEqual(max(cg.width, cg.height), 1024, employee.rawValue)
            XCTAssertGreaterThanOrEqual(cg.height, 534, "\(employee.rawValue): the medium peek is 178 pt tall at @3x")
            XCTAssertTrue(Self.touchesEveryEdge(cg), "\(employee.rawValue): trimmed to its figure")
        }
        XCTAssertNil(UIImage(named: "LAAWidgetCompanyIcon", in: bundle, with: nil))
    }

    private static func touchesEveryEdge(_ image: CGImage) -> Bool {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * w + x) * 4 + 3] }
        let top = (0..<w).contains { alpha($0, 0) > 8 }, bottom = (0..<w).contains { alpha($0, h - 1) > 8 }
        let left = (0..<h).contains { alpha(0, $0) > 8 }, right = (0..<h).contains { alpha(w - 1, $0) > 8 }
        return top && bottom && left && right
    }

    func testTimelineIncludesFreshnessAndResetDeadlines() throws {
        let now = Date()
        let first = now.addingTimeInterval(600)
        let second = now.addingTimeInterval(900)
        let meter = WidgetUsageMeter(id: "provider.google-ai-pro.quota.weekly", label: "Claude Weekly", unit: .percent, amount: 12,
            observedAt: now, freshUntil: now.addingTimeInterval(1200), resetsAt: second, stale: false, retained: false)
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: [])
            .withUsage(WidgetUsageSnapshot(meters: [meter], checkedAt: now))
        let timeline = LAAEmployeeTimelineProvider.makeTimeline(configuration: LAAEmployeeWidgetIntent(), snapshot: snapshot)
        let dates = timeline.entries.map(\.date)
        XCTAssertTrue([first, second, now.addingTimeInterval(1200)].allSatisfy(dates.contains))
        XCTAssertTrue(dates.contains { abs($0.timeIntervalSince(timeline.entries[0].date) - 1800) < 0.01 })
        XCTAssertEqual(timeline.policy, .after(timeline.entries[0].date.addingTimeInterval(900)))
        XCTAssertFalse(timeline.entries[0].usage!.meters[0].isPast(at: timeline.entries[0].date))
        XCTAssertTrue(timeline.entries[0].usage!.meters[0].isPast(at: first))
    }

    func testDefaultTimelineWithoutSnapshotKeepsMonetAndUnresolvedDashboard() throws {
        let timeline = LAAEmployeeTimelineProvider.makeTimeline(configuration: LAAEmployeeWidgetIntent(), snapshot: nil)
        let entry = try XCTUnwrap(timeline.entries.first)
        XCTAssertEqual(entry.employee, .monet)
        XCTAssertEqual(entry.call.workspace?.dashboardID, LAAEmployeeWidgetLinks.unresolvedDashboard)
        XCTAssertEqual(entry.chat.workspace?.dashboardID, LAAEmployeeWidgetLinks.unresolvedDashboard)
        XCTAssertEqual(entry.call.workspace?.profile, "laa-monet")
        XCTAssertEqual(entry.chat.workspace?.profile, "laa-monet")
    }
}
#endif
