#if LAA_BUILD
import Combine
import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

@MainActor
private final class FakeRecoveryVoiceHost {
    let changed = PassthroughSubject<Void, Never>()
    var voiceStatus = LAAEmployeeVoiceStatus(phase: .connecting)
    var readinessQueue: [LAAEmployeeVoiceReadiness] = [.notNeeded]
    var readinessChecks = 0
    var openCount = 0
    var openResult: LAAEmployeeVoiceOpenResult?
    var endCount = 0
    var clearPreparedCount = 0
    var isLocalLivePresented = true
    var canBeginRestartHandoff = true
    var beginRestartHandoffCount = 0
    var endRestartHandoffCount = 0
    var restartCount = 0
    var onRestart: (() -> Bool)?
    var noteVoiceStartFailedCount = 0
    var currentTime: TimeInterval = 0
    var sleepCalls: [TimeInterval] = []
    var holdSleep = false
    var pendingSleep: CheckedContinuation<Void, Error>?
    var localLiveFailureSink: ((LAACallFailureCause) -> Void)?

    func makeHost() -> LAAEmployeeVoiceHost {
        LAAEmployeeVoiceHost(
            unavailable: { nil },
            consent: { _ in nil },
            grant: { _ in },
            open: { context in
                self.openCount += 1
                if let openResult = self.openResult { return openResult }
                return .opened(context)
            },
            adopt: { false },
            status: { self.voiceStatus },
            observe: { changed in [self.changed.sink { _ in changed() }] },
            beginClassicListening: {},
            mute: { _ in },
            speaker: { _ in },
            end: {
                self.endCount += 1
                if let pending = self.pendingSleep {
                    self.pendingSleep = nil
                    pending.resume(throwing: CancellationError())
                }
            },
            prepareOpen: { _ in nil },
            clearPreparedOpen: { self.clearPreparedCount += 1 },
            checkLocalReadiness: { _ in
                self.readinessChecks += 1
                if self.readinessQueue.count > 1 {
                    return self.readinessQueue.removeFirst()
                }
                return self.readinessQueue.first ?? .notNeeded
            },
            observeLocalLiveFailure: { handler in
                self.localLiveFailureSink = handler
                return AnyCancellable { [weak self] in self?.localLiveFailureSink = nil }
            },
            isLocalLivePresented: { self.isLocalLivePresented },
            beginRestartHandoff: {
                self.beginRestartHandoffCount += 1
                return self.canBeginRestartHandoff
            },
            endRestartHandoff: { self.endRestartHandoffCount += 1 },
            restartLocalLive: {
                self.restartCount += 1
                return self.onRestart?() ?? true
            },
            noteVoiceStartFailed: { self.noteVoiceStartFailedCount += 1 },
            now: { self.currentTime },
            sleep: { seconds in
                self.sleepCalls.append(seconds)
                if self.holdSleep {
                    try await withTaskCancellationHandler {
                        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                            if Task.isCancelled {
                                cont.resume(throwing: CancellationError())
                            } else {
                                self.pendingSleep = cont
                            }
                        }
                    } onCancel: {
                        Task { @MainActor in
                            if let pending = self.pendingSleep {
                                self.pendingSleep = nil
                                pending.resume(throwing: CancellationError())
                            }
                        }
                    }
                } else {
                    self.currentTime += seconds
                    await Task.yield()
                }
            }
        )
    }
}

@MainActor
private final class FakeRetryControl: LAAEmployeeCallControlling {
    var unavailableReason: String?
    var onUpdate: ((LAAEmployeeCallSnapshot) -> Void)?
    var consentMode: LiveVoiceModeName?
    var consentChecks = 0
    var startedContexts: [LAAEmployeeCallContext] = []
    var endCount = 0
    var emitOldEndedOnEnd = true
    var activeContext: LAAEmployeeCallContext?

    func requiredConsent(for context: LAAEmployeeCallContext) -> LiveVoiceModeName? {
        consentChecks += 1
        return consentMode
    }

    func grantConsent(_ mode: LiveVoiceModeName) {
        if mode == consentMode { consentMode = nil }
    }

    func start(_ context: LAAEmployeeCallContext) {
        activeContext = context
        startedContexts.append(context)
    }

    func setMuted(_ muted: Bool) {}
    func setSpeaker(_ speaker: Bool) {}

    func end() {
        endCount += 1
        if emitOldEndedOnEnd, let old = activeContext {
            activeContext = nil
            onUpdate?(LAAEmployeeCallSnapshot(context: old, phase: .ended))
        }
    }

    func publish(_ snapshot: LAAEmployeeCallSnapshot) {
        onUpdate?(snapshot)
    }
}

@MainActor
final class LAAEmployeeCallRecoveryTests: XCTestCase {

    // MARK: - B. Readiness Wait

    func testReadinessWaitPollsTransientUnavailableThenConnects() async throws {
        let fake = FakeRecoveryVoiceHost()
        fake.readinessQueue = [
            .notReady(.serviceStarting),
            .notReady(.serviceStarting),
            .ready,
        ]
        fake.voiceStatus = LAAEmployeeVoiceStatus(phase: .connected)
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }

        let context = LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat-1")
        control.start(context)
        try await waitUntil { snapshots.last?.phase == .connected }

        XCTAssertEqual(fake.readinessChecks, 3)
        XCTAssertEqual(fake.openCount, 1)
        XCTAssertTrue(snapshots.contains {
            $0.phase == .connecting && $0.voiceNote == LAACallRecoveryPolicy.defaultConnectingNote
        })
        XCTAssertNil(snapshots.last?.failure)
    }

    func testReadinessWaitTimesOutAfter35sWithRetryableServiceStartingFailure() async throws {
        let fake = FakeRecoveryVoiceHost()
        fake.readinessQueue = [.notReady(.serviceStarting)]
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }

        control.start(LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat-1"))
        try await waitUntil {
            if case .failed? = snapshots.last?.phase { return true }
            return false
        }

        XCTAssertEqual(fake.openCount, 0)
        XCTAssertEqual(fake.clearPreparedCount, 1)
        XCTAssertGreaterThanOrEqual(fake.currentTime, LAACallRecoveryPolicy.defaultStartupBudget)
        XCTAssertEqual(snapshots.last?.failure, .serviceStarting)
        XCTAssertEqual(snapshots.last?.phase, .failed(LAACallFailureCause.serviceStarting.message))
        XCTAssertEqual(snapshots.last?.failure?.retryable, true)
    }

    func testReadinessWaitFailsImmediatelyOnPluginMissingOrNonTransientCause() async throws {
        let fake = FakeRecoveryVoiceHost()
        fake.readinessQueue = [.notReady(.noEngine)]
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }

        control.start(LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat-1"))
        try await waitUntil {
            if case .failed? = snapshots.last?.phase { return true }
            return false
        }

        XCTAssertEqual(fake.readinessChecks, 1)
        XCTAssertTrue(fake.sleepCalls.isEmpty)
        XCTAssertEqual(fake.openCount, 0)
        XCTAssertEqual(snapshots.last?.failure, .noEngine)
        XCTAssertEqual(snapshots.last?.failure?.retryable, false)
    }

    func testEndCancelsReadinessWaitWithoutOpening() async throws {
        let fake = FakeRecoveryVoiceHost()
        fake.readinessQueue = [.notReady(.serviceStarting)]
        fake.holdSleep = true
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }

        control.start(LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat-1"))
        try await waitUntil { fake.pendingSleep != nil }

        control.end()
        XCTAssertEqual(fake.openCount, 0)
        XCTAssertEqual(fake.endCount, 1)
        XCTAssertEqual(snapshots.last?.phase, .ended)
    }

    func testNonLocalPlanNotDelayedByLocalReadiness() async throws {
        let fake = FakeRecoveryVoiceHost()
        fake.readinessQueue = [.notNeeded]
        fake.voiceStatus = LAAEmployeeVoiceStatus(phase: .connected)
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }

        control.start(LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat-1"))
        try await waitUntil { snapshots.last?.phase == .connected }

        XCTAssertTrue(fake.sleepCalls.isEmpty)
        XCTAssertEqual(fake.openCount, 1)
    }

    // MARK: - C. Unscheduled Idle Grace

    func testUnscheduledIdleWithin2sReportsConnectingThenFailsAfterGrace() async throws {
        let fake = FakeRecoveryVoiceHost()
        fake.voiceStatus = LAAEmployeeVoiceStatus(
            phase: .failed(LAACallFailureCause.unknown.message),
            failure: .unknown,
            isUnscheduledIdle: true
        )
        fake.holdSleep = true
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }

        control.start(LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat-1"))
        try await waitUntil { snapshots.last?.phase == .connecting && fake.pendingSleep != nil }

        // Advance past the 2 s open grace window and resume the grace timer.
        fake.currentTime += 2.1
        fake.isLocalLivePresented = false
        let pending = fake.pendingSleep
        fake.pendingSleep = nil
        pending?.resume()

        try await waitUntil {
            if case .failed? = snapshots.last?.phase { return true }
            return false
        }
        XCTAssertEqual(snapshots.last?.failure, .unknown)
    }

    // MARK: - D. One Automatic In-Place Restart

    func testAutoRestartRecoversOnceOnTransientLocalLiveFailure() async throws {
        let fake = FakeRecoveryVoiceHost()
        fake.readinessQueue = [.ready, .notReady(.serviceStarting), .ready]
        fake.voiceStatus = LAAEmployeeVoiceStatus(phase: .connecting)
        fake.onRestart = {
            fake.voiceStatus = LAAEmployeeVoiceStatus(phase: .connected)
            return true
        }
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }

        control.start(LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat-1"))
        try await waitUntil { snapshots.last?.phase == .connecting }

        // Controller fails transiently within startup budget -> auto-restart kicks in.
        fake.voiceStatus = LAAEmployeeVoiceStatus(
            phase: .failed(LAACallFailureCause.serviceStarting.message),
            failure: .serviceStarting
        )
        fake.localLiveFailureSink?(.serviceStarting)

        try await waitUntil { snapshots.last?.phase == .connected }
        XCTAssertEqual(fake.beginRestartHandoffCount, 1)
        XCTAssertEqual(fake.restartCount, 1)
        XCTAssertTrue(snapshots.contains {
            $0.phase == .reconnecting && $0.voiceNote == LAACallRecoveryPolicy.defaultConnectingNote
        })
        XCTAssertFalse(snapshots.contains {
            if case .failed = $0.phase { return true }
            return false
        })

        // A second transient failure does NOT auto-restart again (autoRestartLimit == 1).
        fake.voiceStatus = LAAEmployeeVoiceStatus(
            phase: .failed(LAACallFailureCause.serviceStarting.message),
            failure: .serviceStarting
        )
        fake.changed.send()
        try await waitUntil {
            if case .failed? = snapshots.last?.phase { return true }
            return false
        }
        XCTAssertEqual(fake.restartCount, 1)
        XCTAssertEqual(snapshots.last?.failure, .serviceStarting)
    }

    func testAutoRestartSkipsWhenCallKitCannotStartVoiceOrCauseNotTransient() async throws {
        let fake = FakeRecoveryVoiceHost()
        fake.readinessQueue = [.ready]
        fake.canBeginRestartHandoff = false
        fake.voiceStatus = LAAEmployeeVoiceStatus(phase: .connecting)
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }

        control.start(LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat-1"))
        try await waitUntil { snapshots.last?.phase == .connecting }

        fake.voiceStatus = LAAEmployeeVoiceStatus(
            phase: .failed(LAACallFailureCause.serviceStarting.message),
            failure: .serviceStarting
        )
        fake.changed.send()
        try await waitUntil {
            if case .failed? = snapshots.last?.phase { return true }
            return false
        }
        XCTAssertEqual(fake.beginRestartHandoffCount, 1)
        XCTAssertEqual(fake.restartCount, 0)
        XCTAssertEqual(snapshots.last?.failure, .serviceStarting)
    }

    // MARK: - E. Coordinator One-Tap Retry

    func testLateGPTConsentRequiresExplicitMatchingAnswerAndRestartsOnce() throws {
        let control = FakeRetryControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-monet", name: "Monet", conversationID: "origin")
        let context = try XCTUnwrap(control.startedContexts.first)
        control.consentMode = .gptLive
        let failed = LAAEmployeeCallSnapshot(context: context, phase: .failed("Consent"), failure: .consentNeeded)
        control.publish(failed)
        XCTAssertEqual(calls.missingConsent(for: failed), .gptLive)
        calls.retry()
        calls.allowAndReconnect(.geminiLive, for: failed)
        XCTAssertEqual(control.startedContexts.count, 1)
        calls.allowAndReconnect(.gptLive, for: failed)
        calls.allowAndReconnect(.gptLive, for: failed)
        XCTAssertEqual(control.startedContexts.count, 2)
        XCTAssertEqual(control.startedContexts.last?.conversationID, "origin")
        XCTAssertNotEqual(control.startedContexts.last?.id, context.id)
    }

    func testGPTPhoneBillingRejectsAnOlderCodexVoiceAndMissingMeter() throws {
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([]))
        XCTAssertFalse(LAAStaffGPTQuota.supportsRequestedModel(.available(model: "gpt-live-1-codex", voice: nil)))
        XCTAssertTrue(LAAStaffGPTQuota.supportsRequestedModel(.available(model: "gpt-live-1.2", voice: nil)))
        let plan = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet", route: .gptSubscription, savedVoice: nil))
        XCTAssertTrue(plan.usesGPTSubscription)
        XCTAssertEqual(plan.route, .gptSubscription)
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", route: .gptSubscription, savedVoice: nil))

        let now = try XCTUnwrap(LAAUsageItem.date("2026-12-21T04:15:00Z"))
        let makeMeter: (
            _ windows: [LAAUsageItem.Window],
            _ availability: String,
            _ stale: Bool,
            _ estimated: Bool,
            _ expired: Bool,
            _ active: Bool?,
            _ freshUntil: String?
        ) -> LAAUsageItem = { windows, availability, stale, estimated, expired, active, freshUntil in
            let detail = LAAUsageItem.Detail(
                windows: windows, sourceKind: nil, freshUntil: freshUntil, credits: nil, components: nil,
                currency: nil, creditUnit: nil, grantedAmount: nil, monthlyGrantedAmount: nil,
                dailyRemaining: nil, dailyGrantedAmount: nil, fallbackAiCredits: nil, usd: nil,
                monthlyRemainingPercent: nil, recordedCostUsd: nil, recordedRequestCount: nil,
                lastRecordedAt: nil, models: nil, expiresOnUtc: nil, renewsAt: nil, sourceLag: nil,
                periodTimezone: nil, totalBytes: nil, availableBytes: nil, status: nil,
                warningFreeBytes: nil, criticalFreeBytes: nil, fableWeekly: nil, thirdPartyWindows: nil,
                active3p: nil
            )
            return LAAUsageItem(
                id: "provider.codex.quota", kind: "quota", label: "Codex", value: 79, unit: "percent",
                source: "codexbar-usage-proxy", observedAt: "2026-12-21T04:14:00Z",
                availability: availability, stale: stale, estimated: estimated, expired: expired,
                nullReason: nil, detail: detail, group: "codex", groupName: "Codex", active: active
            )
        }
        let weeklyOK = LAAUsageItem.Window(label: "Weekly", remainingPercent: 79, resetsAt: "2026-12-26T22:02:49Z", windowMinutes: 10_080)
        let fiveHourOK = LAAUsageItem.Window(label: "Session", remainingPercent: 100, resetsAt: "2026-12-21T09:15:00Z", windowMinutes: 300)
        let fiveHourEmpty = LAAUsageItem.Window(label: "Session", remainingPercent: 0, resetsAt: "2026-12-21T09:15:00Z", windowMinutes: 300)
        let weeklyEmpty = LAAUsageItem.Window(label: "Weekly", remainingPercent: 0, resetsAt: "2026-12-26T22:02:49Z", windowMinutes: 10_080)
        let weeklyPast = LAAUsageItem.Window(label: "Weekly", remainingPercent: 79, resetsAt: "2026-12-20T00:00:00Z", windowMinutes: 10_080)

        // ChatGPT Pro reports only the weekly window (no 300-minute window).
        XCTAssertTrue(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyOK], "available", false, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        // Plus/standard with both windows remains allowed.
        XCTAssertTrue(LAAStaffGPTQuota.hasRoom([makeMeter([fiveHourOK, weeklyOK], "available", false, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        // Exhausted 5h window or weekly window must be denied.
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([fiveHourEmpty, weeklyOK], "available", false, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyEmpty], "available", false, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        // Missing weekly window, empty windows, past reset, stale, expired, unavailable, estimated, inactive all denied.
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([fiveHourOK], "available", false, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([], "available", false, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyPast], "available", false, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyOK], "available", true, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyOK], "available", false, false, true, true, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyOK], "unavailable", false, false, false, true, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyOK], "available", false, true, false, true, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyOK], "available", false, false, false, false, "2026-12-21T04:25:00Z")], at: now))
        XCTAssertFalse(LAAStaffGPTQuota.hasRoom([makeMeter([weeklyOK], "available", false, false, false, true, "2026-12-21T04:10:00Z")], at: now))
    }

    func testCoordinatorRetryWaitsForAvailabilityIgnoresOldEndedAndSkipsSecondConsent() async throws {
        let control = FakeRetryControl()
        let coordinator = LAAEmployeeCallCoordinator(control: control)
        coordinator.retryPollInterval = .milliseconds(10)
        coordinator.retryWaitTimeout = 1.0

        coordinator.start(profile: "laa-monet", name: "Monet", conversationID: "chat-42")
        let firstContext = try XCTUnwrap(control.startedContexts.first)
        XCTAssertEqual(control.consentChecks, 1)

        control.publish(LAAEmployeeCallSnapshot(
            context: firstContext,
            phase: .failed(LAACallFailureCause.serviceStarting.message),
            failure: .serviceStarting
        ))
        XCTAssertEqual(coordinator.snapshot?.failure, .serviceStarting)

        // Simulate teardown delay before unavailableReason clears.
        control.unavailableReason = "別の通話を終了してください"
        control.consentMode = .geminiLive
        coordinator.retry()

        let retryContext = try XCTUnwrap(coordinator.snapshot?.context)
        XCTAssertNotEqual(retryContext.id, firstContext.id)
        XCTAssertEqual(retryContext.profile, "laa-monet")
        XCTAssertEqual(retryContext.name, "Monet")
        XCTAssertEqual(retryContext.conversationID, "chat-42")
        XCTAssertEqual(coordinator.snapshot?.phase, .connecting)
        XCTAssertTrue(coordinator.isShowingCall)
        XCTAssertEqual(control.endCount, 1)
        XCTAssertEqual(control.startedContexts.count, 1, "must wait while unavailableReason != nil")

        control.unavailableReason = nil
        try await waitUntil { control.startedContexts.count == 2 }
        XCTAssertEqual(control.startedContexts.last?.id, retryContext.id)
        XCTAssertEqual(control.consentChecks, 1, "retry must not prompt for consent a second time")
        XCTAssertNil(coordinator.consentRequest)
    }

    func testCoordinatorRetryIsNoOpForNonRetryableCauses() throws {
        let control = FakeRetryControl()
        let coordinator = LAAEmployeeCallCoordinator(control: control)

        for cause in [LAACallFailureCause.microphoneDenied, .consentNeeded, .noEngine, .quotaExhausted, .rateLimited] {
            coordinator.start(profile: "laa-monet", name: "Monet", conversationID: "chat-1")
            let context = try XCTUnwrap(control.startedContexts.last)
            control.publish(LAAEmployeeCallSnapshot(
                context: context,
                phase: .failed(cause.message),
                failure: cause
            ))
            let beforeStarts = control.startedContexts.count
            let beforeEnds = control.endCount
            coordinator.retry()
            XCTAssertEqual(control.startedContexts.count, beforeStarts, "\(cause) must not retry")
            XCTAssertEqual(control.endCount, beforeEnds, "\(cause) must not tear down on retry")
            coordinator.end()
        }
    }

    func testGPTLive429AndQuotaClassification() {
        for code in ["gpt_live_api_quota", "insufficient_quota", "billing_hard_limit_reached",
                     "credit_balance_too_low", "billing_not_active", "quota_exceeded"] {
            let cause = LAACallFailureCause.classify(LAACallFailureInput(errorCodeString: code))
            XCTAssertEqual(cause, .quotaExhausted, "\(code) must classify as quotaExhausted")
            XCTAssertFalse(cause.retryable, "\(code) must not offer retry")
            XCTAssertFalse(cause.isTransient, "\(code) must not auto-restart")
        }
        for code in ["gpt_live_api_rate_limited", "rate_limit_exceeded", "slow_down"] {
            let cause = LAACallFailureCause.classify(LAACallFailureInput(errorCodeString: code))
            XCTAssertEqual(cause, .rateLimited, "\(code) must classify as rateLimited")
            XCTAssertFalse(cause.retryable, "\(code) must not offer retry")
            XCTAssertFalse(cause.isTransient, "\(code) must not auto-restart")
        }
        XCTAssertEqual(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 429)), .quotaExhausted)
        XCTAssertEqual(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 429, detail: "rate_limit_exceeded")), .rateLimited)
        XCTAssertEqual(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 429, detail: "insufficient_quota")), .quotaExhausted)
        XCTAssertEqual(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 402)), .quotaExhausted)
        XCTAssertEqual(LAACallFailureCause.classify(LAACallFailureInput(
            httpStatus: 502,
            detail: "OpenAIの利用上限または残高不足です（HTTP 429）。No other voice path was used."
        )), .quotaExhausted)
        XCTAssertEqual(LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 502)), .serviceStarting)
        let copy = LAACallFailureCause.quotaExhausted.message
        XCTAssertTrue(copy.contains("OpenAI"))
        XCTAssertTrue(copy.contains("Local Live"))
        let raw = "raw-secret-server-detail-xyz"
        let classified = LAACallFailureCause.classify(LAACallFailureInput(httpStatus: 429, detail: raw))
        XCTAssertFalse(classified.message.contains(raw))
        XCTAssertFalse(classified.message.contains("raw-secret"))
    }

    // MARK: - H. Call Screen Snapshots (440x956 Light/Dark, Connected & Failed with Retry)

    func testCallScreenSnapshotsLightDarkAndFailed() throws {
        XCTAssertEqual(LAAEmployeeCallView.mascotSize, 280)
        XCTAssertEqual(LAAEmployeeCallView.mascotFrameSize, 288)
        let shotsDir = ProcessInfo.processInfo.environment["LAA_WRITE_SHOTS_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let control = FakeRetryControl()
        let coordinator = LAAEmployeeCallCoordinator(control: control)
        coordinator.start(profile: "laa-monet", name: "Monet", conversationID: "chat-snap")
        let context = try XCTUnwrap(control.startedContexts.first)

        let states: [(label: String, snapshot: LAAEmployeeCallSnapshot)] = [
            ("connected", LAAEmployeeCallSnapshot(context: context, phase: .connected, connectedAt: Date())),
            ("failed", LAAEmployeeCallSnapshot(
                context: context,
                phase: .failed(LAACallFailureCause.serviceStarting.message),
                failure: .serviceStarting
            )),
        ]
        for (label, snap) in states {
            control.publish(snap)
            for dark in [false, true] {
                let name = "after-call-\(label)-\(dark ? "dark" : "light")"
                let view = LAAEmployeeCallView(calls: coordinator)
                    .preferredColorScheme(dark ? .dark : .light)
                try renderCallView(view, width: 440, height: 956, dark: dark, name: name, shotsDir: shotsDir)
            }
        }
        coordinator.end()
    }

    #if DEBUG
    func testRenderedSpeechSettingsAtPhoneAndDesktopWidths() throws {
        let dir = ProcessInfo.processInfo.environment["LAA_WRITE_SHOTS_DIR"].map { URL(fileURLWithPath: $0) }
        for width: CGFloat in [440, 680] {
            for dark in [false, true] {
                try renderCallView(LAAStaffVoiceFixture().environment(\.scenePhase, .active),
                                   width: width, height: 956, dark: dark,
                                   name: "after-speech-\(Int(width))-\(dark ? "dark" : "light")", shotsDir: dir)
            }
        }
    }
    #endif

    private func renderCallView<V: View>(
        _ view: V,
        width: CGFloat,
        height: CGFloat,
        dark: Bool,
        name: String,
        shotsDir: URL?
    ) throws {
        let host = UIHostingController(rootView: view)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.userInterfaceStyle = dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        if let shotsDir, let data = image.pngData() {
            try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
            try data.write(to: shotsDir.appendingPathComponent("\(name).png"))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Condition not met within \(timeout)")
    }
}
#endif
