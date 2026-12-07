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
    @State private var hovered: Section?

    static let sections: [Section] = Section.allCases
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
                        row(Self.sections.suffix(2), equal: false)
                    }
                }
            } else if typeSize.isAccessibilitySize {
                VStack(spacing: 0) {
                    row(Self.sections.prefix(2), equal: true)
                    row(Self.sections.suffix(2), equal: true)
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
                            withAnimation(.snappy) { reader.scrollTo(now, anchor: .center) }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.segment")
    }

    private func row(_ sections: ArraySlice<Section>, equal: Bool) -> some View {
        let items = Array(sections)
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, section in
                let selected = selection == section
                if !desktop && index > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s12)
                        .opacity(Self.showsDivider(before: index, in: items, selection: selection) ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Button { selection = section } label: {
                    HStack(spacing: LAASpace.s4) {
                        Text(verbatim: section.title)
                            .laaFont(control.label, weight: selected ? .semibold : .medium)
                            .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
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
                                // laa-design:allow pill Selection inside the glass segmented bar follows the OS shape.
                                Capsule()
                                    .fill(LAAColor.selectionFill)
                                    .overlay(
                                        // laa-design:allow pill Matching subtle outline for crisp glass contrast.
                                        Capsule().strokeBorder(LAAColor.link.opacity(0.28), lineWidth: LAAStroke.rule)
                                    )
                            } else if selected && !desktop {
                                RoundedRectangle(cornerRadius: control.radius, style: .continuous)
                                    .fill(LAAColor.selectionFill)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: control.radius, style: .continuous)
                                            .strokeBorder(LAAColor.link.opacity(0.28), lineWidth: LAAStroke.rule)
                                    )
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
        .modifier(LAAWorkSectionTrackModifier(desktop: desktop, capsule: useCapsuleTrack, radius: control.radius))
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
/// `GlassEffectContainer` renders segment labels and the selected pill crisply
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
            content.laaGlass(in: Capsule(), interactive: false, tinted: false)
        } else {
            content.laaGlass(in: RoundedRectangle(cornerRadius: radius, style: .continuous),
                             interactive: false, tinted: false)
        }
    }
}
#endif
