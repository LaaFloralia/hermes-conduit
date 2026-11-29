#if LAA_BUILD
import XCTest
@testable import Conduit

/// VQ-01/VQ-10 pure state-machine coverage: clip choice, exact playback rate,
/// bounded crossfades, accessibility/low-power freezing, and emoji-free words.
@MainActor
final class LAAStaffMotionMachineTests: XCTestCase {
    private let idleURL = URL(fileURLWithPath: "/tmp/monet-idle-512.mov")
    private let thinkingURL = URL(fileURLWithPath: "/tmp/monet-thinking-512.mov")
    private let researchURL = URL(fileURLWithPath: "/tmp/monet-research-512.mov")
    private let callIdleURL = URL(fileURLWithPath: "/tmp/monet-idle-768.mov")
    private let avatarURL = URL(fileURLWithPath: "/tmp/monet-avatar-512.png")

    private var assets: StaffAssets {
        StaffAssets(avatar: avatarURL, hero: nil, loop: idleURL, thinkingLoop: thinkingURL, researchLoop: researchURL, callIdleLoop: callIdleURL, turn: nil, defaultMark: nil)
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

    func testAllEightStatesUseTheExactPlaybackRates() {
        let expectations: [(LAAStaffMotionState, Float, LAAStaffClipKind, Bool)] = [
            (.idle, 1.0, .idle, true),
            (.thinking, 1.0, .thinking, true),
            (.researching, 1.0, .research, true),
            (.tool, 1.12, .research, true),
            (.speaking, 1.4, .idle, true),
            (.listening, 0.85, .idle, true),
            (.done, 1.0, .still, false),
            (.error, 0.0, .still, false),
        ]
        XCTAssertEqual(LAAStaffMotionState.allCases.count, 8)
        for (state, rate, clip, plays) in expectations {
            let decision = resolve(state)
            XCTAssertEqual(decision.playbackRate, rate, state.rawValue)
            XCTAssertEqual(decision.clip, clip, state.rawValue)
            XCTAssertEqual(decision.shouldPlayVideo, plays, state.rawValue)
            if plays {
                XCTAssertFalse(decision.freezesFrameOne, state.rawValue)
            } else {
                XCTAssertTrue(decision.freezesFrameOne, state.rawValue)
            }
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

    func testReduceMotionLowPowerCompactAndErrorFreezeOnFrameOneStill() {
        let cases: [(String, LAAStaffMotionDecision)] = [
            ("reduceMotion", resolve(.idle, reduceMotion: true)),
            ("lowPower", resolve(.thinking, lowPower: true)),
            ("compact", resolve(.tool, surface: .compact)),
            ("error", resolve(.error)),
        ]
        for (name, decision) in cases {
            XCTAssertFalse(decision.shouldPlayVideo, name)
            XCTAssertTrue(decision.freezesFrameOne, name)
            XCTAssertEqual(decision.clip, .still, name)
            XCTAssertNil(decision.url(in: assets), name)
        }
        XCTAssertEqual(cases[0].1.crossfadeDuration, 0.0)
        XCTAssertEqual(cases[1].1.crossfadeDuration, 0.0)
    }

    func testOffscreenInactiveAndScrollingPlaybackAlsoFreezeWithoutVideo() {
        for (name, decision) in [
            ("invisible", resolve(.idle, visible: false)),
            ("inactive", resolve(.idle, active: false)),
            ("scrolling", resolve(.speaking, scrolling: true)),
        ] {
            XCTAssertFalse(decision.shouldPlayVideo, name)
            XCTAssertTrue(decision.freezesFrameOne, name)
            XCTAssertEqual(decision.clip, .still, name)
        }
    }

    func testCallSurfaceAndLargeSizesPreferThe768CallIdleLoop() {
        let smallChat = resolve(.idle, surface: .chat, size: 40)
        XCTAssertEqual(smallChat.clip, .idle)
        XCTAssertEqual(smallChat.url(in: assets), idleURL)

        let largeChat = resolve(.idle, surface: .chat, size: 160)
        XCTAssertEqual(largeChat.clip, .callIdle)
        XCTAssertEqual(largeChat.url(in: assets), callIdleURL)

        let call = resolve(.listening, surface: .call, size: 40)
        XCTAssertEqual(call.clip, .callIdle)
        XCTAssertEqual(call.url(in: assets), callIdleURL)
        XCTAssertEqual(call.playbackRate, 0.85)
    }


    func testResearchLoopResolvesAndResearchingFallsBackToThinking() {
        let resolver = StaffAssetResolver(root: URL(fileURLWithPath: "/tmp/staff-root"), exists: { _ in true })
        let resolved = resolver.resolve(profile: "laa-monet")
        XCTAssertEqual(resolved.researchLoop?.lastPathComponent, "monet-research-512.mov")

        let researching = resolve(.researching)
        XCTAssertEqual(researching.clip, .research)
        XCTAssertEqual(researching.url(in: assets), researchURL)
        XCTAssertEqual(researching.playbackRate, 1.0)
        XCTAssertTrue(researching.shouldPlayVideo)
        XCTAssertFalse(researching.freezesFrameOne)

        let noResearch = StaffAssets(avatar: avatarURL, loop: idleURL, thinkingLoop: thinkingURL, callIdleLoop: callIdleURL)
        let fallback = resolve(.researching, assets: noResearch)
        XCTAssertEqual(fallback.clip, .thinking)
        XCTAssertEqual(fallback.url(in: noResearch), thinkingURL)
    }

    func testToolUsesResearchLoopAt112PercentAndFallsBackToThinking() {
        let tool = resolve(.tool)
        XCTAssertEqual(tool.clip, .research)
        XCTAssertEqual(tool.url(in: assets), researchURL)
        XCTAssertEqual(tool.playbackRate, 1.12)

        let noResearch = StaffAssets(avatar: avatarURL, loop: idleURL, thinkingLoop: thinkingURL, callIdleLoop: callIdleURL)
        let fallback = resolve(.tool, assets: noResearch)
        XCTAssertEqual(fallback.clip, .thinking)
        XCTAssertEqual(fallback.url(in: noResearch), thinkingURL)
        XCTAssertEqual(fallback.playbackRate, 1.12)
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

    func testMissingLargeLoopFallsBackToThe512LoopAndMissingThinkingFallsBackToIdle() {
        let noLarge = StaffAssets(avatar: avatarURL, loop: idleURL, thinkingLoop: thinkingURL, callIdleLoop: nil)
        let large = resolve(.idle, surface: .call, size: 270, assets: noLarge)
        XCTAssertEqual(large.clip, .idle)
        XCTAssertEqual(large.url(in: noLarge), idleURL)

        let noThinking = StaffAssets(avatar: avatarURL, loop: idleURL, thinkingLoop: nil, callIdleLoop: callIdleURL)
        let thinking = resolve(.thinking, surface: .chat, size: 40, assets: noThinking)
        XCTAssertEqual(thinking.clip, .idle)
        XCTAssertEqual(thinking.url(in: noThinking), idleURL)

        let empty = resolve(.idle, assets: StaffAssets())
        XCTAssertEqual(empty.clip, .still)
        XCTAssertFalse(empty.shouldPlayVideo)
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
}
#endif
