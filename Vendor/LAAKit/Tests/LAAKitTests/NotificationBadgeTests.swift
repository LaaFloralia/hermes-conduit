import LAAKit
import Testing
#if os(macOS)
import AppKit
import SwiftUI
#endif

struct NotificationBadgeTests {
    @Test func canonicalCountLabel() {
        for count in [-1, 0] { #expect(LAANotificationBadge.label(for: count) == nil) }
        #expect(LAANotificationBadge.label(for: 1) == "1")
        #expect(LAANotificationBadge.label(for: 9) == "9")
        #expect(LAANotificationBadge.label(for: 10) == "10")
        #expect(LAANotificationBadge.label(for: 99) == "99")
        #expect(LAANotificationBadge.label(for: 100) == "99+")
        #expect(LAANotificationBadge.label(for: Int.max) == "99+")
    }

    #if os(macOS)
    @MainActor @Test func layoutKeepsTheHeightAndAddsOnlyTheOptionalRing() {
        func size(_ count: Int, _ size: LAANotificationBadgeSize = .standard, ring: Bool = false) -> CGSize {
            NSHostingView(rootView: LAANotificationBadge(count: count, size: size, separationRing: ring)).fittingSize
        }
        #expect(size(0) == .zero)
        #expect(size(1) == CGSize(width: 18, height: 18))
        #expect(size(9, .compact) == CGSize(width: 16, height: 16))
        #expect(size(1, ring: true) == CGSize(width: 21, height: 21))
        #expect(size(10).width > 18 && size(10).height == 18)
        #expect(size(100).width > size(10).width && size(100).height == 18)
    }
    @MainActor @Test func badgesGrowOutwardAboveBothGlyphs() {
        let widths = [1, 10, 100].map { count in
            NSHostingView(rootView: LAANotificationBadge(count: count, size: .standard)).fittingSize
        }
        for (glyph, visual, pitch, chrome) in [(24.0, 24.0, 45.0, false), (20.0, 36.0, 44.0, true)] {
            let glyphInset = (visual - glyph) / 2
            let current = CGRect(x: glyphInset, y: glyphInset, width: glyph, height: glyph)
            let next = current.offsetBy(dx: pitch, dy: 0)
            let anchorX = visual - LAAGlassTabBarLayout.badgeLeadingInset
            let anchorY = glyphInset - (chrome ? 1.5 : 0)
            let rects = widths.map { CGRect(origin: CGPoint(x: anchorX, y: anchorY - $0.height), size: $0) }
            func covers(_ badge: CGRect, _ glyph: CGRect) -> Bool {
                let shared = badge.intersection(glyph)
                return !shared.isNull && shared.width > 0 && shared.height > 0
            }
            #expect(rects.allSatisfy { $0.minX == anchorX && !covers($0, current) && !covers($0, next) })
            #expect(rects[0].maxX < rects[1].maxX && rects[1].maxX < rects[2].maxX)
        }
    }
    #endif
}
