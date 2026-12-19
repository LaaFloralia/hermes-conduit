#if LAA_BUILD
import SwiftUI
import UIKit

/// A single, non-modal pass over the live shell. No movie players or network requests.
struct LAAStaffRise: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let interrupted: Bool
    @State private var portraits: [LAAStaff: UIImage] = [:]
    @State private var start: Date?
    @State private var finished = false
    @MainActor private static var presented = false
    private static let duration = 1.48

    private var enabled: Bool {
        !finished && !interrupted && !reduceMotion && !UIAccessibility.isVoiceOverRunning
            && UIDevice.current.userInterfaceIdiom == .phone && phase == .active
    }

    var body: some View {
        ZStack {
            if enabled, let start {
                GeometryReader { proxy in
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { clock in
                        let t = min(1, max(0, clock.date.timeIntervalSince(start) / Self.duration))
                        ZStack {
                            LAAColor.background.opacity(0.88 * min(1, t * 5, (1 - t) * 3))
                            if #available(iOS 26.0, *), !reduceTransparency {
                                GlassEffectContainer(spacing: 8) {
                                    constellation(t, size: proxy.size)
                                }
                            } else {
                                constellation(t, size: proxy.size)
                            }
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: enabled) {
            guard enabled, !Self.presented else { return }
            Self.presented = true
            let loader = Task.detached(priority: .userInitiated) {
                var frames: [LAAStaff: UIImage] = [:]
                for item in Path.all {
                    if Task.isCancelled { break }
                    let image = LAAStaffBadgeImageCache.shared.image(for: "laa-" + item.staff.rawValue, staff: item.staff)
                    frames[item.staff] = image?.preparingThumbnail(of: CGSize(width: 320, height: 320)) ?? image
                }
                return frames
            }
            defer {
                finished = true
                start = nil
                portraits.removeAll()
            }
            let frames = await withTaskCancellationHandler { await loader.value } onCancel: { loader.cancel() }
            guard !Task.isCancelled, frames[.monet] != nil else { return }
            portraits = frames
            start = Date()
            try? await Task.sleep(for: .seconds(Self.duration))
        }
    }

    private func constellation(_ time: Double, size: CGSize) -> some View {
        ZStack {
            ForEach(Path.all, id: \.staff) { path in
                if let image = portraits[path.staff] {
                    let p = min(1, max(0, (time - path.lag) / 0.78))
                    let exit = min(1, max(0, (time - 0.56 - path.lag * 0.45) / 0.4))
                    let x = path.x + path.drift * sin(.pi * p)
                    let y = path.y + (1.2 - path.y) * pow(1 - p, 3) - 1.12 * exit * exit
                    let side = min(size.width, size.height * 0.56) * path.diameter
                    Image(uiImage: image)
                        .resizable().scaledToFit()
                        .padding(side * 0.07)
                        .frame(width: side, height: side)
                        .background { lens }
                        .rotationEffect(.degrees(path.drift * 210 * (1 - p - exit)))
                        .scaleEffect(0.72 + 0.28 * sin(.pi * p))
                        .position(x: x * size.width, y: y * size.height)
                        .zIndex(path.diameter)
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder private var lens: some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            Color.clear.glassEffect(.regular, in: Circle())
        } else {
            Circle().fill(LAAColor.surface)
        }
    }

    /// Normalized centre, scale, sway and stagger, in depth order with Monet foremost.
    private struct Path: Sendable {
        let staff: LAAStaff
        let x, y, diameter, drift, lag: Double
        init(_ staff: LAAStaff, _ x: Double, _ y: Double, _ diameter: Double, _ drift: Double, _ lag: Double) {
            self.staff = staff
            self.x = x
            self.y = y
            self.diameter = diameter
            self.drift = drift
            self.lag = lag
        }
        static let all: [Self] = [
            .init(.monet, 0.5, 0.48, 0.37, 0, 0.06),
            .init(.design, 0.1684, 0.3889, 0.21, -0.003, 0.1465),
            .init(.argus, 0.7736, 0.5465, 0.235, 0.1054, 0.0829),
            .init(.cto, 0.386, 0.2616, 0.225, 0.0003, 0.0443),
            .init(.cmo, 0.6718, 0.3052, 0.195, 0.0006, 0.0588),
            .init(.cfo, 0.1289, 0.6148, 0.18, -0.0738, 0.0938),
            .init(.cpo, 0.8263, 0.2744, 0.17, 0.0914, 0.0918),
            .init(.reviewer, 0.4387, 0.6377, 0.21, -0.008, 0.16),
            .init(.researcher, 0.6324, 0.71, 0.16, 0.0957, 0.1181),
            .init(.cro, 0.2336, 0.768, 0.16, 0.0079, 0.1458),
            .init(.clo, 0.8286, 0.7631, 0.16, 0.0449, 0.1308),
            .init(.cso, 0.5078, 0.1409, 0.16, 0.0704, 0.0367)
        ]
    }
}
#endif
