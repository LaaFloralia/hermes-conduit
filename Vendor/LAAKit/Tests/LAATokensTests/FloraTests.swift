import SwiftUI
import XCTest
@testable import LAATokens

final class FloraTests: XCTestCase {
    func testEveryGlyphParsesInsideTheGridAndUsesSeveralColours() {
        XCTAssertGreaterThanOrEqual(LAAFloraData.glyphs.count, 71)
        for (name, glyph) in LAAFloraData.glyphs {
            XCTAssertGreaterThan(glyph.duration, 0.2, name)
            XCTAssertLessThanOrEqual(glyph.duration, 0.85, name)
            XCTAssertGreaterThanOrEqual(Set(glyph.layers.map(\.paint)).count, 2, "\(name) is one colour")
            XCTAssertTrue(glyph.layers.contains { $0.motion != nil }, "\(name) does not move")
            for layer in glyph.layers {
                let box = LAASVGPath.parse(layer.data).boundingRect
                XCTAssertFalse(box.isNull || box.isEmpty && layer.stroke == nil, name)
                XCTAssertTrue(CGRect(x: 0.5, y: 0.5, width: 23, height: 23).contains(box), "\(name) leaves the grid: \(box)")
            }
        }
    }

    func testMotionStartsAndEndsExactly() {
        XCTAssertEqual(LAAFloraMotion.settle(0), 0)
        XCTAssertEqual(LAAFloraMotion.settle(1), 1)
        XCTAssertGreaterThan(LAAFloraMotion.settle(0.75), 1)
        for glyph in LAAFloraData.glyphs.values {
            for motion in glyph.layers.compactMap(\.motion) {
                XCTAssertLessThan(motion.start, motion.end)
                XCTAssertLessThanOrEqual(motion.end, 1.001)
                let rest = motion.transform(1)
                XCTAssertEqual(rest.a, 1, accuracy: 1e-9); XCTAssertEqual(rest.b, 0, accuracy: 1e-9)
                XCTAssertEqual(rest.tx, 0, accuracy: 1e-9); XCTAssertEqual(rest.ty, 0, accuracy: 1e-9)
                XCTAssertEqual(motion.trimEnd(1), 1, accuracy: 1e-9)
            }
        }
    }

    func testSymbolsPointAtGlyphsAndLeaveSignsAlone() {
        for (symbol, glyph) in LAAFloraData.symbols { XCTAssertNotNil(LAAFloraData.glyphs[glyph], symbol) }
        for sign in ["trash", "checkmark", "xmark", "chevron.right", "exclamationmark.triangle", "arrow.up", "play.fill", "paperplane"] {
            XCTAssertNil(LAAFloraData.symbols[sign], sign)
        }
    }

    /// Both can sit on one screen, so they must not be the same drawing.
    func testSyncAndRefreshAreDifferentDrawings() throws {
        let paths = { (name: String) in try XCTUnwrap(LAAFloraData.glyphs[name]).layers.map(\.data) }
        XCTAssertNotEqual(try paths("sync"), try paths("refresh"))
    }

    func testConceptsUsedAsTabsHaveGlyphs() {
        for icon in [LAAIcon.chat, .work, .calendar, .studio, .usage, .brain, .image] { XCTAssertTrue(LAAFloraIcon.has(icon.rawValue)) }
        XCTAssertTrue(LAAFloraIcon.has("focus"))
    }

    func testMixing() {
        XCTAssertEqual(LAARGB(0x000000).mixed(with: LAARGB(0xFFFFFF), 0).hex, "#000000")
        XCTAssertEqual(LAARGB(0x000000).mixed(with: LAARGB(0xFFFFFF), 1).hex, "#FFFFFF")
    }

    @MainActor func testArtworkDrawsMoreThanOneHue() throws {
        let renderer = ImageRenderer(content: LAAFloraArtwork(LAAFloraData.glyphs["focus"]!, size: 48, selected: true).foregroundStyle(.black))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var seen = Set<Int>()
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] == 255 {
            seen.insert(Int(pixels[i]) / 24 << 16 | Int(pixels[i + 1]) / 24 << 8 | Int(pixels[i + 2]) / 24)
        }
        XCTAssertGreaterThanOrEqual(seen.count, 5)
    }
}
