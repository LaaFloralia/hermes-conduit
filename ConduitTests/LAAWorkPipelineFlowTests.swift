#if LAA_BUILD
import CoreGraphics
import Foundation
import LAAKit
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAAWorkPipelineFlowTests: XCTestCase {
    // MARK: - Geometry (iPhone Z-Flow & Shared component.roleFlow H2 Grammar)

    func testIPhoneZFlowGeometry390And440Widths() {
        XCTAssertEqual(LAAWorkPipelineGeometry.cardCornerRadius, 8, accuracy: 0.01)
        XCTAssertEqual(LAAWorkPipelineGeometry.connectorLineWidth, 1.5, accuracy: 0.01)

        for contentWidth in [CGFloat(358), CGFloat(408)] {
            let geometry = LAAWorkPipelineGeometry(width: contentWidth, scale: 1, desktop: false)
            XCTAssertEqual(geometry.mode, .zFlow)
            XCTAssertEqual(geometry.frames.count, 5)
            XCTAssertEqual(geometry.connectors.count, 4)
            XCTAssertEqual(geometry.totalHeight, 216, accuracy: 0.01)

            let intake = geometry.frame(for: .intake)
            let router = geometry.frame(for: .router)
            let swarms = geometry.frame(for: .swarms)
            let veritas = geometry.frame(for: .veritas)
            let release = geometry.frame(for: .release)

            // Zero horizontal overflow across all five cards.
            for frame in geometry.frames {
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, contentWidth + 0.01)
                XCTAssertGreaterThanOrEqual(frame.height, 44)
            }

            // UI test invariants: 02 (compute) and 04 (reviewer) share a row; 05 sits below 03 (dots).
            XCTAssertEqual(router.midY, veritas.midY, accuracy: 0.01)
            XCTAssertEqual(router.midY, swarms.midY, accuracy: 0.01)
            XCTAssertEqual(router.height, 88, accuracy: 0.01)
            XCTAssertEqual(intake.height, 48, accuracy: 0.01)
            XCTAssertEqual(release.height, 48, accuracy: 0.01)
            XCTAssertGreaterThan(release.minY, swarms.midY)

            // Pairwise non-overlapping cards.
            for i in 0..<geometry.frames.count {
                for j in (i + 1)..<geometry.frames.count {
                    XCTAssertFalse(geometry.frames[i].intersects(geometry.frames[j]),
                                   "cards \(i) and \(j) must not overlap")
                }
            }

            // Strictly orthogonal connectors with open arrowheads terminating cleanly at receiving edges.
            for connector in geometry.connectors {
                XCTAssertTrue(connector.isOrthogonal)
                XCTAssertGreaterThan(connector.wingLength, 0)
                XCTAssertGreaterThan(connector.wingHalfSpread, 0)
            }
            let c01 = geometry.connectors[0]
            XCTAssertEqual(c01.orientation, .vertical)
            XCTAssertEqual(c01.start.x, router.midX, accuracy: 0.01)
            XCTAssertEqual(c01.end.x, router.midX, accuracy: 0.01)
            XCTAssertEqual(c01.start.y, intake.maxY, accuracy: 0.01)
            XCTAssertEqual(c01.end.y, router.minY, accuracy: 0.01)
            XCTAssertEqual(c01.arrowTip.y, router.minY - 1, accuracy: 0.01)

            let c12 = geometry.connectors[1]
            XCTAssertEqual(c12.orientation, .horizontal)
            XCTAssertEqual(c12.start.y, router.midY, accuracy: 0.01)
            XCTAssertEqual(c12.end.y, swarms.midY, accuracy: 0.01)
            XCTAssertEqual(c12.arrowTip.x, swarms.minX - 1, accuracy: 0.01)

            let c23 = geometry.connectors[2]
            XCTAssertEqual(c23.orientation, .horizontal)
            XCTAssertEqual(c23.start.y, swarms.midY, accuracy: 0.01)
            XCTAssertEqual(c23.end.y, veritas.midY, accuracy: 0.01)
            XCTAssertEqual(c23.arrowTip.x, veritas.minX - 1, accuracy: 0.01)

            let c34 = geometry.connectors[3]
            XCTAssertEqual(c34.orientation, .vertical)
            XCTAssertEqual(c34.start.x, veritas.midX, accuracy: 0.01)
            XCTAssertEqual(c34.end.x, veritas.midX, accuracy: 0.01)
            XCTAssertEqual(c34.start.y, veritas.maxY, accuracy: 0.01)
            XCTAssertEqual(c34.end.y, release.minY, accuracy: 0.01)
            XCTAssertEqual(c34.arrowTip.y, release.minY - 1, accuracy: 0.01)
        }
    }

    // MARK: - Geometry (Mac Catalyst Single Row & Narrow Fallback)

    func testMacSingleRowGeometryAndLaneVerticalInvariant() {
        let scale: CGFloat = 1 / 0.77
        let fullWidth: CGFloat = 1040 * scale
        let geometry = LAAWorkPipelineGeometry(width: fullWidth, scale: scale, desktop: true)

        XCTAssertEqual(geometry.mode, .singleRow)
        XCTAssertEqual(geometry.frames.count, 5)
        XCTAssertEqual(geometry.connectors.count, 4)
        XCTAssertEqual(geometry.totalHeight, 72 * scale, accuracy: 0.01)

        let router = geometry.frame(for: .router)
        let swarms = geometry.frame(for: .swarms)
        let veritas = geometry.frame(for: .veritas)
        let release = geometry.frame(for: .release)

        // All five cards align on one horizontal rail and never exceed width.
        for index in 0..<5 {
            let rect = geometry.frames[index]
            XCTAssertEqual(rect.minY, 0, accuracy: 0.01)
            XCTAssertEqual(rect.height, 72 * scale, accuracy: 0.01)
            if index > 0 {
                XCTAssertGreaterThan(rect.minX, geometry.frames[index - 1].maxX)
            }
        }
        XCTAssertLessThanOrEqual(release.maxX, fullWidth + 0.01)
        XCTAssertEqual(router.midY, veritas.midY, accuracy: 0.01)

        // Every horizontal open arrowhead terminates cleanly at the receiving card's leading edge.
        for (index, connector) in geometry.connectors.enumerated() {
            XCTAssertTrue(connector.isOrthogonal)
            XCTAssertEqual(connector.orientation, .horizontal)
            XCTAssertEqual(connector.arrowTip.x, geometry.frames[index + 1].minX - 1 * scale, accuracy: 0.01)
        }

        // Card 05 lane buttons sit at height 28*scale with 4*scale bottom inset (minY = 40*scale),
        // strictly below Card 03 Dots seat midY (36*scale), preserving `xcc.minY > pro.midY`.
        let laneMinY = release.maxY - (LAAWorkPipelineGeometry.desktopLaneHeight + CGFloat(LAASpace.s4)) * scale
        XCTAssertGreaterThan(laneMinY, swarms.midY)

        // Minimum Mac window width (~661 visual pt) still fits in one row.
        let minMac = LAAWorkPipelineGeometry(width: 661 * scale, scale: scale, desktop: true)
        XCTAssertEqual(minMac.mode, .singleRow)
        XCTAssertGreaterThanOrEqual(minMac.frame(for: .release).width, 120 * scale)

        // Extremely narrow container falls back cleanly to Z-flow without negative widths.
        let cramped = LAAWorkPipelineGeometry(width: 360 * scale, scale: scale, desktop: true)
        XCTAssertEqual(cramped.mode, .zFlow)
        for frame in cramped.frames {
            XCTAssertGreaterThan(frame.width, 0)
        }
    }

    // MARK: - Single Active Teal Focal Priority (H2)

    func testFocalStageDeterministicPriorityAlwaysSelectsSingleStage() {
        // 1. Running sessions -> .swarms wins over review and decisions.
        XCTAssertEqual(
            LAAWorkPipelinePresentation.focalStage(
                runningSessions: 2,
                activeDotsCount: 0,
                veritasTally: LAAWorkReviewerTally(verifying: 1, queued: 2),
                veritasSnapshot: LAAReviewerSnapshot(state: "running"),
                waitingOwnerDecisions: 3,
                boardLoaded: true
            ),
            .swarms
        )

        // 1b. Active Dots seats with 0 running sessions -> .swarms.
        XCTAssertEqual(
            LAAWorkPipelinePresentation.focalStage(
                runningSessions: 0,
                activeDotsCount: 1,
                veritasTally: LAAWorkReviewerTally(queued: 2),
                veritasSnapshot: nil,
                waitingOwnerDecisions: 1,
                boardLoaded: true
            ),
            .swarms
        )

        // 2. No running swarms, awaiting review > 0 -> .veritas wins over intake.
        XCTAssertEqual(
            LAAWorkPipelinePresentation.focalStage(
                runningSessions: 0,
                activeDotsCount: 0,
                veritasTally: LAAWorkReviewerTally(verifying: 0, queued: 1),
                veritasSnapshot: LAAReviewerSnapshot(state: "idle"),
                waitingOwnerDecisions: 2,
                boardLoaded: true
            ),
            .veritas
        )

        // 3. No running swarms or review, loaded owner decisions > 0 -> .intake.
        XCTAssertEqual(
            LAAWorkPipelinePresentation.focalStage(
                runningSessions: 0,
                activeDotsCount: 0,
                veritasTally: LAAWorkReviewerTally(),
                veritasSnapshot: LAAReviewerSnapshot(state: "idle"),
                waitingOwnerDecisions: 2,
                boardLoaded: true
            ),
            .intake
        )

        // 4. Everything idle (or board unloaded) -> orchestrator fallback .router.
        XCTAssertEqual(
            LAAWorkPipelinePresentation.focalStage(
                runningSessions: 0,
                activeDotsCount: 0,
                veritasTally: LAAWorkReviewerTally(),
                veritasSnapshot: LAAReviewerSnapshot(state: "idle"),
                waitingOwnerDecisions: 0,
                boardLoaded: true
            ),
            .router
        )
        XCTAssertEqual(
            LAAWorkPipelinePresentation.focalStage(
                runningSessions: 0,
                activeDotsCount: 0,
                veritasTally: LAAWorkReviewerTally(),
                veritasSnapshot: nil,
                waitingOwnerDecisions: 2,
                boardLoaded: false
            ),
            .router
        )
    }

    // MARK: - Dynamic Type vertical 5-card stack threshold (Iris HF2)

    func testFallbackLayoutTriggersAboveXLarge() {
        XCTAssertFalse(LAAWorkPipelinePresentation.usesFallbackLayout(for: .large))
        XCTAssertFalse(LAAWorkPipelinePresentation.usesFallbackLayout(for: .xLarge))
        XCTAssertTrue(LAAWorkPipelinePresentation.usesFallbackLayout(for: .xxLarge))
        XCTAssertTrue(LAAWorkPipelinePresentation.usesFallbackLayout(for: .xxxLarge))
        XCTAssertTrue(LAAWorkPipelinePresentation.usesFallbackLayout(for: .accessibility1))
        // Vertical large-text stack preserves strict causal stage order 01 -> 05.
        XCTAssertEqual(
            LAAWorkPipelineStage.allCases.map(\.desktopTitle),
            ["Owner Intake", "Quota Router", "Active Swarms", "Veritas Gate", "TestFlight"]
        )
    }

    // MARK: - Stage 01: Owner Intake

    func testIntakePresentationUsesDecisionsBoardStateNeverFalseClear() {
        let unloadedNil = LAAWorkPipelinePresentation.intake(boardCount: nil, isLoaded: false)
        XCTAssertEqual(unloadedNil.full, "—")
        XCTAssertEqual(unloadedNil.tone, .idle)

        let unloadedZero = LAAWorkPipelinePresentation.intake(boardCount: 0, isLoaded: false)
        XCTAssertEqual(unloadedZero.full, "—")
        XCTAssertEqual(unloadedZero.tone, .idle)

        let clearMetric = LAAWorkPipelinePresentation.intake(boardCount: 0, isLoaded: true)
        XCTAssertEqual(clearMetric.full, "Clear")
        XCTAssertEqual(clearMetric.tone, .idle)

        let waitingMetric = LAAWorkPipelinePresentation.intake(boardCount: 3, isLoaded: true)
        XCTAssertEqual(waitingMetric.full, "3 Waiting")
        XCTAssertEqual(waitingMetric.narrow, "3 Wait")
        XCTAssertEqual(waitingMetric.tone, .attention)
        XCTAssertTrue(waitingMetric.tone.showsAttentionSpine)
    }

    // MARK: - Stage 02: Quota Router

    func testRouterPresentationPrecedenceAndStaleWebGuard() {
        let now = Date(timeIntervalSince1970: 1_766_700_000)

        let empty = LAAWorkPipelinePresentation.router(compute: nil, now: now)
        XCTAssertEqual(empty.full, "—")
        XCTAssertEqual(empty.tone, .idle)

        let failover = LAAReviewerSnapshot.Compute(
            schema: "1",
            google: .init(
                preferred: "ultra1", active: "ultra2", failoverActive: true, reason: "five_hour", fresh: true,
                accounts: [
                    .init(id: "ultra1", endsOn: nil, available: false, fresh: true, activeSessions: 0, fiveHour: nil, weekly: nil),
                    .init(id: "ultra2", endsOn: nil, available: true, fresh: true, activeSessions: 2, fiveHour: nil, weekly: nil)
                ]
            ),
            colab: nil,
            web: nil
        )
        let failoverMetric = LAAWorkPipelinePresentation.router(compute: failover, now: now)
        XCTAssertEqual(failoverMetric.full, "Ultra 1 → 2")
        XCTAssertEqual(failoverMetric.narrow, "U1 → U2")
        XCTAssertEqual(failoverMetric.tone, .active)

        let webRunning = LAAReviewerSnapshot.Compute(
            schema: "1",
            google: .init(preferred: "ultra1", active: nil, failoverActive: false, reason: nil, fresh: true, accounts: []),
            colab: nil,
            web: .init(
                activeAccount: "ultra1", fresh: true,
                accounts: [
                    .init(id: "ultra1", running: 1, queued: 0, submits24h: 2, lastSubmitAt: nil, lastModel: "neon", limited: false, fresh: true)
                ]
            )
        )
        let webMetric = LAAWorkPipelinePresentation.router(compute: webRunning, now: now)
        XCTAssertEqual(webMetric.full, "Web Now")
        XCTAssertEqual(webMetric.tone, .active)

        let staleWeb = LAAReviewerSnapshot.Compute(
            schema: "1",
            google: .init(preferred: "ultra1", active: nil, failoverActive: false, reason: nil, fresh: true, accounts: []),
            colab: nil,
            web: .init(
                activeAccount: "ultra1", fresh: false,
                accounts: [
                    .init(id: "ultra1", running: 1, queued: 0, submits24h: 2, lastSubmitAt: nil, lastModel: "neon", limited: false, fresh: false)
                ]
            )
        )
        let staleWebMetric = LAAWorkPipelinePresentation.router(compute: staleWeb, now: now)
        XCTAssertNotEqual(staleWebMetric.full, "Web Now")
        XCTAssertEqual(staleWebMetric.full, "Ultra 1")
        XCTAssertEqual(staleWebMetric.tone, .idle)

        let limited = LAAReviewerSnapshot.Compute(
            schema: "1",
            google: .init(
                preferred: "ultra1", active: nil, failoverActive: false, reason: "weekly", fresh: true,
                accounts: [
                    .init(id: "ultra1", endsOn: nil, available: false, fresh: true, activeSessions: 0, fiveHour: nil, weekly: nil),
                    .init(id: "ultra2", endsOn: nil, available: false, fresh: true, activeSessions: 0, fiveHour: nil, weekly: nil)
                ]
            ),
            colab: nil,
            web: nil
        )
        let limitedMetric = LAAWorkPipelinePresentation.router(compute: limited, now: now)
        XCTAssertEqual(limitedMetric.full, "Ultra Limited")
        XCTAssertEqual(limitedMetric.narrow, "Limited")
        XCTAssertEqual(limitedMetric.tone, .attention)
    }

    // MARK: - Stage 03: Active Swarms

    func testSwarmsPresentationCombinesRunningSessionsAndDotsSeats() {
        let now = Date(timeIntervalSince1970: 1_766_700_000)

        let unloaded = LAAWorkPipelinePresentation.swarms(
            runningSessions: 0,
            dotsPoll: LAAWorkDotsPollState(),
            hasLoadedSessions: false
        )
        XCTAssertEqual(unloaded.full, "—")
        XCTAssertEqual(unloaded.tone, .idle)

        var activePoll = LAAWorkDotsPollState()
        if let snap = LAAWorkDotsFixture.snapshot(named: "dual-active", now: now) {
            activePoll.apply(.updated(snap, etag: nil))
        }
        let active = LAAWorkPipelinePresentation.swarms(
            runningSessions: 7,
            dotsPoll: activePoll,
            hasLoadedSessions: true
        )
        XCTAssertEqual(active.full, "7 · Dots 2/2")
        XCTAssertEqual(active.narrow, "7 · D2/2")
        XCTAssertEqual(active.tone, .active)

        var failedPoll = LAAWorkDotsPollState()
        failedPoll.apply(.failed(.unreachable))
        let runningWithoutDots = LAAWorkPipelinePresentation.swarms(
            runningSessions: 3,
            dotsPoll: failedPoll,
            hasLoadedSessions: true
        )
        XCTAssertEqual(runningWithoutDots.full, "3 · Dots —")
        XCTAssertEqual(runningWithoutDots.tone, .active)

        let idleFailedDots = LAAWorkPipelinePresentation.swarms(
            runningSessions: 0,
            dotsPoll: failedPoll,
            hasLoadedSessions: true
        )
        XCTAssertEqual(idleFailedDots.tone, .error)
    }

    // MARK: - Stage 04: Veritas Gate

    func testVeritasPresentationPrecedenceBatchSizeAndZeroTriangleInText() {
        let decisionTally = LAAWorkReviewerTally(verifying: 1, queued: 2, rework: 1, verified: 5, needsOwner: 2)
        let decisionMetric = LAAWorkPipelinePresentation.veritas(
            snapshot: LAAReviewerSnapshot(state: "running"),
            tally: decisionTally,
            loading: false
        )
        XCTAssertEqual(decisionMetric.full, "Decision 2")
        XCTAssertEqual(decisionMetric.narrow, "Decision 2")
        XCTAssertFalse(decisionMetric.full.contains(LAAShape.attention))
        XCTAssertEqual(decisionMetric.tone, .attention)

        let verifyingTally = LAAWorkReviewerTally(verifying: 3, queued: 1, rework: 1, verified: 4, needsOwner: 0)
        let verifyingMetric = LAAWorkPipelinePresentation.veritas(
            snapshot: LAAReviewerSnapshot(state: "running"),
            tally: verifyingTally,
            loading: false
        )
        XCTAssertEqual(verifyingMetric.full, "Verifying 3")
        XCTAssertEqual(verifyingMetric.tone, .active)

        let batchMetric = LAAWorkPipelinePresentation.veritas(
            snapshot: LAAReviewerSnapshot(state: "running", batchSize: 4),
            tally: LAAWorkReviewerTally(),
            loading: false
        )
        XCTAssertEqual(batchMetric.full, "Verifying 4")
        XCTAssertEqual(batchMetric.tone, .active)

        let reworkTally = LAAWorkReviewerTally(verifying: 0, queued: 0, rework: 1, verified: 4, needsOwner: 0)
        let reworkMetric = LAAWorkPipelinePresentation.veritas(
            snapshot: LAAReviewerSnapshot(state: "idle"),
            tally: reworkTally,
            loading: false
        )
        XCTAssertEqual(reworkMetric.full, "Rework 1")
        XCTAssertEqual(reworkMetric.tone, .attention)

        let idleMetric = LAAWorkPipelinePresentation.veritas(
            snapshot: LAAReviewerSnapshot(state: "idle"),
            tally: LAAWorkReviewerTally(),
            loading: false
        )
        XCTAssertEqual(idleMetric.full, "Idle")
        XCTAssertEqual(idleMetric.tone, .idle)

        let unavailableMetric = LAAWorkPipelinePresentation.veritas(
            snapshot: nil,
            tally: LAAWorkReviewerTally(),
            loading: false
        )
        XCTAssertEqual(unavailableMetric.full, "Unavailable")
        XCTAssertEqual(unavailableMetric.tone, .error)
    }

    // MARK: - Stage 05: Release / TestFlight

    func testReleaseToneAttentionPrecedenceAndQueuedLaneActive() {
        let now = Date(timeIntervalSince1970: 1_766_700_000)

        XCTAssertEqual(LAAWorkPipelinePresentation.releaseLaneTone(.running), .active)
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseLaneTone(.queued), .active)
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseLaneTone(.capped), .attention)
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseLaneTone(.stale), .attention)
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseLaneTone(.unavailable), .error)
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseLaneTone(.idle), .idle)

        var runningPoll = LAAWorkBuildEnvPollState()
        if let snap = LAAWorkBuildEnvFixture.snapshot(named: "parallel-running", now: now) {
            runningPoll.apply(.updated(snap, etag: nil))
        }
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseTone(buildEnvPoll: runningPoll), .active)

        var idlePoll = LAAWorkBuildEnvPollState()
        if let snap = LAAWorkBuildEnvFixture.snapshot(named: "idle", now: now) {
            idlePoll.apply(.updated(snap, etag: nil))
        }
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseTone(buildEnvPoll: idlePoll), .idle)

        var cappedPoll = LAAWorkBuildEnvPollState()
        if let snap = LAAWorkBuildEnvFixture.snapshot(named: "unavailable", now: now) {
            cappedPoll.apply(.updated(snap, etag: nil))
        }
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseTone(buildEnvPoll: cappedPoll), .attention)

        let policy = LAAWorkBuildEnvSnapshot.ParallelPolicy(
            releaseLane: "xcode_cloud", simAndPublicDevLane: "grok_mac_vm",
            privateDevLane: "mac_mini", xcodeCloudReleaseOnlyDefault: true
        )
        let mixedSnap = LAAWorkBuildEnvSnapshot(
            schema: LAAWorkBuildEnvSnapshot.expectedSchema,
            observedAt: nil,
            parallelPolicy: policy,
            xcodeCloud: .init(
                state: .capped, reason: "free_tier_exhausted", sourceStatus: "ok", parallelSupported: true,
                releaseAvailable: false, nonReleasePolicy: "release_only_default",
                runningCount: 0, queuedCount: 0, stuckCount: 0, activeRuns: [], lastRun: nil,
                budget: .init(freeMinutes: 1500, measuredMinutes: 1500, releaseMinutes: 900, nonReleaseMinutes: 600,
                              remainingFreeMinutes: 0, effectiveRemainingFreeMinutes: 0,
                              releaseReserveMinutes: 300, captureReserveMinutes: 450, fallbackThresholdMinutes: 60,
                              releaseOnlyDefault: true),
                updatedAt: nil
            ),
            grokMacVm: .init(
                state: .running, reason: nil, sourceStatus: "ok", parallelSupported: true,
                publicReposOnly: false, githubAppAuthorized: true, activeCount: 1, activeJobs: [],
                totalReceipts: 1, lastReceipt: nil, poolUsedPct: 10, updatedAt: nil
            ),
            macMini: .init(state: .idle, reason: nil, sourceStatus: "ok", holder: nil)
        )
        var mixedPoll = LAAWorkBuildEnvPollState()
        mixedPoll.apply(.updated(mixedSnap, etag: nil))
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseTone(buildEnvPoll: mixedPoll), .attention)

        var failedPoll = LAAWorkBuildEnvPollState()
        failedPoll.apply(.failed(.unreachable))
        XCTAssertEqual(LAAWorkPipelinePresentation.releaseTone(buildEnvPoll: failedPoll), .error)
    }

    // MARK: - Stage Metadata

    func testStageMetadata() {
        XCTAssertEqual(LAAWorkPipelineStage.allCases.map(\.numeral), ["01", "02", "03", "04", "05"])
        XCTAssertEqual(LAAWorkPipelineStage.intake.shortTitle, "Intake")
        XCTAssertEqual(LAAWorkPipelineStage.release.compactTitle, "Release")
        XCTAssertEqual(LAAWorkPipelineStage.release.desktopTitle, "TestFlight")
        XCTAssertFalse(LAAWorkPipelineStage.release.compactTitle.contains("Live"))
        XCTAssertFalse(LAAWorkPipelineStage.release.desktopTitle.contains("Live"))
    }
}
#endif
