#if LAA_BUILD
import LAAKit
import QuartzCore
import SwiftUI
import UIKit

/// The round Liquid Glass button of a composer's bottom row: attach, stop and
/// Send. It uses the same glass, glyph and hit geometry as toolbar chrome.
///
/// Its colour is fixed by its role, not by whether it can be pressed now
/// (owner, 2026-11-12: Send changed colour once text was typed; it keeps the
/// colour it had before). A button that cannot act is only disabled.
///
/// Display and action only, free of Work's and Chat's types:
///
///     LAAGlassActionButton(systemImage: "arrow.up", label: "送信", enabled: canSubmit,
///                          identifier: "work.composer.send", action: submit)
///     LAAGlassActionButton(systemImage: "stop.fill", label: "中断", role: .stop, action: stop)
///     LAAGlassActionButton(systemImage: "photo", label: "画像を添付", role: .neutral) { … }
struct LAAGlassActionButton: View {
    enum Role {
        /// Send and the like: the secondary ink on clear glass, as Send was
        /// before anything was typed.
        case send
        /// Attach and other plain actions: the text ink on clear glass.
        case neutral
        /// Ends the running turn: the end colour's square on a faint tint.
        case stop
    }

    let systemImage: String
    /// What VoiceOver reads.
    let label: String
    var role: Role = .send
    var enabled = true
    var identifier: String? = nil
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil
    let action: () -> Void

    static let size = LAAButtonMetrics.chromeIcon.visual
    static let touch = LAAButtonMetrics.chromeIcon.hit

    init(systemImage: String, label: String, role: Role = .send, enabled: Bool = true,
         identifier: String? = nil, glassID: String? = nil, namespace: Namespace.ID? = nil,
         action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.role = role
        self.enabled = enabled
        self.identifier = identifier
        self.glassID = glassID
        self.namespace = namespace
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            LAAGlassActionFace(systemImage: systemImage, role: role, enabled: enabled,
                               glassID: glassID, namespace: namespace)
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: label))
        .modifier(LAAOptionalIdentifier(identifier: identifier))
    }
}

/// The glass circle itself, for a control that is not a plain button (the
/// system photo picker wraps its own label).
struct LAAGlassActionFace: View {
    let systemImage: String
    var role: LAAGlassActionButton.Role = .neutral
    var enabled = true
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil

    private var ink: Color {
        switch role {
        case .send: LAAColor.secondaryText
        case .neutral: enabled ? LAAColor.text : LAAColor.secondaryText
        case .stop: enabled ? LAAColor.end : LAAColor.secondaryText
        }
    }

    var body: some View {
        LAAChromeIconSurface(systemName: systemImage, tint: ink, interactive: enabled,
                             rimReflection: role == .send, glassID: glassID, namespace: namespace)
    }
}

/// Send's glass edge with a reflection travelling round it (owner's
/// reference, 2026-11-14): the 1 px rim of the operating glass, brighter over
/// two arcs that circle once in `period` seconds. It turns the same before and
/// after typing, so Send still looks one way; Reduce Motion and inactive /
/// unfocused / occluded windows hold it still.
///
/// The rotating glint runs on a Core Animation `CAShapeLayer` (`transform.rotation.z`)
/// rather than a SwiftUI `.repeatForever` modifier so active playback stays in
/// WindowServer without waking SwiftUI's DisplayLink / AttributeGraph / `RBPathCopyCGPath`
/// every frame, and removes its animation as soon as the window is not visibly active
/// (2026-12-11 Mac mini profile: ~9% idle CPU while unfocused).
struct LAAGlassRimReflection: View {
    static let period: Double = 9
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var appActivity = LAAAppActivity.shared

    /// The rim at rest and at the reflection's peak: the glass edge, lit by
    /// the same rim light the model and effort pickers use (tan on the paper,
    /// where white would not show; the light glass surface on dark glass).
    static func rim(dark: Bool) -> (rest: Color, peak: Color) {
        dark
            ? (LAAColor.text.opacity(0.16), LAAColor.rimLight.opacity(0.86))
            : (LAAColor.separator.opacity(0.9), LAAColor.rimLight)
    }

    /// Where the light sits round the rim (0...1 of a turn): a long arc, and a short one across from it.
    static let stops: [(at: Double, lit: Bool)] = [
        (0.00, false), (0.10, true), (0.16, true), (0.30, false),
        (0.56, false), (0.62, true), (0.65, true), (0.72, false), (1.00, false),
    ]

    static var litArcs: [(start: Double, end: Double)] {
        zip(stops, stops.dropFirst())
            .filter { $0.0.lit && $0.1.lit }
            .map { ($0.0.at, $0.1.at) }
    }

    static func shouldAnimate(reduceMotion: Bool, sceneActive: Bool, visibleActive: Bool) -> Bool {
        !reduceMotion && sceneActive && visibleActive
    }

    private var shouldTurn: Bool {
        Self.shouldAnimate(
            reduceMotion: reduceMotion,
            sceneActive: scenePhase == .active,
            visibleActive: appActivity.isVisibleActive
        )
    }

    var body: some View {
        let rim = Self.rim(dark: colorScheme == .dark)
        Circle().strokeBorder(rim.rest, lineWidth: LAAStroke.rule)
            .overlay {
                LAAGlassRimGlintRepresentable(
                    peakColor: rim.peak,
                    lineWidth: LAAStroke.rule,
                    period: Self.period,
                    isAnimating: shouldTurn
                )
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct LAAGlassRimGlintRepresentable: UIViewRepresentable {
    let peakColor: Color
    let lineWidth: CGFloat
    let period: CFTimeInterval
    let isAnimating: Bool

    func makeUIView(context: Context) -> LAAGlassRimGlintUIView {
        let view = LAAGlassRimGlintUIView()
        view.configure(
            peakColor: UIColor(peakColor),
            lineWidth: lineWidth,
            period: period,
            isAnimating: isAnimating
        )
        return view
    }

    func updateUIView(_ uiView: LAAGlassRimGlintUIView, context: Context) {
        uiView.configure(
            peakColor: UIColor(peakColor),
            lineWidth: lineWidth,
            period: period,
            isAnimating: isAnimating
        )
    }
}

@MainActor
final class LAAGlassRimGlintUIView: UIView {
    static let rotationAnimationKey = "laa.glassRimReflection.rotation"

    let arcLayer = CAShapeLayer()
    private var peakColor: UIColor = .clear
    private var lineWidth: CGFloat = LAAStroke.rule
    private var period: CFTimeInterval = LAAGlassRimReflection.period
    private var isAnimating = false
    private var lastLayoutBounds: CGRect = .zero
    private var lastLayoutLineWidth: CGFloat = -1

    var hasActiveRotationAnimation: Bool {
        arcLayer.animation(forKey: Self.rotationAnimationKey) != nil
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        arcLayer.fillColor = nil
        arcLayer.lineCap = .round
        layer.addSublayer(arcLayer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateAppearance()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(peakColor: UIColor, lineWidth: CGFloat, period: CFTimeInterval, isAnimating: Bool) {
        self.peakColor = peakColor
        let geometryChanged = self.lineWidth != lineWidth
        let periodChanged = self.period != period
        self.lineWidth = lineWidth
        self.period = period
        self.isAnimating = isAnimating

        updateAppearance()
        if geometryChanged {
            updateGeometry()
        }
        if periodChanged {
            arcLayer.removeAnimation(forKey: Self.rotationAnimationKey)
        }
        syncAnimation()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateGeometry()
        updateAppearance()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncAnimation()
    }

    private func updateGeometry() {
        guard bounds != lastLayoutBounds || lineWidth != lastLayoutLineWidth else { return }
        lastLayoutBounds = bounds
        lastLayoutLineWidth = lineWidth

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        arcLayer.frame = bounds
        arcLayer.lineWidth = lineWidth

        guard bounds.width > 0, bounds.height > 0 else {
            arcLayer.path = nil
            return
        }

        let diameter = min(bounds.width, bounds.height)
        let radius = max(0, (diameter - lineWidth) * 0.5)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let combined = UIBezierPath()
        for arc in LAAGlassRimReflection.litArcs {
            let segment = UIBezierPath(
                arcCenter: center,
                radius: radius,
                startAngle: CGFloat(arc.start * Double.pi * 2.0),
                endAngle: CGFloat(arc.end * Double.pi * 2.0),
                clockwise: true
            )
            combined.append(segment)
        }
        arcLayer.path = combined.cgPath
    }

    private func updateAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        arcLayer.strokeColor = peakColor.resolvedColor(with: traitCollection).cgColor
    }

    private func syncAnimation() {
        let shouldRun = isAnimating && window != nil && period > 0
        if shouldRun {
            guard arcLayer.animation(forKey: Self.rotationAnimationKey) == nil else { return }
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = 0.0
            rotation.toValue = Double.pi * 2.0
            rotation.duration = period
            rotation.repeatCount = .infinity
            rotation.isRemovedOnCompletion = false
            arcLayer.add(rotation, forKey: Self.rotationAnimationKey)
        } else {
            arcLayer.removeAnimation(forKey: Self.rotationAnimationKey)
        }
    }
}

#endif
