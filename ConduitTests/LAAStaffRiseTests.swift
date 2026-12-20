#if LAA_BUILD
import CoreGraphics
import XCTest
@testable import Conduit

final class LAAStaffRiseTests: XCTestCase {
    private typealias Scrub = LAAStaffRiseModel.Scrub

    func testIdleAndHeldPositionsNeverPlayAndScrubbingIsReversible() {
        var scrub = Scrub()
        scrub.advance(seconds: 60)
        XCTAssertEqual(scrub, Scrub())
        XCTAssertFalse(scrub.needsFrames)
        let travel = Scrub.travel(height: 844)
        scrub.begin()
        for p in [0.12, 0.28, 0.48, 0.72, 0.92, 1, 0.72, 0.28, 0] {
            scrub.drag(up: (p * travel) / travel)
            scrub.advance(seconds: 30)
            XCTAssertEqual(scrub.progress, p, accuracy: 1e-10)
            XCTAssertFalse(scrub.needsFrames)
            XCTAssertFalse(scrub.entered)
        }
    }

    func testOvertravelIsBoundedAndDoesNotAccumulateOnReversal() {
        var scrub = Scrub()
        scrub.begin()
        scrub.drag(up: -0.1)
        let near = scrub.overtravel
        XCTAssertLessThan(near, 0)
        scrub.drag(up: -10)
        XCTAssertEqual(scrub.progress, 0)
        XCTAssertLessThan(scrub.overtravel, near)
        XCTAssertGreaterThan(scrub.overtravel, -0.085)
        scrub.drag(up: 10)
        XCTAssertEqual(scrub.progress, 1)
        XCTAssertGreaterThan(scrub.overtravel, 0)
        XCTAssertLessThan(scrub.overtravel, 0.085)
        scrub.drag(up: 0.25)
        XCTAssertEqual(scrub.overtravel, 0)
        XCTAssertEqual(scrub.progress, 0.25)
    }

    func testPartialReleaseAndCancellationHoldStageAndOnlyTopUnlocks() {
        for (position, velocity, cancelled, enters) in [
            (0.499, 0.0, false, false), (0.5, 0, false, false), (0.19, 2.2, false, false),
            (0.78, -2, false, false), (0.72, 3, true, false), (0.983, 2.0, false, false),
            (LAAStaffRiseModel.veilClear, 0, false, true), (1.3, 0, false, true), (-0.2, 0, false, false)
        ] {
            for rate in [60, 120] {
                var scrub = Scrub()
                scrub.begin()
                scrub.drag(up: position)
                scrub.release(velocity: velocity, cancelled: cancelled)
                let held = enters ? 1.0 : min(1, max(0, position))
                for _ in 0..<rate {
                    scrub.advance(seconds: 1 / Double(rate))
                    XCTAssertEqual(scrub.progress, held, accuracy: 1e-10)
                }
                XCTAssertEqual(scrub.entered, enters)
                XCTAssertFalse(scrub.needsFrames)
            }
        }
    }

    func testWheelFollowsImpulsesHoldsMidwayAndUnlocksAtTop() {
        var scrub = Scrub()
        scrub.wheel(up: 0.3)
        scrub.advance(seconds: 1 / 60)
        XCTAssertGreaterThan(scrub.progress, 0)
        XCTAssertLessThan(scrub.progress, 0.3)
        scrub.wheel(up: 0.4)
        for _ in 0..<12 { scrub.advance(seconds: 1 / 60) }
        XCTAssertTrue(scrub.needsFrames)
        let captured = scrub.progress
        scrub.begin()
        scrub.wheel(up: 1)
        scrub.drag(up: -0.2)
        scrub.advance(seconds: 1)
        XCTAssertEqual(scrub.progress, captured - 0.2, accuracy: 1e-10)
        scrub.release(velocity: -4)
        let heldAfterRelease = scrub.progress
        for _ in 0..<60 { scrub.advance(seconds: 1 / 60) }
        XCTAssertEqual(scrub.progress, heldAfterRelease, accuracy: 1e-10)
        XCTAssertFalse(scrub.entered)
        XCTAssertFalse(scrub.needsFrames)

        // Stopping a wheel scroll midway freezes at that position without entering.
        var midWheel = Scrub()
        midWheel.wheel(up: 0.6)
        for _ in 0..<60 { midWheel.advance(seconds: 1 / 60) }
        XCTAssertFalse(midWheel.entered)
        XCTAssertFalse(midWheel.needsFrames)
        XCTAssertEqual(midWheel.progress, 0.6, accuracy: 0.02)

        // Repeated wheel impulses past veilClear commit immediately when scrolled to the top.
        var continuous = Scrub()
        continuous.wheel(up: 1.5)
        for _ in 0..<10 {
            continuous.advance(seconds: 1 / 60)
            if continuous.entered { break }
            continuous.wheel(up: 0.05)
        }
        XCTAssertTrue(continuous.entered)
        XCTAssertEqual(continuous.progress, 1)
        XCTAssertFalse(continuous.needsFrames)

        // Fractional wheel goals between veilClear (0.984) and 1 must also commit immediately.
        var fractional = Scrub()
        fractional.wheel(up: 432.0 / 440.0)
        for frame in 0..<40 {
            fractional.advance(seconds: 1 / 60)
            if fractional.entered { break }
            if frame % 6 == 5 { fractional.wheel(up: 1.0 / 440.0) }
        }
        XCTAssertTrue(fractional.entered)
        XCTAssertEqual(fractional.progress, 1)
        XCTAssertFalse(fractional.needsFrames)
    }

    func testSkipConditionsAndDirectAccessibleEntry() {
        func eligible(excluding flag: Int) -> Bool {
            LAAStaffRiseModel.eligible(phone: flag != 1, interrupted: flag == 2, voiceOver: flag == 3,
                                       reduceMotion: flag == 4, reduceTransparency: flag == 5,
                                       increaseContrast: flag == 6, lowPower: flag == 7)
        }
        XCTAssertTrue(eligible(excluding: 0))
        for flag in 1...7 { XCTAssertFalse(eligible(excluding: flag)) }
        var scrub = Scrub()
        scrub.wheel(up: 0.1)
        scrub.enter()
        scrub.begin()
        scrub.drag(up: -1)
        XCTAssertTrue(scrub.entered)
        XCTAssertFalse(scrub.needsFrames)
        XCTAssertEqual(scrub.progress, 1)
    }

    func testDomeRisesFromBottomAndCompressesIntoCentralOrb() {
        let size = CGSize(width: 440, height: 956)
        let start = LAAStaffRiseModel.domeState(at: 0.02, size: size)
        let mid = LAAStaffRiseModel.domeState(at: 0.16, size: size)
        let settled = LAAStaffRiseModel.domeState(at: 0.32, size: size)

        XCTAssertGreaterThan(start.centerYFraction, 0.90)
        XCTAssertGreaterThan(start.diameter, 400)
        XCTAssertLessThan(mid.centerYFraction, start.centerYFraction)
        XCTAssertLessThan(mid.diameter, start.diameter)
        XCTAssertGreaterThan(mid.chromaticIntensity, 0.5)
        XCTAssertEqual(settled.centerYFraction, LAAStaffRiseModel.orbCenterY, accuracy: 0.01)
        XCTAssertEqual(settled.diameter, LAAStaffRiseModel.orbRestDiameter, accuracy: 2.0)
        XCTAssertGreaterThan(settled.plusOpacity, 0.5)
    }

    func testFountainEmitsAllStaffAndGlassDropsUpwardFromCentralOrb() {
        let emittedStaff = Set(LAAStaffRiseModel.items.compactMap { item -> LAAStaff? in
            if case .staff(let staff) = item.payload { return staff }
            return nil
        })
        XCTAssertEqual(emittedStaff, Set(LAAStaff.allCases), "Every bundled 3D staff mascot must appear in the launch fountain")

        let glassDropCount = LAAStaffRiseModel.items.filter { $0.payload == .glassDrop }.count
        XCTAssertGreaterThanOrEqual(glassDropCount, 4, "Liquid Glass droplets must accompany the 3D staff fountain")
        XCTAssertGreaterThanOrEqual(LAAStaffRiseModel.items.count, 30, "Fountain should feel abundant across overlapping waves")

        // Verify both back-depth (behind orb) and front-depth (in front of orb) layers exist.
        XCTAssertTrue(LAAStaffRiseModel.items.contains { $0.depth < 0 })
        XCTAssertTrue(LAAStaffRiseModel.items.contains { $0.depth > 0 })

        for item in LAAStaffRiseModel.items {
            let born = LAAStaffRiseModel.particleState(for: item, at: item.spawn + 0.005)
            let peak = LAAStaffRiseModel.particleState(for: item, at: item.spawn + item.flight * 0.5)
            let exit = LAAStaffRiseModel.particleState(for: item, at: item.spawn + item.flight * 0.96)
            XCTAssertEqual(born.xFraction, LAAStaffRiseModel.orbCenterX, accuracy: 0.08, "Item \(item.id) should emerge from the central orb")
            XCTAssertEqual(born.yFraction, LAAStaffRiseModel.orbCenterY, accuracy: 0.06, "Item \(item.id) should start at the central orb")
            XCTAssertLessThan(peak.yFraction, born.yFraction, "Item \(item.id) must rise upward from the orb")
            XCTAssertLessThan(exit.yFraction, 0.0, "Item \(item.id) must clear past the top edge")
        }
    }

    func testLensCrownNeverReversesDuringTheLiftOnSmallAndLargePhones() {
        // Sample the entire manual lift independent of elapsed time or refresh rate.
        for size in [CGSize(width: 320, height: 568), CGSize(width: 393, height: 852), CGSize(width: 440, height: 956)] {
            var previous = size.height
            for sample in 0...303 {
                let progress = Double(sample) / 1000
                let lens = LAAStaffRiseModel.domeState(at: progress, size: size)
                let crown = size.height * lens.centerYFraction - lens.diameter / 2
                XCTAssertLessThanOrEqual(crown, previous, "The leading edge must rise continuously, including during compression")
                previous = crown
            }
            XCTAssertLessThan(previous, size.height * 0.45)
        }
    }

    func testScrollHasNoReverseMotionOrGapAndLeavesNoParticlesAtHandoff() {
        let items = LAAStaffRiseModel.items
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        for item in items {
            var previous = LAAStaffRiseModel.orbCenterY
            for frame in 0...174 {
                let state = LAAStaffRiseModel.particleState(for: item, at: Double(frame) / 174)
                XCTAssertLessThanOrEqual(state.yFraction, previous)
                XCTAssertTrue((0...1).contains(state.opacity))
                previous = state.yFraction
                if frame == 174 { XCTAssertFalse(state.visible) }
            }
        }
        for frame in 80...131 {
            let visible = items.filter { item in
                let state = LAAStaffRiseModel.particleState(for: item, at: Double(frame) / 174)
                return state.opacity > 0.5 && (0...0.42).contains(state.yFraction)
            }
            XCTAssertGreaterThanOrEqual(visible.count, 10, "The scroll should remain populated between waves")
        }
    }

    func testWordmarkBlurDissolvesBeforeFountainAndVeilClearsAtEnd() {
        let initialTitle = LAAStaffRiseModel.titleState(at: 0.04)
        let fadingTitle = LAAStaffRiseModel.titleState(at: 0.16)
        let goneTitle = LAAStaffRiseModel.titleState(at: 0.27)
        XCTAssertGreaterThan(initialTitle.opacity, 0.9)
        XCTAssertGreaterThan(fadingTitle.blur, 4.0)
        XCTAssertEqual(goneTitle.opacity, 0.0, accuracy: 0.001)

        XCTAssertEqual(LAAStaffRiseModel.backdropOpacity(at: 1.0), 0.0, accuracy: 0.001)
        XCTAssertEqual(LAAStaffRiseModel.domeState(at: 1.0, size: CGSize(width: 440, height: 956)).overallOpacity, 0.0, accuracy: 0.001)
    }
}
#endif
