@testable import LAAKit
import LAATokens
import Testing
#if canImport(AppKit)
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

    #if canImport(AppKit)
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
    /// The number is drawn on `accentFill`, the only fill the tokens promise 4.5:1 for `onAccent` on.
    @MainActor @Test func prominentCountIsDrawnOnTheAccentFill() throws {
        /// The colour at the top centre: inside the fill, above the number.
        func top(_ view: some View) throws -> NSColor {
            let bitmap = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: view).cgImage))
            return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 1))
        }
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let palette = LAAPalette(theme: theme, dark: dark)
                let badge = LAANotificationBadge(count: 100, separationRing: false)
                    .environment(\.laaPalette, palette)
                    .environment(\.colorScheme, dark ? .dark : .light)
                #expect(try top(badge) == top(palette.accentFill.frame(width: 30, height: 18)), "\(theme.id) dark \(dark)")
            }
        }
    }

    /// Drawn, not computed: the count leaves the tab's icon readable, and no count draws nothing.
    @MainActor @Test(arguments: [0, 2, 12, 120]) func tabCountIsDrawnBesideTheIcon(count: Int) throws {
        let icon = LAATabBarToken.icon, canvas = CGSize(width: 140, height: 80)
        func pixels(_ count: Int) throws -> NSBitmapImageRep {
            let view = Color.white.frame(width: icon, height: icon)
                .overlay(alignment: .topTrailing) { LAATabCount(count: count) }
                .frame(width: canvas.width, height: canvas.height).background(.white)
            return NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: view).cgImage))
        }
        let drawn = try pixels(count)
        var changed: CGRect = .null
        for y in 0..<drawn.pixelsHigh {
            for x in 0..<drawn.pixelsWide {
                guard let color = drawn.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      color.redComponent + color.greenComponent + color.blueComponent < 2.5 else { continue }
                changed = changed.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        guard count > 0 else { #expect(changed.isNull); return }
        let box = CGRect(x: (canvas.width - icon) / 2, y: (canvas.height - icon) / 2, width: icon, height: icon)
        let covered = changed.intersection(box)
        #expect(changed.midX > box.maxX && changed.midY < box.minY)
        #expect(covered.isNull || covered.width * covered.height < 0.05 * box.width * box.height)
    }
    #endif
}
