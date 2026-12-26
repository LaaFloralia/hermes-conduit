#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// Cross-surface PNG snapshot renderer for Iris's `component.roleFlow` visual review: Work (five
/// stages as a serpentine or a Mac row, and the live compute sheet), Usage (the four-role diamond)
/// and Today (Schedule flow plus the ruled Payments and Routine figures).
///
/// Writes PNGs to `LAA_CAPTURE_SHOTS_DIR` (default `/tmp/laa-card-flow-renders`) and attaches
/// every image to the XCTest result bundle.
@MainActor
final class LAACardFlowCrossSurfaceSnapshotTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_798_200_000)

    private static var outputDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["LAA_CAPTURE_SHOTS_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return URL(fileURLWithPath: "/tmp/laa-card-flow-renders", isDirectory: true)
    }

    // MARK: - Work (7 PNGs)

    func testWorkCardFlowSnapshots() throws {
        let decisions = [
            LAADecision(
                id: "dec_flow_0000000001", ref: "J41", title: "Hortensia TestFlight 配信承認",
                summary: "Work / Usage / Today のカード動線統合ビルドを配信します。",
                options: [.init(label: "配信する", recommended: true), .init(label: "保留")],
                createdAt: iso(-3600), category: "owner", audience: "owner"
            ),
            LAADecision(
                id: "dec_flow_0000000002", ref: "J42", title: "Gazania 実稼働ゲート確認",
                summary: "前向き検証完了後の切替条件を確認します。",
                options: [.init(label: "承認", recommended: true)],
                createdAt: iso(-7200), category: "owner", audience: "owner"
            ),
        ]
        LAADecisionBoardSnapshotStore.shared.publish(phase: .loaded, items: decisions)
        defer {
            LAADecisionBoardSnapshotStore.shared.publish(phase: .idle, items: [])
        }

        let reviewerLaunch = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "failover", now: fixedNow))
        let baseSnap = reviewerLaunch.snapshot
        // Align Work sample router state with Usage's Ultra 2 0%-reserve policy (`Ultra 1` active,
        // `Pro Sub4` standby overflow, `Ultra 2` 0% reserve with 0 active sessions).
        let alignedGoogle = LAAReviewerSnapshot.Compute.Google(
            preferred: "ultra1",
            active: "ultra1",
            failoverActive: false,
            reason: nil,
            fresh: true,
            accounts: [
                .init(
                    id: "ultra1", endsOn: "2026-12-27", available: true, fresh: true, activeSessions: 12,
                    fiveHour: .init(remaining: 82, resetsAt: iso(7200), disabled: false),
                    weekly: .init(remaining: 68, resetsAt: iso(3 * 86_400), disabled: false)
                ),
                .init(
                    id: "sub4", endsOn: nil, available: true, fresh: true, activeSessions: 0,
                    fiveHour: .init(remaining: 100, resetsAt: iso(7200), disabled: false),
                    weekly: .init(remaining: 95, resetsAt: iso(3 * 86_400), disabled: false)
                ),
                .init(
                    id: "ultra2", endsOn: nil, available: false, fresh: true, activeSessions: 0,
                    fiveHour: .init(remaining: 100, resetsAt: iso(7200), disabled: false),
                    weekly: .init(remaining: 100, resetsAt: iso(6 * 86_400), disabled: false)
                ),
            ]
        )
        let alignedCompute = LAAReviewerSnapshot.Compute(
            schema: baseSnap.compute?.schema ?? "1",
            google: alignedGoogle,
            colab: baseSnap.compute?.colab,
            web: baseSnap.compute?.web
        )
        let alignedSnapshot = LAAReviewerSnapshot(
            state: baseSnap.state,
            open: baseSnap.open,
            deferred: baseSnap.deferred,
            batchSize: baseSnap.batchSize,
            checkedAt: baseSnap.checkedAt,
            lastArchivedAt: baseSnap.lastArchivedAt,
            events: baseSnap.events,
            ultra2: baseSnap.ultra2,
            compute: alignedCompute
        )
        // The failover fixture's 12 running sessions are recorded on `ultra2`; align them
        // with the Ultra 1 active / Ultra 2 standby state above so Sessions 12 sits under Ultra 1.
        let alignedSessions = reviewerLaunch.sessions.map { session -> LAAWorkSession in
            var copy = session
            copy.account = "ultra1"
            return copy
        }
        let dotsSnap = try XCTUnwrap(LAAWorkDotsFixture.snapshot(named: "dual-active", now: fixedNow))
        let buildSnap = try XCTUnwrap(LAAWorkBuildEnvFixture.snapshot(named: "parallel-running", now: fixedNow))

        let makeView: (Bool) -> AnyView = { desktop in
            let view = ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: "Work")
                        .laaTextStyle(.title)
                        .foregroundStyle(LAAColor.text)
                    Spacer(minLength: LAASpace.s8)
                    Text(verbatim: "Sessions")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.link)
                }

                LAAWorkReviewer(
                    tally: LAAWorkReviewerTally(sessions: alignedSessions),
                    sessions: alignedSessions,
                    hasLoadedSessions: true,
                    compact: true,
                    pipeline: .init(
                        isVisible: false,
                        refreshToken: 0,
                        onOpenSwarmSession: nil,
                        previewReviewerSnapshot: alignedSnapshot,
                        previewDotsSnapshot: dotsSnap,
                        previewBuildEnvSnapshot: buildSnap
                    )
                )

                LAAWorkSessionTallyLine(
                    tally: LAAWorkSessionTally(sessions: alignedSessions),
                    compact: true
                )

                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)

                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    Text(verbatim: "Active")
                        .laaTextStyle(.section)
                        .foregroundStyle(LAAColor.secondaryText)
                    ForEach(Array(alignedSessions.prefix(4))) { session in
                        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                            LAAWorkStatusMark(status: LAAWorkStatus.session(session.phase))
                            if let ref = LAAWorkRef.display(session.ref) {
                                Text(verbatim: ref)
                                    .laaTextStyle(.note)
                                    .monospacedDigit()
                                    .foregroundStyle(LAAColor.secondaryText)
                            }
                            Text(verbatim: session.name)
                                .laaTextStyle(.body)
                                .foregroundStyle(LAAColor.text)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, LAASpace.s8)
                        Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                    }
                }

                Spacer(minLength: 0)
                }
                .padding(.horizontal, desktop ? LAASpacing.x3 : LAASpacing.horizontal)
                .padding(.top, LAASpace.s24)
                .padding(.bottom, LAASpace.s24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background)
            return AnyView(view)
        }

        try capture(makeView(false), size: CGSize(width: 390, height: 844), desktop: false, style: .light, name: "work-390-light")
        try capture(makeView(false), size: CGSize(width: 390, height: 844), desktop: false, style: .dark, name: "work-390-dark")
        try capture(makeView(true), size: CGSize(width: 1280, height: 800), desktop: true, style: .light, name: "work-1280-light")
        try capture(makeView(true), size: CGSize(width: 1280, height: 800), desktop: true, style: .dark, name: "work-1280-dark")
        try capture(makeView(false), size: CGSize(width: 390, height: 844), desktop: false, style: .light, dynamicTypeSize: .accessibility2, name: "work-390-largetext")

        let sheet = AnyView(LAAWorkGoogleSheet(compute: alignedCompute, sessions: alignedSessions, now: fixedNow))
        try capture(sheet, size: CGSize(width: 390, height: 844), desktop: false, style: .light, name: "work-live-390-light")
        try capture(sheet, size: CGSize(width: 390, height: 844), desktop: false, style: .dark, name: "work-live-390-dark")
    }

    // MARK: - Usage (8 PNGs)

    func testUsageCardFlowSnapshots() throws {
        let priority = LAAUsagePriority(preferred: "ultra", accounts: ["ultra", "sub4"], excluded: ["ultra2"])
        let items = try decodeUsageItems([
            googleUsageRow("ultra", active: true, fiveHour: 82, weekly: 68),
            googleUsageRow("sub4", active: false, fiveHour: 100, weekly: 95),
            googleUsageRow("ultra2", active: false, fiveHour: 100, weekly: 100),
            claudeUsageRow(fiveHour: 94, weekly: 91),
            claudeUsageRow(fiveHour: 100, weekly: 88)
                .merging(["id": "provider.codex.quota", "label": "Codex"]) { _, new in new },
            openGatewayUsageRow(balance: 9.53),
        ])
        let pipeline = LAAUsageRoutingModel.buildPipeline(items: items, priority: priority, now: fixedNow)

        func makeView(_ selection: LAAUsageRoutingNodeID) -> some View {
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s16) {
                    Text(verbatim: "Usage")
                        .laaTextStyle(.title)
                        .foregroundStyle(LAAColor.text)
                    LAAUsageRoutingFlowView(
                        pipeline: pipeline,
                        selectedNodeID: .constant(selection)
                    )
                }
                .padding(.horizontal, LAASpacing.x5)
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.vertical, LAASpace.s24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background)
        }

        try capture(makeView(.design), size: CGSize(width: 390, height: 844), desktop: false, style: .light, name: "usage-390-light")
        try capture(makeView(.design), size: CGSize(width: 390, height: 844), desktop: false, style: .dark, name: "usage-390-dark")
        try capture(makeView(.design), size: CGSize(width: 1280, height: 800), desktop: true, style: .light, name: "usage-1280-light")
        try capture(makeView(.design), size: CGSize(width: 1280, height: 800), desktop: true, style: .dark, name: "usage-1280-dark")
        try capture(makeView(.design), size: CGSize(width: 390, height: 844), desktop: false, style: .light, dynamicTypeSize: .accessibility2, name: "usage-390-largetext")
        try capture(makeView(.design), size: CGSize(width: 390, height: 844), desktop: false, style: .light, dynamicTypeSize: .accessibility5, name: "usage-390-ax5")
        try capture(makeView(.primary), size: CGSize(width: 390, height: 844), desktop: false, style: .light, name: "usage-390-orchestrator")
        try capture(makeView(.primary), size: CGSize(width: 440, height: 956), desktop: false, style: .dark, name: "usage-440-orchestrator")
        try capture(makeView(.primary), size: CGSize(width: 1280, height: 800), desktop: true, style: .light, name: "usage-1280-orchestrator")
    }

    // MARK: - Today (4 PNGs)

    func testTodayCardFlowSnapshots() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let jst: (Int, Int) -> Date = { hour, minute in
            cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: hour, minute: minute))!
        }

        let entries = [
            LAATodayFocusEntry(id: "e1", title: "Morning Sync", start: jst(9, 0), end: jst(9, 45)),
            LAATodayFocusEntry(id: "e2", title: "Design Review", start: jst(10, 0), end: jst(11, 30)),
            LAATodayFocusEntry(id: "e3", title: "Release Gate", start: jst(14, 0), end: jst(15, 0)),
        ]
        let schedule = LAATodayExecutionFlowModel.scheduleSummary(entries: entries, now: jst(10, 15), timeZone: cal.timeZone)

        let payments = [
            LAARecurringPayment(
                id: "p1", source: .personal, editable: true, name: "X", plan: "",
                category: "other", iconKey: "x", amount: 1000, currency: "JPY",
                billingYen: 1000, monthlyYen: 1000, cadence: "monthly",
                billingDay: 3, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "p2", source: .ledger, editable: false, name: "Claude", plan: "Max",
                category: "ai", iconKey: "claude", amount: 30000, currency: "JPY",
                billingYen: 30000, monthlyYen: 30000, cadence: "monthly",
                billingDay: 28, billingMonth: nil, nextDate: nil, status: "active", note: "", attention: []
            ),
        ]
        let paySummary = LAATodayPaymentsEngine.project(
            items: payments,
            paidOverrides: [:],
            year: 2026,
            month: 12,
            today: jst(10, 15)
        )
        let paymentMetrics = LAATodayExecutionFlowModel.paymentsMetrics(summary: paySummary, annualSum: nil, showAnnual: false)

        let routineItems = [
            LAAOwnerRoutineItem(id: "r1", period: "起床後", time: "07:00", name: "起床", action: "水", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 30),
            LAAOwnerRoutineItem(id: "r2", period: "午前", time: "10:00", name: "英語", action: "読む", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 60),
            LAAOwnerRoutineItem(id: "r3", period: "夜", time: "21:00", name: "振り返り", action: "書く", firstStep: nil, goalId: nil, status: "adopted", durationMinutes: 30),
        ]
        let routineMetrics = LAATodayExecutionFlowModel.routineMetrics(
            items: routineItems,
            checkedIDs: ["r1"],
            now: jst(10, 15),
            calendar: cal
        )

        let makeView: (Bool) -> AnyView = { desktop in
            let view = ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s24) {
                    Text(verbatim: "Today")
                        .laaTextStyle(.title)
                        .foregroundStyle(LAAColor.text)

                    VStack(alignment: .leading, spacing: LAASpace.s8) {
                        Text(verbatim: "Schedule")
                            .laaTextStyle(.section)
                            .foregroundStyle(LAAColor.secondaryText)
                        LAATodayExecutionFlowStrip(stages: schedule.stages, identifier: "laa.today.schedule.flow")
                    }

                    VStack(alignment: .leading, spacing: LAASpace.s8) {
                        Text(verbatim: "Payments")
                            .laaTextStyle(.section)
                            .foregroundStyle(LAAColor.secondaryText)
                        LAATodayRuledMetricsRow(metrics: paymentMetrics, identifier: "laa.today.payments.metrics")
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: LAASpace.s8) {
                        Text(verbatim: "Routine")
                            .laaTextStyle(.section)
                            .foregroundStyle(LAAColor.secondaryText)
                        LAATodayRuledMetricsRow(metrics: routineMetrics, identifier: "laa.today.routine.metrics")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, desktop ? LAASpacing.x3 : LAASpacing.horizontal)
                .padding(.vertical, LAASpace.s24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background)
            return AnyView(view)
        }

        try capture(makeView(false), size: CGSize(width: 390, height: 844), desktop: false, style: .light, name: "today-390-light")
        try capture(makeView(false), size: CGSize(width: 390, height: 844), desktop: false, style: .dark, name: "today-390-dark")
        try capture(makeView(true), size: CGSize(width: 1280, height: 800), desktop: true, style: .light, name: "today-1280-light")
        try capture(makeView(true), size: CGSize(width: 1280, height: 800), desktop: true, style: .dark, name: "today-1280-dark")
    }

    // MARK: - Capture Harness

    private func capture<V: View>(
        _ view: V,
        size: CGSize,
        desktop: Bool,
        style: UIUserInterfaceStyle,
        dynamicTypeSize: DynamicTypeSize = .large,
        name: String,
        settle: TimeInterval = 0.6
    ) throws {
        let scale = LAAType.platformScale
        let windowSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let bridge = LAABridgeSession(statusForTesting: .paired)

        let previousTheme = LAASelectedTheme.shared.themeID
        LAASelectedTheme.shared.apply(LAAThemeSets.defaultID)
        defer { LAASelectedTheme.shared.apply(previousTheme) }

        let screen = view
            .environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .environment(\.timeZone, TimeZone(identifier: "Asia/Tokyo")!)
            .environment(\.laaDesktop, desktop)
            .environment(\.laaTabActive, true)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.horizontalSizeClass, desktop ? .regular : .compact)
            .laaAccessibility(reduceMotion: true)
            .transaction { $0.disablesAnimations = true }
            .preferredColorScheme(style == .dark ? .dark : .light)

        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: windowSize)
        window.traitOverrides.horizontalSizeClass = desktop ? .regular : .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        host.view.layoutIfNeeded()

        let rawFormat = UIGraphicsImageRendererFormat()
        rawFormat.scale = 2
        rawFormat.opaque = true
        rawFormat.preferredRange = .standard
        let rawImage = UIGraphicsImageRenderer(bounds: window.bounds, format: rawFormat).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), "drawHierarchy failed for \(name)")
        }

        let targetBounds = CGRect(origin: .zero, size: size)
        let outFormat = UIGraphicsImageRendererFormat()
        outFormat.scale = 2
        outFormat.opaque = true
        outFormat.preferredRange = .standard
        let finalImage = UIGraphicsImageRenderer(bounds: targetBounds, format: outFormat).image { _ in
            rawImage.draw(in: targetBounds)
        }

        XCTAssertEqual(finalImage.cgImage?.width, Int(size.width) * 2, "width mismatch for \(name)")
        XCTAssertEqual(finalImage.cgImage?.height, Int(size.height) * 2, "height mismatch for \(name)")

        let attachment = XCTAttachment(image: finalImage)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        let png = try XCTUnwrap(finalImage.pngData(), "PNG encoding failed for \(name)")
        XCTAssertGreaterThan(png.count, 1024, "PNG unexpectedly small for \(name)")
        let dir = Self.outputDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let outURL = dir.appendingPathComponent("\(name).png")
        try png.write(to: outURL, options: .atomic)
    }

    // MARK: - Fixture Helpers

    private func iso(_ offset: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: fixedNow.addingTimeInterval(offset))
    }

    private func decodeUsageItems(_ rows: [[String: Any]]) throws -> [LAAUsageItem] {
        let data = try JSONSerialization.data(withJSONObject: rows)
        return try JSONDecoder().decode([LAAUsageItem].self, from: data)
    }

    private func googleUsageRow(_ aid: String, active: Bool, fiveHour: Double, weekly: Double) -> [String: Any] {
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

    private func claudeUsageRow(fiveHour: Double, weekly: Double) -> [String: Any] {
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

    private func openGatewayUsageRow(balance: Double, granted: Double = 10.0) -> [String: Any] {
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
}
#endif
