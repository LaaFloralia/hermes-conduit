#if LAA_BUILD
import LAAKit
import SwiftUI

/// Local presentation only. The composer, chair, live speaker and call menu
/// own their own targets; the showcase never writes to the groups store.
struct LAAAllStaffCarousel: View {
    @Binding var selection: String
    let size: CGFloat
    let motionState: LAAStaffMotionState
    let paused: Bool

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.layoutDirection) private var direction
    @State private var showingIntro = false
    @State private var displacement: CGFloat = 0
    @GestureState private var dragging = false

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var sign: CGFloat { direction == .rightToLeft ? -1 : 1 }
    private var selected: String { LAAGroupHeader.normalizedShowcaseProfile(selection) }
    private var settle: Animation? { reduceMotion ? nil : LAAGlassMotion.spring(.snappy, reduceMotion: false) }

    /// Keeping the same profile identity as an icon comes forward preserves
    /// its decoded still. The two extra positions are outside the visible arc.
    struct Slot: Identifiable {
        let id: String
        let staff: LAAStaff
        let offset: Int
    }

    private static let rings: [String: [Slot]] = {
        let roster = LAAGroupHeader.allStaffShowcaseProfiles
        var result: [String: [Slot]] = [:]
        for (center, profile) in roster.enumerated() {
            result[profile] = (-4...4).compactMap { offset in
                let id = roster[(center + offset + roster.count) % roster.count]
                guard let staff = LAAStaff(profile: id) else { return nil }
                return Slot(id: id, staff: staff, offset: offset)
            }
        }
        return result
    }()

    static func slots(around profile: String) -> [Slot] { rings[profile] ?? [] }

    /// A short flick advances one place; a deliberate long pull may pass
    /// two. Vertical drags and taps must never change the selection.
    static func steps(translation: CGSize, predicted: CGFloat, pitch: CGFloat) -> Int {
        let dx = translation.width
        guard abs(dx) > abs(translation.height), abs(dx) >= 8 else { return 0 }
        let projected = dx.sign == predicted.sign ? abs(predicted) : 0
        guard max(abs(dx), projected) >= pitch * 0.4 else { return 0 }
        return (dx < 0 ? 1 : -1) * (abs(dx) >= pitch * 1.5 ? 2 : 1)
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 5 * LAAConversationHeaderLayout.controlHeight
            let pitch = geometry.size.width / (wide ? 5 : 3)
            let radius = wide ? 2 : 1
            ZStack {
                ForEach(Self.slots(around: selected)) { slot in
                    let position = CGFloat(slot.offset) + (reduceMotion ? 0 : displacement)
                    let depth = abs(position)
                    let scale = 1 - min(1, depth) * 0.30 - min(1, max(0, depth - 1)) * 0.18
                    let fade = min(1, max(0, CGFloat(radius + 1) - depth))
                    Button {
                        if slot.offset == 0 { showingIntro = true } else { move(slot.offset) }
                    } label: {
                        // Only the settled foreground icon can start a silent loop.
                        StaffAvatarView(profile: slot.id, name: slot.staff.name, size: size,
                                        scrolling: paused || showingIntro || dragging || reduceMotion || slot.offset != 0,
                                        motionState: motionState)
                            .scaleEffect(scale)
                            .opacity((1 - min(2, depth) * 0.18) * fade)
                            .frame(width: pitch, height: size)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(LAATactilePressButtonStyle())
                    .offset(x: position * pitch * sign)
                    .zIndex(-Double(depth))
                    .allowsHitTesting(abs(slot.offset) <= radius)
                    .accessibilityHidden(abs(slot.offset) > radius)
                    .accessibilityLabel(Text(verbatim: slot.offset == 0
                        ? LAACopy.staffIntroHeaderLabel(slot.staff.name) : "\(slot.staff.name) に切り替え"))
                    .accessibilityValue(Text(verbatim: slot.staff.role))
                    .accessibilityIdentifier(slot.identifier)
                    .transition(.identity)
                }
            }
            .frame(width: geometry.size.width, height: size)
            .clipped()
            .contentShape(Rectangle())
            .laaSwipeNavigationExcluded()
            .laaFixtureHitProbe()
            .highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { value in
                        let delta = value.translation
                        guard !reduceMotion, abs(delta.width) > abs(delta.height) else { return }
                        displacement = min(2, max(-2, sign * delta.width / pitch))
                    }
                    .onEnded { value in
                        let steps = Self.steps(translation: value.translation,
                                               predicted: value.predictedEndTranslation.width, pitch: pitch)
                        move(steps * Int(sign))
                    }
            )
        }
        .frame(maxWidth: 5 * size * 0.72, minHeight: size, maxHeight: size)
        .onChange(of: dragging) { _, active in
            // A system cancellation need not deliver onEnded.
            if !active, displacement != 0 { withAnimation(settle) { displacement = 0 } }
        }
        .sheet(isPresented: $showingIntro) {
            if let staff = LAAStaff(profile: selected) {
                LAAStaffIntroView(profile: selected, name: staff.name, onClose: { showingIntro = false })
            }
        }
    }

    private func move(_ steps: Int) {
        let next = LAAGroupHeader.nextShowcaseProfile(from: selected, offset: steps)
        if steps != 0 { Haptics.selection() }
        withAnimation(settle) {
            displacement = 0
            if steps != 0 { selection = next }
        }
    }
}

private extension LAAAllStaffCarousel.Slot {
    var identifier: String {
        switch offset {
        case 0: "laa.group.header.intro"
        case -1: "laa.group.header.prev"
        case 1: "laa.group.header.next"
        default: "laa.group.header.\(id)"
        }
    }
}
#endif
