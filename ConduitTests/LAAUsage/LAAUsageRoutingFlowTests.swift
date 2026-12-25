#if LAA_BUILD
import Foundation
import LAAKit
import XCTest
@testable import Conduit

@MainActor
final class LAAUsageRoutingFlowTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_200_000)

    private func iso(_ offset: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: now.addingTimeInterval(offset))
    }

    private func decode(_ rows: [[String: Any]]) throws -> [LAAUsageItem] {
        let data = try JSONSerialization.data(withJSONObject: rows)
        return try JSONDecoder().decode([LAAUsageItem].self, from: data)
    }

    private func googleRow(
        _ aid: String,
        active: Bool,
        fiveHour: Double,
        weekly: Double
    ) -> [String: Any] {
        [
            "id": "provider.google-ai-pro-\(aid).quota",
            "kind": "quota",
            "label": "Google \(aid)",
            "value": min(fiveHour, weekly),
            "unit": "percent",
            "source": "codexbar-usage-proxy",
            "observedAt": iso(-60),
            "availability": "available",
            "stale": false,
            "estimated": false,
            "expired": false,
            "group": "google-ai-pro",
            "groupName": "AI Ultra",
            "active": active,
            "detail": [
                "freshUntil": iso(540),
                "windows": [
                    ["label": "5時間", "remainingPercent": fiveHour, "windowMinutes": 300, "resetsAt": iso(7200)],
                    ["label": "週間", "remainingPercent": weekly, "windowMinutes": 10_080, "resetsAt": iso(3 * 86_400)],
                ],
            ],
        ]
    }

    private func claudeRow(fiveHour: Double, weekly: Double) -> [String: Any] {
        [
            "id": "provider.claude.quota",
            "kind": "quota",
            "label": "Claude",
            "value": min(fiveHour, weekly),
            "unit": "percent",
            "source": "codexbar-usage-proxy",
            "observedAt": iso(-60),
            "availability": "available",
            "stale": false,
            "estimated": false,
            "expired": false,
            "detail": [
                "freshUntil": iso(540),
                "windows": [
                    ["label": "5h", "remainingPercent": fiveHour, "windowMinutes": 300, "resetsAt": iso(7200)],
                    ["label": "Weekly", "remainingPercent": weekly, "windowMinutes": 10_080, "resetsAt": iso(4 * 86_400)],
                ],
            ],
        ]
    }

    private func openGatewayRow(balance: Double, granted: Double = 10.0) -> [String: Any] {
        [
            "id": "provider.opengateway.balance",
            "kind": "balance",
            "label": "OpenGateway",
            "value": balance,
            "unit": "usd",
            "source": "codexbar-usage-proxy",
            "observedAt": iso(-60),
            "availability": "available",
            "stale": false,
            "estimated": false,
            "expired": false,
            "detail": [
                "sourceKind": "live",
                "currency": "USD",
                "grantedAmount": granted,
            ],
        ]
    }

    func testUltra2RemainsPermanentlyVisibleWhenExcludedAtZeroDrain() throws {
        let json = """
        {"google": {"accounts": ["ultra", "sub4"], "preferred": "ultra", "excluded": ["ultra2"]}}
        """
        let decoded = try JSONDecoder().decode([String: LAAUsagePriority].self, from: Data(json.utf8))
        let priority = try XCTUnwrap(decoded["google"])
        XCTAssertEqual(priority.preferred, "ultra")
        XCTAssertEqual(priority.accounts, ["ultra", "sub4"])
        XCTAssertEqual(priority.excluded, ["ultra2"])

        let items = try decode([
            googleRow("ultra", active: true, fiveHour: 80, weekly: 70),
            googleRow("ultra2", active: false, fiveHour: 100, weekly: 100),
            googleRow("sub4", active: false, fiveHour: 100, weekly: 95),
        ])

        XCTAssertEqual(LAAUsageRoutingModel.visibleUltraSeats(items: items, priority: priority), [1, 2])
        XCTAssertEqual(LAAUsageRoutingModel.visibleProKeys(items: items, priority: priority), ["sub4"])
        XCTAssertTrue(LAAUsageRoutingModel.isSelectablePriority(accountKey: "ultra", priority: priority))
        XCTAssertTrue(LAAUsageRoutingModel.isSelectablePriority(accountKey: "sub4", priority: priority))
        XCTAssertFalse(LAAUsageRoutingModel.isSelectablePriority(accountKey: "ultra2", priority: priority))

        XCTAssertEqual(LAAUsageRoutingModel.seatRole(accountKey: "ultra", item: items[0], priority: priority), .active)
        XCTAssertEqual(LAAUsageRoutingModel.seatRole(accountKey: "ultra2", item: items[1], priority: priority), .reserved)
        XCTAssertEqual(LAAUsageRoutingModel.seatRole(accountKey: "sub4", item: items[2], priority: priority), .overflow)
        XCTAssertEqual(LAAUsageSeatRole.reserved.badgeText, "Reserved 0%")
    }

    func testUltra2RemainsVisibleWithEmptyFeedOrAdditionalSeats() throws {
        XCTAssertEqual(LAAUsageRoutingModel.visibleUltraSeats(items: [], priority: nil), [1, 2])

        let withSeat3 = try decode([
            googleRow("ultra", active: true, fiveHour: 85, weekly: 80),
            googleRow("ultra3", active: false, fiveHour: 90, weekly: 90),
        ])
        let priority = LAAUsagePriority(preferred: "ultra", accounts: ["ultra", "sub4"], excluded: ["ultra2"])
        XCTAssertEqual(LAAUsageRoutingModel.visibleUltraSeats(items: withSeat3, priority: priority), [1, 2, 3])
    }

    func testRoutingPipelineBuildsFiveSingleRoleNodesWithSingleFocalSurface() throws {
        let priority = LAAUsagePriority(preferred: "ultra", accounts: ["ultra", "sub4"], excluded: ["ultra2"])
        let items = try decode([
            googleRow("ultra", active: true, fiveHour: 82, weekly: 74),
            googleRow("sub4", active: false, fiveHour: 100, weekly: 96),
            googleRow("ultra2", active: false, fiveHour: 100, weekly: 100),
            claudeRow(fiveHour: 80, weekly: 49),
            openGatewayRow(balance: 9.85),
        ])

        let pipeline = LAAUsageRoutingModel.buildPipeline(items: items, priority: priority, now: now)
        XCTAssertEqual(pipeline.allNodes.map(\.number), ["01", "02", "03", "04", "05"])
        XCTAssertEqual(pipeline.allNodes.filter(\.isFocal).map(\.id), [.ultra1])

        XCTAssertEqual(pipeline.ultra1.title, "Ultra 1")
        XCTAssertEqual(pipeline.ultra1.roleTag, "Active")
        XCTAssertEqual(pipeline.ultra1.metricPrimary, "5h 82%")
        XCTAssertEqual(pipeline.ultra1.metricSecondary, "7d 74%")

        XCTAssertEqual(pipeline.proSub4.title, "Pro Sub4")
        XCTAssertEqual(pipeline.proSub4.roleTag, "Overflow")
        XCTAssertEqual(pipeline.proSub4.metricPrimary, "5h 100%")
        XCTAssertEqual(pipeline.proSub4.metricSecondary, "7d 96%")

        XCTAssertEqual(pipeline.ultra2.title, "Ultra 2")
        XCTAssertEqual(pipeline.ultra2.roleTag, "Reserved 0%")
        XCTAssertEqual(pipeline.ultra2.allocationLabel, "0% Drain")
        XCTAssertEqual(pipeline.ultra2.tone, .reserved)
        XCTAssertEqual(pipeline.ultra2.metricPrimary, "5h 100%")
        XCTAssertEqual(pipeline.ultra2.metricSecondary, "7d 100%")

        XCTAssertEqual(pipeline.claudeMax.title, "Claude Max")
        XCTAssertEqual(pipeline.claudeMax.roleTag, "Design")
        XCTAssertEqual(pipeline.claudeMax.metricPrimary, "5h 80%")
        XCTAssertEqual(pipeline.claudeMax.metricSecondary, "7d 49%")

        XCTAssertEqual(pipeline.zdrDS1214.title, "ZDR DS1214")
        XCTAssertEqual(pipeline.zdrDS1214.roleTag, "Implementation")
        XCTAssertEqual(pipeline.zdrDS1214.metricPrimary, "$9.85")
        XCTAssertEqual(pipeline.zdrDS1214.metricSecondary, "ZDR")
    }

    func testRoutingPipelineShiftsSingleFocalToProSub4WhenSub4CarriesTraffic() throws {
        let priority = LAAUsagePriority(preferred: "sub4", accounts: ["ultra", "sub4"], excluded: ["ultra2"])
        let items = try decode([
            googleRow("ultra", active: false, fiveHour: 4, weekly: 8),
            googleRow("sub4", active: true, fiveHour: 88, weekly: 90),
            googleRow("ultra2", active: false, fiveHour: 100, weekly: 100),
        ])

        let pipeline = LAAUsageRoutingModel.buildPipeline(items: items, priority: priority, now: now)
        XCTAssertEqual(pipeline.allNodes.filter(\.isFocal).map(\.id), [.proSub4])
        XCTAssertEqual(pipeline.proSub4.roleTag, "Active")
        XCTAssertEqual(pipeline.ultra1.tone, .critical)
        XCTAssertEqual(pipeline.ultra2.roleTag, "Reserved 0%")
        XCTAssertFalse(pipeline.ultra2.isFocal)
    }

    func testRoutingPipelineNeverFabricatesZeroWhenFeedMissing() {
        let priority = LAAUsagePriority(preferred: "ultra", accounts: ["ultra", "sub4"], excluded: ["ultra2"])
        let pipeline = LAAUsageRoutingModel.buildPipeline(items: [], priority: priority, now: now)

        XCTAssertEqual(pipeline.ultra1.metricPrimary, LAAWidgetUsageBuilder.notFetched)
        XCTAssertEqual(pipeline.proSub4.metricPrimary, LAAWidgetUsageBuilder.notFetched)
        XCTAssertEqual(pipeline.ultra2.metricPrimary, LAAWidgetUsageBuilder.notFetched)
        XCTAssertEqual(pipeline.claudeMax.metricPrimary, LAAWidgetUsageBuilder.notFetched)
        XCTAssertEqual(pipeline.zdrDS1214.metricPrimary, LAAWidgetUsageBuilder.notFetched)
        XCTAssertEqual(pipeline.ultra2.roleTag, "Reserved 0%")
    }

    func testForkRailOriginatesFromActiveDispatchCardNeverReserve() throws {
        let priority = LAAUsagePriority(preferred: "ultra", accounts: ["ultra", "sub4"], excluded: ["ultra2"])
        let u1ActiveItems = try decode([
            googleRow("ultra", active: true, fiveHour: 80, weekly: 70),
            googleRow("sub4", active: false, fiveHour: 100, weekly: 95),
            googleRow("ultra2", active: false, fiveHour: 100, weekly: 100),
        ])
        let u1Pipeline = LAAUsageRoutingModel.buildPipeline(items: u1ActiveItems, priority: priority, now: now)
        XCTAssertEqual(u1Pipeline.activeDispatchSource, .ultra1)
        XCTAssertEqual(u1Pipeline.specialistSourceCaption, "From 01 Ultra 1")

        // Wide fallback places stem under Ultra 1 (left card), not centre card Pro Sub4 (Iris H1).
        let wideU1 = LAAOrthogonalForkRail.fallbackFraction(for: .ultra1, wide: true)
        let wideSub4 = LAAOrthogonalForkRail.fallbackFraction(for: .proSub4, wide: true)
        XCTAssertLessThan(wideU1, 0.25)
        XCTAssertGreaterThan(wideSub4, 0.40)

        // Measured pixel center takes precedence over fallback and clamps cleanly inside container.
        XCTAssertEqual(LAAOrthogonalForkRail.resolvedStemX(measured: 88, width: 400, fallbackFraction: 0.23), 88, accuracy: 0.01)
        XCTAssertEqual(LAAOrthogonalForkRail.resolvedStemX(measured: nil, width: 400, fallbackFraction: 0.23), 92, accuracy: 0.01)
        XCTAssertEqual(LAAOrthogonalForkRail.resolvedStemX(measured: 2, width: 400, fallbackFraction: 0.23), 12, accuracy: 0.01)

        // When Pro Sub4 carries traffic, activeDispatchSource shifts to .proSub4, never .ultra2.
        let sub4ActiveItems = try decode([
            googleRow("ultra", active: false, fiveHour: 5, weekly: 10),
            googleRow("sub4", active: true, fiveHour: 85, weekly: 90),
            googleRow("ultra2", active: false, fiveHour: 100, weekly: 100),
        ])
        let sub4Pipeline = LAAUsageRoutingModel.buildPipeline(
            items: sub4ActiveItems,
            priority: LAAUsagePriority(preferred: "sub4", accounts: ["ultra", "sub4"], excluded: ["ultra2"]),
            now: now
        )
        XCTAssertEqual(sub4Pipeline.activeDispatchSource, .proSub4)
        XCTAssertEqual(sub4Pipeline.specialistSourceCaption, "From 02 Pro Sub4")
        XCTAssertFalse(sub4Pipeline.specialistSourceCaption.contains("Ultra 2"))
    }
}
#endif
