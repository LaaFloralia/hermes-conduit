#if LAA_BUILD
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// Always-thinking motion state-machine coverage: all eight states resolve to
/// the thinking clip at rate 1.0 when allowed, still when disallowed, large
/// thinking clip preference, art metrics bounds, and emoji-free words.
@MainActor
final class LAAStaffMotionMachineTests: XCTestCase {
    private let idleURL = URL(fileURLWithPath: "/tmp/monet-idle-512.mov")
    private let thinkingURL = URL(fileURLWithPath: "/tmp/monet-thinking-512.mov")
    private let thinkingLargeURL = URL(fileURLWithPath: "/tmp/monet-thinking-768.mov")
    private let researchURL = URL(fileURLWithPath: "/tmp/monet-research-512.mov")
    private let callIdleURL = URL(fileURLWithPath: "/tmp/monet-idle-768.mov")
    private let avatarURL = URL(fileURLWithPath: "/tmp/monet-avatar-512.png")

    private var assets: StaffAssets {
        StaffAssets(
            avatar: avatarURL,
            hero: nil,
            loop: idleURL,
            thinkingLoop: thinkingURL,
            thinkingLargeLoop: nil,
            researchLoop: researchURL,
            callIdleLoop: callIdleURL,
            turn: nil,
            defaultMark: nil
        )
    }

    private var assetsWithLargeThinking: StaffAssets {
        StaffAssets(
            avatar: avatarURL,
            hero: nil,
            loop: idleURL,
            thinkingLoop: thinkingURL,
            thinkingLargeLoop: thinkingLargeURL,
            researchLoop: researchURL,
            callIdleLoop: callIdleURL,
            turn: nil,
            defaultMark: nil
        )
    }

    private func resolve(
        _ state: LAAStaffMotionState,
        surface: LAAStaffSurface = .chat,
        size: CGFloat = 40,
        visible: Bool = true,
        active: Bool = true,
        reduceMotion: Bool = false,
        lowPower: Bool = false,
        scrolling: Bool = false,
        assets: StaffAssets? = nil,
        requestedCrossfade: TimeInterval = LAAStaffMotionMachine.defaultCrossfadeDuration
    ) -> LAAStaffMotionDecision {
        LAAStaffMotionMachine.resolve(
            state: state,
            surface: surface,
            size: size,
            visible: visible,
            active: active,
            reduceMotion: reduceMotion,
            lowPower: lowPower,
            scrolling: scrolling,
            assets: assets ?? self.assets,
            requestedCrossfade: requestedCrossfade
        )
    }

    func testWorkAdaLoopsOnlyDuringAnActiveUnobscuredTurn() {
        let profile = LAAGroup.profile(LAAWorkHeaderAvatar.staff)
        XCTAssertEqual(profile, "laa-cto")
        let art = StaffAssetResolver.bundled.resolve(profile: profile)
        XCTAssertNotNil(art.avatar)
        XCTAssertNotNil(art.thinkingLoop)
        let phases: [(String, Bool, LAAStaffMotionState)] = [
            ("created", false, .thinking), ("running", false, .thinking), ("running", true, .idle),
            ("idle", false, .idle), ("awaiting_review", false, .idle), ("awaiting_decision", false, .idle),
            ("error", false, .error), ("stop_unconfirmed", false, .error), ("stopped", false, .done),
            ("closed", false, .done), ("unknown", false, .idle)
        ]
        for (phase, pending, expected) in phases {
            let motion = LAAWorkHeaderAvatar.motion(phase: phase, needsDecision: pending)
            XCTAssertEqual(motion, expected, phase)
            let header = LAAHeaderMotion(motion, surface: .work, visible: true, active: true, reduceMotion: false, lowPower: false)
            let player = resolve(motion, surface: .work, size: 82, scrolling: !header.allowsClip, assets: art)
            XCTAssertEqual(header.leans, expected == .thinking, phase)
            XCTAssertEqual(player.shouldPlayVideo, expected == .thinking, phase)
            XCTAssertEqual(player.clip, expected == .thinking ? .thinking : .still, phase)
        }
        for (visible, active, reduce, lowPower) in [(false, true, false, false), (true, false, false, false),
                                                  (true, true, true, false), (true, true, false, true)] {
            let header = LAAHeaderMotion(.thinking, surface: .work, visible: visible, active: active,
                                         reduceMotion: reduce, lowPower: lowPower)
            XCTAssertFalse(header.allowsClip)
            XCTAssertFalse(header.leans)
        }
    }

    func testPaneHeadingFollowsChildAndSuccessorThenRestoresTheParentOnPop() throws {
        func session(_ id: String, _ phase: String) throws -> LAAWorkSession {
            let data = Data("""
            {"id":"\(id)","name":"\(id)","requestId":"fixture","workspaceId":"workspace","profile":"test",
             "phase":"\(phase)","createdAt":"2026-12-20T00:00:00Z","updatedAt":"2026-12-20T00:00:00Z"}
            """.utf8)
            return try JSONDecoder().decode(LAAWorkSession.self, from: data)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let drafts = LAAWorkDrafts.makeStore(fileURL: url)
        let standalone = LAAWorkSessionDetail(id: "project", projects: [], workspaces: [], drafts: drafts)
        XCTAssertEqual(standalone.heading(desktop: false), .stacked)
        XCTAssertEqual(standalone.heading(desktop: true), .inline)
        XCTAssertEqual(standalone.pushedSession("project-child").heading(desktop: true), .inline)

        var pane = LAAWorkPaneHeadings()
        let root = LAAWorkSessionDetail(id: "root", projects: [], workspaces: [], drafts: drafts) { entry, visible in
            pane.update(entry, visible: visible)
        }
        let child = root.pushedSession("child")
        let successor = child.pushedSession("successor")
        @MainActor func publish(
            _ detail: LAAWorkSessionDetail,
            _ phase: String?,
            visible: Bool = true,
            working: LAAWorkingStatus? = nil
        ) throws {
            XCTAssertEqual(detail.heading(desktop: true), .pane)
            let record = try phase.map { try session(detail.id, $0) }
            detail.onSession?(.init(depth: detail.paneDepth, id: detail.id, session: record, paused: false, working: working), visible)
        }
        let runningActivity = LAAWorkingStatus(word: "Running", startedAt: Date(timeIntervalSinceReferenceDate: 800_000_000), orb: .thinking)
        try publish(root, "running", working: runningActivity)
        XCTAssertEqual(pane.top?.working, runningActivity)
        try publish(child, nil)
        try publish(root, "running", working: runningActivity) // A late parent refresh cannot reclaim the pane.
        XCTAssertEqual(pane.top?.id, "child")
        XCTAssertNil(pane.top?.session, "No parent avatar while a child is loading")
        XCTAssertNil(pane.top?.working, "No parent thinking indicator while a child is loading")
        try publish(child, "idle")
        try publish(root, "running", visible: false)
        XCTAssertEqual(pane.top?.session?.phase, "idle")
        XCTAssertNil(pane.top?.working)
        try publish(successor, "running", working: runningActivity)
        XCTAssertEqual(pane.top?.working, runningActivity)
        try publish(child, "idle", visible: false)
        try publish(child, "idle") // Both may be on screen during interactive pop.
        XCTAssertEqual(pane.top?.session?.id, "successor")
        try publish(successor, nil, visible: false)
        XCTAssertEqual(pane.top?.session?.id, "child")
        try publish(root, "running", working: runningActivity)
        try publish(child, nil, visible: false)
        XCTAssertEqual(pane.top?.session?.id, "root")
        XCTAssertEqual(pane.top?.session?.phase, "running")
        XCTAssertEqual(pane.top?.working, runningActivity)
    }

    func testWorkHeadingClearsTheStatusBarAndBothToolbarControls() throws {
        let art = try XCTUnwrap(LAAStaffArtMetrics.metrics(for: LAAStaff.cto.rawValue))
        for compact in [false, true] {
            let size = compact ? LAAConversationHeaderLayout.compactMascotSize : LAAConversationHeaderLayout.mascotSize
            let overlap = LAAWorkHeaderAvatar.topOverlap(compact: compact)
            let lift = overlap - LAAConversationHeaderLayout.controlHeight
            XCTAssertLessThan(lift, size * CGFloat(art.still.bottom - art.still.height))
            XCTAssertGreaterThan(size - LAAConversationHeaderLayout.nameOverlap(compact: compact), overlap)
        }
        XCTAssertEqual(LAAConversationHeaderLayout.nameWidth(screenWidth: 440), 288)
    }

    func testAllEightStatesResolveToThinkingAtRateOneWhenAllowed() {
        XCTAssertEqual(LAAStaffMotionState.allCases.count, 8)
        let baseline = resolve(.idle)
        for state in LAAStaffMotionState.allCases {
            let decision = resolve(state)
            XCTAssertEqual(decision, baseline, "state change must not alter clip or rate: \(state.rawValue)")
            XCTAssertEqual(decision.clip, .thinking, state.rawValue)
            XCTAssertEqual(decision.url(in: assets), thinkingURL, state.rawValue)
            XCTAssertEqual(decision.playbackRate, 1.0, state.rawValue)
            XCTAssertTrue(decision.shouldPlayVideo, state.rawValue)
            XCTAssertFalse(decision.freezesFrameOne, state.rawValue)
        }
    }

    func testCrossfadeIsClampedToTheTwelveToTwentyFrameVocabulary() {
        XCTAssertEqual(LAAStaffMotionMachine.clampedCrossfade(0.02), 0.12)
        XCTAssertEqual(LAAStaffMotionMachine.clampedCrossfade(0.16), 0.16)
        XCTAssertEqual(LAAStaffMotionMachine.clampedCrossfade(0.8), 0.20)
        XCTAssertEqual(LAAStaffMotionMachine.clampedCrossfade(0.16, reduceMotion: true), 0.0)
        XCTAssertEqual(LAAStaffMotionMachine.clampedCrossfade(0.16, lowPower: true), 0.0)

        XCTAssertEqual(resolve(.idle, requestedCrossfade: 0.02).crossfadeDuration, 0.12)
        XCTAssertEqual(resolve(.idle, requestedCrossfade: 0.8).crossfadeDuration, 0.20)
    }

    func testReduceMotionLowPowerAndCompactFreezeOnStillAcrossAllStates() {
        for state in LAAStaffMotionState.allCases {
            let cases: [(String, LAAStaffMotionDecision)] = [
                ("reduceMotion", resolve(state, reduceMotion: true)),
                ("lowPower", resolve(state, lowPower: true)),
                ("compact", resolve(state, surface: .compact)),
            ]
            for (name, decision) in cases {
                XCTAssertFalse(decision.shouldPlayVideo, "\(name)/\(state.rawValue)")
                XCTAssertTrue(decision.freezesFrameOne, "\(name)/\(state.rawValue)")
                XCTAssertEqual(decision.clip, .still, "\(name)/\(state.rawValue)")
                XCTAssertEqual(decision.playbackRate, 0.0, "\(name)/\(state.rawValue)")
                XCTAssertNil(decision.url(in: assets), "\(name)/\(state.rawValue)")
            }
            XCTAssertEqual(cases[0].1.crossfadeDuration, 0.0)
            XCTAssertEqual(cases[1].1.crossfadeDuration, 0.0)
        }
    }

    func testOffscreenInactiveAndScrollingPlaybackAlsoFreezeWithoutVideo() {
        for state in LAAStaffMotionState.allCases {
            for (name, decision) in [
                ("invisible", resolve(state, visible: false)),
                ("inactive", resolve(state, active: false)),
                ("scrolling", resolve(state, scrolling: true)),
            ] {
                XCTAssertFalse(decision.shouldPlayVideo, "\(name)/\(state.rawValue)")
                XCTAssertTrue(decision.freezesFrameOne, "\(name)/\(state.rawValue)")
                XCTAssertEqual(decision.clip, .still, "\(name)/\(state.rawValue)")
                XCTAssertEqual(decision.playbackRate, 0.0, "\(name)/\(state.rawValue)")
            }
        }
    }

    func testCallSurfaceAndLargeSizesPreferThinkingLargeLoopWhenAvailable() {
        let resolver = StaffAssetResolver(root: URL(fileURLWithPath: "/tmp/staff-root"), exists: { _ in true })
        let resolved = resolver.resolve(profile: "laa-monet")
        XCTAssertEqual(resolved.thinkingLoop?.lastPathComponent, "monet-thinking-512.mov")
        XCTAssertEqual(resolved.thinkingLargeLoop?.lastPathComponent, "monet-thinking-768.mov")
        XCTAssertEqual(resolved.researchLoop?.lastPathComponent, "monet-research-512.mov")

        let smallChat = resolve(.idle, surface: .chat, size: 82, assets: assetsWithLargeThinking)
        XCTAssertEqual(smallChat.clip, .thinking)
        XCTAssertEqual(smallChat.url(in: assetsWithLargeThinking), thinkingURL)
        XCTAssertEqual(smallChat.playbackRate, 1.0)

        let largeChat = resolve(.thinking, surface: .chat, size: 160, assets: assetsWithLargeThinking)
        XCTAssertEqual(largeChat.clip, .thinkingLarge)
        XCTAssertEqual(largeChat.url(in: assetsWithLargeThinking), thinkingLargeURL)
        XCTAssertEqual(largeChat.playbackRate, 1.0)

        let call = resolve(.listening, surface: .call, size: 40, assets: assetsWithLargeThinking)
        XCTAssertEqual(call.clip, .thinkingLarge)
        XCTAssertEqual(call.url(in: assetsWithLargeThinking), thinkingLargeURL)
        XCTAssertEqual(call.playbackRate, 1.0)

        // When no 768 thinking loop exists yet, call and large sizes still play the 512 thinking loop at 1.0.
        let callFallback = resolve(.speaking, surface: .call, size: 280, assets: assets)
        XCTAssertEqual(callFallback.clip, .thinking)
        XCTAssertEqual(callFallback.url(in: assets), thinkingURL)
        XCTAssertEqual(callFallback.playbackRate, 1.0)
    }

    func testChatToolClassificationSeparatesResearchFromExecution() {
        for name in ["search_web", "brain_search", "read_file"] {
            XCTAssertEqual(LAAChatWorking.classifyTool(name), .researching, name)
        }
        for name in ["run_command", "edit_file"] {
            XCTAssertEqual(LAAChatWorking.classifyTool(name), .tool, name)
        }
        XCTAssertEqual(LAAChatWorking.classifyTool(nil), .thinking)
        XCTAssertEqual(LAAChatWorking.classifyTool("  "), .thinking)
    }

    func testMotionStateUsesRunningToolNameAndKeepsOldCallCompatibility() {
        XCTAssertEqual(LAAChatWorking.motionState(isBusy: true, toolRunning: true, runningToolName: "search_web"), .researching)
        XCTAssertEqual(LAAChatWorking.motionState(isBusy: true, toolRunning: true, runningToolName: "run_command"), .tool)
        XCTAssertEqual(LAAChatWorking.motionState(isBusy: true, toolRunning: true), .tool)
        XCTAssertEqual(LAAChatWorking.motionState(isBusy: true, toolRunning: false), .thinking)
        XCTAssertEqual(LAAChatWorking.motionState(isBusy: false, toolRunning: true, runningToolName: "search_web"), .idle)
        XCTAssertEqual(LAAChatWorking.motionState(isBusy: true, toolRunning: true, failed: true, runningToolName: "search_web"), .error)
    }

    func testMissingThinkingClipsFallBackToIdleAndEmptyStaysStill() {
        let noThinking = StaffAssets(avatar: avatarURL, loop: idleURL, thinkingLoop: nil, thinkingLargeLoop: nil, callIdleLoop: callIdleURL)
        let small = resolve(.thinking, surface: .chat, size: 40, assets: noThinking)
        XCTAssertEqual(small.clip, .idle)
        XCTAssertEqual(small.url(in: noThinking), idleURL)
        XCTAssertEqual(small.playbackRate, 1.0)

        let call = resolve(.idle, surface: .call, size: 280, assets: noThinking)
        XCTAssertEqual(call.clip, .callIdle)
        XCTAssertEqual(call.url(in: noThinking), callIdleURL)
        XCTAssertEqual(call.playbackRate, 1.0)

        let empty = resolve(.idle, assets: StaffAssets())
        XCTAssertEqual(empty.clip, .still)
        XCTAssertFalse(empty.shouldPlayVideo)
        XCTAssertEqual(empty.playbackRate, 0.0)
    }

    func testArtMetricsTableCoversAllStaffAndNoThinkingClipUsesScaleOne() {
        for staff in LAAStaff.allCases {
            guard let metrics = LAAStaffArtMetrics.metrics(for: staff.rawValue) else {
                XCTFail("missing art metrics for \(staff.rawValue)")
                continue
            }
            XCTAssertGreaterThanOrEqual(metrics.scale, LAAStaffArtMetrics.minScale)
            XCTAssertLessThanOrEqual(metrics.scale, LAAStaffArtMetrics.maxScale)
            let heightError = abs(metrics.compensatedHeight - metrics.still.height) / metrics.still.height
            let bottomError = abs(metrics.compensatedBottom - metrics.still.bottom)
            XCTAssertLessThanOrEqual(heightError, 0.03, staff.rawValue)
            XCTAssertLessThanOrEqual(bottomError, 0.015, staff.rawValue)
            XCTAssertEqual(
                LAAStaffArtMetrics.compensation(for: staff.rawValue, isThinkingClip: false),
                .identity,
                staff.rawValue
            )
        }
        XCTAssertEqual(LAAStaffArtMetrics.compensation(forProfile: "laa-unknown", isThinkingClip: true), .identity)
    }

    #if DEBUG
    func testFixtureAndSanitizedThinkingWordsCarryNoEmoji() {
        for member in LAAStaffThinkingFixture.staff {
            guard let thinking = member.thinking else { continue }
            for word in [thinking.base] + thinking.alt {
                XCTAssertFalse(word.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }, "\(member.id): \(word)")
                XCTAssertEqual(LAAStaffThinking.sanitizeWord(word), word)
            }
        }
        for words in LAAStaffThinkingFixture.pendingSpecialistWords.values {
            for word in [words.base] + words.alt {
                XCTAssertFalse(word.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }, word)
                XCTAssertEqual(LAAStaffThinking.sanitizeWord(word), word)
            }
        }

        XCTAssertEqual(LAAStaffThinking.sanitizeWord("むむむ… " + String(UnicodeScalar(0x1F423)!)), "むむむ…")
        XCTAssertEqual(LAAStaffThinking.sanitizeWord(String(UnicodeScalar(0x2728)!)), LAAStaffThinking.fallback)
        XCTAssertEqual(LAAStaffThinking.sanitizeWord("  "), LAAStaffThinking.fallback)
    }
    #endif

    func testTabActiveGatesAllContinuousAnimationViews() {
        // 1. LAAStaffThinkingView
        XCTAssertTrue(LAAStaffThinkingView.isPlaybackActive(scenePhase: .active, visibleActive: true, tabActive: true))
        XCTAssertFalse(LAAStaffThinkingView.isPlaybackActive(scenePhase: .active, visibleActive: true, tabActive: false))
        XCTAssertFalse(LAAStaffThinkingView.isPlaybackActive(scenePhase: .background, visibleActive: true, tabActive: true))
        let offTabDecision = resolve(.thinking, active: LAAStaffThinkingView.isPlaybackActive(scenePhase: .active, visibleActive: true, tabActive: false))
        XCTAssertFalse(offTabDecision.shouldPlayVideo)
        XCTAssertEqual(offTabDecision.clip, .still)

        // 2. LAAGlowingParticleBurstOrbView
        XCTAssertTrue(LAAGlowingParticleBurstOrbView.shouldAnimate(appeared: true, isOnScreen: true, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: true))
        XCTAssertFalse(LAAGlowingParticleBurstOrbView.shouldAnimate(appeared: true, isOnScreen: true, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: false))
        XCTAssertFalse(LAAGlowingParticleBurstOrbView.shouldAnimate(appeared: true, isOnScreen: true, reduceMotion: false, scenePhase: .background, visibleActive: true, tabActive: true))

        // 3. LAABurstOrbView
        XCTAssertTrue(LAABurstOrbView.shouldAnimate(isOnScreen: true, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: true))
        XCTAssertFalse(LAABurstOrbView.shouldAnimate(isOnScreen: true, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: false))
        XCTAssertFalse(LAABurstOrbView.shouldAnimate(isOnScreen: true, reduceMotion: true, scenePhase: .active, visibleActive: true, tabActive: true))

        // 4. LAAShimmerTextModifier
        XCTAssertTrue(LAAShimmerTextModifier.shouldAnimate(active: true, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: true))
        XCTAssertFalse(LAAShimmerTextModifier.shouldAnimate(active: true, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: false))
        XCTAssertFalse(LAAShimmerTextModifier.shouldAnimate(active: false, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: true))

        // 5. LAAActivityDots
        XCTAssertTrue(LAAActivityDots.shouldAnimate(reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: true))
        XCTAssertFalse(LAAActivityDots.shouldAnimate(reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: false))
        XCTAssertFalse(LAAActivityDots.shouldAnimate(reduceMotion: false, scenePhase: .inactive, visibleActive: true, tabActive: true))

        // 6. LAAWorkStatusMark
        XCTAssertTrue(LAAWorkStatusMark.shouldAnimate(status: .running, reduceMotion: false, sceneActive: true, visibleActive: true, tabActive: true))
        XCTAssertFalse(LAAWorkStatusMark.shouldAnimate(status: .running, reduceMotion: false, sceneActive: true, visibleActive: true, tabActive: false))

        // 7. LAAStaffThinkingBadge
        XCTAssertTrue(LAAStaffThinkingBadge.shouldAnimate(state: .thinking, reduceMotion: false, sceneActive: true, tabActive: true))
        XCTAssertFalse(LAAStaffThinkingBadge.shouldAnimate(state: .thinking, reduceMotion: false, sceneActive: true, tabActive: false))
        XCTAssertFalse(LAAStaffThinkingBadge.shouldAnimate(state: .thinking, reduceMotion: false, sceneActive: false, tabActive: true))
        XCTAssertFalse(LAAStaffThinkingBadge.shouldAnimate(state: .idle, reduceMotion: false, sceneActive: true, tabActive: true))
    }

    func testBadgeImageCacheCachesHitsAndMissesWithoutRepeatedDiskLoads() {
        var loadCalls: [String] = []
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let stubImage = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let cache = LAAStaffBadgeImageCache { profile, _ in
            loadCalls.append(profile)
            return profile == "laa-monet" ? stubImage : nil
        }

        let first = cache.image(for: "laa-monet")
        let second = cache.image(for: "laa-monet")
        let normalized = cache.image(for: " LAA-MONET ")
        XCTAssertTrue(first === stubImage)
        XCTAssertTrue(second === stubImage)
        XCTAssertTrue(normalized === stubImage)
        XCTAssertEqual(loadCalls, ["laa-monet"], "cache hit must not reload from disk")

        // Negative miss is cached too so unknown profiles do not re-stat disk per render.
        XCTAssertNil(cache.image(for: "laa-unknown"))
        XCTAssertNil(cache.image(for: "laa-unknown"))
        XCTAssertEqual(loadCalls, ["laa-monet", "laa-unknown"])

        cache.removeAll()
        let reloaded = cache.image(for: "laa-monet")
        XCTAssertTrue(reloaded === stubImage)
        XCTAssertEqual(loadCalls, ["laa-monet", "laa-unknown", "laa-monet"])
    }

    func testPhoneUseStartTokenPolicyDeduplicatesAndReconcilesAfterInterval() {
        var policy = LAAPhoneUseStartTokenPolicy(reconcileInterval: 3600)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Initial registration always sends.
        XCTAssertTrue(policy.shouldSend(token: "ab", wakeToken: nil, now: t0))

        // Failure never records success, so next attempt retries immediately.
        XCTAssertTrue(policy.shouldSend(token: "ab", wakeToken: nil, now: t0.addingTimeInterval(2)))

        // Confirmed registration suppresses unchanged foreground refreshes inside TTL.
        policy.recordSuccess(token: "ab", wakeToken: nil, at: t0)
        XCTAssertFalse(policy.shouldSend(token: "ab", wakeToken: nil, now: t0))
        XCTAssertFalse(policy.shouldSend(token: "ab", wakeToken: nil, now: t0.addingTimeInterval(15)))
        XCTAssertFalse(policy.shouldSend(token: "ab", wakeToken: nil, now: t0.addingTimeInterval(3599)))

        // Token rotation or wakeToken arrival/change sends immediately.
        XCTAssertTrue(policy.shouldSend(token: "cd", wakeToken: nil, now: t0.addingTimeInterval(5)))
        XCTAssertTrue(policy.shouldSend(token: "ab", wakeToken: "w1", now: t0.addingTimeInterval(5)))

        // Force override bypasses TTL.
        XCTAssertTrue(policy.shouldSend(token: "ab", wakeToken: nil, now: t0.addingTimeInterval(5), force: true))

        // After reconcileInterval, unchanged pair reconciles once (recovers from Bridge reset).
        XCTAssertTrue(policy.shouldSend(token: "ab", wakeToken: nil, now: t0.addingTimeInterval(3600)))

        policy.recordSuccess(token: "ab", wakeToken: "w1", at: t0.addingTimeInterval(10))
        XCTAssertFalse(policy.shouldSend(token: "ab", wakeToken: "w1", now: t0.addingTimeInterval(20)))
        XCTAssertTrue(policy.shouldSend(token: "ab", wakeToken: "w2", now: t0.addingTimeInterval(20)))
    }
}
#endif
