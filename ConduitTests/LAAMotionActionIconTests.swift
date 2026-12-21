#if LAA_BUILD && DEBUG
import LAAKit
import XCTest
@testable import Conduit

final class LAAMotionActionIconTests: XCTestCase {
    func testAllFourteenKindsExist() {
        let expected: [String] = [
            "call", "search", "new", "refresh", "close", "filter", "settings",
            "fast", "favorite", "lock", "share", "back", "next", "send"
        ]
        XCTAssertEqual(LAAMotionActionKind.allCases.count, 14)
        XCTAssertEqual(LAAMotionActionKind.allCases.map(\.rawValue), expected)
        for kind in LAAMotionActionKind.allCases {
            XCTAssertGreaterThanOrEqual(kind.duration, 0.16)
            XCTAssertLessThanOrEqual(kind.duration, 0.24)
        }
        XCTAssertEqual(LAAMotionActionKind.allCases.filter(\.isToggle), [.fast, .favorite, .lock])
        XCTAssertEqual(LAAMotionActionKind.allCases.filter(\.mirrorsInRTL), [.back, .next])
    }

    func testResolverEnumMappings() {
        let cases: [(LAAIcon, LAAMotionActionKind)] = [
            (.call, .call), (.search, .search), (.new, .new), (.refresh, .refresh),
            (.close, .close), (.filter, .filter), (.settings, .settings),
            (.favorite, .favorite), (.lock, .lock), (.share, .share),
            (.back, .back), (.send, .send)
        ]
        for (icon, kind) in cases {
            let spec = LAAMotionActionSpec.resolve(icon: icon, systemName: "")
            XCTAssertEqual(spec?.kind, kind, "enum \(icon)")
        }
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: .favorite, systemName: "")?.selected, false)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: .lock, systemName: "")?.open, false)
    }

    func testResolverStringMappings() {
        let cases: [(String, LAAMotionActionKind)] = [
            ("phone", .call), ("phone.fill", .call),
            ("magnifyingglass", .search),
            ("plus", .new),
            ("arrow.clockwise", .refresh),
            ("xmark", .close), ("xmark.circle", .close), ("xmark.circle.fill", .close),
            ("slider.horizontal.3", .filter), ("line.3.horizontal.decrease", .filter),
            ("line.3.horizontal.decrease.circle", .filter),
            ("line.3.horizontal.decrease.circle.fill", .filter),
            ("gear", .settings), ("gearshape", .settings), ("gearshape.fill", .settings),
            ("bolt", .fast), ("bolt.fill", .fast),
            ("star", .favorite), ("star.fill", .favorite),
            ("lock", .lock), ("lock.fill", .lock), ("lock.open", .lock), ("lock.open.fill", .lock),
            ("square.and.arrow.up", .share), ("square.and.arrow.up.fill", .share),
            ("chevron.left", .back), ("chevron.backward", .back),
            ("chevron.right", .next), ("chevron.forward", .next),
            ("paperplane", .send), ("paperplane.fill", .send)
        ]
        for (name, kind) in cases {
            let spec = LAAMotionActionSpec.resolve(icon: nil, systemName: name)
            XCTAssertEqual(spec?.kind, kind, "string \(name)")
        }
    }

    func testResolverStateFlags() {
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "star")?.selected, false)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "star.fill")?.selected, true)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "bolt")?.selected, false)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "bolt.fill")?.selected, true)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "lock")?.open, false)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "lock.fill")?.open, false)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "lock.open")?.open, true)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "lock.open.fill")?.open, true)
    }

    func testResolverSendContext() {
        XCTAssertNil(LAAMotionActionSpec.resolve(icon: nil, systemName: "arrow.up"))
        XCTAssertNil(LAAMotionActionSpec.resolve(icon: nil, systemName: "arrow.up", sendContext: false))
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: nil, systemName: "arrow.up", sendContext: true)?.kind, .send)
    }

    func testResolverNonMatches() {
        let nonMatches = [
            "stop.fill", "photo", "phone.down", "phone.down.fill", "video", "video.fill",
            "arrow.up.circle", "arrow.up.circle.fill", "star.circle", "lock.slash",
            "gearshape.2", "plus.circle", "magnifyingglass.circle", "chevron.up",
            "paperplane.circle", "xmark.octagon", "arrow.clockwise.circle", "bolt.circle"
        ]
        for name in nonMatches {
            XCTAssertNil(LAAMotionActionSpec.resolve(icon: nil, systemName: name), "non-match \(name)")
        }
    }

    func testResolverEnumWinsOverString() {
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: .favorite, systemName: "star.fill")?.selected, false)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: .lock, systemName: "lock.open.fill")?.open, false)
        XCTAssertEqual(LAAMotionActionSpec.resolve(icon: .new, systemName: "stop.fill")?.kind, .new)
        XCTAssertNil(LAAMotionActionSpec.resolve(icon: .more, systemName: "plus"))
    }

    func testCubicBezierEasingBoundsAndMonotonicity() {
        XCTAssertEqual(LAAMotionActionEasing.value(0), 0, accuracy: 1e-9)
        XCTAssertEqual(LAAMotionActionEasing.value(1), 1, accuracy: 1e-9)
        var previous = 0.0
        for step in 0...100 {
            let t = Double(step) / 100
            let value = LAAMotionActionEasing.value(t)
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThanOrEqual(value, 1)
            XCTAssertGreaterThanOrEqual(value, previous - 1e-9, "monotonic at \(t)")
            previous = value
        }
        XCTAssertGreaterThan(LAAMotionActionEasing.value(0.5), 0.5)
    }
}
#endif
