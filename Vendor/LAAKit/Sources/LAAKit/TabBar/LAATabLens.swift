import SwiftUI

/// The raised lens alone overhangs the 56 pt track. Its native glass and the
/// optical pass over the actual icons share one continuous presentation rect.
struct LAATabLens: ViewModifier, Animatable {
    let item: Double
    nonisolated var center: Double
    nonisolated var lift: Double
    nonisolated var stretch: Double
    var targetCenter: Double? = nil
    var arrivalSerial: Int = 0
    var onArrive: ((Int) -> Void)? = nil
    @State private var arrivalTracker = LAAGlassTabBarArrivalTracker()
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
    @LAAReduceTransparency private var reduceTransparency

    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(center, .init(lift, stretch)) }
        set { (center, lift, stretch) = (newValue.first, newValue.second.first, newValue.second.second) }
    }

    private var amount: Double { min(1, max(0, lift)) }

    var size: CGSize {
        let bar = LAATabBarToken.height, inset = LAATabBarToken.inset
        let speed = min(0.1, max(0, stretch))
        let raisedHeight = bar + 2 * inset * (1 - 2 * speed)
        let raisedWidth = max(raisedHeight, item * (1.28 + speed))
        let rest = bar - 2 * inset
        return CGSize(width: item + (raisedWidth - item) * amount,
                      height: rest + (raisedHeight - rest) * amount)
    }

    // Xcode compiles the Swift package's Metal resource for app targets.
    // Command-line SwiftPM and hosts without a metallib retain native glass.
    private static let hasLibrary = Bundle.module.url(forResource: "default", withExtension: "metallib") != nil

    private struct ArrivalCheck: Equatable {
        let serial: Int
        let reached: Bool
    }

    func body(content: Content) -> some View {
        let reached = targetCenter.map {
            LAAGlassTabBarLayout.lensHasReached(center: center, target: $0, itemWidth: item)
        } ?? true
        let arrivalCheck = ArrivalCheck(serial: arrivalSerial, reached: reached)
        return content
            .layerEffect(ShaderLibrary.bundle(.module).laaTabRefraction(
                .float2(center, LAATabBarToken.height / 2), .float2(size), .float(amount), .color(palette.bg)),
                maxSampleOffset: CGSize(width: LAASpace.s8, height: LAASpace.s8),
                isEnabled: amount > 0 && !reduceTransparency && Self.hasLibrary)
            .background(alignment: .leading) {
                // laa-design:allow pill One native lifted lens, never a second static glass track.
                let shape = Capsule()
                let rest = reduceTransparency ? palette.selection : palette.text.opacity(scheme == .dark ? 0.14 : 0.08)
                ZStack {
                    shape.fill(rest).opacity(1 - amount)
                    if amount > 0, !reduceTransparency, #available(iOS 26, macOS 26, watchOS 26, *) {
                        shape.fill(.clear)
                            .glassEffect(Glass.clear.interactive(), in: shape)
                            .glassEffectTransition(.materialize)
                            .opacity(amount)
                    }
                }
                .frame(width: size.width, height: size.height)
                .offset(x: center - size.width / 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onChange(of: arrivalCheck) { _, next in
                if arrivalTracker.observe(serial: next.serial, reached: next.reached) {
                    onArrive?(next.serial)
                }
            }
    }
}
