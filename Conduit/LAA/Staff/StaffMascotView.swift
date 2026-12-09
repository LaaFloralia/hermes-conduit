#if LAA_BUILD
import ImageIO
import QuartzCore
import SwiftUI

/// A drag turns the mascot any distance around; a flick carries on and slows.
/// Left alone it comes back to face the viewer, the short way round.
struct StaffTurnSpin: Equatable {
    static let turnsPerPoint = 1.0 / 520
    static let settleAfter = 1.6

    var turn = 0.0
    var velocity = 0.0
    var dragging = false
    var sinceTouch = Double.infinity

    var isFacingFront: Bool {
        !dragging && velocity == 0 && abs(turn - turn.rounded()) < 0.002
    }

    mutating func drag(dx: Double) {
        dragging = true
        velocity = 0
        sinceTouch = 0
        turn += dx * Self.turnsPerPoint
    }

    mutating func release(velocityX: Double) {
        dragging = false
        velocity = velocityX * Self.turnsPerPoint
    }

    mutating func advance(by dt: Double) {
        guard !dragging else { return }
        sinceTouch += dt
        turn += velocity * dt
        velocity *= exp(-2.2 * dt)
        if abs(velocity) < 0.02 { velocity = 0 }
        guard sinceTouch > Self.settleAfter, velocity == 0 else { return }
        turn += (turn.rounded() - turn) * min(1, dt * 4)
    }

    func frame(of count: Int) -> Int {
        Int(((turn - turn.rounded(.down)) * Double(count)).rounded()) % count
    }
}

/// The pre-rendered turn under the finger. One frame decodes at a time off the
/// main thread, so a fast drag skips frames rather than queueing them, and only
/// the frame on screen stays in memory.
@MainActor
final class StaffMascotTurner: ObservableObject {
    @Published private(set) var frame: CGImage?
    @Published private(set) var turning = false
    @Published private(set) var compensation: LAAStaffArtCompensation = .identity

    private var spin = StaffTurnSpin()
    private var source: CGImageSource?
    private var sourceURL: URL?
    private var sourceCount = 1
    private var sourceGeneration = 0
    private var loading = false
    private let loadSource: @Sendable (URL) -> CGImageSource?
    private var link: CADisplayLink?
    private var last = CACurrentMediaTime()
    private var wanted = 0
    private var decoding = false
    private let decoder = DispatchQueue(label: "com.laa.staff.turn", qos: .userInteractive)

    init(loadSource: @escaping @Sendable (URL) -> CGImageSource? = {
        CGImageSourceCreateWithURL($0 as CFURL, nil)
    }) {
        self.loadSource = loadSource
    }

    func drag(by dx: Double, url: URL, profile: String? = nil) {
        turning = true
        spin.drag(dx: dx)
        if sourceURL != url || (source == nil && !loading) {
            sourceGeneration &+= 1
            let generation = sourceGeneration
            sourceURL = url
            source = nil
            frame = nil
            compensation = .identity
            loading = true
            decoding = false
            let loadSource = loadSource
            let targetStill = profile
                .flatMap { LAAStaff(profile: $0)?.rawValue }
                .flatMap { LAAStaffArtMetrics.metrics(for: $0)?.still }
            // Creating a HEIC source reads its container and frame metadata.
            // Measure frame 0 against the staff's still box off the main thread
            // so the handover between compensated video and turn frames has no jump.
            decoder.async { [weak self] in
                let source = loadSource(url)
                let count = source.map { max(CGImageSourceGetCount($0), 1) } ?? 1
                let comp: LAAStaffArtCompensation
                if let source, let targetStill,
                   let frame0 = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    comp = Self.turnCompensation(frame0: frame0, matching: targetStill)
                } else {
                    comp = .identity
                }
                DispatchQueue.main.async {
                    guard let self, self.sourceGeneration == generation else { return }
                    self.loading = false
                    self.source = source
                    self.sourceCount = count
                    self.compensation = comp
                    if self.turning { self.show() }
                }
            }
        }
        show()
    }

    func release(velocityX: Double, reduceMotion: Bool) {
        guard turning else { return }
        guard !reduceMotion else { return stop() }
        spin.release(velocityX: velocityX)
        guard link == nil else { return }
        last = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        spin = StaffTurnSpin()
        turning = false
    }

    /// Computes scale + bottom-center offset aligning turn frame 0 onto the
    /// still's normalized alpha box (which the compensated thinking video also
    /// matches). Returns `.identity` when frame 0 already aligns within 1%.
    nonisolated static func turnCompensation(frame0: CGImage, matching still: LAAStaffArtBox) -> LAAStaffArtCompensation {
        guard let box = alphaBox(of: frame0), box.height > 0 else { return .identity }
        // Tolerances are inclusive: a frame exactly at the limit (0.89 vs 0.885
        // measures 0.0050000000000000044 in Double) counts as aligned.
        let epsilon = 1e-9
        let heightDelta = abs(box.height - still.height) / max(still.height, 0.001)
        let bottomDelta = abs(box.bottom - still.bottom)
        let centerDelta = abs(box.centerX - still.centerX)
        guard heightDelta > 0.01 + epsilon || bottomDelta > 0.005 + epsilon || centerDelta > 0.005 + epsilon else {
            return .identity
        }
        let scale = min(1.25, max(0.85, still.height / box.height))
        let offsetX = still.centerX - (0.5 + (box.centerX - 0.5) * scale)
        let offsetY = still.bottom - (0.5 + (box.bottom - 0.5) * scale)
        return LAAStaffArtCompensation(scale: scale, offsetX: offsetX, offsetY: offsetY)
    }

    nonisolated private static func alphaBox(of cg: CGImage) -> LAAStaffArtBox? {
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w
        var maxX = -1
        var minY = h
        var maxY = -1
        for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w {
                if buf[row + x * 4 + 3] > 24 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let height = Double(maxY - minY + 1) / Double(h)
        let centerX = (Double(minX) + Double(maxX + 1)) * 0.5 / Double(w)
        let bottom = Double(maxY + 1) / Double(h)
        return LAAStaffArtBox(height: height, centerX: centerX, bottom: bottom)
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        spin.advance(by: min(now - last, 0.1))
        last = now
        show()
        if spin.isFacingFront { stop() }
    }

    private func show() {
        guard let source else { return }
        wanted = spin.frame(of: sourceCount)
        guard !decoding else { return }
        decoding = true
        let index = wanted
        let generation = sourceGeneration
        decoder.async { [weak self] in
            let image = CGImageSourceCreateImageAtIndex(source, index, [
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
            DispatchQueue.main.async {
                guard let self, self.sourceGeneration == generation else { return }
                self.decoding = false
                self.frame = image
                if self.wanted != index { self.show() }
            }
        }
    }
}

/// The mascot's looped video, with the 360° turn taking over under the finger.
struct StaffMascotView: View {
    let profile: String
    let name: String
    var fallbackURL: URL? = nil
    var size: CGFloat
    var activity: StaffAvatarActivity = .resting
    var motionState: LAAStaffMotionState? = nil
    var surface: LAAStaffSurface = .chat
    var level: Float = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var turner = StaffMascotTurner()
    @State private var lastX: CGFloat = 0

    private var turnURL: URL? { StaffAssetResolver.bundled.resolve(profile: profile).turn }
    private var showsTurn: Bool { turner.turning && turner.frame != nil }

    var body: some View {
        ZStack {
            StaffAvatarView(
                profile: profile,
                name: name,
                fallbackURL: fallbackURL,
                size: size,
                activity: activity,
                motionState: motionState,
                surface: surface
            )
                .opacity(showsTurn ? 0 : 1)
            Group {
                if let frame = turner.frame {
                    Image(decorative: frame, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .scaleEffect(CGFloat(turner.compensation.scale), anchor: .center)
                        .offset(
                            x: CGFloat(turner.compensation.offsetX) * size,
                            y: CGFloat(turner.compensation.offsetY) * size
                        )
                        .accessibilityHidden(true)
                }
            }
            .opacity(showsTurn ? 1 : 0)
            .allowsHitTesting(false)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showsTurn)
        .scaleEffect(x: reduceMotion ? 1 : 1 + CGFloat(level) * 0.05,
                     y: reduceMotion ? 1 : 1 - CGFloat(level) * 0.05, anchor: .bottom)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
        .contentShape(Rectangle())
        .gesture(turnGesture)
        .laaSwipeNavigationExcluded()
        .onChange(of: profile) { _, _ in turner.stop() }
        .onDisappear { turner.stop() }
    }

    private var turnGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard let turnURL else { return }
                turner.drag(by: value.translation.width - lastX, url: turnURL, profile: profile)
                lastX = value.translation.width
            }
            .onEnded { value in
                lastX = 0
                turner.release(velocityX: value.velocity.width, reduceMotion: reduceMotion)
            }
    }
}
#endif
