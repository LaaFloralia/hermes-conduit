import Foundation
import SwiftUI
import Testing
@testable import LAAKit

struct MotionGlyphTests {
    /// One entry of the Web twin's `MOTION_ICONS` table, read from the real file so the two systems cannot drift.
    struct WebGlyph {
        var ink = ""
        var part = ""
        var wash: String?
        var dot: String?
        var move = ""
        var at: [Double]?
    }

    static let webTwin = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("web/components/motion-icons.js")

    static func webGlyphs() throws -> [String: WebGlyph] {
        let source = try String(contentsOf: webTwin, encoding: .utf8)
        let entry = /^\s*([a-z]+): \{ (.+) \},?\s*$/
        let field = /([a-z]+): '([^']*)'/
        let origin = /at: \[([0-9.]+), ([0-9.]+)\]/
        var result: [String: WebGlyph] = [:]
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            guard let match = text.wholeMatch(of: entry) else { continue }
            var glyph = WebGlyph()
            for hit in String(match.2).matches(of: field) {
                let value = String(hit.2)
                switch String(hit.1) {
                case "ink": glyph.ink = value
                case "part": glyph.part = value
                case "wash": glyph.wash = value
                case "dot": glyph.dot = value
                case "move": glyph.move = value
                default: break
                }
            }
            if let hit = text.firstMatch(of: origin) {
                glyph.at = [Double(hit.1) ?? .nan, Double(hit.2) ?? .nan]
            }
            result[String(match.1)] = glyph
        }
        return result
    }

    /// Every glyph's layers parse with the kit's SVG path parser to a non-empty path that stays on the 24 grid.
    @Test func everyGlyphParsesInsideTheGrid() {
        #expect(LAAMotionGlyph.allCases.count == 9)
        for glyph in LAAMotionGlyph.allCases {
            for role in LAAMotionGlyphRole.allCases {
                guard let data = glyph.pathData(for: role) else { continue }
                #expect(!data.isEmpty, "\(glyph.rawValue).\(role.rawValue) is empty")
                let path = LAASVGPath.parse(data)
                #expect(!path.isEmpty, "\(glyph.rawValue).\(role.rawValue) parsed to nothing")
                let box = path.boundingRect
                #expect(box.minX >= -0.001 && box.minY >= -0.001 && box.maxX <= 24.001 && box.maxY <= 24.001,
                        "\(glyph.rawValue).\(role.rawValue) leaves the 24 grid: \(box)")
            }
            #expect(!LAASVGPath.parse(glyph.ink).isEmpty)
            #expect(!LAASVGPath.parse(glyph.part).isEmpty)
        }
    }

    /// The Swift path strings are the Web twin's, byte for byte, and so are the move and the origin.
    @Test func pathDataMatchesTheWebTwin() throws {
        let web = try Self.webGlyphs()
        #expect(web.count >= LAAMotionGlyph.allCases.count)
        for glyph in LAAMotionGlyph.allCases {
            let entry = try #require(web[glyph.rawValue], "missing in motion-icons.js: \(glyph.rawValue)")
            #expect(glyph.ink == entry.ink, "\(glyph.rawValue).ink")
            #expect(glyph.part == entry.part, "\(glyph.rawValue).part")
            #expect(glyph.wash == entry.wash, "\(glyph.rawValue).wash")
            #expect(glyph.dot == entry.dot, "\(glyph.rawValue).dot")
            #expect(glyph.move.rawValue == entry.move, "\(glyph.rawValue).move")
            if let at = entry.at {
                #expect(glyph.origin.x == at[0] && glyph.origin.y == at[1], "\(glyph.rawValue).at")
            } else {
                #expect(glyph.origin == CGPoint(x: 12, y: 12), "\(glyph.rawValue) default origin")
            }
        }
    }

    /// Progress 0 and 1 (and every sample between, and nonsense values) stay finite; 1 is the resting pose.
    @Test func progressEndsAreFiniteAndOneIsRest() {
        for glyph in LAAMotionGlyph.allCases {
            for p in [0.0, 0.1, 0.3, 0.5, 0.65, 0.78, 0.9, 1.0, -1.0, 2.0, Double.nan, .infinity, -.infinity] {
                let pose = glyph.pose(progress: p)
                #expect(pose.offsetX.isFinite && pose.offsetY.isFinite && pose.scaleX.isFinite
                        && pose.scaleY.isFinite && pose.rotation.isFinite && pose.trim.isFinite,
                        "\(glyph.rawValue) at \(p)")
                #expect(pose.trim >= 0 && pose.trim <= 1, "\(glyph.rawValue) trim at \(p)")
                #expect(pose.scaleX > 0 && pose.scaleY > 0, "\(glyph.rawValue) scale at \(p)")
            }
            #expect(glyph.pose(progress: 1) == .rest, "\(glyph.rawValue) is not at rest at the end")
            #expect(glyph.pose(progress: 0).offsetX.isFinite && glyph.pose(progress: 0).trim.isFinite)
            #expect(glyph.duration > 0)
            #expect(!glyph.pose(progress: 1).isDisplaced)
        }
    }

    /// Each glyph moves with its own move, the part always moves and the ink never does.
    @Test func everyGlyphHasItsOwnMovement() {
        for glyph in LAAMotionGlyph.allCases {
            let samples = (0...20).map { Double($0) / 20 }
            #expect(samples.contains(where: { glyph.pose(progress: $0).isDisplaced }), "\(glyph.rawValue) never moves")
            #expect(!glyph.moves(.ink))
            #expect(glyph.moves(.part))
            // A wash or dot only moves when the Web twin's selectors say so.
            if glyph.wash != nil { #expect(glyph.moves(.wash) == [.hop, .rise, .slide, .look, .settle].contains(glyph.move)) }
            if glyph.dot != nil { #expect(glyph.moves(.dot) == [.swing, .rise, .blink, .look].contains(glyph.move)) }
        }
        #expect(LAAMotionGlyph.chart.move == .draw)
        #expect(LAAMotionGlyph.today.move == .hop)
        #expect(LAAMotionGlyph.chains.move == .settle)
        #expect(LAAMotionGlyph.bots.move == .blink)
        #expect(LAAMotionGlyph.records.move == .settle)
        #expect(LAAMotionGlyph.playbook.move == .draw)
        #expect(LAAMotionGlyph.automated.move == .settle)
        #expect(LAAMotionGlyph.finance.move == .draw)
        #expect(LAAMotionGlyph.thesis.move == .look)
        // A draw glyph trims its stroke; nothing else does.
        for glyph in LAAMotionGlyph.allCases {
            #expect((glyph.pose(progress: 0.5).trim < 1) == (glyph.move == .draw))
        }
    }

    /// The bar draws the ink mask in `accent` and the part mask in `second`: no role may appear in both.
    @Test func inkAndPartLayersNeverShareARole() {
        let inkLayer = LAAMotionGlyphArtwork.Layer.ink
        let partLayer = LAAMotionGlyphArtwork.Layer.part
        for role in LAAMotionGlyphRole.allCases {
            #expect(!(inkLayer.admits(role) && partLayer.admits(role)), "\(role) is drawn in both layers")
            #expect(LAAMotionGlyphArtwork.Layer.whole.admits(role))
        }
        #expect(inkLayer.admits(.ink))
        #expect(!inkLayer.admits(.part) && !inkLayer.admits(.wash) && !inkLayer.admits(.dot))
        #expect(partLayer.admits(.part) && partLayer.admits(.wash) && partLayer.admits(.dot))
        #expect(!partLayer.admits(.ink))
        for glyph in LAAMotionGlyph.allCases {
            #expect(!glyph.ink.isEmpty && !glyph.part.isEmpty)
            #expect(glyph.ink != glyph.part, "\(glyph.rawValue): ink and part are the same path")
        }
    }

    /// Reduce Motion never displaces anything: the glyph changes colour and stays put.
    @Test func reduceMotionNeverDisplaces() {
        for glyph in LAAMotionGlyph.allCases {
            for p in [0.0, 0.25, 0.5, 0.65, 0.78, 1.0] {
                let pose = glyph.pose(progress: p, reduceMotion: true)
                #expect(pose == .rest, "\(glyph.rawValue) displaced at \(p) under Reduce Motion")
                #expect(!pose.isDisplaced)
            }
        }
    }

    /// The cache renders the still pair for a cold glyph, prepares a strip asynchronously, and purge drops
    /// everything so the next appearance prepares again (memory warning).
    @MainActor
    @Test func cacheRendersStillPreparesStripAndPurges() async throws {
        let cache = LAAMotionTabCache()
        #expect(cache.still(for: .chart, scale: 2) != nil)
        #expect(cache.strip(for: .chart, scale: 2) == nil)
        await cache.prepare(scale: 2, glyphs: [.chart, .bots], moving: true)
        let chart = cache.strip(for: .chart, scale: 2)
        let bots = cache.strip(for: .bots, scale: 2)
        #expect(chart != nil && chart!.count > 1)
        #expect(bots != nil && bots!.count > 1)
        // One frame per 1/60 s of the glyph's own duration, plus the resting last frame.
        #expect(chart?.count == Int(ceil(LAAMotionGlyph.frameRate * LAAMotionGlyph.chart.duration)) + 1)
        #expect(bots?.count == Int(ceil(LAAMotionGlyph.frameRate * LAAMotionGlyph.bots.duration)) + 1)
        // The strip is the real move: a draw glyph's part is empty at frame 0 and drawn at the end, the
        // bot's eyes squeeze at 78 % of its blink, and the ink mask is the same in every frame.
        let chartFrames = try #require(chart)
        let chartAlpha = chartFrames.map { Self.alpha($0.part) }
        #expect(Self.coverage(chartAlpha.first ?? nil) == 0)
        #expect(Self.coverage(chartAlpha.last ?? nil) > 0.05)
        #expect(Set(chartFrames.map { Self.alpha($0.ink) ?? [] }).count == 1)
        let botFrames = try #require(bots)
        let n = Double(botFrames.count - 1)
        let blinkIndex = (0...Int(n)).min { a, b in
            abs(LAAMotionGlyph.curve.value(at: Double(a) / n) - 0.78)
                < abs(LAAMotionGlyph.curve.value(at: Double(b) / n) - 0.78)
        } ?? 0
        #expect(Self.coverage(Self.alpha(botFrames[blinkIndex].part)) < Self.coverage(Self.alpha(botFrames[0].part)) / 2)
        #expect(Set(botFrames.map { Self.alpha($0.ink) ?? [] }).count == 1)
        // The still pair is the regular glyph and the resting selected pair.
        let still = try #require(cache.still(for: .chart, scale: 2))
        #expect(Self.coverage(Self.alpha(still.regular)) > 0.1)
        #expect(Self.coverage(Self.alpha(still.selected.ink)) > 0.1)
        #expect(Self.coverage(Self.alpha(still.selected.part)) > 0.05)
        cache.purge()
        #expect(cache.strip(for: .chart, scale: 2) == nil)
        #expect(cache.purgeCount == 1)
        #expect(cache.still(for: .chart, scale: 2) != nil)
    }

    /// The RGBA pixels of one rendered template mask, drawn into our own bitmap through
    /// `render(rasterizationScale:renderer:)` (the same path the bar's cache uses).
    @MainActor
    static func pixels(_ glyph: LAAMotionGlyph, selected: Bool, progress: Double,
                       layer: LAAMotionGlyphArtwork.Layer, reduceMotion: Bool = false) -> [UInt8]? {
        let side = 24.0
        let scale: CGFloat = 2
        let view = LAAMotionGlyphArtwork(glyph, selected: selected, progress: progress, layer: layer,
                                         reduceMotion: reduceMotion)
            .foregroundStyle(Color.primary)
            .frame(width: side, height: side)
        let renderer = ImageRenderer(content: view)
        var pixels: [UInt8]?
        renderer.render(rasterizationScale: scale) { size, draw in
            let w = Int((size.width * scale).rounded())
            let h = Int((size.height * scale).rounded())
            guard w > 0, h > 0 else { return }
            var data = [UInt8](repeating: 0, count: w * h * 4)
            data.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.scaleBy(x: scale, y: scale)
                draw(ctx)
            }
            pixels = data
        }
        return pixels
    }

    /// Fraction of pixels a mask paints (alpha > 0).
    static func coverage(_ pixels: [UInt8]?) -> Double {
        guard let pixels, !pixels.isEmpty else { return -1 }
        var covered = 0
        for i in stride(from: 3, to: pixels.count, by: 4) where pixels[i] > 0 { covered += 1 }
        return Double(covered) / Double(pixels.count / 4)
    }

    /// Alpha channel of a rendered mask as a 1-byte-per-pixel array, for coverage checks.
    @MainActor
    static func alpha(_ cg: CGImage?) -> [UInt8]? {
        guard let cg else { return nil }
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var alpha = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { alpha[i] = pixels[i * 4 + 3] }
        return alpha
    }

    /// The still glyph, the ink mask and the part mask all paint something; the ink mask never moves and a
    /// draw glyph's part mask is empty before its draw starts. The cache's own mask keeps the same pixels.
    @MainActor
    @Test func renderedMasksHaveContent() {
        for glyph in LAAMotionGlyph.allCases {
            #expect(Self.coverage(Self.pixels(glyph, selected: false, progress: 0, layer: .whole)) > 0,
                    "\(glyph.rawValue) still")
            #expect(Self.coverage(Self.pixels(glyph, selected: true, progress: 1, layer: .ink)) > 0,
                    "\(glyph.rawValue) ink")
            #expect(Self.coverage(Self.pixels(glyph, selected: true, progress: 1, layer: .part)) > 0,
                    "\(glyph.rawValue) part")
            #expect(Self.pixels(glyph, selected: true, progress: 0.4, layer: .ink)
                    == Self.pixels(glyph, selected: true, progress: 1, layer: .ink), "\(glyph.rawValue) ink moved")
            if glyph.move == .draw {
                #expect(Self.coverage(Self.pixels(glyph, selected: true, progress: 0, layer: .part)) == 0,
                        "\(glyph.rawValue) part is drawn before its draw starts")
            }
        }
        // The cache's production path returns fresh pixels on every call, never the previous render's.
        for _ in 0..<3 {
            let part0 = LAAMotionTabCache.mask(.chart, selected: true, progress: 0, layer: .part, scale: 2)
            let ink1 = LAAMotionTabCache.mask(.chart, selected: true, progress: 1, layer: .ink, scale: 2)
            let part0Again = LAAMotionTabCache.mask(.chart, selected: true, progress: 0, layer: .part, scale: 2)
            #expect(Self.coverage(Self.alpha(part0)) == 0)
            #expect(Self.coverage(Self.alpha(ink1)) > 0.1)
            #expect(Self.coverage(Self.alpha(part0Again)) == 0)
        }
    }

    /// Reduce Motion is colour only, in pixels: at any progress the part mask is identical to the resting one.
    @MainActor
    @Test func reduceMotionRendersTheRestingPart() {
        for glyph in LAAMotionGlyph.allCases {
            let resting = Self.pixels(glyph, selected: true, progress: 1, layer: .part)
            #expect(Self.coverage(resting) > 0, "\(glyph.rawValue) rest")
            for p in [0.0, 0.3, 0.5, 0.78] {
                #expect(Self.pixels(glyph, selected: true, progress: p, layer: .part, reduceMotion: true) == resting,
                        "\(glyph.rawValue) displaced at \(p) under Reduce Motion")
            }
        }
    }

    /// The tab type names a glyph and carries the kit's title and badge; the bar modifier takes the kit's
    /// parameters, so a host swaps `laaGlassTabBar` for `laaMotionGlassTabBar` without touching the card.
    @Test func tabCarriesGlyphTitleAndBadge() {
        let tabs = [LAAMotionGlassTab("today", title: "Today", glyph: .today, badge: 2),
                    LAAMotionGlassTab("bots", title: "Bots", glyph: .bots)]
        #expect(tabs.map(\.id) == ["today", "bots"])
        #expect(tabs.map(\.glyph) == [.today, .bots])
        #expect(tabs[0].badge == 2 && tabs[1].badge == 0)
        #expect(tabs[0].title == "Today")
    }
}
