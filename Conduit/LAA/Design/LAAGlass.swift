#if LAA_BUILD
import LAAKit
import SwiftUI

extension EnvironmentValues {
    /// True while inside an enclosing `LAAGlassClusterScope` so nested scopes
    /// render directly instead of creating a nested `GlassEffectContainer`.
    @Entry var laaInsideGlassCluster = false
}

/// Single-level Liquid Glass container with structural nesting protection.
/// On iOS 26+ when transparency is enabled and no outer cluster is active, wraps
/// `content` in `LAAGlassCluster` and sets `laaInsideGlassCluster = true`.
/// Otherwise renders `content` directly so nested `GlassEffectContainer` is impossible.
struct LAAGlassClusterScope<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    @Environment(\.laaInsideGlassCluster) private var insideCluster
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency

    init(
        spacing: CGFloat = CGFloat(LAAGlassToken.clusterSpacing),
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.content = content()
    }

    private var reduceTransparency: Bool {
        systemReduceTransparency || forceReduceTransparency
    }

    @ViewBuilder var body: some View {
        if #available(iOS 26.0, *), !reduceTransparency, !insideCluster {
            LAAGlassCluster(spacing: Double(spacing)) {
                content
            }
            .environment(\.laaInsideGlassCluster, true)
        } else {
            content
        }
    }
}

/// Centralized Liquid Glass spring presets. The press, bar and week presets come from the
/// kit's shared `LAAInteractionMotion` (one source with the glass tab bar); `snappy` and `soft`
/// stay on `LAAMotionToken` for the controls outside those three families.
/// Extends `LAAGlassMotion` (declared in `LAACeremony.swift`) and collapses to `nil`
/// under Reduce Motion so state changes switch cleanly without travel.
extension LAAGlassMotion {
    struct SpringSpec: Equatable, Sendable {
        let response: Double
        let damping: Double

        init(response: Double, damping: Double) {
            self.response = response
            self.damping = damping
        }

        init(_ token: LAASpringToken) {
            self.response = token.response
            self.damping = token.damping
        }

        init(_ spring: LAAInteractionMotion.Spring) {
            self.response = spring.response
            self.damping = spring.dampingFraction
        }
    }

    enum Preset: Equatable, Sendable {
        /// Standard interactive travel (selection indicators, switch snap, cluster changes).
        case snappy
        /// Larger morph transitions for panels and floating glass surfaces.
        case soft
        /// A press and its release, and a control's own glyph change (`LAAInteractionMotion.button`).
        case tactilePress
        /// Bars: a lens landing, a floating or bottom bar arriving and leaving, the composer's rows
        /// and trays (`LAAInteractionMotion.bar`).
        case bar
        /// The calendar's week: a day's highlight, a week paging in, a swipe settling
        /// (`LAAInteractionMotion.week`).
        case week
    }

    static let snappy = SpringSpec(LAAMotionToken.snappy)
    static let soft = SpringSpec(LAAMotionToken.soft)
    static let tactilePress = SpringSpec(LAAInteractionMotion.button)
    static let bar = SpringSpec(LAAInteractionMotion.bar)
    static let week = SpringSpec(LAAInteractionMotion.week)

    static func spec(for preset: Preset) -> SpringSpec {
        switch preset {
        case .snappy: snappy
        case .soft: soft
        case .tactilePress: tactilePress
        case .bar: bar
        case .week: week
        }
    }

    static func spring(_ preset: Preset, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        let spec = spec(for: preset)
        return .spring(response: spec.response, dampingFraction: spec.damping)
    }

    /// The preset for an event handler in a view that reads no Reduce Motion environment of its
    /// own; `nil` (the change is immediate) while the system setting is on.
    @MainActor static func event(_ preset: Preset) -> Animation? {
        spring(preset, reduceMotion: UIAccessibility.isReduceMotionEnabled)
    }

    /// The preset's spring, or under Reduce Motion the shared 150 ms cross-fade
    /// (`LAAInteractionMotion.reducedCrossFadeDuration`). Only for changes that stay in place
    /// under Reduce Motion: a glyph or colour swap, an `.opacity` insertion that takes no room.
    static func crossFade(_ preset: Preset, reduceMotion: Bool) -> Animation? {
        guard reduceMotion else { return spring(preset, reduceMotion: false) }
        return .easeInOut(duration: LAAInteractionMotion.reducedCrossFadeDuration)
    }

    /// `motion` normally; a fade alone under Reduce Motion.
    static func transition(_ motion: AnyTransition, reduceMotion: Bool) -> AnyTransition {
        LAAInteractionMotion.transition(motion, reduceMotion: reduceMotion)
    }

    /// Tight interactive spring for continuous finger tracking along a glass track.
    static func follow(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return .interactiveSpring(
            response: LAAMotionToken.quick,
            dampingFraction: LAAMotionToken.snappy.damping
        )
    }

    /// Executes `body` inside the preset spring when motion is enabled, or directly under Reduce Motion.
    @discardableResult
    static func perform<Result>(
        _ preset: Preset = .snappy,
        reduceMotion: Bool,
        _ body: () throws -> Result
    ) rethrows -> Result {
        if let animation = spring(preset, reduceMotion: reduceMotion) {
            return try withAnimation(animation, body)
        }
        return try body()
    }
}

/// Single Hortensia Liquid Glass surface modifier layered on top of LAAKit tokens.
/// Applies native `Glass.regular` on iOS 26+ with optional accent tint, interactive specular
/// response, `glassEffectID` morph identity, and Increase Contrast `LAAColor.text` border.
/// Falls back to opaque `palette.surface` + 1pt `LAAColor.separator` (which resolves to
/// `text` under Increase Contrast) when Reduce Transparency is active or pre-iOS 26.
struct LAAGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tinted: Bool
    let glassID: String?
    let namespace: Namespace.ID?

    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var reduceTransparency: Bool { systemReduceTransparency || forceReduceTransparency }
    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            if let glassID, let namespace {
                content
                    .glassEffect(glass, in: shape)
                    .glassEffectID(reduceMotion ? nil : glassID, in: namespace)
                    .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                    .overlay {
                        if contrast == .increased {
                            shape.strokeBorder(LAAColor.text, lineWidth: LAAStroke.rule)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            } else {
                content
                    .glassEffect(glass, in: shape)
                    .overlay {
                        if contrast == .increased {
                            shape.strokeBorder(LAAColor.text, lineWidth: LAAStroke.rule)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
        } else {
            content
                .background(shape.fill(palette.surface))
                .overlay {
                    shape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
    }

    @available(iOS 26.0, *)
    private var glass: Glass {
        var surface = Glass.regular
        if tinted { surface = surface.tint(palette.accent.opacity(0.18)) }
        if interactive { surface = surface.interactive() }
        return surface
    }
}

extension View {
    /// Unified interactive Liquid Glass surface on top of LAAKit.
    /// Reading surfaces (rows, cards, prose, timeline blocks) stay opaque.
    func laaInteractiveGlass<S: InsettableShape>(
        in shape: S,
        interactive: Bool = true,
        tinted: Bool = false,
        glassID: String? = nil,
        namespace: Namespace.ID? = nil
    ) -> some View {
        modifier(
            LAAGlassSurfaceModifier(
                shape: shape,
                interactive: interactive,
                tinted: tinted,
                glassID: glassID,
                namespace: namespace
            )
        )
    }

    /// Standard control sizing via `LAAButtonStyle` (`primary` or `secondary`),
    /// separating visual height (44/36 pt iPhone, 32/28 pt Mac) from hit target (44/28 pt).
    func laaGlassButton(prominent: Bool = false) -> some View {
        buttonStyle(LAAButtonStyle(prominent ? .primary : .secondary))
    }
}

/// 1pt vertical hairline divider for closely related actions inside `LAAGlassButtonGroup`.
struct LAAGlassGroupDivider: View {
    var height: CGFloat? = nil

    private var resolvedHeight: CGFloat {
        height ?? ((LAAPlatform.current == .mac ? LAASpace.s12 : LAASpace.s16) * LAAType.platformScale)
    }

    var body: some View {
        Rectangle()
            .fill(LAAColor.separator)
            .frame(width: LAAStroke.rule, height: resolvedHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Shared-body Liquid Glass action capsule (Liquid Glass UI *Share* verb).
/// Hosts closely related chrome actions (children pass `onGlass: true` so there is never
/// glass-on-glass) at Doc+ chrome heights (36pt visual / 44pt hit iPhone, 28pt Mac).
struct LAAGlassButtonGroup<Content: View>: View {
    let spacing: CGFloat
    let tinted: Bool
    let glassID: String?
    let namespace: Namespace.ID?
    let content: Content

    init(
        spacing: CGFloat = 0,
        tinted: Bool = false,
        glassID: String? = nil,
        namespace: Namespace.ID? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.tinted = tinted
        self.glassID = glassID
        self.namespace = namespace
        self.content = content()
    }

    var body: some View {
        let visualHeight = LAAButtonMetrics.chromeIcon.visual
        let hitHeight = LAAButtonMetrics.chromeSurfaceHit
        HStack(alignment: .center, spacing: spacing) {
            content
        }
        .padding(.horizontal, LAASpace.s4 * LAAType.platformScale)
        .frame(height: visualHeight)
        .laaInteractiveGlass(
            // laa-design:allow pill Shared-body Liquid Glass action capsule follows OS glass capsule geometry.
            in: Capsule(),
            interactive: true,
            tinted: tinted,
            glassID: glassID,
            namespace: namespace
        )
        .frame(minHeight: hitHeight)
        .fixedSize()
    }
}

/// Reusable traveling selection indicator and pure layout math for segmented Liquid Glass tracks
/// (Liquid Glass UI *Travel* verb + `LAAGlassTabBar` idiom).
struct LAAGlassTravelingLens: View {
    static let edgeGiveFraction: CGFloat = 0.25
    static let liftedScale: CGFloat = 1.04

    let id: AnyHashable
    let namespace: Namespace.ID?
    let lifted: Bool

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(
        id: AnyHashable = AnyHashable("selection"),
        in namespace: Namespace.ID? = nil,
        lifted: Bool = false
    ) {
        self.id = id
        self.namespace = namespace
        self.lifted = lifted
    }

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var reduceTransparency: Bool { systemReduceTransparency || forceReduceTransparency }

    @ViewBuilder var body: some View {
        Group {
            if lifted {
                liftedLens
            } else {
                restingCapsule
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var restingCapsule: some View {
        // laa-design:allow pill Selection inside the glass segmented track follows OS glass capsule geometry.
        let capsule = Capsule()
            .fill(LAAColor.selectionFill)
            .overlay(
                // laa-design:allow pill Selected capsule border clarifies contrast on glass.
                Capsule().strokeBorder(
                    contrast == .increased ? LAAColor.text : LAAColor.link.opacity(0.28),
                    lineWidth: LAAStroke.rule
                )
            )
        if let namespace, !reduceMotion {
            capsule.matchedGeometryEffect(id: id, in: namespace)
        } else {
            capsule
        }
    }

    @ViewBuilder private var liftedLens: some View {
        // laa-design:allow pill Lifted traveling lens follows OS clear-glass capsule geometry.
        let shape = Capsule()
        if #available(iOS 26.0, *), !reduceTransparency, !reduceMotion {
            shape
                .fill(.clear)
                .glassEffect(Glass.clear.interactive(), in: shape)
                .glassEffectTransition(.materialize)
                .overlay {
                    if contrast == .increased {
                        shape.strokeBorder(LAAColor.text, lineWidth: LAAStroke.rule)
                    }
                }
                .scaleEffect(Self.liftedScale)
        } else {
            shape
                .fill(LAAColor.selectionFill)
                .overlay(
                    shape.strokeBorder(
                        contrast == .increased ? LAAColor.text : LAAColor.link.opacity(0.28),
                        lineWidth: LAAStroke.rule
                    )
                )
        }
    }

    // MARK: - Pure slot layout math

    /// Slot index under track coordinate `x`; values outside the track clamp to the end slots.
    static func index(
        atX x: CGFloat,
        count: Int,
        itemWidth: CGFloat,
        inset: CGFloat = CGFloat(LAASpace.s4)
    ) -> Int {
        guard count > 0, itemWidth > 0, x.isFinite else { return 0 }
        let slot = Int(((x - inset) / itemWidth).rounded(.down))
        return min(max(slot, 0), count - 1)
    }

    /// Horizontal center of slot `index`.
    static func centerX(
        ofIndex index: Int,
        itemWidth: CGFloat,
        inset: CGFloat = CGFloat(LAASpace.s4)
    ) -> CGFloat {
        inset + (CGFloat(index) + 0.5) * itemWidth
    }

    /// Lens center X following a finger at `x`: linear between first and last slot centers,
    /// then rubber-banded asymptote up to `edgeGiveFraction` of one slot past either end.
    static func clampedCenterX(
        _ x: CGFloat,
        count: Int,
        itemWidth: CGFloat,
        inset: CGFloat = CGFloat(LAASpace.s4)
    ) -> CGFloat {
        let low = centerX(ofIndex: 0, itemWidth: itemWidth, inset: inset)
        let high = centerX(ofIndex: max(count, 1) - 1, itemWidth: itemWidth, inset: inset)
        guard x.isFinite, itemWidth > 0 else { return low }
        let limit = itemWidth * edgeGiveFraction
        func band(_ over: CGFloat) -> CGFloat {
            limit * (1 - 1 / (over / limit * 0.55 + 1))
        }
        if x < low { return low - band(low - x) }
        if x > high { return high + band(x - high) }
        return x
    }
}

/// Compatibility entry point; all tabs use the same unbranded heading.
struct LAATabHeading: View {
    let title: String
    var identifier = ""
    var body: some View { LAAScreenHeader(title: title, identifier: identifier) }
}

/// Native switch adapter for Hortensia toggles. The system switch keeps its
/// standard accessibility and hit area; compact hides only the visual label.
struct LAALiquidGlassToggleStyle: ToggleStyle {
    var showsLabel: Bool = true

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if showsLabel {
            Toggle(configuration)
                .toggleStyle(.switch)
                .tint(LAAColor.filledButton)
        } else {
            Toggle(configuration)
                .toggleStyle(.switch)
                .tint(LAAColor.filledButton)
                .labelsHidden()
        }
    }
}

extension ToggleStyle where Self == LAALiquidGlassToggleStyle {
    static var laaLiquidGlass: LAALiquidGlassToggleStyle { LAALiquidGlassToggleStyle(showsLabel: true) }
    static var laaLiquidGlassCompact: LAALiquidGlassToggleStyle { LAALiquidGlassToggleStyle(showsLabel: false) }
}
#endif
