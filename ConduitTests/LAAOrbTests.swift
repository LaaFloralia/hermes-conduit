#if LAA_BUILD && DEBUG
import LAAKit
import Metal
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// The particle orb and the composer's static glass face.
@MainActor
final class LAAOrbTests: XCTestCase {
    func testKitOrbKeepsTheHostSlotAtRowAndHeroSizes() {
        for diameter: CGFloat in [LAATranscriptMetrics.thoughtOrb, 120] {
            let renderer = ImageRenderer(content: LAAOrbView(state: .speaking, level: 1, diameter: diameter))
            renderer.render { size, _ in
                XCTAssertEqual(size, CGSize(width: diameter, height: diameter))
            }
        }
    }

    func testBurstOrbAndShimmerTextAndLoadingDotsRenderAtExactDimensions() {
        for style in [ColorScheme.light, .dark] {
            for state: LAAOrbState in [.idle, .thinking, .tool, .listening, .speaking] {
                let burst = LAABurstOrbView(state: state, level: 0.7, size: 24, isOnScreen: false)
                    .environment(\.colorScheme, style)
                let renderer = ImageRenderer(content: burst)
                renderer.render { size, _ in
                    XCTAssertEqual(size, CGSize(width: 24, height: 24))
                }
            }
            let shimmer = Text(verbatim: "考え中")
                .modifier(LAAShimmerTextModifier(active: true))
                .environment(\.colorScheme, style)
            ImageRenderer(content: shimmer).render { size, _ in
                XCTAssertGreaterThan(size.width, 0)
                XCTAssertGreaterThan(size.height, 0)
            }
        }
        XCTAssertEqual(LAATranscriptMetrics.thoughtOrb, 24 * LAATranscriptMetrics.scale)
        XCTAssertEqual(LAATranscriptMetrics.thoughtTextSize, 14 * LAATranscriptMetrics.scale)
    }

    func testOrbStyleDefaultsToGlowingBurstAndPersistsSelection() throws {
        let suite = "laa.appearance-test.orb.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = LAAOrbStyleStore(defaults: defaults)
        XCTAssertEqual(store.style, .glowingBurst)
        XCTAssertEqual(LAAOrbStyleStore.storedStyle(in: defaults), .glowingBurst)

        store.select(.classic)
        XCTAssertEqual(store.style, .classic)
        XCTAssertEqual(LAAOrbStyleStore.storedStyle(in: defaults), .classic)

        let reloaded = LAAOrbStyleStore(defaults: defaults)
        XCTAssertEqual(reloaded.style, .classic)

        defaults.set("unknown-orb-style", forKey: LAAOrbStyleStore.defaultsKey)
        reloaded.reload()
        XCTAssertEqual(reloaded.style, .glowingBurst)
    }

    func testOrbViewPreservesExactLayoutFrameForBothStyles() {
        for style in LAAOrbStyle.allCases {
            for diameter: CGFloat in [20, 24, 32, 160] {
                let orb = LAAOrbView(state: .thinking, level: 0.4, diameter: diameter, isOnScreen: false, styleOverride: style)
                let renderer = ImageRenderer(content: orb)
                renderer.render { size, _ in
                    XCTAssertEqual(size, CGSize(width: diameter, height: diameter))
                }
            }
        }
    }

    func testGlowingBurstParametersCoverAllStatesAndPowerModes() {
        XCTAssertEqual(MemoryLayout<LAABurstOrbUniforms>.stride, 48, "16-byte aligned 3x float4 Metal uniform layout")
        XCTAssertGreaterThanOrEqual(LAAGlowingParticleBurstMetrics.canvasScale, 1.8)

        let idle = LAAGlowingBurstParameters.target(for: .idle, level: 0)
        let thinking = LAAGlowingBurstParameters.target(for: .thinking, level: 0)
        let tool = LAAGlowingBurstParameters.target(for: .tool, level: 0)
        let listeningLow = LAAGlowingBurstParameters.target(for: .listening, level: -1)
        let listeningHigh = LAAGlowingBurstParameters.target(for: .listening, level: 2.5)
        let speaking = LAAGlowingBurstParameters.target(for: .speaking, level: 0.8)

        XCTAssertLessThan(idle.speed, thinking.speed)
        XCTAssertLessThan(idle.burstRadius, thinking.burstRadius)
        XCTAssertGreaterThan(tool.turbulence, thinking.turbulence)
        XCTAssertEqual(listeningLow.audioLevel, 0.0)
        XCTAssertEqual(listeningHigh.audioLevel, 1.0)
        XCTAssertGreaterThan(speaking.burstRadius, idle.burstRadius)

        XCTAssertEqual(LAAGlowingBurstParameters.framesPerSecond(animates: true, lowPower: false, thermalState: .nominal), 60)
        XCTAssertEqual(LAAGlowingBurstParameters.framesPerSecond(animates: true, lowPower: true, thermalState: .nominal), 20)
        XCTAssertEqual(LAAGlowingBurstParameters.framesPerSecond(animates: true, lowPower: false, thermalState: .serious), 30)
        XCTAssertEqual(LAAGlowingBurstParameters.framesPerSecond(animates: false, lowPower: false, thermalState: .nominal), 0)
    }

    /// Verifies the restored Hortensia Thinking orb geometry and palettes directly
    /// on the compiled Metal shader: incandescent central core, open contrasty
    /// mid-zone, distinct spherical outer particle contour at r ~ 0.85..1.00,
    /// clean zero-alpha outer quad perimeter, and preserved Light/Dark palettes.
    func testThinkingOrbRestoresParticleContourAndCoreWhilePreservingPalettes() throws {
        let pipeline = try XCTUnwrap(LAAGlowingParticleBurstPipeline.shared, "Metal pipeline required")
        let size = 256
        let canvasScale: Float = Float(LAAGlowingParticleBurstMetrics.canvasScale)

        for isDark in [false, true] {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            let texture = try XCTUnwrap(pipeline.device.makeTexture(descriptor: desc))
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store

            let params = LAAGlowingBurstParameters.target(for: .thinking, level: 0)
            var uniforms = LAABurstOrbUniforms(
                resolution: SIMD2<Float>(Float(size), Float(size)),
                time: LAAGlowingParticleBurstMetrics.stillFrameTime,
                diameterPt: 120,
                canvasScale: canvasScale,
                intensity: params.intensity,
                burstRadius: params.burstRadius,
                turbulence: params.turbulence,
                audioLevel: params.audioLevel,
                isDark: isDark ? 1.0 : 0.0,
                stateMode: params.stateMode,
                reduceMotion: 0.0
            )
            let cmd = try XCTUnwrap(pipeline.commandQueue.makeCommandBuffer())
            let enc = try XCTUnwrap(cmd.makeRenderCommandEncoder(descriptor: pass))
            enc.setRenderPipelineState(pipeline.state)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<LAABurstOrbUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()

            var pixels = [UInt8](repeating: 0, count: size * size * 4)
            texture.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)

            var coreAlphaSum = 0.0, coreCount = 0
            var midAlphaSum = 0.0, midCount = 0
            var contourAlphaSum = 0.0, contourCount = 0
            var contourPeakAlpha = 0.0
            var farEdgeMaxAlpha = 0.0
            var sumR = 0.0, sumG = 0.0, sumB = 0.0

            for y in 0..<size {
                for x in 0..<size {
                    let nx = ((Float(x) + 0.5) / Float(size) * 2.0 - 1.0) * canvasScale
                    let ny = ((Float(y) + 0.5) / Float(size) * 2.0 - 1.0) * canvasScale
                    let r = hypot(nx, ny)
                    let idx = (y * size + x) * 4
                    let b = Double(pixels[idx]) / 255.0
                    let g = Double(pixels[idx + 1]) / 255.0
                    let red = Double(pixels[idx + 2]) / 255.0
                    let a = Double(pixels[idx + 3]) / 255.0

                    if r < 0.22 {
                        coreAlphaSum += a; coreCount += 1
                    } else if r >= 0.54 && r <= 0.72 {
                        midAlphaSum += a; midCount += 1
                    } else if r >= 0.85 && r <= 1.01 {
                        contourAlphaSum += a; contourCount += 1
                        contourPeakAlpha = max(contourPeakAlpha, a)
                    } else if r > 1.75 {
                        farEdgeMaxAlpha = max(farEdgeMaxAlpha, a)
                    }
                    if r <= 1.05 && a > 0.1 {
                        sumR += red; sumG += g; sumB += b
                    }
                }
            }

            let coreMean = coreAlphaSum / Double(max(1, coreCount))
            let midMean = midAlphaSum / Double(max(1, midCount))
            let contourMean = contourAlphaSum / Double(max(1, contourCount))

            XCTAssertGreaterThan(coreMean, 0.70, "dark=\(isDark): strong central core")
            XCTAssertGreaterThan(contourPeakAlpha, 0.55, "dark=\(isDark): bright outer particle contour")
            XCTAssertGreaterThan(contourMean, midMean * 0.85, "dark=\(isDark): outer particle contour remains distinct relative to mid-zone")
            XCTAssertLessThan(midMean, coreMean * 0.72, "dark=\(isDark): open mid-zone contrast between core and rim")
            XCTAssertLessThan(farEdgeMaxAlpha, 0.01, "dark=\(isDark): clean zero-alpha dissolve inside overscan bounds")
            if isDark {
                XCTAssertGreaterThanOrEqual(sumB, sumG * 0.98, "Dark mode preserves cool ice-blue/white palette")
                XCTAssertGreaterThanOrEqual(sumG, sumR * 0.98)
            } else {
                XCTAssertGreaterThan(sumB, sumR * 2.0, "Light mode preserves rich blue dominance over red")
                XCTAssertGreaterThan(sumG, sumR * 1.5)
                XCTAssertGreaterThan(sumB, sumG * 1.35, "Light mode leans rich azure/cobalt blue rather than pale cyan")
            }
        }
    }

    /// Verifies that Light Mode ONLY enhances central core particle density and blue
    /// richness while Dark Mode retains its exact untouched cool ice-white/blue balance.
    func testLightModeBoostsCoreBlueParticleDensityWhileDarkModeRemainsUnchanged() throws {
        let pipeline = try XCTUnwrap(LAAGlowingParticleBurstPipeline.shared, "Metal pipeline required")
        let size = 256
        let canvasScale: Float = Float(LAAGlowingParticleBurstMetrics.canvasScale)

        func render(isDark: Bool) throws -> [UInt8] {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            let texture = try XCTUnwrap(pipeline.device.makeTexture(descriptor: desc))
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store

            let params = LAAGlowingBurstParameters.target(for: .thinking, level: 0)
            var uniforms = LAABurstOrbUniforms(
                resolution: SIMD2<Float>(Float(size), Float(size)),
                time: LAAGlowingParticleBurstMetrics.stillFrameTime,
                diameterPt: 120,
                canvasScale: canvasScale,
                intensity: params.intensity,
                burstRadius: params.burstRadius,
                turbulence: params.turbulence,
                audioLevel: params.audioLevel,
                isDark: isDark ? 1.0 : 0.0,
                stateMode: params.stateMode,
                reduceMotion: 0.0
            )
            let cmd = try XCTUnwrap(pipeline.commandQueue.makeCommandBuffer())
            let enc = try XCTUnwrap(cmd.makeRenderCommandEncoder(descriptor: pass))
            enc.setRenderPipelineState(pipeline.state)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<LAABurstOrbUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()

            var pixels = [UInt8](repeating: 0, count: size * size * 4)
            texture.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
            return pixels
        }

        let light = try render(isDark: false)
        let dark = try render(isDark: true)

        var lightCoreR = 0.0, lightCoreG = 0.0, lightCoreB = 0.0, lightCoreA = 0.0
        var lightCoreDetailSum = 0.0
        var darkCoreR = 0.0, darkCoreG = 0.0, darkCoreB = 0.0
        var coreCount = 0

        for y in 1..<(size - 1) {
            for x in 1..<(size - 1) {
                let nx = ((Float(x) + 0.5) / Float(size) * 2.0 - 1.0) * canvasScale
                let ny = ((Float(y) + 0.5) / Float(size) * 2.0 - 1.0) * canvasScale
                let r = hypot(nx, ny)
                guard r < 0.36 else { continue }
                let idx = (y * size + x) * 4
                let rightIdx = (y * size + x + 1) * 4
                let downIdx = ((y + 1) * size + x) * 4

                let lb = Double(light[idx]) / 255.0
                let lg = Double(light[idx + 1]) / 255.0
                let lr = Double(light[idx + 2]) / 255.0
                let la = Double(light[idx + 3]) / 255.0
                lightCoreB += lb; lightCoreG += lg; lightCoreR += lr; lightCoreA += la

                // Local high-frequency blue/green gradient measures discrete particle granulation inside the core.
                let gx = abs(lb - Double(light[rightIdx]) / 255.0) + abs(lg - Double(light[rightIdx + 1]) / 255.0)
                let gy = abs(lb - Double(light[downIdx]) / 255.0) + abs(lg - Double(light[downIdx + 1]) / 255.0)
                lightCoreDetailSum += gx + gy

                darkCoreB += Double(dark[idx]) / 255.0
                darkCoreG += Double(dark[idx + 1]) / 255.0
                darkCoreR += Double(dark[idx + 2]) / 255.0
                coreCount += 1
            }
        }

        let count = Double(max(1, coreCount))
        XCTAssertGreaterThan(lightCoreA / count, 0.72, "Light mode center holds dense core presence")
        XCTAssertGreaterThan(lightCoreDetailSum / count, 0.015, "Light mode center shows crisp micro-particle detail rather than a flat blur")
        XCTAssertGreaterThan(lightCoreB, lightCoreG * 1.40, "Light mode center is richly blue-shifted")
        XCTAssertGreaterThan(lightCoreB, lightCoreR * 3.0, "Light mode center keeps high blue saturation over red")

        // Dark mode retains its hot-white/ice-blue incandescent core without light-mode blue shift.
        XCTAssertGreaterThan(darkCoreR / max(0.001, darkCoreB), 0.75, "Dark mode core stays hot ice-white, unaffected by light mode blue boost")
        XCTAssertGreaterThan(darkCoreG / max(0.001, darkCoreB), 0.85, "Dark mode core keeps original cool ice-silver balance")
    }

    /// Regression guard: Hortensia's Thinking orb (`LAAOrbView` / `LAAGlowingParticleBurstPipeline`)
    /// is strictly decoupled from Hortensia's Live Voice call orb (`LiveVoiceOrb` / `LiquidOrbPipeline`).
    /// Mutating Thinking orb style or shader tuning must never alter Voice call orb pipeline or state.
    func testThinkingOrbIsStrictlyDecoupledFromLiveVoiceOrb() throws {
        let suite = "laa.appearance-test.decouple.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let thinkingStore = LAAOrbStyleStore(defaults: defaults)
        let beforeIdle = LiveVoiceOrb.motion(for: .idle)
        let beforeListening = LiveVoiceOrb.motion(for: .listening)
        let beforeSpeaking = LiveVoiceOrb.motion(for: .speaking)

        thinkingStore.select(.classic)
        XCTAssertEqual(LiveVoiceOrb.motion(for: .idle).amplitude, beforeIdle.amplitude)
        XCTAssertEqual(LiveVoiceOrb.motion(for: .listening).amplitude, beforeListening.amplitude)
        XCTAssertEqual(LiveVoiceOrb.motion(for: .speaking).amplitude, beforeSpeaking.amplitude)

        thinkingStore.select(.glowingBurst)
        if let thinkingPipe = LAAGlowingParticleBurstPipeline.shared,
           let voicePipe = LiquidOrbPipeline.shared {
            XCTAssertFalse(
                thinkingPipe.state === voicePipe.state,
                "Thinking orb and Live Voice call orb must compile independent Metal render pipelines"
            )
        }
    }

    func testSendFaceUsesTheChromeHitGeometryAndHasNoAnimationHost() throws {
        XCTAssertEqual(LAAGlassActionButton.size, LAAButtonMetrics.chromeIcon.visual)
        XCTAssertEqual(LAAGlassActionButton.touch, LAAButtonMetrics.chromeIcon.hit)
        XCTAssertGreaterThanOrEqual(LAAGlassActionButton.touch, LAAGlassActionButton.size)
        let face = LAAGlassActionFace(systemImage: "arrow.up", role: .send)
        XCTAssertTrue(face.enabled)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Conduit/LAA/Design/LAAGlassActionButton.swift")
        if FileManager.default.isReadableFile(atPath: source.path) {
            let swift = try String(contentsOf: source, encoding: .utf8)
            XCTAssertTrue(swift.contains("LAAChromeIconSurface("))
            XCTAssertTrue(swift.contains("case .send: LAAColor.secondaryText"),
                          "Send tint must stay constant; no content-dependent Send color")
            for token in ["CABasicAnimation", "repeatForever", "rotationEffect", "TimelineView", "rimReflection:"] {
                XCTAssertFalse(swift.contains(token), token)
            }
        }
    }

    /// Compare the kit orb in a transcript row and at voice size in both appearances.
    func testShotsOfTheOrbInItsRows() throws {
        func label(_ text: String) -> some View {
            Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
        }
        let page = VStack(alignment: .leading, spacing: LAASpacing.x4) {
            label("Chat・考えています")
            LAATypingDots(startedAt: Date().addingTimeInterval(-12), state: .thinking, phrase: "考えています")
            label("Chat・道具を使っています")
            LAATypingDots(state: .tool, phrase: "ファイルを読んでいます")
            label("Chat・別の端末へ返信中（静かな球）")
            LAATypingDots(state: .idle, phrase: "別の端末へ返信中")
            label("Work・進行行")
            LAAWorkProgressLine(compacting: false)
            label("返信の下の印（18 pt）と LAA Voice の大きさ（120 pt）")
            HStack(alignment: .center, spacing: LAASpacing.x6) {
                LAAOrbView(state: .thinking, diameter: 18)
                LAAOrbView(state: .speaking, level: 0.6, diameter: 120)
            }
            .padding(.vertical, LAASpacing.x4)
            label("送信ボタンの縁の反射")
            HStack(spacing: LAASpacing.x3) {
                LAAGlassActionButton(systemImage: "arrow.up", label: "送信") {}
                LAAGlassActionButton(systemImage: "stop.fill", label: "中断", role: .stop) {}
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LAASpacing.horizontal).padding(.vertical, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LAAColor.background.ignoresSafeArea())
        // A hosting controller outside the app's own scene reads `.background`, which would hold the orb still.
        .environment(\.scenePhase, .active)

        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let palette = LAAPalette(dark: style == .dark)
            let host = UIHostingController(rootView: page
                .environment(\.laaPalette, palette)
                .preferredColorScheme(style == .dark ? .dark : .light))
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: try XCTUnwrap(previous?.windowScene ?? scenes.first))
            window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.verticalSizeClass = .regular
            window.traitOverrides.userInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(1.2))
            let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
            func shot(_ name: String) {
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            shot("orb-rows-\(suffix)")

        }
    }
}
#endif
