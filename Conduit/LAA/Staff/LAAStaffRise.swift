#if LAA_BUILD
import ImageIO
import LAAKit
import SwiftUI
import UIKit
import simd

/// One continuous upward scroll: the leading edge of a glass sphere comes up
/// through the bottom of the screen, focuses, and releases the staff into orbit.
enum LAAStaffRiseModel {
    static let orbCenterX = 0.5
    static let orbCenterY = 0.466
    static let orbRestDiameter = 88.0
    static let veilClear = 0.984

    static func eligible(phone: Bool, interrupted: Bool, voiceOver: Bool, reduceMotion: Bool,
                         reduceTransparency: Bool, increaseContrast: Bool, lowPower: Bool) -> Bool {
        phone && !interrupted && !voiceOver && !reduceMotion && !reduceTransparency && !increaseContrast && !lowPower
    }

    /// A pan owns the position, including while reversing out of overtravel.
    /// Only a wheel impulse or a release can start the display-link spring.
    struct Scrub: Equatable {
        private enum Mode: Equatable {
            case rest, drag(origin: Double), wheel(goal: Double, quiet: Double), settle(goal: Double), entered
        }
        private var mode = Mode.rest
        private var position = 0.0
        private var velocity = 0.0
        var progress: Double { clamp01(position) }
        var entered: Bool { mode == .entered }
        var needsFrames: Bool {
            switch mode {
            case .wheel, .settle: true
            default: false
            }
        }
        var overtravel: Double {
            let extra = position - progress
            return extra / (1 + abs(extra) / 0.085)
        }

        static func travel(height: Double) -> Double { max(1, min(440, height * 0.48)) }

        mutating func begin() {
            guard !entered else { return }
            mode = .drag(origin: position)
            velocity = 0
        }

        mutating func drag(up: Double) {
            guard case .drag(let origin) = mode else { return }
            position = origin + up
        }

        mutating func wheel(up delta: Double) {
            guard !entered, delta != 0 else { return }
            let previous: Double
            switch mode {
            case .drag: return
            case .wheel(let goal, _): previous = goal
            default: previous = position
            }
            mode = .wheel(goal: min(1.5, max(-0.5, previous + delta)), quiet: 0)
        }

        static let unlockThreshold = LAAStaffRiseModel.veilClear

        static func destination(at position: Double, velocity: Double) -> Double {
            if position >= unlockThreshold { return 1 }
            return clamp01(position)
        }

        mutating func release(velocity: Double, cancelled: Bool = false) {
            guard case .drag = mode else { return }
            if cancelled {
                if position < 0 {
                    settle(to: 0, velocity: velocity)
                } else {
                    position = clamp01(position)
                    self.velocity = 0
                    mode = .rest
                }
                return
            }
            if position >= Self.unlockThreshold {
                enter()
                return
            }
            if position < 0 {
                settle(to: 0, velocity: velocity)
                return
            }
            // Hold cleanly at the current mid-scroll position without snapping or auto-entering.
            self.velocity = 0
            mode = .rest
        }

        private mutating func settle(to goal: Double, velocity: Double) {
            // Never leave an invisible overlay catching the next tap on Chat.
            if goal >= Self.unlockThreshold, position >= Self.unlockThreshold { enter(); return }
            mode = .settle(goal: goal)
            // Bound the initial slope so even a flick cannot overshoot the detent.
            let limit = (goal - position) * 14
            self.velocity = max(min(0, limit), min(max(0, limit), velocity))
        }

        mutating func enter() {
            position = 1
            velocity = 0
            mode = .entered
        }

        mutating func advance(seconds: Double) {
            let goal, frequency: Double
            switch mode {
            case .wheel(let target, let quiet):
                goal = target
                frequency = 26
                mode = .wheel(goal: target, quiet: quiet + seconds)
            case .settle(let target):
                goal = target
                frequency = 14
            default: return
            }
            // Exact critically damped solution; no Euler drift at 60 vs 120 Hz.
            let error = position - goal
            let slope = velocity + frequency * error
            let decay = exp(-frequency * seconds)
            position = goal + (error + slope * seconds) * decay
            velocity = (velocity - frequency * slope * seconds) * decay
            if case .wheel(let goal, let quiet) = mode {
                if goal >= Self.unlockThreshold, position >= Self.unlockThreshold {
                    enter()
                } else if quiet > 0.16 {
                    let target = Self.destination(at: goal, velocity: velocity)
                    if target >= Self.unlockThreshold, position >= Self.unlockThreshold {
                        enter()
                    } else if abs(position - target) < 0.0005 && abs(velocity) < 0.01 {
                        position = target
                        velocity = 0
                        mode = .rest
                    } else {
                        settle(to: target, velocity: velocity)
                    }
                }
            } else if goal >= Self.unlockThreshold, position >= Self.unlockThreshold {
                enter()
            } else if abs(position - goal) < 0.0005 && abs(velocity) < 0.01 {
                position = goal
                velocity = 0
                mode = .rest
            }
        }
    }

    enum Payload: Sendable, Equatable {
        case staff(LAAStaff), glassDrop, chip(String)
    }

    struct EmitterItem: Sendable {
        let payload: Payload
        let spawn, flight, spreadX, sizeFactor, depth: Double
        var id: Int { Int((spawn * 1000).rounded()) }
        var phase: Double { Double(id) * 2.4 }
    }

    struct DomeState: Equatable, Sendable {
        let centerYFraction, diameter, chromaticIntensity, plusOpacity, overallOpacity: Double
    }

    struct ParticleState: Equatable, Sendable {
        let xFraction, yFraction, scale, rotationDegrees, opacity: Double
        var visible: Bool { opacity > 0.005 }
    }

    static func clamp01(_ value: Double) -> Double { min(1, max(0, value)) }

    static func smoothstep(_ start: Double, _ end: Double, _ value: Double) -> Double {
        let x = clamp01((value - start) / (end - start))
        return x * x * (3 - 2 * x)
    }

    static func backdropOpacity(at t: Double) -> Double { 1 - smoothstep(0.85, veilClear, t) }

    /// The orbital back sphere stays legible in both dark and daylight skies.
    static func globeOpacity(at t: Double, isDark: Bool) -> Double {
        let lift = smoothstep(0, 0.303, t)
        let fade = 1 - smoothstep(0.80, 0.96, t)
        let base = isDark ? (0.36 + 0.64 * lift) : (0.52 + 0.48 * lift)
        return base * fade
    }

    static func titleState(at t: Double) -> (opacity: Double, blur: Double, scale: Double) {
        let dissolve = smoothstep(0.102, 0.238, t)
        return (1 - dissolve, 14 * dissolve, 1 - 0.09 * dissolve)
    }

    static func lensDiameter(in size: CGSize) -> Double { min(size.width * 1.24, size.height * 0.64) }

    static func domeState(at t: Double, size: CGSize) -> DomeState {
        // The contraction lags the lift. The crown crosses the horizon first;
        // the trailing rim catches up as the lens comes into focus.
        let lift = smoothstep(0, 0.303, t)
        let focus = smoothstep(0.048, 0.303, t)
        let exit = smoothstep(0.815, 0.972, t)
        let start = lensDiameter(in: size)
        let pulse = sin((t - 0.303) * 28) * smoothstep(0.303, 0.36, t)
        let rest = orbRestDiameter * (1 + 0.026 * pulse - 0.20 * exit)
        // Peak prismatic refraction during lift, then sustain living Liquid Glass dispersion until exit.
        let riseChromatic = (0.30 + 0.70 * smoothstep(0.012, 0.125, t)) * (1 - 0.48 * smoothstep(0.18, 0.34, t))
        let sustainedChromatic = clamp01(riseChromatic + 0.05 * sin(t * 18)) * (1 - exit)
        return DomeState(
            centerYFraction: 0.992 - (0.992 - orbCenterY) * lift,
            diameter: start + (rest - start) * focus,
            chromaticIntensity: sustainedChromatic,
            plusOpacity: smoothstep(0.241, 0.30, t) * (1 - exit),
            overallOpacity: 1 - exit
        )
    }

    static func particleState(for item: EmitterItem, at t: Double) -> ParticleState {
        let p = clamp01((t - item.spawn) / item.flight)
        let remaining = 1 - p
        // Nearly constant scroll velocity, with a short push at the aperture.
        let push = 0.18 + 0.016 * item.depth
        let rise = (1 - push) * p + push * (1 - remaining * remaining * remaining)
        let fan = 1 - remaining * remaining * remaining * remaining
        let sway = 0.037 * sin(6 * p + item.phase) + 0.045 * sin(8 * t + 2 * p)
        let tilt = 17 * sin(item.phase) + 12 * sin(4 * p + item.phase * 0.6)
        let bloom = smoothstep(0.01, 0.24, p)
        let alpha = smoothstep(0.015, 0.10, p) * (1 - smoothstep(0.89, 1, p))
        return ParticleState(
            xFraction: orbCenterX + (item.spreadX + sway) * fan,
            yFraction: orbCenterY - 0.592 * rise,
            scale: 0.10 + 0.90 * bloom + 0.055 * sin(8 * p),
            rotationDegrees: tilt,
            opacity: alpha * (1 - smoothstep(0.87, veilClear, t))
        )
    }

    // Stagger the lanes rather than randomising a particle system on launch.
    // Columns: payload, birth, flight, horizontal destination, size, depth.
    private static func cast(_ payload: Payload, _ birth: Double, _ flight: Double,
                             _ x: Double, _ size: Double, _ depth: Double) -> EmitterItem {
        EmitterItem(payload: payload, spawn: birth, flight: flight, spreadX: x, sizeFactor: size, depth: depth)
    }

    static let items: [EmitterItem] = [
        cast(.glassDrop,          0.253, 0.318, -0.28, 0.057, -3),
        cast(.staff(.monet),      0.267, 0.411,  0.01, 0.275,  3),
        cast(.staff(.cro),        0.280, 0.389,  0.29, 0.211, -1),
        cast(.staff(.design),     0.294, 0.396, -0.29, 0.207, -1),
        cast(.chip("Monet"),     0.307, 0.421,  0.17, 0.176,  4),
        cast(.glassDrop,          0.316, 0.342, -0.14, 0.081,  2),
        cast(.staff(.cto),        0.328, 0.398, -0.07, 0.184,  1),
        cast(.staff(.argus),      0.337, 0.407,  0.37, 0.206, -2),
        cast(.staff(.cmo),        0.349, 0.424, -0.34, 0.166, -2),
        cast(.glassDrop,          0.359, 0.376,  0.07, 0.046,  1),
        cast(.staff(.reviewer),   0.374, 0.403,  0.12, 0.240,  2),
        cast(.chip("Chat"),      0.381, 0.406, -0.20, 0.166,  4),
        cast(.glassDrop,          0.392, 0.342,  0.30, 0.096,  3),
        cast(.staff(.cso),        0.406, 0.387, -0.03, 0.141, -2),
        cast(.staff(.cpo),        0.414, 0.430, -0.35, 0.204,  1),
        cast(.staff(.researcher), 0.426, 0.394,  0.33, 0.167, -1),
        cast(.glassDrop,          0.435, 0.344, -0.15, 0.069,  3),
        cast(.staff(.monetUncensored), 0.449, 0.421, 0.09, 0.230, 2),
        cast(.staff(.clo),        0.462, 0.417, -0.15, 0.184, -2),
        cast(.chip("Work"),      0.479, 0.392,  0.32, 0.179,  4),
        cast(.glassDrop,          0.487, 0.365, -0.37, 0.107,  2),
        cast(.staff(.cfo),        0.500, 0.417, -0.03, 0.180, -1),
        cast(.glassDrop,          0.512, 0.359,  0.18, 0.052,  1),
        cast(.staff(.cro),        0.524, 0.396, -0.31, 0.216,  1),
        cast(.staff(.design),     0.535, 0.401,  0.27, 0.216,  2),
        cast(.chip("LAA"),       0.548, 0.407, -0.12, 0.148,  4),
        cast(.glassDrop,          0.561, 0.368,  0.36, 0.076,  1),
        cast(.staff(.cto),        0.574, 0.389,  0.05, 0.192, -1),
        cast(.staff(.argus),      0.586, 0.413, -0.28, 0.167, -2),
        cast(.glassDrop,          0.599, 0.366, -0.02, 0.055, -3),
        cast(.staff(.cmo),        0.610, 0.407,  0.34, 0.173, -1),
        cast(.chip("Voice"),     0.622, 0.417,  0.18, 0.172,  4),
        cast(.staff(.reviewer),   0.636, 0.412, -0.10, 0.202,  1),
        cast(.glassDrop,          0.648, 0.340, -0.36, 0.087,  2),
        cast(.staff(.researcher), 0.659, 0.399,  0.29, 0.139, -2),
        cast(.staff(.cpo),        0.675, 0.379, -0.30, 0.165, -1),
        cast(.glassDrop,          0.689, 0.352,  0.23, 0.067,  2),
        cast(.staff(.monet),      0.700, 0.378,  0.01, 0.280,  3),
        cast(.glassDrop,          0.726, 0.320, -0.16, 0.056, -1)
    ].sorted { $0.depth < $1.depth }

    static let behind = items.filter { $0.depth < 0 }
    static let inFront = items.filter { $0.depth > 0 }
    static let reflections = items.filter { if case .staff = $0.payload { return true }; return false }
}

/// Only surfaces, not the animation, are rasterised. Their lifetime is a single
/// presentation. No full-size avatar cache or video decoder.
struct LAAStaffRiseArt: Sendable {
    let portraits: [LAAStaff: CGImage]
    let wordmark: CGImage
    let clouds: CGImage?
    let isDark: Bool

    static func prepare(isDark: Bool, avatar: (LAAStaff) -> URL?) -> Self? {
        var portraits: [LAAStaff: CGImage] = [:]
        for staff in LAAStaff.allCases {
            guard !Task.isCancelled else { return nil }
            portraits[staff] = autoreleasepool { avatar(staff).flatMap(sticker) }
        }
        guard portraits[.monet] != nil, !Task.isCancelled,
              let wordmark = chrome(isDark: isDark), !Task.isCancelled else { return nil }
        return Self(portraits: portraits, wordmark: wordmark, clouds: isDark ? nil : cloudBank(), isDark: isDark)
    }

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func sticker(_ url: URL) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 288]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let canvas = bitmap(288, 288) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: 288, height: 288)
        // Some stills contain a faint floor shadow. Exclude it before dilating
        // or it turns into a conspicuous white shelf under the flying figure.
        canvas.draw(image, in: rect)
        guard let data = canvas.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        for i in stride(from: 0, to: canvas.bytesPerRow * canvas.height, by: 4) where pixels[i + 3] < 100 {
            pixels[i] = 0; pixels[i + 1] = 0; pixels[i + 2] = 0; pixels[i + 3] = 0
        }
        guard let cutout = canvas.makeImage() else { return nil }
        for i in 0..<16 {
            let a = Double(i) * .pi / 8
            canvas.draw(cutout, in: rect.offsetBy(dx: (6 * cos(a)).rounded(), dy: (6 * sin(a)).rounded()))
        }
        canvas.setBlendMode(.sourceIn)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(rect)
        canvas.setBlendMode(.normal)
        canvas.draw(cutout, in: rect)
        return canvas.makeImage()
    }

    private typealias RGB = SIMD3<Double>
    private static func rgb(_ hex: Int) -> RGB {
        RGB(Double(hex >> 16), Double((hex >> 8) & 255), Double(hex & 255))
    }
    private static let ink = rgb(LAAColorValues.burstRimLightHex)
    private static let ice = rgb(LAAColorValues.burstIceTintHex)
    private static let pearl = rgb(LAAColorValues.burstCoreWhiteHex)

    /// Two small, immutable sRGB plates. Premultiply the antialiased edges here
    /// so the same artwork composites cleanly in both colour schemes.
    private static func plate(width: Int, height: Int, pixel: (Int, Int) -> (RGB, Double)) -> CGImage? {
        guard let canvas = bitmap(width, height), let data = canvas.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            if y.isMultiple(of: 32), Task.isCancelled { return nil }
            for x in 0..<width {
                let (color, alpha) = pixel(x, y)
                let i = (y * width + x) * 4
                let c = simd_clamp(color, RGB.zero, RGB(repeating: 255)) * alpha
                bytes[i] = UInt8(c.x); bytes[i + 1] = UInt8(c.y); bytes[i + 2] = UInt8(c.z)
                bytes[i + 3] = UInt8(alpha * 255)
            }
        }
        return canvas.makeImage()
    }

    /// Rounded strokes fused at the joins. The XY components are the surface
    /// slope; Z is the squared height above the lettering's equator.
    private static func chrome(isDark: Bool) -> CGImage? {
        typealias Point = SIMD2<Double>
        func stroke(_ p: Point, _ start: Point, _ end: Point, _ r: Double) -> RGB {
            let v = end - start
            let d = p - start - v * LAAStaffRiseModel.clamp01(simd_dot(p - start, v) / simd_length_squared(v))
            return RGB(d.x, d.y, r * r - simd_length_squared(d))
        }
        func fuse(_ a: RGB, _ b: RGB) -> RGB {
            let t = LAAStaffRiseModel.clamp01(0.5 + (b.z - a.z) / 180)
            var surface = a + (b - a) * t
            surface.z += 90 * t * (1 - t)
            return surface
        }
        return plate(width: 780, height: 306) { column, row in
            let y = Double(row) / 3
            let x = Double(column) / 3 + 0.70 * sin(0.074 * y + Double(column) * 0.016)
            let surface: RGB
            if x < 71 {
                let p = Point(x, y)
                surface = fuse(stroke(p, Point(17, 15), Point(18, 83), 13),
                               stroke(p, Point(18, 83), Point(57, 83), 12.5))
            } else {
                let p = Point(x - (x < 163 ? 72 : 164), y)
                let sides = fuse(stroke(p, Point(13, 83), Point(45, 16), 12.2),
                                 stroke(p, Point(45, 16), Point(77, 83), 12.2))
                surface = fuse(sides, stroke(p, Point(24, 64), Point(66, 63), 9))
            }
            guard surface.z > 0 else { return (.zero, 0) }
            let n = simd_normalize(RGB(surface.x, surface.y, sqrt(surface.z)))
            // Reflect a strip-lit studio and a cool horizon in the curved face.
            let r = 2 * n.z * n - RGB(0, 0, 1)
            let u = r.x - 0.32 * r.z + 0.08 * sin(0.13 * y)
            let v = r.y + 0.22 * r.x + 0.13 * sin(0.075 * x + 0.061 * y)
            func band(_ d: Double, _ w: Double) -> Double {
                1 - LAAStaffRiseModel.smoothstep(0, w, abs(d))
            }
            let ceiling = band(v + 0.52, 0.49) * 0.85 + band(v + 0.06, 0.095) * 0.56
            let floor = band(v - 0.62, 0.31) * 0.44 + band(v - 0.94, 0.085) * 0.65
            let strip = band(u + 0.66, 0.25) + band(u - 0.58, 0.12) * 0.84
            let tone = (isDark ? 0.02 : 0.39) + ceiling + floor + 0.70 * strip
            let blue = ink + (ice - ink) * tone
            let highlight = band(v + 0.41, 0.18) + band(u + 0.56, 0.058) + band(n.z - 0.22, 0.14)
            let warmth = isDark ? RGB.zero : RGB(21, 7, -8) * (1 + r.y)
            let color = blue + warmth + pearl * (0.50 * highlight - 0.29 * band(v - 0.20, 0.17))
            return (color, min(1, surface.z / 7))
        }
    }

    /// Backlit cumulus. A low-frequency bank sets the silhouette, finer octaves
    /// break up its edges. Sample the relief towards the sun for self-shadow.
    private static func cloudBank() -> CGImage? {
        let w = 536, h = 310
        var relief = [Double](repeating: 0, count: w * h)
        var seed: UInt32 = 87
        for pitch in [128, 64, 32, 16, 8, 4, 2] {
            guard !Task.isCancelled else { return nil }
            let stride = w / pitch + 2
            let grid = (0..<(stride * (h / pitch + 2))).map { _ -> Double in
                seed = seed &* 1664525 &+ 1013904223
                return Double(seed) / Double(UInt32.max) - 0.5
            }
            let weight = pow(Double(pitch), 0.79)
            for y in 0..<h {
                let v = LAAStaffRiseModel.smoothstep(0, Double(pitch), Double(y % pitch))
                for x in 0..<w {
                    let i = y / pitch * stride + x / pitch
                    let u = LAAStaffRiseModel.smoothstep(0, Double(pitch), Double(x % pitch))
                    let a = grid[i] + (grid[i + 1] - grid[i]) * u
                    let b = grid[i + stride] + (grid[i + stride + 1] - grid[i + stride]) * u
                    relief[y * w + x] += (a + (b - a) * v) * weight
                }
            }
        }
        let shadow = ink * 0.29 + ice * 0.22 + pearl * 0.49
        let sun = pearl - RGB(0, 7, 11)
        return plate(width: w, height: h) { x, y in
            let dx = Double(x), dy = Double(y)
            let m = relief[y * w + x]
            let slope = m - relief[max(0, y - 15) * w + min(w - 1, x + 9)]
            let lobe = min(0.00155 * (dx - 118) * (dx - 118), 68 + 0.0025 * (dx - 588) * (dx - 588))
            let density = dy - 38 - lobe + 1.27 * m
            let edge = LAAStaffRiseModel.smoothstep(-3, 5, density)
            let haze = LAAStaffRiseModel.smoothstep(30, 245, density)
            let light = 0.38 + (0.012 * slope + 0.008 * m) * (1 - 0.76 * haze)
            let rim = 0.48 * (1 - LAAStaffRiseModel.smoothstep(0, 76, density))
            let color = shadow + (sun - shadow) * LAAStaffRiseModel.clamp01(light + rim - 0.18 * haze)
            return (color, edge)
        }
    }
}

/// Pure lifecycle state machine controlling when `LAAStaffRise` is armed.
///
/// Cold launch begins armed (`generation = 0`). Once dismissed, transient
/// `.active -> .inactive -> .active` interruptions (Control Center, keyboard,
/// alerts, sheets, incoming banners) never re-arm it. Only a genuine `.background`
/// visit followed by `.active` (including iOS's `.background -> .inactive -> .active`
/// resume path) re-arms with a fresh `generation`, unless interrupted.
struct LAAStaffRiseGate: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// Cold launch or freshly re-armed after a `.background -> .active` return.
        case armed
        /// Entrance was completed, skipped, or interrupted; stays hidden while foregrounded.
        case dismissed
        /// Scene truly entered `.background`; eligible to re-arm on the next uninterrupted `.active`.
        case backgrounded
    }

    private(set) var phase: Phase = .armed
    private(set) var generation: UInt64 = 0
    /// Monotonic link counters captured on `.background` entry so prior in-app links
    /// do not suppress later returns, while any link arriving in background or launch still interrupts.
    private(set) var baselineWorkLinkGeneration: UInt64 = 0
    private(set) var baselineChatReveal: Int = 0

    var isArmed: Bool { phase == .armed }
    var isDismissed: Bool { phase != .armed }

    func hasNewLinkSignal(workLinkGeneration: UInt64, chatReveal: Int) -> Bool {
        workLinkGeneration != baselineWorkLinkGeneration || chatReveal != baselineChatReveal
    }

    /// Transitions the gate in response to a `ScenePhase` update.
    /// Returns `true` when the gate freshly re-arms from `.backgrounded`.
    @discardableResult
    mutating func scenePhaseDidChange(
        _ scenePhase: ScenePhase,
        interrupted: Bool,
        workLinkGeneration: UInt64 = 0,
        chatReveal: Int = 0
    ) -> Bool {
        switch scenePhase {
        case .background:
            if phase != .backgrounded {
                baselineWorkLinkGeneration = workLinkGeneration
                baselineChatReveal = chatReveal
            }
            phase = .backgrounded
            return false

        case .inactive:
            let blocked = interrupted || hasNewLinkSignal(workLinkGeneration: workLinkGeneration, chatReveal: chatReveal)
            if blocked, phase == .armed || phase == .backgrounded {
                phase = .dismissed
            }
            return false

        case .active:
            let blocked = interrupted || hasNewLinkSignal(workLinkGeneration: workLinkGeneration, chatReveal: chatReveal)
            switch phase {
            case .armed:
                if blocked { phase = .dismissed }
                return false
            case .dismissed:
                return false
            case .backgrounded:
                if blocked {
                    phase = .dismissed
                    return false
                }
                phase = .armed
                generation &+= 1
                return true
            }

        @unknown default:
            return false
        }
    }

    /// Marks the specified armed generation as finished, skipped, or interrupted.
    /// Late `.onDisappear` callbacks from a prior or backgrounded generation are ignored.
    mutating func dismiss(generation expectedGeneration: UInt64) {
        guard phase == .armed, generation == expectedGeneration else { return }
        phase = .dismissed
    }

    /// Explicitly suppresses both an armed presentation and any pending background-return
    /// re-arm (e.g. when an external URL or deep-link route is consumed before `.active`).
    mutating func suppressPendingReturn() {
        phase = .dismissed
    }
}

/// Consume even a skipped appearance for the current gate generation. Clearing a
/// route or turning off an accessibility setting must never put the overlay back
/// over the app while foregrounded; `LAAStaffRiseGate` re-arms with a fresh
/// generation only after a `.background -> .active` return.
struct LAAStaffRise: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    let interrupted: Bool
    @Binding var dismissed: Bool
    @State private var consumed = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var presenting = false
    @State private var art: LAAStaffRiseArt?
    @State private var scrub = LAAStaffRiseModel.Scrub()

    private enum Status { case waiting, skip, ready }
    private var status: Status {
        guard !dismissed, LAAStaffRiseModel.eligible(
            phone: UIDevice.current.userInterfaceIdiom == .phone, interrupted: interrupted,
            voiceOver: voiceOver || UIAccessibility.isVoiceOverRunning,
            reduceMotion: reduceMotion || forceReduceMotion,
            reduceTransparency: reduceTransparency || forceReduceTransparency,
            increaseContrast: contrast == .increased, lowPower: lowPower
        ) else { return .skip }
        if phase == .active { return .ready }
        return presenting || phase == .background ? .skip : .waiting
    }

    var body: some View {
        ZStack {
            if status == .ready, presenting {
                if let art {
                    LAAStaffRiseCanvas(progress: scrub.progress, art: art, overtravel: scrub.overtravel)
                        .accessibilityHidden(true)
                } else {
                    // The exit is live even during the first bitmap decode.
                    GeometryReader { proxy in
                        LAAColor.background.overlay {
                            LAAStaffRiseCue().offset(y: proxy.size.height * 0.37)
                        }
                    }
                    .accessibilityHidden(true)
                }
                LAAStaffRiseInput { value in
                    if value.entered { dismiss() } else { scrub = value }
                }
            }
        }
        .ignoresSafeArea()
        .transaction { $0.disablesAnimations = true; $0.animation = nil }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        // ConduitApp owns routing. Also stand down for external links that
        // wait there for a connection before publishing a chat destination.
        .onOpenURL { _ in dismiss() }
        .onChange(of: colorScheme) { _, _ in if presenting { dismiss() } }
        .onDisappear { if presenting { dismiss() } }
        .task(id: status) {
            guard status != .waiting else { return }
            guard !consumed, status == .ready else { dismiss(); return }
            consumed = true
            presenting = true
            let dark = colorScheme == .dark
            let loader = Task.detached(priority: .userInitiated) {
                let resolver = StaffAssetResolver.bundled
                return LAAStaffRiseArt.prepare(isDark: dark) { resolver.resolve(profile: "laa-" + $0.rawValue).avatar }
            }
            let result = await withTaskCancellationHandler { await loader.value } onCancel: { loader.cancel() }
            guard !Task.isCancelled, presenting else { return }
            guard let result else { dismiss(); return }
            art = result
        }
    }

    private func dismiss() {
        consumed = true
        dismissed = true
        presenting = false
        art = nil
        scrub = .init()
    }
}

/// Full-screen scroll surface. Direct taps never dismiss the animation; assistive
/// technologies (VoiceOver / Switch Control / Escape) retain direct activation bypass.
private struct LAAStaffRiseInput: UIViewRepresentable {
    typealias Scrub = LAAStaffRiseModel.Scrub
    let update: (Scrub) -> Void

    func makeUIView(context: Context) -> Control {
        let control = Control(frame: .zero)
        control.isAccessibilityElement = true
        control.accessibilityTraits = .button
        control.accessibilityLabel = "Enter Hortensia"
        control.accessibilityHint = "Swipe up all the way to enter"
        control.accessibilityIdentifier = "laa.rise.enter"
        control.accessibilityViewIsModal = true
        let pan = UIPanGestureRecognizer(target: control, action: #selector(Control.pan(_:)))
        pan.allowedScrollTypesMask = .continuous
        control.addGestureRecognizer(pan)
        let wheel = UIPanGestureRecognizer(target: control, action: #selector(Control.wheel(_:)))
        wheel.allowedScrollTypesMask = .discrete
        wheel.allowedTouchTypes = []
        control.addGestureRecognizer(wheel)
        return control
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Control, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateUIView(_ control: Control, context: Context) { control.update = update }
    static func dismantleUIView(_ control: Control, coordinator: ()) {
        control.stop()
        control.update = nil
    }

    final class Control: UIView {
        var update: ((Scrub) -> Void)?
        private var scrub = Scrub()
        private var link: CADisplayLink?
        private var pastThreshold = false
        private var travel: Double { Scrub.travel(height: bounds.height) }

        override func accessibilityActivate() -> Bool { enter(); return true }
        override func accessibilityPerformEscape() -> Bool { enter(); return true }

        @objc func enter() {
            scrub.enter()
            publish()
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            if gesture.state == .began { scrub.begin() }
            scrub.drag(up: -gesture.translation(in: self).y / travel)
            if gesture.state == .ended || gesture.state == .cancelled {
                scrub.release(velocity: -gesture.velocity(in: self).y / travel, cancelled: gesture.state == .cancelled)
            }
            publish()
        }

        @objc func wheel(_ gesture: UIPanGestureRecognizer) {
            scrub.wheel(up: -gesture.translation(in: self).y / travel)
            gesture.setTranslation(.zero, in: self)
            publish()
        }

        @objc private func step(_ sender: CADisplayLink) {
            scrub.advance(seconds: sender.targetTimestamp - sender.timestamp)
            publish()
        }

        private func publish() {
            if !scrub.needsFrames { stop() }
            else if link == nil {
                let driver = CADisplayLink(target: self, selector: #selector(step(_:)))
                driver.add(to: .main, forMode: .common)
                link = driver
            }
            if !scrub.entered && (pastThreshold ? scrub.progress < 0.94 : scrub.progress >= Scrub.unlockThreshold) {
                pastThreshold.toggle()
                Haptics.selection()
            }
            update?(scrub)
        }

        func stop() { link?.invalidate(); link = nil }
    }
}

/// The same stateless frame is used for direct manipulation and inspection.
struct LAAStaffRiseCanvas: View {
    let progress: Double
    let art: LAAStaffRiseArt
    var overtravel: Double = 0

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private typealias Model = LAAStaffRiseModel
    private var night: Bool { art.isDark }
    private var reducedGlass: Bool { reduceTransparency || forceReduceTransparency || contrast == .increased }
    private let ink = LAAColorValues.color(LAAColorValues.burstRimLightHex)
    private let ice = LAAColorValues.color(LAAColorValues.burstIceTintHex)
    private let pearl = LAAColorValues.color(LAAColorValues.burstCoreWhiteHex)
    // laa-design:allow hard-colour Deep space behind the illuminated limbs of the globe.
    private let space = Color.black
    private let ocean = LAAColorValues.color(LAAColorValues.linkLight)
    private let aqua = LAAColorValues.color(LAAColorValues.linkDark)
    private let iris = LAAColorValues.modelAstra
    private var lift: Double { Model.smoothstep(0, 0.303, progress) }
    private var tilt: Double { 6 * (1 - progress) * sin(.pi * lift) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let dome = Model.domeState(at: progress, size: size)
            ZStack {
                LAAGlassClusterScope(spacing: 0) {
                    ZStack {
                        atmosphere(size: size).opacity(Model.backdropOpacity(at: progress))
                        plate(.globe)
                            .rotation3DEffect(.degrees(tilt - 9 * progress * (1 - progress)), axis: (1, 0, 0))
                            .rotationEffect(.degrees(24 - progress * 46))
                            .scaleEffect(0.90 + 0.10 * lift)
                            .offset(y: size.height * (Model.orbCenterY - 0.5 + 0.04 * (1 - lift)))
                            .opacity(Model.globeOpacity(at: progress, isDark: night))
                        lettering(size: size)
                        fountain(Model.behind, size: size)
                        lens(dome, viewport: size)
                            .offset(y: size.height * (dome.centerYFraction - 0.5 - overtravel * 0.44))
                            .opacity(dome.overallOpacity)
                        fountain(Model.inFront, size: size)
                    }
                }
                // Keep the scroll cue outside the Liquid Glass cluster so the rising lens never distorts its label.
                LAAStaffRiseCue()
                    .foregroundStyle(night ? pearl : ink)
                    .offset(y: size.height * (0.37 - 0.045 * progress - 0.14 * overtravel))
                    .opacity(1 - Model.smoothstep(0.78, 0.89, progress))
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    private func plate(_ kind: LAAStaffRisePlate.Kind) -> some View {
        LAAStaffRisePlate(kind: kind, night: night).equatable()
    }

    private func lettering(size: CGSize) -> some View {
        let title = Model.titleState(at: progress)
        let caption = Model.smoothstep(0.29, 0.40, progress) * (1 - Model.smoothstep(0.78, 0.90, progress))
        return ZStack {
            wordmark(width: min(266, size.width * 0.60, size.height * 0.37))
                .scaleEffect(title.scale)
                .rotation3DEffect(.degrees(-tilt), axis: (1, 0, 0))
                .blur(radius: title.blur)
                .opacity(title.opacity)
                .offset(y: -size.height * (0.075 + 0.086 * lift + 0.20 * overtravel))
            Text(verbatim: "Hortensia").font(.custom("Georgia", size: 34, relativeTo: .largeTitle))
                .foregroundStyle(night ? ice : ink)
                .opacity(caption)
                .offset(y: size.height * (0.226 - 0.056 * progress))
        }
    }

    private func atmosphere(size: CGSize) -> some View {
        ZStack(alignment: .bottom) {
            if night {
                space
                // laa-design:allow gradient The horizon light follows the rising lens.
                RadialGradient(colors: [ink, ink.opacity(0.44), space.opacity(0)],
                               center: .center, startRadius: 0, endRadius: size.width * 0.96)
                    .offset(y: size.height * (0.42 - 0.46 * lift))
                plate(.stars).offset(y: -size.height * 0.023 * progress)
            } else {
                ice
                // laa-design:allow gradient Atmospheric scattering in the daylight sky.
                LinearGradient(colors: [ocean.opacity(0.40), ocean.opacity(0.21), ice.opacity(0)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                // laa-design:allow gradient Cool zenith, warmer light at cloud level.
                LinearGradient(colors: [ink.opacity(0.31), iris.opacity(0.17), LAAColorValues.soapGlow.opacity(0.80)],
                               startPoint: .top, endPoint: .bottom)
                if let clouds = art.clouds {
                    Image(decorative: clouds, scale: 1).resizable()
                        .frame(width: size.width * 1.24, height: size.height * 0.39)
                        .offset(x: -size.width * 0.086 * progress, y: size.height * 0.085 * (1 - progress))
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func wordmark(width: Double) -> some View {
        VStack(spacing: LAASpace.s12) {
            Image(decorative: art.wordmark, scale: 3).resizable().scaledToFit()
                .frame(width: width)
                .overlay {
                    // laa-design:allow gradient A softbox crosses the curved metal only as the finger lifts.
                    LinearGradient(colors: [pearl.opacity(0), pearl.opacity(0.60), pearl.opacity(0)],
                                   startPoint: .leading, endPoint: .trailing)
                        .scaleEffect(x: 0.22, y: 1.5)
                        .rotationEffect(.degrees(18))
                        .offset(x: width * (progress * 6 - 0.52))
                        .mask(Image(decorative: art.wordmark, scale: 3).resizable())
                }
                // laa-design:allow shadow Narrow contact shadow behind the floating metal lettering.
                .shadow(color: space.opacity(0.28), radius: 3, y: 3)
            Text(verbatim: "HORTENSIA")
                .font(.system(size: 13, weight: .semibold)).tracking(4)
                .foregroundStyle(night ? ice : ink)
        }
    }

    /// Native iOS 26 Liquid Glass runs at live diameter so backdrop refraction and
    /// specular rim sharpness stay full-strength from bottom lift through central orb.
    private func lens(_ dome: Model.DomeState, viewport: CGSize) -> some View {
        let d = Model.lensDiameter(in: viewport)
        let liveDiameter = max(1, dome.diameter)
        let glint = sin(progress * 16)
        return ZStack {
            Group {
                if reducedGlass {
                    Circle()
                        .fill((night ? ink : pearl).opacity(0.90))
                        .overlay(Circle().strokeBorder((night ? pearl : ink).opacity(0.85), lineWidth: 1.5))
                } else if #available(iOS 26.0, *) {
                    Circle()
                        .fill(.clear)
                        .glassEffect(.clear.tint((night ? ice : pearl).opacity(night ? 0.05 : 0.08)), in: Circle())
                } else {
                    Circle().fill(.ultraThinMaterial)
                }
            }
            .frame(width: liveDiameter, height: liveDiameter)

            ZStack {
                if !reducedGlass {
                    refraction(dome, diameter: d, viewport: viewport)
                    plate(.lens)
                    plate(.spectrum)
                        .offset(x: d * 0.11 * sin(progress * 21 - 2.9), y: d * 0.044 * dome.chromaticIntensity)
                        .rotationEffect(.degrees(9 - progress * 60))
                        .opacity(dome.chromaticIntensity)
                    plate(.glare)
                        .rotationEffect(.degrees(21 * glint + tilt))
                        .opacity(0.84 + 0.16 * sin(progress * 25))
                }
            }
            .frame(width: d, height: d)
            .clipShape(Circle())
            .scaleEffect(liveDiameter / max(1, d))

            if !reducedGlass {
                Circle()
                    .strokeBorder(
                        // laa-design:allow gradient Live-width Fresnel glass rim that stays crisp down to the 88 pt aperture.
                        LinearGradient(
                            colors: [
                                pearl.opacity(night ? 0.92 : 0.96),
                                aqua.opacity(night ? 0.36 : 0.28),
                                ink.opacity(night ? 0.28 : 0.22),
                                pearl.opacity(night ? 0.64 : 0.80)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.25
                    )
                    .frame(width: liveDiameter, height: liveDiameter)
                Circle()
                    .inset(by: 1.5)
                    .strokeBorder(
                        // laa-design:allow gradient Inner specular meniscus ring conveying physical Liquid Glass wall thickness.
                        LinearGradient(
                            colors: [
                                pearl.opacity(night ? 0.36 : 0.56),
                                pearl.opacity(0),
                                ice.opacity(night ? 0.28 : 0.36)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .frame(width: liveDiameter, height: liveDiameter)
            }

            Image(systemName: "plus").font(.system(size: 20, weight: .medium))
                .foregroundStyle(night ? pearl : ink)
                // laa-design:allow shadow Subtle contrast halo keeps the aperture glyph crisp over translucent glass.
                .shadow(color: (night ? space : pearl).opacity(0.35), radius: 2, y: 0.5)
                .rotationEffect(.degrees(45 * (1 - dome.plusOpacity)))
                .opacity(dome.plusOpacity)
        }
        // laa-design:allow shadow Light scattering just outside the spherical Liquid Glass lens.
        .shadow(color: (night ? iris : ink).opacity(night ? 0.26 : 0.18),
                radius: max(10, liveDiameter * 0.052), y: night ? 0 : max(4, liveDiameter * 0.03))
    }

    /// Snell's law at the bright window's incidence angle. As the water-like
    /// dome contracts to glass, the transmitted image grows and the spectrum
    /// splits at the rim. Also visible without live backdrop sampling in previews.
    private func refraction(_ dome: Model.DomeState, diameter d: Double, viewport: CGSize) -> some View {
        let ior = 1.333 + 0.167 * lift
        let bend = asin(0.80) - asin(0.80 / ior)
        let magnification = 1 + tan(bend)
        return ZStack {
            if let clouds = art.clouds {
                Image(decorative: clouds, scale: 1).resizable()
                    .frame(width: viewport.width * 1.24, height: viewport.height * 0.39)
                    .scaleEffect(magnification)
                    .offset(x: viewport.width * 0.04 * lift,
                            y: viewport.height * (0.89 - dome.centerYFraction) * magnification)
                    .opacity(0.58 * (1 - 0.65 * Model.smoothstep(0.18, 0.55, progress)) * (1 - Model.smoothstep(0.72, 0.94, progress)))
            }
            ForEach(Model.reflections, id: \.id) { item in
                if case .staff(let staff) = item.payload, let image = art.portraits[staff] {
                    let age = Model.clamp01((progress - item.spawn) / 0.066)
                    let sign = item.spreadX < 0 ? -1.0 : 1.0
                    Image(decorative: image, scale: 1).resizable()
                        .frame(width: d * 0.32, height: d * 0.52)
                        .scaleEffect(magnification)
                        .rotationEffect(.degrees(sign * (29 - age * 64)))
                        .offset(x: d * sign * (0.36 - 0.14 * age), y: d * (0.20 - 0.83 * age))
                        .opacity(age == 1 ? 0 : 0.68 * sin(.pi * age))
                }
            }
        }
    }

    private func fountain(_ items: [Model.EmitterItem], size: CGSize) -> some View {
        let unit = min(size.width, size.height * 0.54)
        return ForEach(items, id: \.id) { item in
            let state = Model.particleState(for: item, at: progress)
            let side = unit * item.sizeFactor
            let emergence = Model.smoothstep(0.004, 0.053, Model.orbCenterY - state.yFraction)
            particle(item.payload)
                .frame(width: side, height: side)
                .scaleEffect(state.scale)
                .rotationEffect(.degrees(state.rotationDegrees))
                .offset(x: size.width * (state.xFraction - 0.5), y: size.height * (state.yFraction - 0.5))
                .opacity(state.opacity * emergence)
        }
    }

    @ViewBuilder private func particle(_ payload: Model.Payload) -> some View {
        switch payload {
        case .staff(let staff):
            if let portrait = art.portraits[staff] { Image(decorative: portrait, scale: 1).resizable() }
        case .chip(let label): plate(.badge(label))
        case .glassDrop: plate(.drop)
        }
    }
}

private struct LAAStaffRiseCue: View {
    var body: some View {
        VStack(spacing: LAASpace.s8) {
            Image(systemName: "chevron.up").font(.body.weight(.semibold))
            Text(verbatim: "Swipe up to enter").font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
        }
        .frame(minHeight: 44)
    }
}

/// These drawing commands have no access to progress. The display list stays
/// stable across samples; the parent only transforms and fades fixed plates.
private struct LAAStaffRisePlate: View, Equatable {
    enum Kind: Equatable { case stars, globe, lens, spectrum, glare, drop, badge(String) }
    let kind: Kind
    let night: Bool
    private typealias Model = LAAStaffRiseModel
    private var ink: Color { LAAColorValues.color(LAAColorValues.burstRimLightHex) }
    private var ice: Color { LAAColorValues.color(LAAColorValues.burstIceTintHex) }
    private var pearl: Color { LAAColorValues.color(LAAColorValues.burstCoreWhiteHex) }
    private var ocean: Color { LAAColorValues.color(LAAColorValues.linkLight) }
    private var blue: Color { LAAColorValues.modelGemini }
    private var iris: Color { LAAColorValues.modelAstra }
    private var aqua: Color { LAAColorValues.color(LAAColorValues.linkDark) }

    @ViewBuilder var body: some View {
        switch kind {
        case .stars: stars
        case .globe: globe
        default:
            Canvas { context, size in
                context.translateBy(x: size.width * 0.5, y: size.height * 0.5)
                if case .badge(let text) = kind {
                    badge(text, in: &context, side: size.width)
                } else {
                    context.scaleBy(x: size.width, y: size.height)
                    glass(&context)
                }
            }
        }
    }

    private var stars: some View {
        Canvas { context, size in
            for i in 0..<156 {
                let x = Double((i * 73 + i * i * 13 + 11) % 503) / 503 * size.width
                let y = Double((i * 43 + i * i * 29 + 53) % 541) / 541 * size.height
                let point = CGPoint(x: x, y: y)
                let bright = i.isMultiple(of: 13)
                let alpha = (bright ? 0.8 : 0.47) + 0.18 * sin(Double(i))
                if bright { glow(&context, at: point, radius: 4, color: ice.opacity(0.28 * alpha)) }
                let radius = bright ? 0.87 : 0.34 + Double(i % 4) * 0.10
                context.fill(circle(point, radius), with: .color(pearl.opacity(alpha)))
            }
        }
    }

    private func circle(_ center: CGPoint, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    }

    private func glow(_ context: inout GraphicsContext, at point: CGPoint, radius: Double, color: Color) {
        // laa-design:allow gradient Soft falloff of a point light in the launch illustration.
        let light = GraphicsContext.Shading.radialGradient(Gradient(colors: [color, color.opacity(0)]),
                                                           center: point, startRadius: 0, endRadius: radius)
        context.fill(circle(point, radius), with: light)
    }

    /// A pitched, rolling sphere. The two projected semicircles have different
    /// weights so that the far side recedes as the meridians cross the poles.
    private var globe: some View {
        Canvas { context, size in
            let radius = min(size.width * 0.412, size.height * 0.193)
            context.translateBy(x: size.width * 0.5, y: size.height * 0.5)
            if !night {
                // laa-design:allow gradient Subtle translucent volume so the daylight back sphere reads clearly without washing out.
                let daylightVolume = Gradient(stops: [
                    .init(color: pearl.opacity(0.30), location: 0),
                    .init(color: ocean.opacity(0.08), location: 0.62),
                    .init(color: ink.opacity(0.15), location: 1)
                ])
                context.fill(
                    circle(.zero, radius),
                    with: .radialGradient(daylightVolume,
                                          center: CGPoint(x: -radius * 0.24, y: -radius * 0.28),
                                          startRadius: 0, endRadius: radius * 1.18)
                )
            }
            let pitch = 0.54
            let c = cos(pitch), s = sin(pitch)
            let wireColor = night ? ice : ink
            let nearAlpha = night ? 0.34 : 0.30
            let farAlpha = night ? 0.115 : 0.10
            let wireWidth = night ? 0.60 : 0.78
            // A 3D circle on axes u,v projects to an affine ellipse. Start the
            // arc where its depth changes sign, without sampling a polyline.
            func ring(_ u: SIMD3<Double>, _ v: SIMD3<Double>, offset: SIMD3<Double> = .zero) {
                let transform = CGAffineTransform(a: u.x * radius, b: u.y * radius, c: v.x * radius,
                                                  d: v.y * radius, tx: offset.x * radius, ty: offset.y * radius)
                let zero = atan2(-u.z, v.z)
                let shift = asin(Model.clamp01(abs(offset.z) / max(0.001, hypot(u.z, v.z)))) * (offset.z < 0 ? -1 : 1)
                let split = zero + .pi + shift
                for near in [false, true] {
                    var path = Path()
                    path.addArc(center: .zero, radius: 1, startAngle: .radians(near ? zero - shift : split),
                                endAngle: .radians(near ? split : zero + 2 * .pi - shift), clockwise: false)
                    context.stroke(path.applying(transform),
                                   with: .color(wireColor.opacity(near ? nearAlpha : farAlpha)),
                                   lineWidth: wireWidth)
                }
            }
            for i in 0..<6 {
                let a = Double(i) * .pi / 6 + 0.23
                ring(SIMD3(cos(a), -s * sin(a), c * sin(a)), SIMD3(0, c, s))
            }
            for i in -2...2 {
                let y = Double(i) * 0.38, r = sqrt(1 - y * y)
                ring(SIMD3(r, 0, 0), SIMD3(0, -r * s, r * c), offset: SIMD3(0, y * c, y * s))
            }
            context.stroke(circle(.zero, radius),
                           with: .color(wireColor.opacity(night ? 0.28 : 0.36)),
                           lineWidth: night ? 0.65 : 0.90)
            if !night {
                context.stroke(circle(.zero, radius - 1.0),
                               with: .color(pearl.opacity(0.45)),
                               lineWidth: 0.80)
            }
            context.rotate(by: .degrees(-31))
            let orbit = CGRect(x: -1.10 * radius, y: -0.49 * radius, width: 2.2 * radius, height: 0.98 * radius)
            let path = Path(ellipseIn: orbit)
            let orbitColor = night ? aqua : blue
            context.stroke(path, with: .color(orbitColor.opacity(night ? 0.38 : 0.48)), lineWidth: night ? 0.75 : 0.90)
            let phase = -3.7
            let beacon = CGPoint(x: 1.10 * radius * cos(phase), y: 0.49 * radius * sin(phase))
            for width in [8.0, 4.0, 1.5] {
                // laa-design:allow gradient Moving caustic on the orbital filament.
                let trail = GraphicsContext.Shading.radialGradient(
                    Gradient(colors: [orbitColor.opacity((night ? 0.78 : 0.72) / width), orbitColor.opacity(0)]),
                    center: beacon, startRadius: 0, endRadius: radius * 1.2
                )
                context.stroke(path, with: trail, lineWidth: width)
            }
            glow(&context, at: beacon, radius: 13, color: orbitColor.opacity(night ? 0.70 : 0.55))
            context.fill(circle(beacon, night ? 1.7 : 2.0), with: .color(pearl))
            if !night {
                context.stroke(circle(beacon, 2.5), with: .color(ink.opacity(0.32)), lineWidth: 0.75)
            }
        }
    }

    private func glass(_ context: inout GraphicsContext) {
        let sphere = circle(.zero, 0.50)
        context.clip(to: sphere)
        if kind == .spectrum { spectrum(&context); return }
        if kind == .glare { glare(&context); return }
        let droplet = kind == .drop
        let base = night ? ink : ice
        let thickness = droplet ? 0.12 : 0.055
        // laa-design:allow gradient Crystal-clear centre with Fresnel glass wall and luminous grazing rim.
        let depth = Gradient(stops: droplet ? [
            .init(color: base.opacity(night ? 0.24 : 0.12), location: 0),
            .init(color: (night ? iris : pearl).opacity(0.10), location: 0.58),
            .init(color: ink.opacity(0.14), location: 0.80),
            .init(color: pearl.opacity(0.28), location: 1 - thickness),
            .init(color: ice.opacity(0.45), location: 0.968),
            .init(color: pearl.opacity(0.78), location: 0.992),
            .init(color: ink.opacity(0.75), location: 1)
        ] : [
            .init(color: base.opacity(night ? 0.05 : 0.03), location: 0),
            .init(color: (night ? iris : ocean).opacity(night ? 0.06 : 0.04), location: 0.62),
            .init(color: ink.opacity(night ? 0.16 : 0.10), location: 0.84),
            .init(color: pearl.opacity(night ? 0.34 : 0.50), location: 1 - thickness),
            .init(color: ice.opacity(night ? 0.68 : 0.78), location: 0.985),
            .init(color: pearl.opacity(night ? 0.86 : 0.92), location: 0.996),
            .init(color: (night ? ink : ocean).opacity(night ? 0.72 : 0.38), location: 1)
        ])
        // laa-design:allow gradient Depth is measured from the optical centre of the sphere.
        context.fill(sphere, with: .radialGradient(depth, center: .zero, startRadius: 0, endRadius: 0.50))
        // laa-design:allow gradient Broad window reflection at the crown, bright caustic at the foot.
        let rim = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [pearl.opacity(0.95), ice.opacity(0.12), blue.opacity(0.16), pearl.opacity(0.74)]),
            startPoint: CGPoint(x: -0.14, y: -0.48), endPoint: CGPoint(x: 0.10, y: 0.48)
        )
        context.stroke(circle(.zero, 0.496), with: rim, lineWidth: droplet ? 0.045 : 0.010)
        if droplet { glare(&context) }
    }

    private func spectrum(_ caustic: inout GraphicsContext) {
        caustic.opacity *= night ? 0.88 : 0.76
        caustic.translateBy(x: 0, y: -0.397)
        caustic.scaleBy(x: 0.333, y: 0.226)
        // laa-design:allow gradient A compressed spectral reflection sweeps through the crown.
        let rainbow = Gradient(stops: [
            .init(color: ink.opacity(0.20), location: 0), .init(color: ink.opacity(0.37), location: 0.31),
            .init(color: aqua.opacity(0.51), location: 0.54), .init(color: blue.opacity(0.82), location: 0.71),
            .init(color: iris.opacity(0.53), location: 0.81), .init(color: ink.opacity(0.10), location: 0.90),
            .init(color: LAAColorValues.soapGlow.opacity(0.38), location: 0.97), .init(color: ice.opacity(0), location: 1)
        ])
        // laa-design:allow gradient Elliptical refraction follows the curvature of the moving lens.
        caustic.fill(circle(.zero, 1), with: .radialGradient(rainbow, center: .zero, startRadius: 0, endRadius: 1))
    }

    private func glare(_ context: inout GraphicsContext) {
        let droplet = kind == .drop
        glow(&context, at: CGPoint(x: -0.08, y: -0.50), radius: 0.33, color: pearl.opacity(0.34))
        // Offset the centre of a tight band so it grazes the upper rim and
        // feathers to nothing on the sides, without a stack of blurred strokes.
        // laa-design:allow gradient Crown reflection with a narrow white core.
        let crown = Gradient(stops: [
            .init(color: pearl.opacity(0), location: 0), .init(color: pearl.opacity(0.15), location: 0.27),
            .init(color: pearl.opacity(0.59), location: 0.55), .init(color: pearl.opacity(0.22), location: 0.79),
            .init(color: pearl.opacity(0), location: 1)
        ])
        // laa-design:allow gradient The reflected light tracks the tilt of the lens.
        context.fill(circle(.zero, 0.5), with: .radialGradient(crown, center: CGPoint(x: 0.04, y: 0.14),
                                                              startRadius: 0.56, endRadius: 0.655))
        var reflection = context
        reflection.rotate(by: .degrees(-28))
        // The three transmitted wavelengths feather into one long curved
        // catchlight; only the waterline retains a sharply focused highlight.
        reflection.translateBy(x: 0.424, y: 0)
        reflection.scaleBy(x: 0.033, y: 0.18)
        reflection.opacity *= droplet ? 1 : 0.70
        for (x, color) in [(-0.40, blue), (-0.23, aqua), (0.20, LAAColorValues.soapGlow), (0, pearl)] {
            glow(&reflection, at: CGPoint(x: x, y: 0), radius: 1, color: color)
        }
        if droplet {
            context.fill(circle(CGPoint(x: -0.216, y: -0.253), 0.072), with: .color(pearl))
        } else {
            let foot = CGPoint(x: -0.27, y: 0.342)
            glow(&context, at: foot, radius: 0.12, color: aqua.opacity(0.32))
            glow(&context, at: foot, radius: 0.028, color: pearl)
            context.fill(circle(foot, 0.004), with: .color(pearl))
        }
    }

    private func badge(_ label: String, in context: inout GraphicsContext, side: Double) {
        // A rounded speech die with a cut-in tail and an unbroken white keyline.
        context.scaleBy(x: side / 80, y: side / 80)
        var bubble = Path()
        bubble.move(to: CGPoint(x: -20, y: 18))
        bubble.addLine(to: CGPoint(x: -25, y: 27))
        bubble.addLine(to: CGPoint(x: -11, y: 18))
        bubble.addLine(to: CGPoint(x: 20, y: 18))
        bubble.addCurve(to: CGPoint(x: 20, y: -18), control1: CGPoint(x: 46, y: 18), control2: CGPoint(x: 46, y: -18))
        bubble.addLine(to: CGPoint(x: -20, y: -18))
        bubble.addCurve(to: CGPoint(x: -20, y: 18), control1: CGPoint(x: -46, y: -18), control2: CGPoint(x: -46, y: 18))
        bubble.closeSubpath()
        context.stroke(bubble, with: .color(pearl), style: StrokeStyle(lineWidth: 6, lineJoin: .round))
        context.fill(bubble, with: .color(pearl))
        context.stroke(bubble, with: .color(ink), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
        let text = Text(verbatim: label).font(.system(size: 17, weight: .bold, design: .rounded)).foregroundColor(ink)
        context.draw(text, at: .zero)
    }
}
#endif
