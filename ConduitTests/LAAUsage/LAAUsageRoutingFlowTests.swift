#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI
import UIKit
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

    private func codexRow(weekly: Double) -> [String: Any] {
        var row = claudeRow(fiveHour: 100, weekly: weekly)
        row["id"] = "provider.codex.quota"
        row["label"] = "Codex"
        return row
    }

    private let priority = LAAUsagePriority(preferred: "ultra", accounts: ["ultra", "sub4"], excluded: ["ultra2"])

    func testDiamondHasFourSingleRoleNodesWithTheirMarks() throws {
        let items = try decode([
            googleRow("ultra", active: true, fiveHour: 82, weekly: 74),
            claudeRow(fiveHour: 80, weekly: 60),
            codexRow(weekly: 90),
            openGatewayRow(balance: 9.85),
        ])
        let nodes = LAAUsageRoutingModel.buildPipeline(items: items, priority: priority, now: now).allNodes
        XCTAssertEqual(nodes.map(\.id), LAAUsageRoutingNodeID.allCases)
        XCTAssertEqual(nodes.map(\.number), ["01", "02", "03", "04"])
        XCTAssertEqual(nodes.map(\.title), ["Google AI Ultra", "Claude Max", "DeepSeek", "ChatGPT Pro"])
        XCTAssertEqual(nodes.map(\.shortTitle), ["Google AI", "Claude", "DeepSeek", "ChatGPT"])
        XCTAssertEqual(LAAUsageRoutingModel.googleRole, "Orchestrator")
        XCTAssertEqual(nodes.map(\.role), [LAAUsageRoutingModel.googleRole, "Design", "Build", "Review"])
        XCTAssertEqual(nodes.map(\.mark), [.active, .active, .active, .active])
        for node in nodes {
            let provider = try XCTUnwrap(node.provider, "\(node.title) needs its mark")
            XCTAssertTrue(LAAUsageProviderMark.exists(for: provider), "\(node.title) needs its mark")
            let copy = [node.title, node.shortTitle, node.role, node.receives, node.handsOff, node.note].joined(separator: " ")
            for banned in ["DS1214", "Sub4", "Ultra 1", "Ultra 2", "Archive", "Reserve", "0% Drain", "Overflow", "→"] {
                XCTAssertFalse(copy.contains(banned), "\(node.title) must not mention \(banned)")
            }
        }
    }

    func testPrimaryFollowsItsBestRoutableSeat() throws {
        // One routable seat with room keeps 01 ready.
        let oneHealthy = try decode([
            googleRow("ultra", active: false, fiveHour: 1, weekly: 1),
            googleRow("sub4", active: true, fiveHour: 88, weekly: 90),
        ])
        XCTAssertEqual(LAAUsageRoutingModel.buildPipeline(items: oneHealthy, priority: priority, now: now).primary.mark, .active)

        // A full seat kept out of routing does not hide that the usable ones are low.
        let onlyReserved = try decode([
            googleRow("ultra", active: true, fiveHour: 1, weekly: 1),
            googleRow("sub4", active: false, fiveHour: 1, weekly: 1),
            googleRow("ultra2", active: false, fiveHour: 100, weekly: 100),
        ])
        let low = LAAUsageRoutingModel.buildPipeline(items: onlyReserved, priority: priority, now: now).primary
        XCTAssertEqual(low.mark, .attention)
        XCTAssertEqual(low.stateLabel, "Low")
    }

    func testMissingFeedIsUnreadNeverReady() {
        let pipeline = LAAUsageRoutingModel.buildPipeline(items: [], priority: priority, now: now)
        XCTAssertEqual(pipeline.allNodes.map(\.mark), [.unread, .unread, .unread, .unread])
        XCTAssertEqual(pipeline.allNodes.map(\.stateLabel), ["Unread", "Unread", "Unread", "Unread"])
    }

    func testRoutingHeaderFitsWithoutCompressingTheLegend() {
        let pipeline = LAAUsageRoutingModel.buildPipeline(items: [], priority: nil, now: now)
        let flow = LAAUsageRoutingFlowView(pipeline: pipeline, selectedNodeID: .constant(nil))
        let scale = LAAType.platformScale
        func measure(_ width: CGFloat, _ type: DynamicTypeSize = .large) -> CGSize {
            let header = flow.headerRow
                .padding(.horizontal, LAASpacing.x5)
                .environment(\.dynamicTypeSize, type)
            let host = UIHostingController(rootView: header)
            let proposal = CGSize(width: width * scale, height: 844 * scale)
            let size = host.sizeThatFits(in: proposal)
            XCTAssertLessThanOrEqual(size.width, proposal.width + 1)
            return size
        }

        // The snapshot's desktop column caps at 760pt. Compare against the natural
        // line height instead of hardcoding font metrics or a device breakpoint.
        let desktop = measure(760)
        let phone = measure(390)
        XCTAssertGreaterThan(desktop.height, 0)
        XCTAssertEqual(measure(440).height, desktop.height, accuracy: 1)
        XCTAssertEqual(phone.height, 2 * desktop.height + LAASpace.s4, accuracy: 2)
        XCTAssertGreaterThan(measure(390, .accessibility5).height, phone.height)
    }

    func testDiamondForksFromPrimaryAndMergesIntoReview() {
        for width in [CGFloat(358), 408, 640] {
            let plan = LAAUsageRoutingGeometry.plan(width: width)
            XCTAssertEqual(plan.links.map { [$0.from, $0.to, $0.step] }, [[0, 1, 0], [0, 2, 0], [1, 3, 1], [2, 3, 1]])
            XCTAssertEqual(plan.tiles[1].midX, plan.tiles[2].midX, accuracy: 0.01)
            XCTAssertEqual(plan.tiles[0].midY, plan.tiles[3].midY, accuracy: 0.01)
            XCTAssertEqual(plan.tiles[0].midY, (plan.tiles[1].midY + plan.tiles[2].midY) / 2, accuracy: 0.01)
            // Both branches share the stem out of 01 and the stem into 04.
            XCTAssertEqual(plan.links[0].points[0], plan.links[1].points[0])
            XCTAssertEqual(plan.links[0].points[1], plan.links[1].points[1])
            XCTAssertEqual(plan.links[2].points[3], plan.links[3].points[3])
            for link in plan.links {
                for (a, b) in zip(link.points, link.points.dropFirst()) {
                    XCTAssertTrue(abs(a.x - b.x) < 0.001 || abs(a.y - b.y) < 0.001, "lines are orthogonal")
                }
            }
            for node in plan.nodes {
                XCTAssertGreaterThanOrEqual(node.minX, -0.01)
                XCTAssertLessThanOrEqual(node.maxX, width + 0.01)
                XCTAssertLessThanOrEqual(node.maxY, plan.height + 0.01)
            }
        }
    }

    func testDiamondPipelineExcludesTemporaryOperationalLabelsAndPreservesFourRoles() throws {
        let pipeline = LAAUsageRoutingModel.buildPipeline(items: [], priority: nil, now: now)
        XCTAssertEqual(pipeline.allNodes.map(\.id), [.primary, .design, .build, .review])
        XCTAssertEqual(pipeline.allNodes.map(\.number), ["01", "02", "03", "04"])
        XCTAssertEqual(pipeline.primary.title, "Google AI Ultra")
        XCTAssertEqual(pipeline.design.title, "Claude Max")
        XCTAssertEqual(pipeline.build.title, "DeepSeek")
        XCTAssertEqual(pipeline.build.shortTitle, "DeepSeek")
        XCTAssertEqual(pipeline.build.provider, "deepseek")
        XCTAssertEqual(LAAModelFace.face(model: nil, provider: pipeline.build.provider), .deepSeek)
        XCTAssertEqual(LAAUsageProviderMark.asset(for: try XCTUnwrap(pipeline.build.provider)), "LAADeepSeekMark")
        XCTAssertEqual(pipeline.review.title, "ChatGPT Pro")
        XCTAssertEqual(pipeline.allNodes.filter { $0.id == .primary }.map(\.id), [.primary])
        XCTAssertEqual(pipeline.allNodes.map(\.role), ["Orchestrator", "Design", "Build", "Review"])

        let banned = ["DS1214", "Pro Sub4", "Ultra 1", "Ultra 2", "Archive", "Reserve", "0% Drain", "Overflow", "DeepInfra", "OpenCode"]
        for node in pipeline.allNodes {
            let corpus = [node.title, node.shortTitle, node.role, node.receives, node.handsOff, node.note].joined(separator: " ")
            for token in banned {
                XCTAssertFalse(corpus.contains(token), "Usage routing flow must not contain \(token) in \(node.id)")
            }
        }
    }
}
#endif
