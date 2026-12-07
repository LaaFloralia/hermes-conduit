import Foundation

// Standalone logic verifier compiled directly with:
//   swiftc -D LAA_BUILD Conduit/LAA/Staff/StaffAssets.swift Conduit/LAA/Staff/StaffArtMetrics.swift \
//     scripts/laa/test-staff-motion.swift -o /tmp/test-staff-motion && /tmp/test-staff-motion

@main
enum TestStaffMotion {
    static func main() {
        var failures = 0

        func expect(_ condition: Bool, _ message: String, line: Int = #line) {
            if !condition {
                fputs("FAIL (line \(line)): \(message)\n", stderr)
                failures += 1
            }
        }

        let avatarURL = URL(fileURLWithPath: "/tmp/monet-avatar-512.png")
        let idleURL = URL(fileURLWithPath: "/tmp/monet-idle-512.mov")
        let thinkingURL = URL(fileURLWithPath: "/tmp/monet-thinking-512.mov")
        let thinkingLargeURL = URL(fileURLWithPath: "/tmp/monet-thinking-768.mov")
        let researchURL = URL(fileURLWithPath: "/tmp/monet-research-512.mov")
        let callIdleURL = URL(fileURLWithPath: "/tmp/monet-idle-768.mov")

        let baseAssets = StaffAssets(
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

        let largeThinkingAssets = StaffAssets(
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

        // 1. All 8 states resolve to the thinking clip at rate 1.0 when allowed, and produce identical decisions.
        expect(LAAStaffMotionState.allCases.count == 8, "expected 8 LAAStaffMotionState cases")
        let baseline = LAAStaffMotionMachine.resolve(state: .idle, surface: .chat, size: 82, assets: baseAssets)
        for state in LAAStaffMotionState.allCases {
            let d = LAAStaffMotionMachine.resolve(state: state, surface: .chat, size: 82, assets: baseAssets)
            expect(d == baseline, "state \(state.rawValue) decision must equal idle baseline")
            expect(d.clip == .thinking, "\(state.rawValue) clip should be .thinking, got \(d.clip)")
            expect(d.url(in: baseAssets) == thinkingURL, "\(state.rawValue) url should be thinkingURL")
            expect(d.playbackRate == 1.0, "\(state.rawValue) playbackRate should be 1.0, got \(d.playbackRate)")
            expect(d.shouldPlayVideo, "\(state.rawValue) shouldPlayVideo must be true")
            expect(!d.freezesFrameOne, "\(state.rawValue) freezesFrameOne must be false")
        }

        // 2. All disallowed conditions stay on still across all 8 states.
        for state in LAAStaffMotionState.allCases {
            let disallowed: [(String, LAAStaffMotionDecision)] = [
                ("visible=false", LAAStaffMotionMachine.resolve(state: state, visible: false, assets: baseAssets)),
                ("active=false", LAAStaffMotionMachine.resolve(state: state, active: false, assets: baseAssets)),
                ("reduceMotion=true", LAAStaffMotionMachine.resolve(state: state, reduceMotion: true, assets: baseAssets)),
                ("lowPower=true", LAAStaffMotionMachine.resolve(state: state, lowPower: true, assets: baseAssets)),
                ("scrolling=true", LAAStaffMotionMachine.resolve(state: state, scrolling: true, assets: baseAssets)),
                ("surface=compact", LAAStaffMotionMachine.resolve(state: state, surface: .compact, assets: baseAssets)),
                ("emptyAssets", LAAStaffMotionMachine.resolve(state: state, assets: StaffAssets())),
            ]
            for (label, d) in disallowed {
                expect(d.clip == .still, "\(label)/\(state.rawValue) must resolve to .still")
                expect(!d.shouldPlayVideo, "\(label)/\(state.rawValue) must not play video")
                expect(d.freezesFrameOne, "\(label)/\(state.rawValue) must freeze frame 1")
                expect(d.playbackRate == 0.0, "\(label)/\(state.rawValue) playbackRate must be 0")
                expect(d.url(in: baseAssets) == nil, "\(label)/\(state.rawValue) url must be nil")
            }
            expect(disallowed[2].1.crossfadeDuration == 0.0, "reduceMotion crossfade must be 0")
            expect(disallowed[3].1.crossfadeDuration == 0.0, "lowPower crossfade must be 0")
        }

        // 3. thinkingLargeLoop resolution and preference on call / size >= 160.
        let resolver = StaffAssetResolver(root: URL(fileURLWithPath: "/tmp/staff-root"), exists: { _ in true })
        let resolved = resolver.resolve(profile: "laa-monet")
        expect(resolved.thinkingLoop?.lastPathComponent == "monet-thinking-512.mov", "resolver thinkingLoop mismatch")
        expect(resolved.thinkingLargeLoop?.lastPathComponent == "monet-thinking-768.mov", "resolver thinkingLargeLoop mismatch")

        let smallChat = LAAStaffMotionMachine.resolve(state: .idle, surface: .chat, size: 82, assets: largeThinkingAssets)
        expect(smallChat.clip == .thinking && smallChat.url(in: largeThinkingAssets) == thinkingURL, "small chat should use 512 thinking")

        let largeChat = LAAStaffMotionMachine.resolve(state: .thinking, surface: .chat, size: 160, assets: largeThinkingAssets)
        expect(largeChat.clip == .thinkingLarge && largeChat.url(in: largeThinkingAssets) == thinkingLargeURL && largeChat.playbackRate == 1.0,
               "size >= 160 should prefer thinkingLargeLoop at rate 1.0")

        let callSurface = LAAStaffMotionMachine.resolve(state: .speaking, surface: .call, size: 40, assets: largeThinkingAssets)
        expect(callSurface.clip == .thinkingLarge && callSurface.url(in: largeThinkingAssets) == thinkingLargeURL && callSurface.playbackRate == 1.0,
               "surface == .call should prefer thinkingLargeLoop at rate 1.0")

        let callFallback = LAAStaffMotionMachine.resolve(state: .done, surface: .call, size: 280, assets: baseAssets)
        expect(callFallback.clip == .thinking && callFallback.url(in: baseAssets) == thinkingURL && callFallback.playbackRate == 1.0,
               "call without thinkingLargeLoop should use thinkingLoop at rate 1.0")

        let compactLarge = LAAStaffMotionMachine.resolve(state: .thinking, surface: .compact, size: 280, assets: largeThinkingAssets)
        expect(compactLarge.clip == .still && !compactLarge.shouldPlayVideo, "compact must stay still even at large size")

        // 4. Fallback when thinking clips are absent.
        let noThinking = StaffAssets(avatar: avatarURL, loop: idleURL, thinkingLoop: nil, thinkingLargeLoop: nil, callIdleLoop: callIdleURL)
        let fallbackSmall = LAAStaffMotionMachine.resolve(state: .thinking, surface: .chat, size: 40, assets: noThinking)
        expect(fallbackSmall.clip == .idle && fallbackSmall.url(in: noThinking) == idleURL && fallbackSmall.playbackRate == 1.0,
               "missing thinking clip on chat should fall back to idle at rate 1.0")
        expect(!fallbackSmall.clip.isThinkingClip, "fallback idle clip must not be flagged as thinking clip")

        let fallbackCall = LAAStaffMotionMachine.resolve(state: .idle, surface: .call, size: 280, assets: noThinking)
        expect(fallbackCall.clip == .callIdle && fallbackCall.url(in: noThinking) == callIdleURL && fallbackCall.playbackRate == 1.0,
               "missing thinking clip on call should fall back to callIdle at rate 1.0")

        // 5. Crossfade clamping preserved.
        expect(LAAStaffMotionMachine.clampedCrossfade(0.02) == 0.12, "min crossfade clamp")
        expect(LAAStaffMotionMachine.clampedCrossfade(0.16) == 0.16, "default crossfade")
        expect(LAAStaffMotionMachine.clampedCrossfade(0.80) == 0.20, "max crossfade clamp")

        // 6. StaffArtMetrics table completeness, tolerance, and scale=1 when no thinking clip.
        // Staff without a bundled thinking clip (e.g. the contractor `soap`) have no
        // entry by design and must resolve to identity compensation; run from the repo root.
        let staffAssetsDir = URL(fileURLWithPath: "docs/laa/assets/staff", isDirectory: true)
        for staff in LAAStaff.allCases {
            guard let m = LAAStaffArtMetrics.metrics(for: staff.rawValue) else {
                let thinkingClip = staffAssetsDir
                    .appendingPathComponent(staff.rawValue)
                    .appendingPathComponent("\(staff.rawValue)-thinking-512.mov")
                expect(!FileManager.default.fileExists(atPath: thinkingClip.path),
                       "missing StaffArtMetrics entry for \(staff.rawValue), which has a thinking clip")
                expect(LAAStaffArtMetrics.compensation(forProfile: "laa-\(staff.rawValue)", isThinkingClip: true) == .identity,
                       "\(staff.rawValue) without a thinking clip must return identity compensation")
                continue
            }
            expect(m.scale >= 1.0 && m.scale <= 1.6, "\(staff.rawValue) scale out of [1.0, 1.6]: \(m.scale)")
            let hErr = abs(m.compensatedHeight - m.still.height) / m.still.height
            let bErr = abs(m.compensatedBottom - m.still.bottom)
            expect(hErr <= 0.03, "\(staff.rawValue) compensated height error \(hErr) > 3%")
            expect(bErr <= 0.015, "\(staff.rawValue) compensated bottom error \(bErr) > 1.5%")
            let noComp = LAAStaffArtMetrics.compensation(forProfile: "laa-\(staff.rawValue)", isThinkingClip: false)
            expect(noComp == .identity, "\(staff.rawValue) non-thinking clip must return identity compensation")
        }
        expect(LAAStaffArtMetrics.compensation(forProfile: "laa-unknown", isThinkingClip: true) == .identity, "unknown staff must return identity")

        if failures > 0 {
            fputs("FAILED: \(failures) assertion(s) failed\n", stderr)
            exit(1)
        }
        print("PASS: all staff motion machine and art metrics assertions succeeded (\(LAAStaff.allCases.count) staff, \(LAAStaffMotionState.allCases.count) states)")
    }
}
