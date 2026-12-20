#if LAA_BUILD
import CoreGraphics
import SwiftUI
import UIKit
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
        // Zero-drag tap or partial upward scrolls (even with strong upward velocity) must hold
        // at the released position without snapping to 1 or auto-entering.
        for (position, velocity, cancelled, expectedProgress, enters) in [
            (0.0,   0.0, false, 0.0,   false),
            (0.19,  2.2, false, 0.19,  false),
            (0.499, 0.0, false, 0.499, false),
            (0.50,  0.0, false, 0.50,  false),
            (0.50,  3.0, false, 0.50,  false),
            (0.78, -2.0, false, 0.78,  false),
            (0.95,  4.0, false, 0.95,  false),
            (0.983, 0.0, false, 0.983, false),
            (0.99,  3.0, true,  0.99,  false),
            (0.984, 0.0, false, 1.0,   true),
            (1.0,   0.0, false, 1.0,   true),
            (1.3,   0.0, false, 1.0,   true),
            (-0.2,  0.0, false, 0.0,   false)
        ] {
            for rate in [60, 120] {
                var scrub = Scrub()
                scrub.begin()
                scrub.drag(up: position)
                scrub.release(velocity: velocity, cancelled: cancelled)
                for _ in 0..<rate {
                    scrub.advance(seconds: 1 / Double(rate))
                }
                XCTAssertEqual(scrub.entered, enters, "pos=\(position) vel=\(velocity) cancelled=\(cancelled)")
                XCTAssertEqual(scrub.progress, expectedProgress, accuracy: 0.001, "pos=\(position)")
                XCTAssertFalse(scrub.needsFrames)
            }
        }

        // Continuing a second upward scroll from a held mid-scroll position unlocks once reaching the end.
        var multiSwipe = Scrub()
        multiSwipe.begin()
        multiSwipe.drag(up: 0.45)
        multiSwipe.release(velocity: 1.5)
        XCTAssertFalse(multiSwipe.entered)
        XCTAssertEqual(multiSwipe.progress, 0.45, accuracy: 1e-10)
        multiSwipe.begin()
        multiSwipe.drag(up: 0.55)
        XCTAssertFalse(multiSwipe.entered)
        multiSwipe.release(velocity: 0.0)
        XCTAssertTrue(multiSwipe.entered)
        XCTAssertEqual(multiSwipe.progress, 1.0)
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
        for _ in 0..<60 { scrub.advance(seconds: 1 / 60) }
        XCTAssertFalse(scrub.entered)
        XCTAssertEqual(scrub.progress, max(0, captured - 0.2), accuracy: 0.001)
        XCTAssertFalse(scrub.needsFrames)

        // A partial wheel scroll (0.6 total) holds at 0.6 and does NOT auto-enter.
        var partial = Scrub()
        partial.wheel(up: 0.6)
        for _ in 0..<60 { partial.advance(seconds: 1 / 60) }
        XCTAssertFalse(partial.entered)
        XCTAssertEqual(partial.progress, 0.6, accuracy: 0.002)
        XCTAssertFalse(partial.needsFrames)

        // Continuing wheel scroll past unlockThreshold commits immediately.
        partial.wheel(up: 0.45)
        for _ in 0..<60 {
            partial.advance(seconds: 1 / 60)
            if partial.entered { break }
        }
        XCTAssertTrue(partial.entered)
        XCTAssertEqual(partial.progress, 1)
        XCTAssertFalse(partial.needsFrames)

        // Repeated wheel impulses past veilClear must commit immediately rather than swallowing taps while transparent.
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

    func testBackSphereVisibleAndLiquidGlassDispersionSustainedInBothLightAndDark() {
        let size = CGSize(width: 440, height: 956)
        for isDark in [false, true] {
            XCTAssertGreaterThan(LAAStaffRiseModel.globeOpacity(at: 0.0, isDark: isDark), 0.35)
            XCTAssertGreaterThan(LAAStaffRiseModel.globeOpacity(at: 0.35, isDark: isDark), 0.95)
            XCTAssertGreaterThan(LAAStaffRiseModel.globeOpacity(at: 0.70, isDark: isDark), 0.95)
            XCTAssertEqual(LAAStaffRiseModel.globeOpacity(at: 1.0, isDark: isDark), 0.0, accuracy: 0.001)
        }
        for progress in [0.05, 0.16, 0.35, 0.55, 0.75] {
            let dome = LAAStaffRiseModel.domeState(at: progress, size: size)
            XCTAssertGreaterThan(dome.chromaticIntensity, 0.30, "Chromatic glass refraction should stay active at t=\(progress)")
        }
        XCTAssertEqual(LAAStaffRiseModel.domeState(at: 1.0, size: size).chromaticIntensity, 0.0, accuracy: 0.001)
    }

    func testGateArmsOnColdLaunchOnceAndDismisses() {
        // Normal iOS cold launch: .inactive -> .active stays armed at generation 0 until dismissed.
        var normal = LAAStaffRiseGate()
        XCTAssertTrue(normal.isArmed)
        XCTAssertFalse(normal.isDismissed)
        XCTAssertEqual(normal.generation, 0)
        XCTAssertFalse(normal.scenePhaseDidChange(.inactive, interrupted: false))
        XCTAssertTrue(normal.isArmed)
        XCTAssertEqual(normal.generation, 0)
        XCTAssertFalse(normal.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertTrue(normal.isArmed)
        XCTAssertEqual(normal.generation, 0)

        // Dismissing with a mismatched generation is ignored.
        normal.dismiss(generation: 1)
        XCTAssertTrue(normal.isArmed)

        // Dismissing generation 0 marks the gate dismissed permanently.
        normal.dismiss(generation: 0)
        XCTAssertEqual(normal.phase, .dismissed)
        XCTAssertTrue(normal.isDismissed)
        XCTAssertFalse(normal.isArmed)
        XCTAssertEqual(normal.generation, 0)

        // Immediate .active cold launch also stays armed at generation 0 and dismisses cleanly.
        var immediate = LAAStaffRiseGate()
        XCTAssertFalse(immediate.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertTrue(immediate.isArmed)
        XCTAssertEqual(immediate.generation, 0)
        immediate.dismiss(generation: immediate.generation)
        XCTAssertEqual(immediate.phase, .dismissed)
        XCTAssertFalse(immediate.isArmed)
    }

    func testGateNeverRearmsAfterDismissOnAnyScenePhaseTransition() {
        var gate = LAAStaffRiseGate()
        gate.scenePhaseDidChange(.active, interrupted: false)
        gate.dismiss(generation: gate.generation)
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.isArmed)

        // background -> active does NOT re-trigger.
        XCTAssertFalse(gate.scenePhaseDidChange(.background, interrupted: false))
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.isArmed)
        XCTAssertFalse(gate.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.isArmed)
        XCTAssertEqual(gate.generation, 0)

        // background -> inactive -> active does NOT re-trigger.
        XCTAssertFalse(gate.scenePhaseDidChange(.background, interrupted: false))
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.scenePhaseDidChange(.inactive, interrupted: false))
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.isArmed)
        XCTAssertEqual(gate.generation, 0)

        // active -> inactive -> active does NOT re-trigger (including repeated interruptions).
        for interruptedDuringInactive in [false, true, false, true] {
            XCTAssertFalse(gate.scenePhaseDidChange(.inactive, interrupted: interruptedDuringInactive))
            XCTAssertEqual(gate.phase, .dismissed)
            XCTAssertFalse(gate.isArmed)
            XCTAssertFalse(gate.scenePhaseDidChange(.active, interrupted: false))
            XCTAssertEqual(gate.phase, .dismissed)
            XCTAssertFalse(gate.isArmed)
            XCTAssertEqual(gate.generation, 0)
        }
    }

    func testGateSuppressesColdLaunchInterruptionAndNeverRearmsWhenCleared() {
        // Interrupted at .inactive (call, login, sheet, deep link, pending notification/voice intent).
        var interruptedAtInactive = LAAStaffRiseGate()
        XCTAssertFalse(interruptedAtInactive.scenePhaseDidChange(.inactive, interrupted: true))
        XCTAssertEqual(interruptedAtInactive.phase, .dismissed)
        XCTAssertFalse(interruptedAtInactive.isArmed)
        XCTAssertFalse(interruptedAtInactive.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertFalse(interruptedAtInactive.scenePhaseDidChange(.background, interrupted: false))
        XCTAssertFalse(interruptedAtInactive.scenePhaseDidChange(.inactive, interrupted: false))
        XCTAssertFalse(interruptedAtInactive.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertEqual(interruptedAtInactive.phase, .dismissed)
        XCTAssertEqual(interruptedAtInactive.generation, 0)

        // Interrupted at .active.
        var interruptedAtActive = LAAStaffRiseGate()
        XCTAssertFalse(interruptedAtActive.scenePhaseDidChange(.active, interrupted: true))
        XCTAssertEqual(interruptedAtActive.phase, .dismissed)
        XCTAssertFalse(interruptedAtActive.isArmed)
        XCTAssertFalse(interruptedAtActive.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertFalse(interruptedAtActive.scenePhaseDidChange(.background, interrupted: false))
        XCTAssertFalse(interruptedAtActive.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertEqual(interruptedAtActive.phase, .dismissed)
        XCTAssertEqual(interruptedAtActive.generation, 0)

        // Background cold launch (silent push / HealthKit / Watch wake) dismisses and never re-arms on foreground.
        var backgroundLaunch = LAAStaffRiseGate()
        XCTAssertFalse(backgroundLaunch.scenePhaseDidChange(.background, interrupted: false))
        XCTAssertEqual(backgroundLaunch.phase, .dismissed)
        XCTAssertFalse(backgroundLaunch.isArmed)
        XCTAssertFalse(backgroundLaunch.scenePhaseDidChange(.inactive, interrupted: false))
        XCTAssertEqual(backgroundLaunch.phase, .dismissed)
        XCTAssertFalse(backgroundLaunch.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertEqual(backgroundLaunch.phase, .dismissed)
        XCTAssertFalse(backgroundLaunch.isArmed)
        XCTAssertEqual(backgroundLaunch.generation, 0)
    }

    func testGateDismissesMidScrubOnBackgroundAndNeverRearms() {
        var gate = LAAStaffRiseGate()
        var scrub = Scrub()
        scrub.begin()
        scrub.drag(up: 0.48)
        scrub.release(velocity: 0)
        XCTAssertEqual(scrub.progress, 0.48, accuracy: 1e-10)

        XCTAssertFalse(gate.scenePhaseDidChange(.background, interrupted: false))
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.isArmed, "Mid-scrub overlay must unmount on .background so display links stop")

        // Late .onDisappear or subsequent foreground return must stay dismissed.
        gate.dismiss(generation: 0)
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.scenePhaseDidChange(.inactive, interrupted: false))
        XCTAssertFalse(gate.scenePhaseDidChange(.active, interrupted: false))
        XCTAssertEqual(gate.phase, .dismissed)
        XCTAssertFalse(gate.isArmed)
        XCTAssertEqual(gate.generation, 0)
    }

    @MainActor
    func testCanvasSnapshotsLightAndDarkAcrossScroll() throws {
        let resolver = StaffAssetResolver.bundled
        for isDark in [false, true] {
            let art = try XCTUnwrap(LAAStaffRiseArt.prepare(isDark: isDark) {
                resolver.resolve(profile: "laa-" + $0.rawValue).avatar
            })
            let label = isDark ? "dark" : "light"
            for progress in [0.05, 0.16, 0.45] {
                let view = LAAStaffRiseCanvas(progress: progress, art: art)
                    .frame(width: 393, height: 852)
                    .environment(\.colorScheme, isDark ? .dark : .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage, "Failed to render \(label) at \(progress)")
                XCTAssertEqual(image.size.width, 393, accuracy: 1)
                XCTAssertEqual(image.size.height, 852, accuracy: 1)
                let attachment = XCTAttachment(image: image)
                attachment.name = String(format: "staff-rise-%@-%.2f", label, progress)
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
#endif
