#if LAA_BUILD
import LAAKit
import SwiftUI

extension LAACopy {
    static let chatToday = "Today"
    static let chatYesterday = "Yesterday"
    static let chatAttach = "Attach"
    static let chatSend = "Send"
    static let chatMessage = "Message"
    static let chatExpandEditor = "Expand Composer"
    static let chatCopy = "Copy"
    static let chatCopied = "Copied"
    static let chatCode = "Code"
    static let chatStop = "Stop Response"
    static let chatSteer = "Send Direction"
    static let chatInterrupt = "Interrupt and Send"
    static let chatQueue = "Queue Message"
    static let chatComposerUnavailable = "入力できません"
    static let chatFileUnavailable = "このファイルを開けません"
    static let chatCall = "Call"
    static let chatGroupCallUnavailable = "このグループは通話に対応していません"
    static let chatBackground = "Background"
    static let chatGroupSettings = "Group Settings"
    static let chatPaper = "紙"
    static let chatTealNight = "青緑"
    static let chatInk = "墨"
    static let chatDevicePhoto = "Photos"
    static let chatSelected = "Selected"
    static let chatPhotoAdjustments = "Photo Adjustments"
    static let chatPhotoDim = "Darkness"
    static let chatPhotoBlur = "Blur"
    static let chatFixturePhoto = "試験用の写真"
}

private struct LAAChatDesignKey: EnvironmentKey {
    static let defaultValue = false
}

// Shared Markdown appears on paper as well as in chat cards.
private struct LAARichContentStyleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var laaChatDesign: Bool {
        get { self[LAAChatDesignKey.self] }
        set { self[LAAChatDesignKey.self] = newValue }
    }
    var laaRichContentStyle: Bool {
        get { self[LAARichContentStyleKey.self] }
        set { self[LAARichContentStyleKey.self] = newValue }
    }
}

enum LAAChatDay {
    static func previousDate(before order: Int, in visible: [ChatMessageScrollTarget]) -> Date? {
        var lower = 0
        var upper = visible.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if visible[middle].order < order { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0 else { return nil }
        return MessageTimestampFormatter.date(from: visible[lower - 1].message.timestamp)
    }

    static func startsSection(_ date: Date?, after previous: Date?, calendar: Calendar = .current) -> Bool {
        guard let date else { return false }
        guard let previous else { return true }
        return !calendar.isDate(date, inSameDayAs: previous)
    }

    static func label(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return LAACopy.chatToday }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return LAACopy.chatYesterday }
        return LAADateText.string(date, .day, timeZone: calendar.timeZone)
    }
}

enum LAALinkDecoration {
    /// A link reads as the kit's link: accent with a 1pt underline (as
    /// LAAFileLink), no trailing chevron (rule 21). Member mentions are not
    /// external links and stay plain. Nothing is inserted, so copied text is
    /// the text as written.
    static func addingIndicators(to text: NSAttributedString) -> NSAttributedString {
        guard text.length > 0 else { return text }
        var ranges: [NSRange] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
            guard let url, GroupRoomMentions.kind(ofLink: url) == nil, range.length > 0 else { return }
            ranges.append(range)
        }
        guard !ranges.isEmpty else { return text }
        let result = NSMutableAttributedString(attributedString: text)
        for range in ranges {
            result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        return result
    }
}

struct LAAChatDateSeparator: View {
    let date: Date
    var body: some View {
        Text(verbatim: LAAChatDay.label(date))
            .laaTextStyle(.section)
            .fontWeight(.semibold)
            .foregroundStyle(LAAColor.secondaryText)
            .laaPhotoSupportingText()
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("chat.date.separator")
    }
}

/// Where earlier history read through "Load earlier messages" ends once
/// it detached from the live conversation (D-25): the rows below are the
/// live chat, and the one action, named for where it goes, returns to
/// its end.
struct LAAChatDetachedHistoryDivider: View {
    let jump: () -> Void
    var body: some View {
        HStack(spacing: LAASpace.s12) {
            rule
            Button(action: jump) {
                Text(verbatim: "最新")
                    .laaTextStyle(.secondary)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.link)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.detachedHistory.latest")
            rule
        }
        .laaPhotoSupportingText()
        .padding(.vertical, LAASpace.s8)
        .laaChatColumn(.center)
    }

    private var rule: some View {
        Rectangle()
            .fill(LAAColor.separator)
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
}

private struct LAAChatDaySection: ViewModifier {
    let date: Date?
    let previous: Date?
    func body(content: Content) -> some View {
        VStack(spacing: LAASpace.s12) {
            if let date, LAAChatDay.startsSection(date, after: previous) {
                LAAChatDateSeparator(date: date).padding(.top, LAASpace.s24)
            }
            content
        }
    }
}

private struct LAAChatColumn: ViewModifier {
    let alignment: Alignment
    func body(content: Content) -> some View {
        content
            .containerRelativeFrame(.horizontal) { width, _ in max(1, width - 40) }
            .frame(maxWidth: .infinity, alignment: alignment)
    }
}

/// The composer's +, field and send in Liquid Glass, as in Messages:
/// regular glass, never clear, so a transcript scrolling under the field
/// stays frosted behind the draft. Standard photo mode, Reduce Transparency and
/// iOS 17–25 get the opaque reading surface with
/// a hairline; Increase Contrast firms the border (the separator has its
/// own high-contrast value).
private struct LAAComposerGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    /// The send colour once there is something to send.
    let fill: Color?
    let interactive: Bool
    @Environment(\.laaPalette) private var palette
    @Environment(\.laaBackgroundKind) private var kind
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.laaBubble) private var bubble
    @Environment(\.colorScheme) private var scheme
    @Environment(\.laaWallpaperGround) private var ground

    private var reduceTransparency: Bool { systemReduceTransparency || forceReduceTransparency }

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), kind == .photo, fill == nil,
           LAAChatReadingTone.usesGlass(bubble, reduced: reduceTransparency, increasedContrast: contrast == .increased) {
            let ink = LAAChatReadingTone.palette(dark: scheme == .dark)
            let opacity = max(0.78, LAAChatReadingTone.metadata.opacity(ink, ground: ground))
            content
                .background(ink.surface.opacity(opacity), in: shape)
                .glassEffect(interactive ? Glass.clear.interactive() : Glass.clear, in: shape)
        } else if kind == .photo {
            opaqueSurface(content)
        } else if let fill {
            if #available(iOS 26.0, *), !reduceTransparency {
                let glass = Glass.regular.tint(fill)
                content
                    .glassEffect(interactive ? glass.interactive() : glass, in: shape)
                    .overlay {
                        if contrast == .increased {
                            shape.strokeBorder(LAAColor.text, lineWidth: LAAStroke.rule)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            } else {
                opaqueSurface(content)
            }
        } else {
            content.laaInteractiveGlass(in: shape, interactive: interactive)
        }
    }

    private func opaqueSurface(_ content: Content) -> some View {
        content
            .background(fill ?? palette.surface, in: shape)
            .overlay {
                shape.strokeBorder(contrast == .increased ? LAAColor.text : LAAColor.separator, lineWidth: LAAStroke.rule)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// Controls not already backed by composer glass need their own photo surface.
private struct LAAComposerPhotoSurface: ViewModifier {
    let enabled: Bool
    @Environment(\.laaBackgroundKind) private var kind

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.laaChatReadingSurface(.metadata, radius: LAARadius.card, fallback: kind == .photo ? LAAColor.surface : nil)
        } else { content }
    }
}

/// One glass group for the composer, kept apart at rest: neighbouring
/// controls must not melt into each other. Routed through `LAAGlassClusterScope`
/// so composers hosted inside `LAAWorkingCluster` never nest a second glass
/// container, while standalone composers still receive one outer container.
private struct LAAComposerGlassGroup: ViewModifier {
    func body(content: Content) -> some View {
        LAAGlassClusterScope(spacing: 0) { content }
    }
}

enum LAAComposerShape {
    /// Half the 44pt controls, so a single line is a capsule like the
    /// buttons beside it and taller drafts keep the same corners.
    static var field: RoundedRectangle {
        RoundedRectangle(cornerRadius: LAASpacing.minimumTouchTarget / 2, style: .continuous)
    }
}

extension View {
    func laaChatDaySection(date: Date?, previous: Date?) -> some View {
        modifier(LAAChatDaySection(date: date, previous: previous))
    }
    func laaChatColumn(_ alignment: Alignment) -> some View { modifier(LAAChatColumn(alignment: alignment)) }
    func laaComposerGlass<S: InsettableShape>(in shape: S, fill: Color? = nil, interactive: Bool = true) -> some View {
        modifier(LAAComposerGlass(shape: shape, fill: fill, interactive: interactive))
    }
    func laaComposerPhotoInk(bare: Bool = false) -> some View {
        modifier(LAAComposerPhotoSurface(enabled: bare))
    }
    func laaComposerGlassGroup() -> some View { modifier(LAAComposerGlassGroup()) }
}
#endif
