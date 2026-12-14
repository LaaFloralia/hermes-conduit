#if LAA_BUILD
import LAAKit
import MetalKit
import QuartzCore
import SwiftUI
import UIKit

enum LAAGlowingParticleBurstMetrics {
    /// Overscan multiplier around the logical layout diameter so sparks and wide
    /// atmospheric bloom dissolve cleanly to alpha = 0 well inside quad bounds.
    static let canvasScale: CGFloat = 2.2
    /// Deterministic high-aesthetic still timestamp used under Reduce Motion or off-screen hold.
    static let stillFrameTime: Float = 1.65
}

/// 16-byte-aligned uniform layout matching `LAABurstOrbUniforms` in `LAAGlowingParticleBurst.metal`.
struct LAABurstOrbUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var diameterPt: Float

    var canvasScale: Float
    var intensity: Float
    var burstRadius: Float
    var turbulence: Float

    var audioLevel: Float
    var isDark: Float
    var stateMode: Float
    var reduceMotion: Float
}

/// Pure parameter snapshot per `LAAOrbState`, testable without a Metal device.
struct LAAGlowingBurstParameters: Equatable {
    var speed: Float
    var intensity: Float
    var burstRadius: Float
    var turbulence: Float
    var audioLevel: Float
    var stateMode: Float

    static func target(for state: LAAOrbState, level: Double) -> LAAGlowingBurstParameters {
        let clamped = Float(level.isFinite ? min(1.0, max(0.0, level)) : 0.0)
        switch state {
        case .idle:
            return LAAGlowingBurstParameters(
                speed: 0.42,
                intensity: 0.66,
                burstRadius: 0.78,
                turbulence: 0.46,
                audioLevel: 0.0,
                stateMode: 0.0
            )
        case .thinking:
            return LAAGlowingBurstParameters(
                speed: 1.00,
                intensity: 1.06,
                burstRadius: 1.00,
                turbulence: 1.00,
                audioLevel: 0.0,
                stateMode: 1.0
            )
        case .tool:
            return LAAGlowingBurstParameters(
                speed: 1.24,
                intensity: 1.12,
                burstRadius: 0.96,
                turbulence: 1.24,
                audioLevel: 0.0,
                stateMode: 2.0
            )
        case .listening:
            return LAAGlowingBurstParameters(
                speed: 0.90 + 0.55 * clamped,
                intensity: 0.96 + 0.16 * clamped,
                burstRadius: 0.92 + 0.12 * clamped,
                turbulence: 0.88 + 0.34 * clamped,
                audioLevel: clamped,
                stateMode: 3.0
            )
        case .speaking:
            return LAAGlowingBurstParameters(
                speed: 1.08 + 0.65 * clamped,
                intensity: 1.04 + 0.18 * clamped,
                burstRadius: 0.96 + 0.14 * clamped,
                turbulence: 1.05 + 0.36 * clamped,
                audioLevel: clamped,
                stateMode: 4.0
            )
        }
    }

    static func framesPerSecond(
        animates: Bool,
        lowPower: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> Int {
        guard animates else { return 0 }
        if lowPower { return 20 }
        switch thermalState {
        case .serious, .critical:
            return 30
        default:
            return 60
        }
    }
}

/// Shared compiled Metal render pipeline for `LAAGlowingParticleBurst.metal`.
final class LAAGlowingParticleBurstPipeline {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let state: MTLRenderPipelineState

    static let shared = LAAGlowingParticleBurstPipeline()

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "laaBurstOrbVertex"),
              let fragment = library.makeFunction(name: "laaBurstOrbFragment"),
              let queue = device.makeCommandQueue()
        else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "LAA Glowing Particle Burst Orb"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        // Premultiplied RGBA over a fully transparent clearColor (0,0,0,0).
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let pipelineState = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }
        self.device = device
        self.commandQueue = queue
        self.state = pipelineState
    }
}

/// Main-thread MTKView renderer driving smooth state transitions and 60fps continuous phase.
final class LAAGlowingParticleBurstRenderer: NSObject, MTKViewDelegate {
    private let pipeline: LAAGlowingParticleBurstPipeline
    private var currentParams: LAAGlowingBurstParameters
    private var targetParams: LAAGlowingBurstParameters
    private var currentIsDark: Float
    private var targetIsDark: Float
    private var diameterPt: Float
    private var animates: Bool
    private var reduceMotion: Bool
    private var lastFrameAt: CFTimeInterval = CACurrentMediaTime()
    private var motionPhase: CFTimeInterval = Double(LAAGlowingParticleBurstMetrics.stillFrameTime)

    init(
        pipeline: LAAGlowingParticleBurstPipeline,
        state: LAAOrbState,
        level: Double,
        diameterPt: CGFloat,
        isDark: Bool,
        animates: Bool,
        reduceMotion: Bool
    ) {
        self.pipeline = pipeline
        let initial = LAAGlowingBurstParameters.target(for: state, level: level)
        self.currentParams = initial
        self.targetParams = initial
        let darkValue: Float = isDark ? 1.0 : 0.0
        self.currentIsDark = darkValue
        self.targetIsDark = darkValue
        self.diameterPt = Float(max(1.0, diameterPt))
        self.animates = animates
        self.reduceMotion = reduceMotion
        super.init()
    }

    func update(
        state: LAAOrbState,
        level: Double,
        diameterPt: CGFloat,
        isDark: Bool,
        animates: Bool,
        reduceMotion: Bool
    ) -> Bool {
        let nextTarget = LAAGlowingBurstParameters.target(for: state, level: level)
        let nextDark: Float = isDark ? 1.0 : 0.0
        let nextDiameter = Float(max(1.0, diameterPt))

        let visualChanged = nextTarget != targetParams
            || nextDark != targetIsDark
            || abs(nextDiameter - self.diameterPt) > 0.25
            || reduceMotion != self.reduceMotion
            || animates != self.animates

        targetParams = nextTarget
        targetIsDark = nextDark
        self.diameterPt = nextDiameter
        self.reduceMotion = reduceMotion

        if !self.animates && animates {
            lastFrameAt = CACurrentMediaTime()
        }
        self.animates = animates

        if !animates {
            currentParams = targetParams
            currentIsDark = targetIsDark
            motionPhase = Double(LAAGlowingParticleBurstMetrics.stillFrameTime)
        }
        return visualChanged
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if !animates {
            view.setNeedsDisplay()
        }
    }

    func draw(in view: MTKView) {
        guard view.drawableSize.width > 0,
              view.drawableSize.height > 0,
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = pipeline.commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        else { return }

        let now = CACurrentMediaTime()
        let dt = min(0.05, max(0.0, now - lastFrameAt))
        lastFrameAt = now

        if animates {
            let stateBlend = Float(1.0 - exp(-dt * 7.5))
            let audioBlend = Float(1.0 - exp(-dt * 12.0))
            let schemeBlend = Float(1.0 - exp(-dt * 10.0))

            currentParams.speed += (targetParams.speed - currentParams.speed) * stateBlend
            currentParams.intensity += (targetParams.intensity - currentParams.intensity) * stateBlend
            currentParams.burstRadius += (targetParams.burstRadius - currentParams.burstRadius) * stateBlend
            currentParams.turbulence += (targetParams.turbulence - currentParams.turbulence) * stateBlend
            currentParams.audioLevel += (targetParams.audioLevel - currentParams.audioLevel) * audioBlend
            currentParams.stateMode += (targetParams.stateMode - currentParams.stateMode) * stateBlend
            currentIsDark += (targetIsDark - currentIsDark) * schemeBlend

            motionPhase += dt * Double(max(0.05, currentParams.speed))
        }

        var uniforms = LAABurstOrbUniforms(
            resolution: SIMD2<Float>(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            time: Float(motionPhase),
            diameterPt: diameterPt,
            canvasScale: Float(LAAGlowingParticleBurstMetrics.canvasScale),
            intensity: currentParams.intensity,
            burstRadius: currentParams.burstRadius,
            turbulence: currentParams.turbulence,
            audioLevel: currentParams.audioLevel,
            isDark: currentIsDark,
            stateMode: currentParams.stateMode,
            reduceMotion: reduceMotion ? 1.0 : 0.0
        )

        encoder.setRenderPipelineState(pipeline.state)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<LAABurstOrbUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

private struct LAAGlowingParticleBurstMetalHost: UIViewRepresentable {
    let pipeline: LAAGlowingParticleBurstPipeline
    let state: LAAOrbState
    let level: Double
    let diameter: CGFloat
    let isDark: Bool
    let animates: Bool
    let reduceMotion: Bool
    let framesPerSecond: Int
    let contentScale: CGFloat

    func makeCoordinator() -> LAAGlowingParticleBurstRenderer {
        LAAGlowingParticleBurstRenderer(
            pipeline: pipeline,
            state: state,
            level: level,
            diameterPt: diameter,
            isDark: isDark,
            animates: animates,
            reduceMotion: reduceMotion
        )
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: pipeline.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isOpaque = false
        view.backgroundColor = .clear
        view.layer.isOpaque = false
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.isOpaque = false
        }
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.contentScaleFactor = contentScale
        view.delegate = context.coordinator
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        configure(view, needsStillDraw: !animates)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        let changed = context.coordinator.update(
            state: state,
            level: level,
            diameterPt: diameter,
            isDark: isDark,
            animates: animates,
            reduceMotion: reduceMotion
        )
        if abs(view.contentScaleFactor - contentScale) > 0.05 {
            view.contentScaleFactor = contentScale
        }
        configure(view, needsStillDraw: !animates && changed)
    }

    private func configure(_ view: MTKView, needsStillDraw: Bool) {
        view.preferredFramesPerSecond = max(1, framesPerSecond)
        view.isPaused = !animates
        view.enableSetNeedsDisplay = !animates
        if !animates && needsStillDraw {
            view.setNeedsDisplay()
        }
    }
}

/// Native 60fps transparent Metal host for Hortensia's borderless glowing particle burst orb.
struct LAAGlowingParticleBurstOrbView: View {
    var state: LAAOrbState
    var level: Double = 0
    var diameter: CGFloat
    var isOnScreen = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var appeared = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState

    static func shouldAnimate(
        appeared: Bool,
        isOnScreen: Bool,
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool,
        tabActive: Bool = true
    ) -> Bool {
        appeared && isOnScreen && !reduceMotion && scenePhase != .background && visibleActive && tabActive
    }

    private var shouldAnimate: Bool {
        Self.shouldAnimate(
            appeared: appeared,
            isOnScreen: isOnScreen,
            reduceMotion: reduceMotion,
            scenePhase: scenePhase,
            visibleActive: appActivity.isVisibleActive,
            tabActive: tabActive
        )
    }

    private var targetFPS: Int {
        LAAGlowingBurstParameters.framesPerSecond(
            animates: shouldAnimate,
            lowPower: lowPower,
            thermalState: thermalState
        )
    }

    private var resolvedScale: CGFloat {
        // Keep compact orbs (20-32pt) razor-crisp at up to 3x; cap large hero orbs at 2x for GPU budget.
        let base = max(1.0, displayScale)
        return diameter >= 100 ? min(base, 2.0) : min(max(base, 2.0), 3.0)
    }

    var body: some View {
        Group {
            if let pipeline = LAAGlowingParticleBurstPipeline.shared {
                LAAGlowingParticleBurstMetalHost(
                    pipeline: pipeline,
                    state: state,
                    level: level,
                    diameter: diameter,
                    isDark: colorScheme == .dark,
                    animates: shouldAnimate,
                    reduceMotion: reduceMotion,
                    framesPerSecond: targetFPS,
                    contentScale: resolvedScale
                )
            } else {
                // Metal-unavailable fallback (never crashes in headless environments).
                LAABurstOrbView(
                    state: state,
                    level: level,
                    size: diameter,
                    isOnScreen: isOnScreen
                )
            }
        }
        .onAppear {
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            thermalState = ProcessInfo.processInfo.thermalState
            appeared = true
        }
        .onDisappear {
            appeared = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermalState = ProcessInfo.processInfo.thermalState
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
