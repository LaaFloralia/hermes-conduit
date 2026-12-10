#if LAA_BUILD
import XCTest
@testable import Conduit

/// Iris P2 (2026-12-09): the Day timeline scrolled `hour-N` to the viewport top
/// at the hour rule itself, so the gutter label centred on that rule lost its
/// top half under the All Day divider (`05:00`). Anchors now start `topInset`
/// above the rule, leaving the whole label inside the viewport.
@MainActor
final class LAATodayTimelineScrollAnchorTests: XCTestCase {
    /// `.note` gutter labels are well under 2 × topInset (12 pt) tall.
    private let labelHalfHeight = 8.0

    func testEveryHourLabelSitsBelowTheScrolledViewportTop() {
        let plan = LAATodayOverlapPacking.pack(items: [], maxColumns: 2, canvasWidth: 360)
        let scale = plan.scale
        XCTAssertEqual(scale.topInset, LAATodayOverlapPacking.defaultTopInset)
        for hour in 0..<24 {
            let viewportTop = LAATodayTimelineScrollAnchors.anchorTop(hour: hour, scale: scale)
            let labelCenter = scale.y(for: Double(hour * 60))
            XCTAssertEqual(labelCenter - viewportTop, scale.topInset, accuracy: 1e-6, "hour \(hour)")
            XCTAssertGreaterThanOrEqual(labelCenter - labelHalfHeight - viewportTop, 0, "hour \(hour) label clipped")
        }
    }

    func testAnchorsAreMonotonicAndFitTheCanvasWithStretchedSegments() {
        let items = (0..<4).map { index in
            LAATodayOverlapItem(id: "e\(index)", startMinutes: 5 * 60 + Double(index) * 5, endMinutes: 5 * 60 + Double(index) * 5 + 10)
        }
        let scale = LAATodayOverlapPacking.pack(items: items, maxColumns: 2, canvasWidth: 360).scale
        var previous = -1.0
        for hour in 0...24 {
            let top = LAATodayTimelineScrollAnchors.anchorTop(hour: hour, scale: scale)
            XCTAssertGreaterThanOrEqual(top, previous, "hour \(hour)")
            XCTAssertLessThanOrEqual(top, scale.totalHeight, "hour \(hour)")
            previous = top
        }
        XCTAssertEqual(LAATodayTimelineScrollAnchors.anchorTop(hour: 0, scale: scale), 0, accuracy: 1e-6)
        let fiveAM = LAATodayTimelineScrollAnchors.anchorTop(hour: 5, scale: scale)
        XCTAssertEqual(scale.y(for: 300) - fiveAM, scale.topInset, accuracy: 1e-6)
    }
}
#endif
