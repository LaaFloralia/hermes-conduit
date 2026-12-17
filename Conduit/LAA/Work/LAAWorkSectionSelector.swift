#if LAA_BUILD
import SwiftUI
import LAAKit

/// Equal segments while they fit; otherwise scroll the current one into view.
/// At accessibility sizes, use two rows.
struct LAAWorkSectionSelector: View {
    typealias Section = LAAWorkHub.Section
    @Binding var selection: Section
    let decisions: Int
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Namespace private var workPill
    @State private var hovered: Section?
    @State private var trackWidth: CGFloat = 0
    @State private var dragX: CGFloat? = nil
    @State private var dragHoverIndex: Int? = nil
    @State private var suppressTap = false
    @GestureState private var fingerDown = false

    static let sections: [Section] = Section.allCases
    private static var trackSpace: String { "laa.work.section.track" }
    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var isDragging: Bool { dragX != nil }
    private var hit: CGFloat { desktop ? LAAControl.Mac.hitArea * LAAType.platformScale : LAAControl.IPhone.hitArea }
    private var control: LAAControlSize { desktop ? LAAControl.Mac.secondary : LAAControl.IPhone.compact }
    private var iphoneTrackHeight: CGFloat { LAATabHeaderLayout.innerTabTrackHeightIPhone }
    private var macTrackHeight: CGFloat { LAATabHeaderLayout.innerTabTrackHeightMac }
    private var useCapsuleTrack: Bool { !desktop && !typeSize.isAccessibilitySize }

    static func showsDivider(before index: Int, in sections: [Section], selection: Section) -> Bool {
        guard index > 0, sections.indices.contains(index) else { return false }
        return selection != sections[index] && selection != sections[index - 1]
    }

    var body: some View {
        Group {
            if desktop {
                ViewThatFits(in: .horizontal) {
                    row(Self.sections[...], equal: false).fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 0) {
                        row(Self.sections.prefix(2), equal: false)
                        row(Self.sections.dropFirst(2), equal: false)
                    }
                }
            } else if typeSize.isAccessibilitySize {
                VStack(spacing: 0) {
                    row(Self.sections.prefix(2), equal: true)
                    row(Self.sections.dropFirst(2), equal: true)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    row(Self.sections[...], equal: true)
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) {
                            row(Self.sections[...], equal: false)
                        }
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        .onAppear { reader.scrollTo(selection, anchor: .center) }
                        .onChange(of: selection) { _, now in
                            LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                                reader.scrollTo(now, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
        .sensoryFeedback(.selection, trigger: dragHoverIndex) { old, new in
            old != nil && new != nil && old != new
        }
        .onChange(of: fingerDown) { _, down in
            guard !down else { return }
            Task { @MainActor in
                if !fingerDown, dragX != nil { endSlide() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.segment")
    }

    private func row(_ sections: ArraySlice<Section>, equal: Bool) -> some View {
        let items = Array(sections)
        let supportsSlide = useCapsuleTrack && equal && items.count > 1
        let inset = CGFloat(LAASpace.s4)
        let itemWidth = max(1, (trackWidth - 2 * inset) / CGFloat(max(items.count, 1)))
        let activeSection: Section = (supportsSlide ? dragHoverIndex.flatMap { items.indices.contains($0) ? items[$0] : nil } : nil) ?? selection

        let track = HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, section in
                let selected = selection == section
                let lit = activeSection == section
                if !desktop && index > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s12)
                        .opacity(Self.showsDivider(before: index, in: items, selection: activeSection) ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Button {
                    guard !suppressTap else {
                        suppressTap = false
                        return
                    }
                    LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                        selection = section
                    }
                } label: {
                    HStack(spacing: LAASpace.s4) {
                        Text(verbatim: section.title)
                            .laaFont(control.label, weight: lit ? .semibold : .medium)
                            .foregroundStyle(lit ? LAAColor.link : LAAColor.text)
                            .lineLimit(1)
                        LAANotificationBadge(count: count(section), size: .compact, separationRing: false)
                            .accessibilityHidden(true)
                    }
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, desktop ? LAASpace.s12 : LAASpace.s8)
                        .frame(maxWidth: equal ? .infinity : nil,
                               minHeight: useCapsuleTrack ? (iphoneTrackHeight - LAASpace.s8) : hit)
                        .background {
                            if selected && useCapsuleTrack {
                                if !(supportsSlide && isDragging) {
                                    LAAGlassTravelingLens(id: "work.section.pill", in: workPill)
                                }
                            } else if selected && !desktop {
                                let shape = RoundedRectangle(cornerRadius: control.radius, style: .continuous)
                                let pill = shape
                                    .fill(LAAColor.selectionFill)
                                    .overlay(
                                        shape.strokeBorder(
                                            contrast == .increased ? LAAColor.text : LAAColor.link.opacity(0.28),
                                            lineWidth: LAAStroke.rule
                                        )
                                    )
                                if !reduceMotion {
                                    pill.matchedGeometryEffect(id: "work.section.pill", in: workPill)
                                } else {
                                    pill
                                }
                            } else if desktop && hovered == section && !selected {
                                RoundedRectangle(cornerRadius: control.radius)
                                    .fill(LAAColor.subtleSurface)
                                    .frame(height: typeSize.isAccessibilitySize ? nil : macTrackHeight)
                            }
                        }
                        .frame(minHeight: hit)
                        .overlay(alignment: .bottom) {
                            if desktop && selected {
                                Rectangle().fill(LAAColor.link).frame(height: LAAStroke.ruleStrong)
                                    .padding(.horizontal, LAASpace.s12).accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = section } else if hovered == section { hovered = nil }
                }
                .id(section)
                .accessibilityLabel(Text(verbatim: label(section)))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("work.section.\(section.rawValue)")
            }
        }
        .padding(.horizontal, LAASpace.s4)
        .frame(height: useCapsuleTrack ? iphoneTrackHeight : nil)
        .background(alignment: .leading) {
            if supportsSlide, let x = dragX, trackWidth > 2 * inset {
                let center = LAAGlassTravelingLens.clampedCenterX(x, count: items.count, itemWidth: itemWidth, inset: inset)
                LAAGlassTravelingLens(lifted: true)
                    .frame(width: itemWidth, height: iphoneTrackHeight - LAASpace.s8)
                    .offset(x: center - itemWidth / 2)
                    .animation(LAAGlassMotion.follow(reduceMotion: reduceMotion), value: dragX)
            }
        }
        .modifier(LAAWorkSectionTrackModifier(desktop: desktop, capsule: useCapsuleTrack, radius: control.radius))

        return applySlideIfNeeded(
            track,
            enabled: supportsSlide,
            items: items,
            itemWidth: itemWidth,
            inset: inset
        )
    }

    @ViewBuilder
    private func applySlideIfNeeded<V: View>(
        _ content: V,
        enabled: Bool,
        items: [Section],
        itemWidth: CGFloat,
        inset: CGFloat
    ) -> some View {
        if enabled {
            content
                .coordinateSpace(.named(Self.trackSpace))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if abs(width - trackWidth) >= 0.5 { trackWidth = width }
                }
                .simultaneousGesture(slideGesture(items: items, itemWidth: itemWidth, inset: inset))
        } else {
            content
        }
    }

    private func slideGesture(items: [Section], itemWidth: CGFloat, inset: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.trackSpace))
            .updating($fingerDown) { _, down, _ in down = true }
            .onChanged { value in
                guard items.count > 1, trackWidth > 2 * inset else { return }
                if dragX == nil, abs(value.translation.height) > abs(value.translation.width) {
                    return
                }
                let x = value.location.x
                let hover = LAAGlassTravelingLens.index(atX: x, count: items.count, itemWidth: itemWidth, inset: inset)
                dragX = x
                if hover != dragHoverIndex { dragHoverIndex = hover }
            }
            .onEnded { value in
                guard dragX != nil else { return }
                let targetIndex = LAAGlassTravelingLens.index(atX: value.location.x, count: items.count, itemWidth: itemWidth, inset: inset)
                endSlide()
                suppressTap = true
                Task { @MainActor in suppressTap = false }
                if items.indices.contains(targetIndex), items[targetIndex] != selection {
                    LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                        selection = items[targetIndex]
                    }
                }
            }
    }

    private func endSlide() {
        dragX = nil
        dragHoverIndex = nil
    }

    private func count(_ section: Section) -> Int {
        section == .decisions ? decisions : 0
    }

    private func label(_ section: Section) -> String {
        let number = count(section)
        return number > 0 ? "\(section.title) \(number)" : section.title
    }
}

/// Applies Liquid Glass directly to the selector HStack on iPhone so iOS 26/27
/// `LAAGlassClusterScope` renders segment labels and the traveling lens crisply
/// above the glass layer instead of fogging them behind a `.background` glass slab.
/// Matches `LAASegmentedControl` and `LAASearchField` capsule geometry on standard text sizes.
private struct LAAWorkSectionTrackModifier: ViewModifier {
    let desktop: Bool
    let capsule: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        if desktop {
            content
        } else if capsule {
            // laa-design:allow pill Interactive Liquid Glass segmented bar follows OS capsule geometry.
            content.laaInteractiveGlass(in: Capsule(), interactive: true)
        } else {
            content.laaInteractiveGlass(
                in: RoundedRectangle(cornerRadius: radius, style: .continuous),
                interactive: true
            )
        }
    }
}
#endif
