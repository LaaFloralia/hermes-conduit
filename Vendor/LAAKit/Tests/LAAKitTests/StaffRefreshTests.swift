import CoreGraphics
import SwiftUI
import Testing
@testable import LAAKit
#if os(iOS) && !targetEnvironment(macCatalyst)
import UIKit
#endif

@MainActor
private final class RefreshTestRecorder {
    var actionCount = 0
    var finishedCount = 0
    var finishedAt: Date?
    var actionStarted = false
    var actionFinished = false
    var run2ActionRan = false
    var run2FinishedAt: Date?
}

/// A one-shot async gate that deliberately ignores task cancellation, used to hold a slow
/// `action()` open while a teardown and retry happen.
@MainActor
private final class RefreshTestGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if opened {
                continuation.resume()
            } else {
                self.continuation = continuation
            }
        }
    }

    func open() {
        opened = true
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume()
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
/// Hostless `UIRefreshControl` that tracks begin/end calls and simulates `isRefreshing` without a
/// window. UIKit ignores `beginRefreshing()` offscreen and cannot dispatch `sendActions(for:)`
/// when `UIApp == nil`, so tests inject this factory and invoke `handleRefresh(_:)` directly.
@MainActor
private final class HostlessRefreshControl: UIRefreshControl {
    var beginCount = 0
    var endCount = 0
    private var simulatedRefreshing = false

    override var isRefreshing: Bool { simulatedRefreshing }

    override func beginRefreshing() {
        beginCount += 1
        simulatedRefreshing = true
    }

    override func endRefreshing() {
        endCount += 1
        simulatedRefreshing = false
    }
}
#endif

private final class FakeRefreshControl {}

@MainActor
private final class FakeScroll: LAAStaffRefreshScrollBinding {
    typealias Control = FakeRefreshControl
    var installedRefreshControl: FakeRefreshControl?
    var alwaysBounceVertical: Bool

    init(control: FakeRefreshControl? = nil, bounce: Bool = true) {
        installedRefreshControl = control
        alwaysBounceVertical = bounce
    }
}

struct StaffRefreshTests {
    private func pose(_ phase: LAAStaffRefreshPhase, _ elapsed: Double,
                      pull: CGFloat = 60, still: Bool = false) -> LAAStaffRefreshPose {
        LAAStaffRefreshMotion.pose(phase, elapsed: elapsed, clock: 0, pull: pull,
                                   island: 51, floor: 170, still: still)
    }

    @MainActor
    private func waitForLeaving(_ model: LAAStaffRefreshModel, deadline: Date) async -> Date? {
        while Date() < deadline {
            if case .leaving = model.phase { return Date() }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    @MainActor
    private func waitForIdle(_ model: LAAStaffRefreshModel, deadline: Date) async {
        while model.phase != .idle, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Polls briefly for an asynchronous condition (e.g. the unstructured run task starting).
    @MainActor
    private func waitForCondition(timeout: TimeInterval = 0.25,
                                  _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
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

    // MARK: - Runner isolation, dwell guarantee, and double-firing guards

    @MainActor
    @Test func heldPullSurvivesParentCancellationAndMidRefreshUpdates() async throws {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        let runner = LAAStaffRefreshRunner(model: model)
        let recorder = RefreshTestRecorder()

        model.touched(true)
        model.pulled(190)
        #expect(model.phase == .pulling)

        let outer = Task { @MainActor in
            runner.trigger(isTouching: true, action: {
                recorder.actionCount += 1
                recorder.actionStarted = true
                try? await Task.sleep(for: .milliseconds(120))
                recorder.actionFinished = true
            }, onFinished: {
                recorder.finishedCount += 1
                recorder.finishedAt = Date()
            })
            try? await Task.sleep(for: .seconds(10))
        }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(runner.isRunning)
        outer.cancel()

        // Simulated mid-refresh state updates (SwiftUI re-evaluation) while the finger stays down.
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(100))
            model.pulled(190)
            model.touched(true)
        }
        try? await Task.sleep(for: .milliseconds(900))
        #expect(model.phase == .pulling)
        #expect(recorder.actionCount == 1)
        #expect(recorder.actionFinished)
        #expect(recorder.finishedCount == 0)

        let releasedAt = Date()
        model.touched(false)
        try? await Task.sleep(for: .milliseconds(450))
        if case .working = model.phase {} else {
            Issue.record("Expected .working 0.45s after release, got \(model.phase)")
        }
        #expect(recorder.finishedCount == 0)

        let leftAt = try #require(await waitForLeaving(model, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + 1.5)))
        #expect(leftAt.timeIntervalSince(releasedAt) >= LAAStaffRefreshMotion.shortestStay - 0.05)

        let endDeadline = Date().addingTimeInterval(1.0)
        while recorder.finishedCount == 0, Date() < endDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let finishedAt = try #require(recorder.finishedAt)
        #expect(finishedAt.timeIntervalSince(leftAt) >= 0)

        await waitForIdle(model, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.exit + 1.0))
        #expect(model.phase == .idle)
        #expect(!runner.isRunning)
    }

    @MainActor
    @Test func quickPullDwellsFullShortestStayAfterRelease() async throws {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        let runner = LAAStaffRefreshRunner(model: model)
        let recorder = RefreshTestRecorder()

        model.touched(true)
        model.pulled(190)
        let started = runner.trigger(isTouching: true, action: {
            recorder.actionCount += 1
        }, onFinished: {
            recorder.finishedCount += 1
            recorder.finishedAt = Date()
        })
        #expect(started)
        try? await Task.sleep(for: .milliseconds(80))
        let releasedAt = Date()
        model.touched(false)

        try? await Task.sleep(for: .milliseconds(900))
        if case .working = model.phase {} else {
            Issue.record("Expected .working 0.9s after release, got \(model.phase)")
        }
        #expect(recorder.finishedCount == 0)

        let leftAt = try #require(await waitForLeaving(model, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + 1.5)))
        #expect(leftAt.timeIntervalSince(releasedAt) >= LAAStaffRefreshMotion.shortestStay - 0.05)

        let endDeadline = Date().addingTimeInterval(1.0)
        while recorder.finishedCount == 0, Date() < endDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let finishedAt = try #require(recorder.finishedAt)
        #expect(finishedAt.timeIntervalSince(leftAt) >= 0)

        await waitForIdle(model, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.exit + 1.0))
        #expect(model.phase == .idle)
        #expect(!runner.isRunning)
    }

    @MainActor
    @Test func teardownDuringSlowActionAndImmediateRetryIsolatesStaleRun() async throws {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        let runner = LAAStaffRefreshRunner(model: model)
        let recorder = RefreshTestRecorder()
        let gate = RefreshTestGate()

        model.touched(true)
        model.pulled(190)
        let first = runner.trigger(isTouching: true, action: {
            recorder.actionCount += 1
            await gate.wait()
            recorder.actionFinished = true
        }, onFinished: {
            recorder.finishedCount += 1
        })
        #expect(first)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(runner.isRunning)

        // View dismissal while Run #1's action is still running and ignoring cancellation.
        runner.teardown()
        #expect(!runner.isRunning)
        #expect(model.phase == .idle)
        #expect(!model.isRefreshing)
        #expect(recorder.finishedCount == 1)

        // Immediate retry (Run #2).
        model.touched(true)
        model.pulled(190)
        let second = runner.trigger(isTouching: true, action: {
            recorder.actionCount += 1
            recorder.run2ActionRan = true
        }, onFinished: {
            recorder.finishedCount += 1
            recorder.run2FinishedAt = Date()
        })
        #expect(second)
        #expect(runner.isRunning)
        #expect(model.phase == .pulling)
        let run2ReleasedAt = Date()
        model.touched(false)

        // Let stale Run #1's action complete now.
        await gate.open()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(runner.isRunning)
        #expect(model.isRefreshing)
        #expect(recorder.finishedCount == 1)
        #expect(recorder.run2ActionRan)
        #expect(recorder.actionCount == 2)

        let leftAt = try #require(await waitForLeaving(model, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + 1.5)))
        #expect(leftAt.timeIntervalSince(run2ReleasedAt) >= LAAStaffRefreshMotion.shortestStay - 0.05)

        let endDeadline = Date().addingTimeInterval(1.0)
        while recorder.finishedCount < 2, Date() < endDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(recorder.finishedCount == 2)
        let run2FinishedAt = try #require(recorder.run2FinishedAt)
        #expect(run2FinishedAt.timeIntervalSince(leftAt) >= 0)

        await waitForIdle(model, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.exit + 1.0))
        #expect(model.phase == .idle)
        #expect(!runner.isRunning)
    }

    @MainActor
    @Test func staleRunAfterTeardownWithoutRetryLeavesIdleAndDoesNotRefireOnFinished() async throws {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        let runner = LAAStaffRefreshRunner(model: model)
        let recorder = RefreshTestRecorder()
        let gate = RefreshTestGate()

        model.touched(true)
        model.pulled(190)
        let started = runner.trigger(isTouching: true, action: {
            recorder.actionCount += 1
            await gate.wait()
        }, onFinished: {
            recorder.finishedCount += 1
        })
        #expect(started)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(runner.isRunning)

        runner.teardown()
        #expect(recorder.finishedCount == 1)
        #expect(model.phase == .idle)
        #expect(!model.isRefreshing)
        #expect(!runner.isRunning)

        await gate.open()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(model.phase == .idle)
        #expect(!model.isRefreshing)
        #expect(recorder.finishedCount == 1)
        #expect(!runner.isRunning)
    }

    @MainActor
    @Test func duplicateTriggerAndConcurrentRunFireActionOnce() async throws {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        let runner = LAAStaffRefreshRunner(model: model)
        let recorder = RefreshTestRecorder()

        model.touched(true)
        model.pulled(190)
        let first = runner.trigger(isTouching: true, action: {
            recorder.actionCount += 1
            try? await Task.sleep(for: .milliseconds(200))
        }, onFinished: {
            recorder.finishedCount += 1
        })
        let second = runner.trigger(isTouching: true, action: {
            recorder.actionCount += 1
        }, onFinished: {
            recorder.finishedCount += 1
        })
        #expect(first)
        #expect(!second)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(recorder.actionCount == 1)
        #expect(recorder.finishedCount == 0)
        #expect(runner.isRunning)

        let releasedAt = Date()
        model.touched(false)
        let leftAt = try #require(await waitForLeaving(model, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + 1.5)))
        #expect(leftAt.timeIntervalSince(releasedAt) >= LAAStaffRefreshMotion.shortestStay - 0.05)
        #expect(recorder.actionCount == 1)

        let endDeadline = Date().addingTimeInterval(1.0)
        while recorder.finishedCount == 0, Date() < endDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(recorder.finishedCount == 1)
        await waitForIdle(model, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.exit + 1.0))
        #expect(model.phase == .idle)
        #expect(!runner.isRunning)

        // Concurrent model.run calls execute action strictly once.
        let model2 = LAAStaffRefreshModel()
        model2.windowSafeTopOverride = 62
        let recorder2 = RefreshTestRecorder()
        let t1 = Task { @MainActor in
            await model2.run {
                recorder2.actionCount += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let t2 = Task { @MainActor in
            await model2.run {
                recorder2.actionCount += 1
            }
        }
        await t1.value
        await t2.value
        #expect(recorder2.actionCount == 1)
        await waitForIdle(model2, deadline: Date().addingTimeInterval(LAAStaffRefreshMotion.exit + 1.0))
        #expect(model2.phase == .idle)
    }

    @MainActor
    @Test func commitInsetStepDoesNotBouncePullingMascot() async {
        let model = LAAStaffRefreshModel()
        model.windowSafeTopOverride = 62
        let runner = LAAStaffRefreshRunner(model: model)
        model.touched(true)
        let pull = model.pulled(contentOffsetY: -158, contentInsetTop: 62)
        #expect(pull == 96)
        #expect(model.phase == .pulling)
        let poseBefore = model.pose(at: Date(), still: false).bottom

        // Trigger via runner: even synchronously BEFORE the unstructured Task starts `model.run()`,
        // a `+60 pt` inset jump from `UIRefreshControl.beginRefreshing()` must not collapse `pull`.
        let triggered = runner.trigger(isTouching: true, action: {})
        #expect(triggered)
        let syncEffective = model.pulled(contentOffsetY: -160, contentInsetTop: 122)
        #expect(syncEffective == 98)
        let poseSync = model.pose(at: Date(), still: false).bottom
        #expect(poseSync >= poseBefore - 0.01)
        #expect(abs(poseSync - poseBefore) < 1.0)

        let started = await waitForCondition { model.isRefreshing }
        #expect(started)

        // Continued pull while refreshing with `+60 pt` inset stays monotonically smooth.
        let effective = model.pulled(contentOffsetY: -162, contentInsetTop: 122)
        #expect(effective == 100)
        let poseAfter = model.pose(at: Date(), still: false).bottom
        #expect(poseAfter >= poseSync - 0.01)
        #expect(abs(poseAfter - poseBefore) < 1.0)

        model.touched(false)
        let done = await waitForCondition(timeout: LAAStaffRefreshMotion.shortestStay + LAAStaffRefreshMotion.exit + 2.0) {
            !runner.isRunning && model.phase == .idle
        }
        #expect(done)
    }

    // MARK: - Scroll control attachment & restoration

    @MainActor
    @Test func binderRestoresPreExistingControlAndBounce() {
        let existing = FakeRefreshControl()
        let scroll = FakeScroll(control: existing, bounce: false)
        let binder = LAAStaffRefreshControlBinder<FakeScroll>()
        let installed = FakeRefreshControl()

        binder.attach(installed, to: scroll)
        #expect(scroll.installedRefreshControl === installed)
        #expect(scroll.alwaysBounceVertical == true)

        binder.detach()
        #expect(scroll.installedRefreshControl === existing)
        #expect(scroll.alwaysBounceVertical == false)
    }

    @MainActor
    @Test func binderSwitchingScrollRestoresFirstScroll() {
        let existing1 = FakeRefreshControl()
        let scroll1 = FakeScroll(control: existing1, bounce: false)
        let existing2 = FakeRefreshControl()
        let scroll2 = FakeScroll(control: existing2, bounce: false)
        let binder = LAAStaffRefreshControlBinder<FakeScroll>()

        let installed1 = FakeRefreshControl()
        binder.attach(installed1, to: scroll1)
        #expect(scroll1.installedRefreshControl === installed1)
        #expect(scroll1.alwaysBounceVertical == true)

        let installed2 = FakeRefreshControl()
        binder.attach(installed2, to: scroll2)
        #expect(scroll1.installedRefreshControl === existing1)
        #expect(scroll1.alwaysBounceVertical == false)
        #expect(scroll2.installedRefreshControl === installed2)
        #expect(scroll2.alwaysBounceVertical == true)

        binder.detach()
        #expect(scroll2.installedRefreshControl === existing2)
        #expect(scroll2.alwaysBounceVertical == false)
    }

    @MainActor
    @Test func binderDoesNotClobberExternallyReplacedControl() {
        let scroll = FakeScroll(control: nil, bounce: false)
        let binder = LAAStaffRefreshControlBinder<FakeScroll>()
        let installed = FakeRefreshControl()
        binder.attach(installed, to: scroll)
        #expect(scroll.installedRefreshControl === installed)

        let external = FakeRefreshControl()
        scroll.installedRefreshControl = external
        binder.detach()
        #expect(scroll.installedRefreshControl === external)
        #expect(scroll.alwaysBounceVertical == false)
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    @MainActor
    @Test func realScrollViewRestoresPreExistingRefreshControlAndBounce() {
        let scroll = UIScrollView()
        let existing = UIRefreshControl()
        scroll.refreshControl = existing
        scroll.alwaysBounceVertical = false

        let runner = LAAStaffRefreshRunner()
        let bridge = LAAStaffRefreshBridge.BridgeView(runner: runner, action: {})
        bridge.attach(to: scroll)
        #expect(scroll.refreshControl !== existing)
        #expect(scroll.refreshControl != nil)
        #expect(scroll.alwaysBounceVertical == true)

        bridge.detach()
        #expect(scroll.refreshControl === existing)
        #expect(scroll.alwaysBounceVertical == false)
    }

    @MainActor
    @Test func realRefreshControlRedundantValueChangedDoesNotDoubleFire() async throws {
        let scroll = UIScrollView()
        let runner = LAAStaffRefreshRunner()
        let recorder = RefreshTestRecorder()
        let gate = RefreshTestGate()
        let bridge = LAAStaffRefreshBridge.BridgeView(runner: runner, action: {
            recorder.actionCount += 1
            await gate.wait()
        }, controlFactory: { HostlessRefreshControl() })
        bridge.attach(to: scroll)
        let control = try #require(scroll.refreshControl as? HostlessRefreshControl)
        #expect(control.actions(forTarget: bridge, forControlEvent: .valueChanged)?.contains("handleRefresh:") == true)
        control.beginRefreshing()
        bridge.handleRefresh(control)
        #expect(runner.isRunning)
        let started = await waitForCondition { recorder.actionCount == 1 && runner.model.isRefreshing }
        #expect(started)
        #expect(recorder.actionCount == 1)
        #expect(control.isRefreshing)

        // Redundant valueChanged while active must not end the control or re-fire.
        bridge.handleRefresh(control)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(recorder.actionCount == 1)
        #expect(runner.isRunning)
        #expect(control.isRefreshing)

        await gate.open()
        let deadline = Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + LAAStaffRefreshMotion.exit + 2.0)
        while runner.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(!runner.isRunning)
        #expect(recorder.actionCount == 1)
        #expect(!control.isRefreshing)
        #expect(control.beginCount == 1)
        #expect(control.endCount == 1)
        bridge.detach()
    }

    @MainActor
    @Test func refreshControlClearedBySystemIsReattachedAndExternalControlIsNotClobbered() throws {
        let scroll = UIScrollView()
        let runner = LAAStaffRefreshRunner()
        let bridge = LAAStaffRefreshBridge.BridgeView(runner: runner, action: {})
        bridge.attach(to: scroll)
        let control = try #require(scroll.refreshControl)

        // SwiftUI/UIKit clearing our control must re-attach it immediately.
        scroll.refreshControl = nil
        #expect(scroll.refreshControl === control)

        // An external control that replaced ours is left alone.
        let external = UIRefreshControl()
        scroll.refreshControl = external
        #expect(scroll.refreshControl === external)
        #expect(scroll.refreshControl !== control)

        bridge.detach()
    }

    @MainActor
    @Test func pullBackstopStartsRefreshOnceHoldsUntilReleaseAndDwells() async throws {
        let scroll = UIScrollView()
        let runner = LAAStaffRefreshRunner()
        let recorder = RefreshTestRecorder()
        let bridge = LAAStaffRefreshBridge.BridgeView(runner: runner, action: {
            recorder.actionCount += 1
        }, controlFactory: { HostlessRefreshControl() })
        bridge.attach(to: scroll)
        let control = try #require(scroll.refreshControl as? HostlessRefreshControl)
        #expect(control.actions(forTarget: bridge, forControlEvent: .valueChanged)?.contains("handleRefresh:") == true)

        // Short pulls below the trigger threshold do nothing.
        bridge.handlePullObserved(LAAStaffRefreshMotion.nativePullTriggerThreshold - 5, touching: true)
        #expect(!runner.isRunning)
        #expect(!control.isRefreshing)
        #expect(control.beginCount == 0)
        #expect(runner.model.phase == .idle)

        // A pull past the threshold without `.valueChanged` starts the refresh once.
        let started = Date()
        bridge.handlePullObserved(LAAStaffRefreshMotion.nativePullTriggerThreshold + 5, touching: true)
        #expect(runner.isRunning)
        #expect(control.isRefreshing)
        #expect(control.beginCount == 1)
        let enteredPulling = await waitForCondition { runner.model.phase == .pulling && recorder.actionCount == 1 }
        #expect(enteredPulling)
        #expect(runner.model.phase == .pulling)

        // A second observation while already running must not double-fire.
        bridge.handlePullObserved(LAAStaffRefreshMotion.nativePullTriggerThreshold + 20, touching: true)
        #expect(recorder.actionCount == 1)
        #expect(control.beginCount == 1)

        // The figure stays hanging while the finger is down.
        try? await Task.sleep(for: .milliseconds(120))
        #expect(runner.model.phase == .pulling)
        #expect(recorder.actionCount == 1)

        // Release: the scroll phase ends the touch; the figure falls, dwells, then ends the control.
        bridge.handlePullObserved(0, touching: false)
        runner.model.touched(false)
        let deadline = Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + LAAStaffRefreshMotion.exit + 2.0)
        while runner.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(!runner.isRunning)
        #expect(recorder.actionCount == 1)
        #expect(!control.isRefreshing)
        #expect(control.endCount == 1)
        #expect(Date().timeIntervalSince(started) >= LAAStaffRefreshMotion.shortestStay)
        await waitForIdle(runner.model, deadline: Date().addingTimeInterval(2.0))
        #expect(runner.model.phase == .idle)
        bridge.detach()
    }

    @MainActor
    @Test func pullBackstopDoesNotDoubleFireAfterValueChanged() async throws {
        let scroll = UIScrollView()
        let runner = LAAStaffRefreshRunner()
        let recorder = RefreshTestRecorder()
        let gate = RefreshTestGate()
        let bridge = LAAStaffRefreshBridge.BridgeView(runner: runner, action: {
            recorder.actionCount += 1
            await gate.wait()
        }, controlFactory: { HostlessRefreshControl() })
        bridge.attach(to: scroll)
        let control = try #require(scroll.refreshControl as? HostlessRefreshControl)
        #expect(control.actions(forTarget: bridge, forControlEvent: .valueChanged)?.contains("handleRefresh:") == true)
        control.beginRefreshing()
        bridge.handleRefresh(control)
        #expect(runner.isRunning)
        let started = await waitForCondition { recorder.actionCount == 1 && runner.model.isRefreshing }
        #expect(started)

        bridge.handlePullObserved(LAAStaffRefreshMotion.nativePullTriggerThreshold + 10, touching: true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(recorder.actionCount == 1)
        #expect(runner.isRunning)
        #expect(control.beginCount == 1)

        await gate.open()
        runner.model.touched(false)
        let deadline = Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + LAAStaffRefreshMotion.exit + 2.0)
        while runner.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(!runner.isRunning)
        #expect(recorder.actionCount == 1)
        #expect(!control.isRefreshing)
        #expect(control.endCount == 1)
        bridge.detach()
    }

    @MainActor
    @Test func sub130ptPullTriggersNativeRefreshAndShortPeekDoesNot() async throws {
        let scroll = UIScrollView()
        let runner = LAAStaffRefreshRunner()
        let recorder = RefreshTestRecorder()
        let bridge = LAAStaffRefreshBridge.BridgeView(runner: runner, action: {
            recorder.actionCount += 1
        }, controlFactory: { HostlessRefreshControl() })
        bridge.attach(to: scroll)
        let control = try #require(scroll.refreshControl as? HostlessRefreshControl)

        // A 60 pt short peek must not start a refresh.
        bridge.handlePullObserved(60, touching: true)
        #expect(!runner.isRunning)
        #expect(!control.isRefreshing)
        #expect(control.beginCount == 0)
        #expect(runner.model.phase == .idle)

        // A 105 pt drag (< 130 pt) starts the refresh once.
        let started = Date()
        bridge.handlePullObserved(105, touching: true)
        #expect(runner.isRunning)
        #expect(control.isRefreshing)
        #expect(control.beginCount == 1)
        let enteredPulling = await waitForCondition { runner.model.phase == .pulling && recorder.actionCount == 1 }
        #expect(enteredPulling)

        // Holds until release.
        try? await Task.sleep(for: .milliseconds(120))
        #expect(runner.model.phase == .pulling)
        #expect(recorder.actionCount == 1)

        runner.model.touched(false)
        let deadline = Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + LAAStaffRefreshMotion.exit + 2.0)
        while runner.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(!runner.isRunning)
        #expect(recorder.actionCount == 1)
        #expect(!control.isRefreshing)
        #expect(control.endCount == 1)
        #expect(Date().timeIntervalSince(started) >= LAAStaffRefreshMotion.shortestStay)
        await waitForIdle(runner.model, deadline: Date().addingTimeInterval(2.0))
        #expect(runner.model.phase == .idle)
        bridge.detach()
    }
    #endif
}
