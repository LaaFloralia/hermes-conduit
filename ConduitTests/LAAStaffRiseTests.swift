#if LAA_BUILD
import CoreGraphics
import XCTest
@testable import Conduit

final class LAAStaffRiseTests: XCTestCase {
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
