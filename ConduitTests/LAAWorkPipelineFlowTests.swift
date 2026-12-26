#if LAA_BUILD
import CoreGraphics
import Foundation
import LAAKit
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAAWorkPipelineFlowTests: XCTestCase {
    // MARK: - Geometry

    func testIPhoneSerpentineAt390And440Widths() {
        for width in [CGFloat(358), CGFloat(408)] {
            XCTAssertEqual(LAAWorkPipelineGeometry.mode(width: width, scale: 1, desktop: false), .serpentine)
            let plan = LAAWorkPipelineGeometry.plan(width: width, desktop: false)
            XCTAssertEqual(plan.height, 224, accuracy: 0.01)

            let centres: [(CGFloat, CGFloat)] = [
                (width / 6, 32), (width / 2, 32), (width * 5 / 6, 32), (width * 5 / 6, 152), (width / 2, 152),
            ]
            XCTAssertEqual(plan.tiles.count, 5)
            for (tile, centre) in zip(plan.tiles, centres) {
                XCTAssertEqual(tile.midX, centre.0, accuracy: 0.01)
                XCTAssertEqual(tile.midY, centre.1, accuracy: 0.01)
                XCTAssertEqual(tile.width, 64, accuracy: 0.01)
                XCTAssertEqual(tile.height, 64, accuracy: 0.01)
            }
            for (index, node) in plan.nodes.enumerated() {
                XCTAssertGreaterThanOrEqual(node.minX, -0.01)
                XCTAssertLessThanOrEqual(node.maxX, width + 0.01)
                for other in plan.nodes.dropFirst(index + 1) {
                    XCTAssertFalse(node.insetBy(dx: 0.01, dy: 0.01).intersects(other), "hit areas must not overlap")
                }
            }

            XCTAssertEqual(plan.links.map(\.step), [0, 1, 2, 3])
            for link in plan.links where link.from != 2 {
                let gap = max(plan.tiles[link.from].minX, plan.tiles[link.to].minX)
                    - min(plan.tiles[link.from].maxX, plan.tiles[link.to].maxX)
                XCTAssertGreaterThanOrEqual(gap, 50, "the dot needs a visible line to travel")
                assertEndsUnderTiles(link, plan)
            }

            // 03 to 04 leaves and enters on the right, inside the content width and clear of the words.
            let turn = plan.links[2]
            XCTAssertEqual(turn.points.count, 4)
            XCTAssertEqual(turn.points[1].x, plan.tiles[2].maxX + 16, accuracy: 0.01)
            XCTAssertEqual(turn.points[2].x, turn.points[1].x, accuracy: 0.01)
            XCTAssertLessThan(turn.points[1].x, width)
            XCTAssertGreaterThan(turn.points[1].x, plan.tiles[2].midX + LAAWorkPipelineGeometry.compactTextWidth / 2)
            assertEndsUnderTiles(turn, plan)

            // 04 to 05 runs right to left.
            XCTAssertGreaterThan(plan.links[3].points[0].x, plan.links[3].points[1].x)
        }
    }

    func testMacSingleRowAndNarrowFallback() {
        let scale: CGFloat = 1 / 0.77
        for (width, gap) in [(CGFloat(661), CGFloat(68.2)), (1040, 144)] {
            XCTAssertEqual(LAAWorkPipelineGeometry.mode(width: width * scale, scale: scale, desktop: true), .singleRow)
            let plan = LAAWorkPipelineGeometry.plan(width: width * scale, scale: scale, desktop: true)
            XCTAssertEqual(plan.height, 104 * scale, accuracy: 0.01)
            XCTAssertEqual(Set(plan.tiles.map(\.minY)), [0])
            for link in plan.links {
                XCTAssertEqual(plan.tiles[link.to].minX - plan.tiles[link.from].maxX, gap * scale, accuracy: 0.01)
                assertEndsUnderTiles(link, plan)
            }
        }
        XCTAssertEqual(LAAWorkPipelineGeometry.mode(width: 480 * scale, scale: scale, desktop: true), .singleRow)
        XCTAssertEqual(LAAWorkPipelineGeometry.mode(width: 470 * scale, scale: scale, desktop: true), .serpentine)
    }

    private func assertEndsUnderTiles(_ link: LAAFlowPlan.Link, _ plan: LAAFlowPlan,
                                      file: StaticString = #filePath, line: UInt = #line) {
        for (point, tile) in [(link.points.first, link.from), (link.points.last, link.to)] {
            XCTAssertTrue(point.map(plan.tiles[tile].contains) ?? false, "a line must reach under its tile",
                          file: file, line: line)
        }
        for (a, b) in zip(link.points, link.points.dropFirst()) {
            XCTAssertTrue(abs(a.x - b.x) < 0.001 || abs(a.y - b.y) < 0.001, "lines are orthogonal",
                          file: file, line: line)
        }
    }

    // MARK: - Dot motion

    func testDotTravelsRestsHiddenAndStaggers() throws {
        XCTAssertNil(LAADotLineMotion.dot(at: 2.2, step: 0), "hidden rest after 2.1s of travel")
        let middle = try XCTUnwrap(LAADotLineMotion.dot(at: 1.05, step: 0))
        XCTAssertEqual(middle.progress, 0.5, accuracy: 0.001)
        XCTAssertEqual(middle.opacity, 1, accuracy: 0.001)
        let later = try XCTUnwrap(LAADotLineMotion.dot(at: 1.05 + 0.42, step: 1))
        XCTAssertEqual(later.progress, middle.progress, accuracy: 0.001)
        let nextCycle = try XCTUnwrap(LAADotLineMotion.dot(at: 1.05 + 2.52, step: 0))
        XCTAssertEqual(nextCycle.progress, middle.progress, accuracy: 0.001)
        XCTAssertEqual(LAADotLineMotion.resting.progress, 0.68)
    }

    func testDotRestsWheneverMotionIsUnwantedOrUnseen() {
        func animates(onScreen: Bool = true, reduce: Bool = false, lowPower: Bool = false,
                      phase: ScenePhase = .active, active: Bool = true, tab: Bool = true) -> Bool {
            LAADotLineMotion.shouldAnimate(isOnScreen: onScreen, reduceMotion: reduce, lowPower: lowPower,
                                           scenePhase: phase, visibleActive: active, tabActive: tab)
        }
        XCTAssertTrue(animates())
        XCTAssertFalse(animates(onScreen: false))
        XCTAssertFalse(animates(reduce: true))
        XCTAssertFalse(animates(lowPower: true))
        XCTAssertFalse(animates(phase: .inactive))
        XCTAssertFalse(animates(active: false))
        XCTAssertFalse(animates(tab: false))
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

    // MARK: - Large text list

    func testLargeTextListStartsAboveXLarge() {
        XCTAssertFalse(LAAFlowMetrics.stacks(.large))
        XCTAssertFalse(LAAFlowMetrics.stacks(.xLarge))
        XCTAssertTrue(LAAFlowMetrics.stacks(.xxLarge))
        XCTAssertTrue(LAAFlowMetrics.stacks(.xxxLarge))
        XCTAssertTrue(LAAFlowMetrics.stacks(.accessibility1))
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
        XCTAssertEqual(waitingMetric.mark, .attention)
        XCTAssertEqual(unloadedNil.mark, .unread)
        XCTAssertEqual(clearMetric.mark, .idle)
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
        XCTAssertEqual(failoverMetric.full, "Ultra 2")
        XCTAssertEqual(failoverMetric.narrow, "U2")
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

    func testSwarmsTileMatchesUnreadDotsSummary() {
        let now = Date(timeIntervalSince1970: 1_766_700_000)

        // 0 active with a stale seat: the tile must say "Dots —", not "Dots 0/2".
        var mixedPoll = LAAWorkDotsPollState()
        if let snap = LAAWorkDotsFixture.snapshot(named: "mixed-states", now: now) {
            mixedPoll.apply(.updated(snap, etag: nil))
        }
        let mixed = LAAWorkPipelinePresentation.swarms(
            runningSessions: 0,
            dotsPoll: mixedPoll,
            hasLoadedSessions: true
        )
        XCTAssertEqual(mixed.full, "0 · Dots —")
        XCTAssertEqual(mixed.narrow, "0 · D—")
        XCTAssertEqual(mixed.tone, .attention)

        // One active seat still counts even when the other seat is unavailable.
        var unavailablePoll = LAAWorkDotsPollState()
        if let snap = LAAWorkDotsFixture.snapshot(named: "unavailable", now: now) {
            unavailablePoll.apply(.updated(snap, etag: nil))
        }
        let unavailable = LAAWorkPipelinePresentation.swarms(
            runningSessions: 0,
            dotsPoll: unavailablePoll,
            hasLoadedSessions: true
        )
        XCTAssertEqual(unavailable.full, "0 · Dots 1/2")
        XCTAssertEqual(unavailable.narrow, "0 · D1/2")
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
        let building = LAAWorkPipelinePresentation.release(buildEnvPoll: runningPoll)
        XCTAssertEqual(building.full, "Building")
        XCTAssertEqual(building.tone, .active)
        XCTAssertTrue(building.accessibilityValue.contains("Xcode Cloud"))

        var idlePoll = LAAWorkBuildEnvPollState()
        if let snap = LAAWorkBuildEnvFixture.snapshot(named: "idle", now: now) {
            idlePoll.apply(.updated(snap, etag: nil))
        }
        XCTAssertEqual(LAAWorkPipelinePresentation.release(buildEnvPoll: idlePoll).full, "Idle")
        XCTAssertEqual(LAAWorkPipelinePresentation.release(buildEnvPoll: LAAWorkBuildEnvPollState()).full, "—",
                       "not read yet is never Idle")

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
        let capped = LAAWorkPipelinePresentation.release(buildEnvPoll: mixedPoll)
        XCTAssertEqual(capped.full, "Capped")
        XCTAssertEqual(capped.tone, .attention)

        var failedPoll = LAAWorkBuildEnvPollState()
        failedPoll.apply(.failed(.unreachable))
        let failed = LAAWorkPipelinePresentation.release(buildEnvPoll: failedPoll)
        XCTAssertEqual(failed.full, "—")
        XCTAssertEqual(failed.mark, .unread)
    }

    // MARK: - Swarm summary and live compute

    private func compute(
        colab accounts: [LAAReviewerSnapshot.Compute.Colab.Account] = [],
        web: LAAReviewerSnapshot.Compute.Web? = nil
    ) -> LAAReviewerSnapshot.Compute {
        .init(schema: "1", google: nil, colab: .init(preferred: nil, fresh: true, accounts: accounts, llm: nil), web: web)
    }

    private func colab(_ id: String, _ active: Int?, balance: Double? = nil, rate: Double? = nil,
                       fresh: Bool = true, updatedAt: String? = nil,
                       lastBalance: Double? = nil) -> LAAReviewerSnapshot.Compute.Colab.Account {
        .init(id: id, active: active, limit: 5, balance: balance, rate: rate, fresh: fresh,
              updatedAt: updatedAt, lastBalance: lastBalance)
    }

    private func web(_ id: String = "ultra1", running: Int = 0, queued: Int = 0, submits: Int = 0, limited: Bool = false,
                     fresh: Bool = true) -> LAAReviewerSnapshot.Compute.Web {
        .init(activeAccount: id, fresh: fresh, accounts: [
            .init(id: id, running: running, queued: queued, submits24h: submits, lastSubmitAt: nil, lastModel: nil,
                  limited: limited, fresh: fresh),
        ])
    }

    func testLiveColabRunningIdleAndUnread() {
        let running = LAAWorkLiveCompute(compute: compute(colab: [
            colab("ultra1", 2, balance: 1773, rate: 5.4), colab("ultra2", 0, balance: 2236, rate: 0),
        ])).colab
        XCTAssertEqual(running.headline.text, "Colab 稼働中 (2 VM稼働)")
        XCTAssertEqual(running.headline.mark, .active)
        XCTAssertEqual(running.vmCount, 2)
        XCTAssertEqual(running.rate, 5.4)
        XCTAssertEqual(running.balance, 4009)
        XCTAssertEqual(running.accounts.map(\.usage), ["2/5", "0/5"])
        XCTAssertEqual(running.accounts.map(\.mark), [.active, .idle])

        let idle = LAAWorkLiveCompute(compute: compute(colab: [
            colab("ultra1", 0, balance: 1773, rate: 0), colab("ultra2", 0, balance: 2236, rate: 0),
        ])).colab
        XCTAssertEqual(idle.headline.text, "Colab 待機中 (0稼働 · \(LAAWorkLiveCompute.units(4009))残)")
        XCTAssertEqual(idle.headline.mark, .idle)
        XCTAssertEqual(idle.vmCount, 0)

        // One unread account does not hide a running one, and never reads as 0.
        let partlyUnread = LAAWorkLiveCompute(compute: compute(colab: [
            colab("ultra1", 1, balance: 1773, rate: 5.4), colab("ultra2", nil, fresh: false),
        ])).colab
        XCTAssertEqual(partlyUnread.headline.text, "Colab 稼働中 (1 VM稼働)")
        XCTAssertEqual(partlyUnread.accounts.last?.usage, "未確認")
        XCTAssertEqual(partlyUnread.balance, 1773, "totals add read accounts only")

        // Nothing seen running while an account is unread is unread, not idle.
        let unsure = LAAWorkLiveCompute(compute: compute(colab: [colab("ultra1", 0), colab("ultra2", nil, fresh: false)])).colab
        XCTAssertEqual(unsure.headline.text, "Colab 未確認")
        XCTAssertNil(unsure.vmCount)
        let staleRunning = LAAWorkLiveCompute(compute: compute(colab: [colab("ultra1", 3, fresh: false)])).colab
        XCTAssertEqual(staleRunning.headline.mark, .unread)
        XCTAssertEqual(LAAWorkLiveCompute(compute: nil).colab.headline.text, "Colab 未確認")
    }

    func testLiveColabUnreadShowsLastCheckedAndLastKnownBalance() {
        let stamp = "2026-12-27T00:15:00.000Z"
        let clock = LAAWorkComputePresentation.clockLabel(stamp)!
        let units = LAAWorkLiveCompute.units(4009)

        // Both stale accounts: newest updatedAt and summed lastBalance.
        let both = LAAWorkLiveCompute(compute: compute(colab: [
            colab("ultra1", nil, fresh: false, updatedAt: "2026-12-27T00:10:00.000Z", lastBalance: 1773),
            colab("ultra2", nil, fresh: false, updatedAt: stamp, lastBalance: 2236),
        ])).colab
        XCTAssertEqual(both.headline.text, "Colab 未確認")
        XCTAssertEqual(both.lastCheckedAt, stamp)
        XCTAssertEqual(both.lastKnownBalance, 4009)
        XCTAssertEqual(both.unreadDetail, "最終確認 \(clock) · 当時の残高 \(units)")

        // Only the timestamp is known.
        let clockOnly = LAAWorkLiveCompute(compute: compute(colab: [
            colab("ultra1", nil, fresh: false, updatedAt: stamp),
        ])).colab
        XCTAssertEqual(clockOnly.unreadDetail, "最終確認 \(clock)")

        // Only the balance is known.
        let balanceOnly = LAAWorkLiveCompute(compute: compute(colab: [
            colab("ultra1", nil, fresh: false, lastBalance: 4009),
        ])).colab
        XCTAssertEqual(balanceOnly.unreadDetail, "当時の残高 \(units)")

        // Neither is known: plain unread, no subline.
        let neither = LAAWorkLiveCompute(compute: compute(colab: [
            colab("ultra1", nil, fresh: false),
        ])).colab
        XCTAssertNil(neither.unreadDetail)
        XCTAssertNil(LAAWorkLiveCompute(compute: nil).colab.unreadDetail)

        // Live accounts never show the stale subline.
        let live = LAAWorkLiveCompute(compute: compute(colab: [
            colab("ultra1", 2, balance: 1773, rate: 5.4),
        ])).colab
        XCTAssertNil(live.unreadDetail)
    }

    func testColabAccountDecodesLegacyAndStaleFields() throws {
        let legacy = try JSONDecoder().decode(
            LAAReviewerSnapshot.Compute.Colab.Account.self,
            from: Data(#"{"id":"ultra1","active":1,"limit":5,"balance":100.5,"rate":0.5,"fresh":true}"#.utf8)
        )
        XCTAssertNil(legacy.updatedAt)
        XCTAssertNil(legacy.lastBalance)

        let stale = try JSONDecoder().decode(
            LAAReviewerSnapshot.Compute.Colab.Account.self,
            from: Data(#"{"id":"ultra1","active":null,"limit":null,"balance":null,"rate":null,"fresh":false,"updatedAt":"2026-12-27T00:15:00.000Z","lastBalance":4009}"#.utf8)
        )
        XCTAssertEqual(stale.updatedAt, "2026-12-27T00:15:00.000Z")
        XCTAssertEqual(stale.lastBalance, 4009)
        XCTAssertNil(stale.balance)
    }

    func testLiveWebGeminiFollowsRunningLimitedQueuedIdleUnreadOrder() {
        func headline(_ source: LAAReviewerSnapshot.Compute.Web?) -> String {
            LAAWorkLiveCompute(compute: compute(web: source)).web.headline.text
        }
        XCTAssertEqual(headline(web(running: 1, queued: 2, limited: true)), "WebGemini 稼働中 (1件実行)")
        XCTAssertEqual(headline(web(queued: 2, limited: true)), "WebGemini 上限")
        XCTAssertEqual(headline(web(queued: 2)), "WebGemini 順番待ち (2件)")
        XCTAssertEqual(headline(web(submits: 5)), "WebGemini 待機中 (24hで5件)")
        XCTAssertEqual(headline(web(fresh: false)), "WebGemini 未確認")
        XCTAssertEqual(headline(nil), "WebGemini 未確認")
        XCTAssertNil(LAAWorkLiveCompute(compute: compute(web: web(fresh: false))).web.runningCount,
                     "the Bridge sends 0 for a stale source")
    }

    func testSwarmSummarySplitsDS1214AndNeverShowsUnreadAsZero() throws {
        let priority = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "priority"))
        let summary = LAAWorkSwarmSummary(sessions: priority.sessions, sessionsLoaded: true, dots: 1,
                                          compute: priority.snapshot.compute)
        XCTAssertEqual(summary.parts.map(\.text), ["Sessions 1", "Dots 1", "WebGemini 1", "DS1214 1", "Colab 5"])
        XCTAssertEqual(LAAWorkSwarmSummary.running(priority.sessions).count,
                       LAAWorkSessionTally(sessions: priority.sessions).running,
                       "Sessions and DS1214 add up to the stage 03 count")

        let unread = LAAWorkSwarmSummary(sessions: [], sessionsLoaded: false, dots: nil, compute: nil)
        XCTAssertEqual(unread.parts.map(\.text), ["Sessions —", "Dots —", "WebGemini —", "DS1214 —", "Colab —"])
        XCTAssertEqual(unread.compactParts.count, 5, "unread sources stay visible")

        let resting = LAAWorkSwarmSummary(sessions: [], sessionsLoaded: true, dots: 0,
                                          compute: compute(colab: [colab("ultra1", 0)], web: web()))
        XCTAssertEqual(resting.compactParts.map(\.text), ["WebGemini 0"])
        XCTAssertFalse(summary.parts.contains { $0.label.contains("Duet") })
    }

    func testLiveDotsCountIsUnreadWhenNoSeatCouldBeRead() {
        XCTAssertNil(LAAWorkPipelinePresentation.liveDotsCount(in: nil))
        XCTAssertEqual(LAAWorkPipelinePresentation.liveDotsCount(in: LAAWorkDotsFixture.snapshot(named: "dual-active", now: Date())), 2)
    }

    // MARK: - Stage Metadata

    func testStageMetadata() {
        XCTAssertEqual(LAAWorkPipelineStage.allCases.map(\.numeral), ["01", "02", "03", "04", "05"])
        XCTAssertEqual(LAAWorkPipelineStage.intake.compactTitle, "Owner")
        XCTAssertNil(LAAWorkPipelineStage.veritas.icon, "Veritas shows the staff portrait")
        XCTAssertEqual(LAAWorkPipelineStage.release.compactTitle, "Release")
        XCTAssertEqual(LAAWorkPipelineStage.release.desktopTitle, "TestFlight")
        XCTAssertFalse(LAAWorkPipelineStage.release.compactTitle.contains("Live"))
        XCTAssertFalse(LAAWorkPipelineStage.release.desktopTitle.contains("Live"))
    }
}
#endif
