import CoreGraphics
import SwiftUI
import Testing
@testable import LAAKit

struct StaffRefreshTests {
    private func pose(_ phase: LAAStaffRefreshPhase, _ elapsed: Double,
                      pull: CGFloat = 60, still: Bool = false) -> LAAStaffRefreshPose {
        LAAStaffRefreshMotion.pose(phase, elapsed: elapsed, clock: 0, pull: pull,
                                   island: 51, floor: 170, still: still)
    }

    /// Mirrors Hortensia's reference motion invariants: starts tucked inside the island,
    /// stretches as pulled, falls smoothly at 120fps without jumping (<9 pt/frame) or piercing the list,
    /// lands squashed, crouches, and leaps completely back inside the island.
    @Test func figureHangsFallsLandsAndLeavesWithoutJumping() {
        #expect(pose(.idle, 0).opacity == 0)
        #expect(pose(.pulling, 0, pull: 0).bottom == 51)
        #expect(pose(.pulling, 0, pull: 120).bottom > pose(.pulling, 0, pull: 40).bottom)
        let hanging = pose(.pulling, 0, pull: 120)
        #expect(hanging.bottom <= 51 + LAAStaffRefreshMotion.size)
        #expect(hanging.lip > 0)

        let from = hanging.bottom
        var last = pose(.working(from: from), 0)
        #expect(abs(last.bottom - from) < 0.001)
        for frame in 1...180 {
            let next = pose(.working(from: from), Double(frame) / 120)
            #expect(abs(next.bottom - last.bottom) < 9)
            #expect(next.bottom <= 170.001)
            last = next
        }
        #expect(pose(.working(from: from), LAAStaffRefreshMotion.fall + 0.01).stretch < -0.2)

        #expect(pose(.leaving(from: 170), 0).bottom == 170)
        let gone = pose(.leaving(from: 170), LAAStaffRefreshMotion.exit)
        #expect(gone.opacity == 0)
        #expect(gone.bottom < 51)
        #expect(abs(gone.lip) < 0.5)
    }

    @Test func reduceMotionHoldsStillAndFadesOnly() {
        for elapsed in [0.0, 0.1, 0.3, 1.2] {
            let stillPose = pose(.working(from: 80), elapsed, still: true)
            #expect(stillPose.bottom == 170)
            #expect(stillPose.stretch == 0)
            #expect(stillPose.degrees == 0)
            #expect(stillPose.sparks == 0)
            #expect(stillPose.lip == 0)
            #expect(stillPose.opacity == 1)
        }
        #expect(pose(.pulling, 0, pull: 24, still: true).opacity == 0.5)
        #expect(pose(.leaving(from: 170), 0.2, still: true).opacity == 0)
    }

    @Test func islandCutoutGeometryAndLandscapeSafeArea() {
        #expect(LAAStaffRefreshFrame.hasIsland(safeTop: 59) == true)
        #expect(LAAStaffRefreshFrame.hasIsland(safeTop: 62) == true)
        #expect(LAAStaffRefreshFrame.hasIsland(safeTop: 47) == false)
        // Landscape reports safeTop == 0: must never draw a phantom Dynamic Island.
        #expect(LAAStaffRefreshFrame.hasIsland(safeTop: 0) == false)
        #expect(LAAStaffRefreshFrame.islandEdge(safeTop: 59) == LAAStaffRefreshFrame.islandTop + LAAStaffRefreshFrame.islandSize.height)
        #expect(LAAStaffRefreshFrame.islandEdge(safeTop: 47) == 47)
        #expect(LAAStaffRefreshFrame.islandEdge(safeTop: 0) == 0)

        let rect = CGRect(origin: .zero, size: LAAStaffRefreshFrame.islandSize)
        // Zero lip draws nothing so the system hardware Dynamic Island silhouette never widens.
        #expect(LAAIslandShape(lip: 0).path(in: rect).isEmpty)
        let bulged = LAAIslandShape(lip: 5).path(in: rect).boundingRect
        #expect(bulged.maxY > rect.maxY + 3.5)
        // Central lower-lip bulge stays well inside the 95 pt iPhone 18 Pro pill width.
        #expect(bulged.width <= 65)
        #expect(bulged.minX > rect.minX + 20)
        #expect(bulged.maxX < rect.maxX - 20)
    }

    @Test func trimmedStripsTransparentPaddingAndFloorShadow() throws {
        let size = 64
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Faint floor shadow (alpha ~80 < 150) at bottom
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.3)
        ctx.fill(CGRect(x: 10, y: 2, width: 44, height: 6))
        // Opaque mascot body centered inside (y in CoreGraphics bottom-up coords: 16..<48)
        ctx.setFillColor(red: 0, green: 0.35, blue: 0.37, alpha: 1.0)
        ctx.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        let image = try #require(ctx.makeImage())
        let trimmed = try #require(LAAStaffRefreshFrame.trimmed(image))
        #expect(trimmed.width == 32)
        #expect(trimmed.height == 32)
    }

    @MainActor
    @Test func webFloorRemainsConstantAtNativeRestingLineAcrossPullAndReduceMotion() {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        model.touched(true)
        model.pulled(30)
        let pullStill = model.pose(at: Date(), still: true)
        model.pulled(140)
        let deepPullStill = model.pose(at: Date(), still: true)
        // Constant floor (62 + 56 = 118 pt): never drifts during pull or jumps on release.
        #expect(pullStill.bottom == 62 + LAAStaffRefreshMotion.webFloorOffset)
        #expect(deepPullStill.bottom == 62 + LAAStaffRefreshMotion.webFloorOffset)
    }

    @MainActor
    @Test func modelRunsActionOnceAndReturnsToIdle() async {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 59
        model.touched(true)
        model.pulled(30)
        #expect(model.phase == .pulling)
        model.touched(false)
        var runs = 0
        await model.run { runs += 1 }
        #expect(runs == 1)
        try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.exit + 0.1))
        #expect(model.phase == .idle)

        // Short pull let go without committing returns cleanly to idle without firing.
        model.touched(true)
        model.pulled(20)
        model.touched(false)
        #expect(model.phase == .pulling)
        model.pulled(0)
        #expect(model.phase == .idle)
        #expect(runs == 1)
    }

    @MainActor
    @Test func manualPullThresholdGatesWebViewRefresh() async {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 59
        var runs = 0
        // Below threshold: cancels back to idle.
        model.touched(true)
        model.pulled(40, manualThresholdCue: true)
        let firedShort = model.commitManualPullIfReady { runs += 1 }
        #expect(firedShort == false)
        #expect(model.phase == .idle)
        #expect(runs == 0)

        // Past threshold: commits and runs once, then finishes leaving back to idle.
        model.touched(true)
        model.pulled(LAAStaffRefreshMotion.pullThreshold + 12, manualThresholdCue: true)
        let firedLong = model.commitManualPullIfReady { runs += 1 }
        #expect(firedLong == true)
        let deadline = Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + LAAStaffRefreshMotion.exit + 2.0)
        while model.phase != .idle, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(runs == 1)
        #expect(model.phase == .idle)
    }

    @Test @MainActor
    func heldPullWaitsForReleaseBeforeCountingShortestStay() async throws {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        model.touched(true)
        model.pulled(90)

        let runTask = Task { @MainActor in
            await model.run {
                // Fast local reload finishes while finger is still held down.
            }
        }
        // Hold finger down past shortestStay (1.3s > 1.15s); mascot must remain hanging (.pulling), not leave mid-air.
        try? await Task.sleep(for: .milliseconds(1300))
        #expect(model.phase == .pulling)

        // Release finger: mascot drops and must stay .working for the full shortestStay after release.
        let releasedAt = Date()
        model.touched(false)
        try? await Task.sleep(for: .milliseconds(450))
        if case .working = model.phase {
            // Reached the floor after the 0.27s fall.
            let settledPose = model.pose(at: Date(), still: false)
            #expect(settledPose.bottom > 105)
        } else {
            Issue.record("Expected .working phase 0.45s after release, got \(model.phase)")
        }
        // Measure first transition into .leaving separately from crouch/exit tail.
        var leftAt: Date?
        let leaveDeadline = Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + 1.5)
        while Date() < leaveDeadline {
            if case .leaving = model.phase {
                leftAt = Date()
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let firstLeaving = try #require(leftAt)
        #expect(firstLeaving.timeIntervalSince(releasedAt) >= LAAStaffRefreshMotion.shortestStay - 0.03)
        await runTask.value
        let idleDeadline = Date().addingTimeInterval(LAAStaffRefreshMotion.exit + 1.0)
        while model.phase != .idle, Date() < idleDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.phase == .idle)
    }

    @MainActor
    @Test func reverseDragCancelPullResetsTouchSoSubsequentVoiceOverRefreshDoesNotStrand() async {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        var runs = 0

        // Below-threshold drag reversed back to 0: cancelPull must reset touching as well as phase.
        model.touched(true)
        model.pulled(30, manualThresholdCue: true)
        #expect(model.phase == .pulling)
        model.cancelPull()
        #expect(model.phase == .idle)
        #expect(runs == 0)

        // Above-threshold drag reversed back to 0 before lift: zero reloads and clean reset.
        model.touched(true)
        model.pulled(LAAStaffRefreshMotion.pullThreshold + 16, manualThresholdCue: true)
        model.cancelPull()
        #expect(model.phase == .idle)
        #expect(runs == 0)

        // Subsequent VoiceOver Refresh action (no finger touch) must complete .working -> .leaving -> .idle without stranding.
        let startedAt = Date()
        await model.run { runs += 1 }
        #expect(runs == 1)
        let deadline = Date().addingTimeInterval(LAAStaffRefreshMotion.exit + 1.0)
        while model.phase != .idle, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.phase == .idle)
        #expect(Date().timeIntervalSince(startedAt) < LAAStaffRefreshMotion.shortestStay + LAAStaffRefreshMotion.exit + 1.5)
    }
}
