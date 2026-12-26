#if LAA_BUILD
import LAAKit
import SwiftUI

/// One transcript for every LAA conversation: the employee Chat and the Work
/// Session, on the iPhone and the Mac (P0-7, ADVICE-V2 §3.5). The owner's
/// words sit in a soft trailing bubble; an employee's or an agent's words are
/// set straight on the paper under a speaker line, as a page of a book.
enum LAATranscriptMetrics {
    /// Catalyst draws UIKit points at 0.77 Mac points; the tokens are Mac
    /// points on the Mac (`LAAReadingStyle.platformScale`).
    static var scale: CGFloat { LAAReadingStyle.platformScale }

    private typealias Tokens = LAAComponentToken.Transcript
    static let ownerBubbleRadius: CGFloat = Tokens.bubbleRadius
    static var ownerBubblePaddingV: CGFloat { Tokens.bubblePaddingV * scale }
    static var ownerBubblePaddingH: CGFloat { Tokens.bubblePaddingH * scale }
    static let ownerBubbleShare: CGFloat = Tokens.bubbleMaxWidth
    static var ownerBubbleMacMax: CGFloat { Tokens.bubbleMaxWidthMac * scale }

    static var avatar: CGFloat { Tokens.mascot * scale }
    /// Fixed-frame 30 pt speaker/source avatar for settled transcript rows and group headers.
    static var speakerAvatar: CGFloat { LAASender.avatarSize * scale }
    static var speakerSpacing: CGFloat { Tokens.speakerGap * scale }
    static var speakerNameSize: CGFloat { Tokens.speakerName * scale }
    static var speakerRoleSize: CGFloat { Tokens.speakerRole * scale }
    static var speakerToProse: CGFloat { Tokens.speakerGap * scale }
    static var turnGap: CGFloat { Tokens.turnGap * scale }
    static var rowGap: CGFloat { Tokens.paragraphGap * scale }

    static var thoughtOrb: CGFloat { 24 * scale }
    static var thoughtTextSize: CGFloat { 14 * scale }
    static var thoughtMinHeight: CGFloat { LAAControl.Mac.iconButton.visual * scale }

    /// The widest the prose runs: the Mac's 680 pt measure, left-anchored.
    static var proseMeasure: CGFloat? {
        #if targetEnvironment(macCatalyst)
        LAAReadingStyle.macMeasure
        #else
        nil
        #endif
    }

    /// The owner's bubble in a column `column` wide.
    static func ownerBubbleMaxWidth(column: CGFloat) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        min(ownerBubbleMacMax, max(1, column * ownerBubbleShare))
        #else
        max(1, (column * ownerBubbleShare).rounded(.down))
        #endif
    }

    /// Text width available inside an owner bubble for a given transcript column width.
    static func ownerBubbleTextWidth(column: CGFloat) -> CGFloat {
        max(120, ownerBubbleMaxWidth(column: column) - ownerBubblePaddingH * 2)
    }

    /// Pixel-accurate initial bubble text width before geometry reports, avoiding
    /// any first-frame flash for default-collapsed sent messages.
    static var defaultOwnerBubbleTextWidth: CGFloat {
        #if targetEnvironment(macCatalyst)
        ownerBubbleTextWidth(column: LAAReadingStyle.macMeasure)
        #else
        ownerBubbleTextWidth(column: 357)
        #endif
    }
}

/// Offers its content at most the owner's share of the width it is offered
/// (`LAATranscriptMetrics.ownerBubbleMaxWidth`), whatever column it sits in,
/// and puts it at the trailing edge. It takes the whole offered width, so its
/// placement reads the column from its own bounds.
struct LAAOwnerBubbleWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        guard let width = proposal.width, width.isFinite else { return child.sizeThatFits(proposal) }
        let size = child.sizeThatFits(Self.childProposal(width: width, height: proposal.height))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let offer = Self.childProposal(width: bounds.width, height: proposal.height)
        let size = child.sizeThatFits(offer)
        child.place(at: CGPoint(x: bounds.maxX - size.width, y: bounds.minY), proposal: ProposedViewSize(size))
    }

    static func childProposal(width: CGFloat, height: CGFloat?) -> ProposedViewSize {
        ProposedViewSize(width: LAATranscriptMetrics.ownerBubbleMaxWidth(column: width), height: height)
    }
}

/// Fixed-frame SF Symbol tile for non-staff notification sources
/// (`decision_board`, `proactive_alert`, `system_notice`).
struct LAASourceAvatarTile: View {
    let symbolName: String
    var size: CGFloat = LAASender.avatarSize

    var body: some View {
        ZStack {
            Circle()
                .fill(LAAColor.subtleSurface)
            Circle()
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
            LAASymbol(symbolName)
                .font(.system(size: size * 0.45, weight: .medium))
                .foregroundStyle(LAAColor.secondaryText)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Fixed-frame 30 pt local cached avatar for settled transcript rows and previews.
/// Strictly resolves bundled local assets via `LAAChatsAvatarCache` (zero network
/// URLs, zero `StaffAvatarLoop`/`AVQueuePlayer`), renders `LAASourceAvatarTile`
/// for notification sources, and renders `LAAAgentPlaceholderAvatar` for invalid
/// or neutral speakers.
struct LAATranscriptAvatar: View {
    let author: LAASender.Author
    var size: CGFloat = LAASender.avatarSize

    var body: some View {
        Group {
            if let sourceKind = author.sourceKind, sourceKind.usesSourceTile {
                LAASourceAvatarTile(symbolName: sourceKind.symbolName, size: size)
            } else if author.isNeutral {
                LAAAgentPlaceholderAvatar(size: size)
            } else if let profile = author.profile,
                      let image = LAAChatsAvatarCache.image(profile: profile) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                LAAAgentPlaceholderAvatar(size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The speaker line above a turn: the picture, the name in 13/500 and
/// the role as a muted 12 pt label (`Administration`, `Secretary`), optional
/// report source label (`完了報告`, `定期実行`), and the message's time.
/// The owner's line trails, mirrored.
struct LAATranscriptSpeakerLine<Avatar: View>: View {
    let name: String
    var role: String? = nil
    var sourceKind: LAAMessageSourceKind? = nil
    var timestamp: String? = nil
    var trailing = false
    var avatarSize: CGFloat = LAATranscriptMetrics.avatar
    var nameIdentifier = "chat.sender.agent"
    @ViewBuilder let avatar: Avatar

    var body: some View {
        HStack(spacing: LAATranscriptMetrics.speakerSpacing) {
            if trailing {
                LAATranscriptTime(timestamp: timestamp)
                if let role { LAATranscriptRoleBadge(role: role) }
                nameText
                avatarView
            } else {
                avatarView
                nameText
                if let role { LAATranscriptRoleBadge(role: role) }
                if let sourceKind, !sourceKind.usesSourceTile {
                    LAATranscriptRoleBadge(role: sourceKind.label).accessibilityIdentifier("chat.sender.source")
                }
                LAATranscriptTime(timestamp: timestamp)
            }
        }
        .frame(minHeight: avatarSize)
    }

    private var avatarView: some View {
        avatar.frame(width: avatarSize, height: avatarSize)
            .accessibilityHidden(true)
    }

    private var nameText: some View {
        Text(verbatim: name)
            .font(.system(size: LAATranscriptMetrics.speakerNameSize, weight: .medium))
            .laaWallpaperText(.name)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            .accessibilityIdentifier(nameIdentifier)
    }
}

/// A role or report source in the speaker line: an opaque 4 pt square in
/// every mode, never glass (owner, 2026-12-25).
struct LAATranscriptRoleBadge: View {
    let role: String
    @ScaledMetric(relativeTo: .caption) private var size = LAATranscriptMetrics.speakerRoleSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceOpaque

    var body: some View {
        if LAATranscriptRoleLabel.isAdministration(role) {
            LAAAdministrationRoleLabel(role: role)
        } else {
            let shape = RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
            Text(verbatim: role)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(contrast == .increased || reduceTransparency || forceOpaque
                                 ? LAAColor.text : LAAColor.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, LAASpace.s8)
                .padding(.vertical, LAASpace.s4)
                .background(LAAColor.subtleSurface, in: shape)
                .overlay { shape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule) }
        }
    }
}

/// A role in the speaker line: staff roles stay muted 12 pt text, while the
/// owner's `Administration` role carries a subtly elevated square-cornered
/// accent-tinted plate (DESIGN.md: 4 pt corner, `selectionFill` ground,
/// `accent` text, never loud or garish).
struct LAATranscriptRoleLabel: View {
    let role: String
    @ScaledMetric(relativeTo: .caption) private var size = LAATranscriptMetrics.speakerRoleSize

    static func isAdministration(_ role: String) -> Bool {
        role == LAAOwnerIdentity.role
    }

    var body: some View {
        if Self.isAdministration(role) {
            LAAAdministrationRoleLabel(role: role)
        } else {
            Text(verbatim: role)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .laaPhotoSupportingText()
        }
    }
}

/// High-contrast solid plate for the owner's `Administration` role across ALL
/// Hortensia themes (light & dark) and photo wallpapers (owner 2026-12-07).
struct LAAAdministrationRoleLabel: View {
    let role: String
    @ScaledMetric(relativeTo: .caption) private var size = LAATranscriptMetrics.speakerRoleSize

    init(role: String = LAAOwnerIdentity.role) {
        self.role = role
    }

    var body: some View {
        Text(verbatim: role)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(LAAColor.filledButtonText)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, LAASpace.s8)
            .padding(.vertical, LAASpace.s4)
            .background(
                RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                    .fill(LAAColor.filledButton)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                    .strokeBorder(LAAColor.filledButton, lineWidth: LAAStroke.rule)
            )
    }
}

/// A message's time in the speaker line, 12 tabular muted.
struct LAATranscriptTime: View {
    let timestamp: String?
    var body: some View {
        if let timestamp, let label = MessageTimestampFormatter.displayString(for: timestamp) {
            Text(verbatim: label)
                .font(.system(size: LAATranscriptMetrics.speakerRoleSize, weight: .regular))
                .monospacedDigit()
                .laaWallpaperText(.quiet)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// The owner's turn: the speaker line (picture, LAA, Administration) and,
/// 8 pt under it, the bubble the caller puts in `content` (it applies
/// `laaTranscriptOwnerBubble()` to what sits inside). `continues` drops the
/// line for the next message of the same run.
struct LAATranscriptOwnerTurn<Content: View>: View {
    var continues = false
    var timestamp: String? = nil
    @ViewBuilder let content: Content
    @State private var bubbleTextWidth: CGFloat = LAATranscriptMetrics.defaultOwnerBubbleTextWidth

    var body: some View {
        VStack(alignment: .trailing, spacing: LAATranscriptMetrics.speakerToProse) {
            if !continues {
                LAATranscriptSpeakerLine(name: LAAOwnerIdentity.name, role: LAAOwnerIdentity.role,
                                         timestamp: timestamp, trailing: true, nameIdentifier: "chat.sender.owner.name") {
                    LAAOwnerAvatarView()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: LAAOwnerIdentity.spokenHeader))
                .accessibilityIdentifier("chat.sender.owner")
            }
            LAAOwnerBubbleWidth {
                content
                    .environment(\.laaOwnerBubbleMaxTextWidth, bubbleTextWidth)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.top, continues ? 0 : LAATranscriptMetrics.turnGap - LAATranscriptMetrics.rowGap)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .modifier(LAAOwnerColumnWidthReader { column in
            let next = LAATranscriptMetrics.ownerBubbleTextWidth(column: column).rounded(.down)
            if abs(next - bubbleTextWidth) >= 2 {
                bubbleTextWidth = next
            }
        })
    }
}

private struct LAAOwnerColumnWidthReader: ViewModifier {
    let onChange: (CGFloat) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width.rounded(.down)
            } action: { _, width in
                guard width > 0, width.isFinite else { return }
                onChange(width)
            }
        } else {
            content
        }
    }
}

/// An employee's or an agent's turn: the speaker line, then the prose flush
/// with the margin on the paper. No bubble.
struct LAATranscriptAgentTurn<Avatar: View, Content: View>: View {
    let name: String
    var continues = false
    var role: String? = nil
    var sourceKind: LAAMessageSourceKind? = nil
    var timestamp: String? = nil
    var avatarSize: CGFloat = LAATranscriptMetrics.avatar
    @ViewBuilder let avatar: Avatar
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: LAATranscriptMetrics.speakerToProse) {
            if !continues {
                LAATranscriptSpeakerLine(
                    name: name,
                    role: role,
                    sourceKind: sourceKind,
                    timestamp: timestamp,
                    avatarSize: avatarSize
                ) { avatar }
            }
            content
                .frame(maxWidth: LAATranscriptMetrics.proseMeasure ?? .infinity, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, continues ? 0 : LAATranscriptMetrics.turnGap - LAATranscriptMetrics.rowGap)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The thinking row (HO-05): the particle orb and one muted line, no box, the
/// same in Chat and in Session. `isLive` animates the orb; a settled line
/// holds a still frame.
struct LAAThoughtLine: View {
    let text: String
    var isLive = true
    var state: LAAOrbState = .thinking
    /// Words arriving as they are thought: the line keeps its newest end and
    /// one identity, so a delta never restarts the fade.
    var streams = false

    var body: some View {
        HStack(spacing: LAATranscriptMetrics.speakerSpacing) {
            LAAOrbView(state: isLive ? state : .idle, diameter: LAATranscriptMetrics.thoughtOrb, isOnScreen: isLive)
                // Under the speaker's picture, where the reply will start.
                .frame(width: LAATranscriptMetrics.avatar, height: LAATranscriptMetrics.avatar)
            Text(verbatim: text)
                .id(streams ? "live" : text)
                .font(.system(size: LAATranscriptMetrics.thoughtTextSize))
                .foregroundStyle(isLive ? LAAColor.text : LAAColor.secondaryText)
                .lineLimit(1)
                .truncationMode(streams ? .head : .tail)
                .contentTransition(streams ? .identity : .opacity)
                .modifier(LAAShimmerTextModifier(active: isLive))
            Spacer(minLength: 0)
        }
        .frame(minHeight: LAATranscriptMetrics.thoughtMinHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }
}

/// Reuse the conversation surface without changing the owner's text measure.
private struct LAATranscriptOwnerBubble: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, LAATranscriptMetrics.ownerBubblePaddingH)
            .padding(.vertical, LAATranscriptMetrics.ownerBubblePaddingV)
            .foregroundStyle(LAAColor.text)
            .laaChatReadingSurface(.owner, radius: LAATranscriptMetrics.ownerBubbleRadius,
                                   fallback: LAAColor.subtleSurface)
    }
}

extension View {
    /// The owner's bubble around a message's content.
    func laaTranscriptOwnerBubble() -> some View { modifier(LAATranscriptOwnerBubble()) }
}
#endif
