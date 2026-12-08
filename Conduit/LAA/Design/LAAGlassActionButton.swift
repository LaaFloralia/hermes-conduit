#if LAA_BUILD
import LAAKit
import SwiftUI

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
/// after typing, so Send still looks one way; Reduce Motion holds it still.
struct LAAGlassRimReflection: View {
    static let period: Double = 9
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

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

    var body: some View {
        let rim = Self.rim(dark: colorScheme == .dark)
        let arcs = zip(Self.stops, Self.stops.dropFirst()).filter { $0.lit && $1.lit }
        Circle().strokeBorder(rim.rest, lineWidth: LAAStroke.rule)
            .overlay {
                ZStack {
                    ForEach(Array(arcs.enumerated()), id: \.offset) { _, arc in
                        Circle().inset(by: LAAStroke.rule / 2).trim(from: arc.0.at, to: arc.1.at)
                            .stroke(rim.peak, style: StrokeStyle(lineWidth: LAAStroke.rule, lineCap: .round))
                    }
                }
                .rotationEffect(.degrees(turning ? 360 : 0))
                .animation(turning ? .linear(duration: Self.period).repeatForever(autoreverses: false) : nil, value: turning)
            }
            .onAppear { turning = !reduceMotion }
            .onChange(of: reduceMotion) { _, still in turning = !still }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#endif
