#if LAA_BUILD && DEBUG && canImport(UIKit)
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// Isolated ImageRenderer fixtures for the production action glyphs, tab
/// artwork and chrome button. No source parsing, windows, timers or file I/O.
@MainActor
final class LAAMotionFixtureRenderTests: XCTestCase {
    private let palette = LAAPalette(theme: LAAThemeSets.set(id: nil), dark: false)
    private let cell = CGSize(width: 64, height: 64)

    func testActionGlyphFixturesCoverIdleInteractiveAndReducedMotionAtIPhoneAndMacSizes() throws {
        let sizes: [(String, CGFloat)] = [("iphone-20pt", CGFloat(LAAIconSize.default)), ("mac-16pt", CGFloat(LAAIconSize.inline))]
        let stroke = CGFloat(LAAStroke.icon) * LAAType.platformScale
        for (name, size) in sizes {
            for kind in LAAMotionActionKind.allCases {
                let idleSpec = LAAMotionActionSpec(kind: kind)
                let active = activeSpec(for: kind)
                let idle = try render(canvas(LAAMotionActionIcon(spec: idleSpec, size: size).foregroundStyle(palette.text)), size: cell)
                let mid = try render(canvas(drawing(active, 0.5, size: size, stroke: stroke).foregroundStyle(palette.text)), size: cell)
                let reduced = try render(canvas(LAAMotionActionIcon(spec: active, size: size).foregroundStyle(palette.text), reduceMotion: true), size: cell)
                let settled = try render(canvas(drawing(active, 1, size: size, stroke: stroke).foregroundStyle(palette.text)), size: cell)
                if kind == .lock {
                    // Lock's p=0.5 leg retraction is hidden by the same-color body edge at 20pt; p=0.85 shows the gap.
                    let late = try render(canvas(drawing(active, 0.85, size: size, stroke: stroke).foregroundStyle(palette.text)), size: cell)
                    XCTAssertTrue(diff(idle, mid) > 0 || diff(idle, late) > 0, "action lock \(name) must show visible motion at 0.5 or 0.85")
                    XCTAssertGreaterThan(diff(idle, settled), 0, "action lock \(name) settled state must differ from idle")
                } else {
                    XCTAssertGreaterThan(diff(idle, mid), 0, "action \(kind.rawValue) \(name) mid-impulse 0.5 must differ from idle")
                    if kind == .fast || kind == .favorite {
                        XCTAssertGreaterThan(diff(idle, settled), 0, "action \(kind.rawValue) \(name) settled state must differ from idle")
                    }
                }
                XCTAssertEqual(diff(reduced, settled), 0, "action \(kind.rawValue) \(name) reduced motion must equal settled active")
            }
            let sheet = VStack(spacing: 4) { ForEach(LAAMotionActionKind.allCases) { self.actionRow($0, size: size, stroke: stroke) } }
            let sheetSize = CGSize(width: 148, height: CGFloat(LAAMotionActionKind.allCases.count) * 48 + 16)
            attach(try render(canvas(sheet, size: sheetSize), size: sheetSize, scale: 1), name: "action-sheet-\(name)")
        }
    }

    /// What the icon draws at one moment: its Floralia glyph, or the older sign for the kinds that stay signs.
    @ViewBuilder private func drawing(_ spec: LAAMotionActionSpec, _ progress: Double, size: CGFloat, stroke: CGFloat) -> some View {
        if let flora = spec.flora, let glyph = LAAFloraData.glyphs[flora] {
            LAAFloraArtwork(glyph, size: Double(size), progress: progress)
        } else {
            LAAMotionActionArtwork(kind: spec.kind, selected: spec.selected, open: spec.open, progress: progress, size: size,
                                   direction: .engage, strokeWidth: stroke)
        }
    }

    func testNavigationTabFixturesCoverIdleInteractiveAndReducedMotionAtIPhoneAndMacSizes() throws {
        let sizes: [(String, CGFloat)] = [("iphone-24pt", CGFloat(LAAIconSize.tab)), ("mac-18pt", CGFloat(LAAIconSize.row))]
        for (name, size) in sizes {
            for tab in LAATab.destinations {
                let glyph = try XCTUnwrap(LAAFloraData.glyphs[tab.flora], "tab \(tab.rawValue) has no Floralia glyph")
                XCTAssertNotEqual(tab.flora, "favorite", "tab \(tab.rawValue) must not borrow the star")
                XCTAssertNotEqual(tab.flora, "terminal", "tab \(tab.rawValue) must not borrow the terminal")
                let unselected = try render(canvas(LAAFloraArtwork(glyph, size: size, selected: false, progress: 1).foregroundStyle(palette.textMuted)), size: cell)
                let selected = try render(canvas(LAAFloraArtwork(glyph, size: size, selected: true, progress: 1).foregroundStyle(palette.accent)), size: cell)
                let mid = try render(canvas(LAAFloraArtwork(glyph, size: size, selected: true, progress: 0.5).foregroundStyle(palette.accent)), size: cell)
                let reduced = try render(canvas(LAAFloraIcon(tab.flora, size: size, selected: true).foregroundStyle(palette.accent), reduceMotion: true), size: cell)
                XCTAssertGreaterThan(diff(unselected, selected), 0, "tab \(tab.rawValue) \(name) unselected must differ from selected")
                XCTAssertGreaterThan(diff(mid, selected), 0, "tab \(tab.rawValue) \(name) progress 0.5 must differ from progress 1")
                XCTAssertEqual(diff(reduced, selected), 0, "tab \(tab.rawValue) \(name) Reduce Motion still must equal progress 1")
                XCTAssertGreaterThanOrEqual(distinctHues(selected), 3, "tab \(tab.rawValue) \(name) selected artwork must draw at least 3 distinct hues")
            }
            let sheet = VStack(spacing: 4) { ForEach(LAATab.destinations) { self.tabRow($0, size: size) } }
            let sheetSize = CGSize(width: 148, height: CGFloat(LAATab.destinations.count) * 48 + 16)
            attach(try render(canvas(sheet, size: sheetSize), size: sheetSize, scale: 1), name: "tab-sheet-\(name)")
        }
    }

    func testChromeButtonFixturesCoverIdleAndReducedMotionAtPlatformSize() throws {
        let button = LAAChromeIconButton(icon: .call, label: "Call", tint: palette.accent) {}
        let idle = try render(canvas(button), size: cell)
        let reduced = try render(canvas(button, reduceMotion: true), size: cell)
        XCTAssertEqual(diff(idle, reduced), 0, "chrome button must be stable at rest under reduced motion")
        let blank = try render(canvas(EmptyView()), size: cell)
        XCTAssertGreaterThan(diff(idle, blank), 0, "chrome button must render visible content")
        let sheet = HStack(spacing: 8) {
            button
            LAAChromeIconSurface(icon: .call, tint: palette.accent, impulse: 0)
            LAAChromeIconSurface(systemName: "arrow.up", tint: palette.accent, sendContext: true)
        }
        let sheetSize = CGSize(width: 208, height: 80)
        attach(try render(canvas(sheet, size: sheetSize), size: sheetSize, scale: 1), name: "chrome-sheet-\(LAAPlatform.current == .mac ? "mac" : "iphone")")
    }

    func testFixtureMetricsMatchIPhoneAndMacTokens() {
        XCTAssertEqual(LAAControl.IPhone.iconButton.visual, 36)
        XCTAssertEqual(LAAControl.IPhone.iconButton.icon, 20)
        XCTAssertEqual(LAAControl.IPhone.hitArea, 44)
        XCTAssertEqual(LAAControl.Mac.iconButton.visual, 28)
        XCTAssertEqual(LAAControl.Mac.iconButton.icon, 16)
        XCTAssertEqual(LAAControl.Mac.hitArea, 28)
        XCTAssertEqual(LAAIconSize.tab, 24)
        XCTAssertEqual(LAAIconSize.row, 18)
        XCTAssertEqual(LAAIconSize.default, 20)
        XCTAssertEqual(LAAIconSize.inline, 16)
        XCTAssertEqual(LAAMotionActionKind.allCases.count, 14)
        XCTAssertEqual(LAATab.destinations.count, 5)
        let metrics = LAAButtonMetrics.chromeIcon
        let mac = LAAPlatform.current == .mac
        XCTAssertEqual(metrics.visual, CGFloat(mac ? LAAControl.Mac.iconButton.visual : LAAControl.IPhone.iconButton.visual) * LAAType.platformScale, accuracy: 0.001)
        XCTAssertEqual(metrics.glyph, CGFloat(mac ? LAAControl.Mac.iconButton.icon : LAAControl.IPhone.iconButton.icon) * LAAType.platformScale, accuracy: 0.001)
        XCTAssertEqual(LAAButtonMetrics.chromeSurfaceHit, mac ? metrics.visual : CGFloat(LAAControl.IPhone.hitArea), accuracy: 0.001)
    }

    private func activeSpec(for kind: LAAMotionActionKind) -> LAAMotionActionSpec {
        switch kind {
        case .fast, .favorite: return LAAMotionActionSpec(kind: kind, selected: true)
        case .lock: return LAAMotionActionSpec(kind: .lock, open: true)
        default: return LAAMotionActionSpec(kind: kind)
        }
    }

    private func actionRow(_ kind: LAAMotionActionKind, size: CGFloat, stroke: CGFloat) -> some View {
        let active = activeSpec(for: kind)
        // Lock's p=0.5 leg retraction is hidden by the same-color body edge at 20pt; p=0.85 shows the gap.
        let sample: CGFloat = kind == .lock ? 0.85 : 0.5
        return HStack(spacing: 4) {
            LAAMotionActionIcon(spec: LAAMotionActionSpec(kind: kind), size: size).foregroundStyle(palette.text)
            LAAMotionActionArtwork(kind: kind, selected: active.selected, open: active.open, progress: sample, size: size, direction: .engage, strokeWidth: stroke).foregroundStyle(palette.text)
            LAAMotionActionIcon(spec: active, size: size).foregroundStyle(palette.text).environment(\.laaForceReduceMotion, true)
        }.frame(width: 132, height: 44)
    }

    private func tabRow(_ tab: LAATab, size: CGFloat) -> some View {
        HStack(spacing: 4) {
            LAAFloraIcon(tab.flora, size: size, selected: false).foregroundStyle(palette.textMuted)
            if let glyph = LAAFloraData.glyphs[tab.flora] {
                LAAFloraArtwork(glyph, size: size, selected: true, progress: 0.5).foregroundStyle(palette.accent)
                LAAFloraArtwork(glyph, size: size, selected: true, progress: 1).foregroundStyle(palette.accent).environment(\.laaForceReduceMotion, true)
            }
        }.frame(width: 132, height: 44)
    }

    private func canvas<V: View>(_ content: V, size: CGSize? = nil, reduceMotion: Bool = false) -> some View {
        let resolved = size ?? cell
        return content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.bg)
            .environment(\.laaPalette, palette)
            .environment(\.colorScheme, .light)
            .environment(\.scenePhase, .active)
            .environment(\.laaVisibleActive, true)
            .environment(\.laaForceReduceMotion, reduceMotion)
            .environment(\.laaForceReduceTransparency, true)
            .frame(width: resolved.width, height: resolved.height)
    }

    private func render<V: View>(_ view: V, size: CGSize, scale: CGFloat = 2) throws -> UIImage {
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        renderer.isOpaque = true
        let cg = try XCTUnwrap(renderer.cgImage, "ImageRenderer produced no image")
        return UIImage(cgImage: cg, scale: scale, orientation: .up)
    }

    private func attach(_ image: UIImage, name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func diff(_ a: UIImage, _ b: UIImage) -> Int {
        guard let x = bytes(a), let y = bytes(b), x.count == y.count else { return -1 }
        var n = 0
        for i in stride(from: 0, to: x.count, by: 4) where x[i] != y[i] || x[i + 1] != y[i + 1] || x[i + 2] != y[i + 2] || x[i + 3] != y[i + 3] { n += 1 }
        return n
    }

    /// How many distinct hue bins (30° each) carry at least 4 opaque pixels.
    private func distinctHues(_ image: UIImage) -> Int {
        guard let pixels = bytes(image) else { return 0 }
        var bins = [Int](repeating: 0, count: 12)
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 200 {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b), chroma = high - low
            guard chroma > 0.08 else { continue }
            var hue: Double
            if high == r { hue = ((g - b) / chroma).truncatingRemainder(dividingBy: 6) }
            else if high == g { hue = (b - r) / chroma + 2 }
            else { hue = (r - g) / chroma + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
            bins[min(11, Int(hue * 12))] += 1
        }
        return bins.filter { $0 >= 4 }.count
    }

    private func bytes(_ image: UIImage) -> [UInt8]? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? data : nil
    }
}
#endif
