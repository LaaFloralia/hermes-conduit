import Foundation
import SwiftUI
import Testing
@testable import LAAKit

/// The shared interaction springs against the 2026-12-22 simulated candidates (`springs.json`,
/// SHA-256 9af31c2a709fa25bc4ce29fd80388595ae3102498605c2b4cc06d67e9da38106), recomputed with
/// SwiftUI's own `Spring` instead of the study's synthetic step. All of it is simulation: no
/// device frames are measured here, and the owner has not adopted the values.
struct InteractionMotionTests {
    /// One row of the study: a role sampled at a display rate.
    struct Sample: Sendable {
        let hz: Double
        let settlesMs: Double
        let overshootPct: Double
        let firstFrame: Double
    }

    /// `springs.json`, verbatim.
    static let study: [LAAInteractionMotion.Role: (response: Double, damping: Double, samples: [Sample])] = [
        .button: (0.22, 0.85, [
            Sample(hz: 60, settlesMs: 150.0, overshootPct: 0.615, firstFrame: 0.086),
            Sample(hz: 90, settlesMs: 155.6, overshootPct: 0.627, firstFrame: 0.042),
            Sample(hz: 120, settlesMs: 150.0, overshootPct: 0.629, firstFrame: 0.025),
        ]),
        .bar: (0.34, 0.85, [
            Sample(hz: 60, settlesMs: 233.3, overshootPct: 0.625, firstFrame: 0.04),
            Sample(hz: 90, settlesMs: 233.3, overshootPct: 0.629, firstFrame: 0.019),
            Sample(hz: 120, settlesMs: 233.3, overshootPct: 0.628, firstFrame: 0.011),
        ]),
        .week: (0.44, 0.85, [
            Sample(hz: 60, settlesMs: 300.0, overshootPct: 0.629, firstFrame: 0.025),
            Sample(hz: 90, settlesMs: 300.0, overshootPct: 0.627, firstFrame: 0.012),
            Sample(hz: 120, settlesMs: 300.0, overshootPct: 0.629, firstFrame: 0.007),
        ]),
    ]

    @Test func tokensAreTheStudyValues() throws {
        for role in LAAInteractionMotion.Role.allCases {
            let spring = LAAInteractionMotion.spring(role)
            let candidate = try #require(Self.study[role])
            #expect(spring.response == candidate.response, "\(role)")
            #expect(spring.dampingFraction == candidate.damping, "\(role)")
        }
        #expect(LAAInteractionMotion.spring(.button) == LAAInteractionMotion.button)
        #expect(LAAInteractionMotion.spring(.bar) == LAAInteractionMotion.bar)
        #expect(LAAInteractionMotion.spring(.week) == LAAInteractionMotion.week)
        #expect(LAAInteractionMotion.button.response < LAAInteractionMotion.bar.response)
        #expect(LAAInteractionMotion.bar.response < LAAInteractionMotion.week.response)
    }

    /// Frame-sampled step of SwiftUI's spring, as the study sampled its synthetic one: the peak
    /// overshoot, the first frame that stays within 2 % of the target, and the first frame's value.
    static func sampled(_ spring: LAAInteractionMotion.Spring, hz: Double) -> (overshootPct: Double, settlesMs: Double, firstFrame: Double) {
        let model = SwiftUI.Spring(response: spring.response, dampingRatio: spring.dampingFraction)
        let frames = Int(hz * 1.5)
        let values = (0...frames).map { model.value(target: 1.0, initialVelocity: 0.0, time: Double($0) / hz) }
        let peak = values.max() ?? 1
        var settled = frames
        for index in stride(from: frames, through: 0, by: -1) {
            if abs(1 - values[index]) > 0.02 { break }
            settled = index
        }
        return ((peak - 1) * 100, Double(settled) / hz * 1000, values[1])
    }

    @Test func swiftUISpringReproducesTheStudyAtEachDisplayRate() throws {
        for role in LAAInteractionMotion.Role.allCases {
            let candidate = try #require(Self.study[role])
            for sample in candidate.samples {
                let native = Self.sampled(LAAInteractionMotion.spring(role), hz: sample.hz)
                let frame = 1000 / sample.hz
                #expect(abs(native.overshootPct - sample.overshootPct) <= 0.01, "\(role) \(sample.hz) Hz overshoot \(native.overshootPct)")
                #expect(abs(native.settlesMs - sample.settlesMs) <= frame / 2, "\(role) \(sample.hz) Hz settles \(native.settlesMs)")
                #expect(abs(native.firstFrame - sample.firstFrame) <= 0.0015, "\(role) \(sample.hz) Hz first frame \(native.firstFrame)")
            }
        }
    }

    @Test func noVisibleBounceAndSettlingOrder() {
        // Damping 0.85: under 1 % overshoot, so a control lands without a visible bounce.
        for role in LAAInteractionMotion.Role.allCases {
            let native = Self.sampled(LAAInteractionMotion.spring(role), hz: 120)
            #expect(native.overshootPct < 1.0, "\(role)")
        }
        let button = Self.sampled(LAAInteractionMotion.button, hz: 120).settlesMs
        let bar = Self.sampled(LAAInteractionMotion.bar, hz: 120).settlesMs
        let week = Self.sampled(LAAInteractionMotion.week, hz: 120).settlesMs
        #expect(button < bar && bar < week)
        #expect(week <= 300.5)
    }

    /// The first time the step from rest reaches `level`, to within 0.005 ms.
    static func firstCrossingMs(_ spring: LAAInteractionMotion.Spring, level: Double) -> Double {
        let model = SwiftUI.Spring(response: spring.response, dampingRatio: spring.dampingFraction)
        func value(_ ms: Double) -> Double { model.value(target: 1.0, initialVelocity: 0.0, time: ms / 1000) }
        var high = 0.0
        while value(high) < level { high += 1 }
        var low = max(0, high - 1)
        while high - low > 0.005 {
            let middle = (low + high) / 2
            if value(middle) < level { low = middle } else { high = middle }
        }
        return high
    }

    /// Settling within ±2 % is the candidates' criterion. The first 90 % crossing comes much
    /// earlier (the comparison's 111.5 / 172.4 / 223.0 ms), and `response` is the undamped period,
    /// longer than either, so none of the three numbers stands in for another.
    @Test func settlingIsNotTheFirstNinetyPercentCrossing() throws {
        let crossings: [LAAInteractionMotion.Role: Double] = [.button: 111.5, .bar: 172.4, .week: 223.0]
        for role in LAAInteractionMotion.Role.allCases {
            let spring = LAAInteractionMotion.spring(role)
            let crossing = Self.firstCrossingMs(spring, level: 0.9)
            let expected = try #require(crossings[role])
            #expect(abs(crossing - expected) <= 0.25, "\(role) first 90 % at \(crossing) ms")
            for hz in [60.0, 90.0, 120.0] {
                let settles = Self.sampled(spring, hz: hz).settlesMs
                #expect(crossing < settles, "\(role) \(hz) Hz")
                #expect(settles < spring.response * 1000, "\(role) \(hz) Hz")
            }
        }
    }

    @Test func reduceMotionNeverSprings() {
        for role in LAAInteractionMotion.Role.allCases {
            let spring = LAAInteractionMotion.spring(role)
            #expect(LAAInteractionMotion.animation(role, reduceMotion: false)
                    == .spring(response: spring.response, dampingFraction: spring.dampingFraction))
            #expect(LAAInteractionMotion.animation(role, reduceMotion: false, reduced: .crossFade)
                    == .spring(response: spring.response, dampingFraction: spring.dampingFraction))
            #expect(LAAInteractionMotion.animation(role, reduceMotion: true) == nil)
            #expect(LAAInteractionMotion.animation(role, reduceMotion: true, reduced: .instant) == nil)
            #expect(LAAInteractionMotion.animation(role, reduceMotion: true, reduced: .crossFade)
                    == .easeInOut(duration: 0.15))
        }
        #expect(LAAInteractionMotion.reducedCrossFadeDuration == 0.15)
    }
}
