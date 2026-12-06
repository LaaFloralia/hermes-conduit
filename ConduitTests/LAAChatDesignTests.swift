#if LAA_BUILD
import XCTest
import SwiftUI
import UIKit
import LAAKit
@testable import Conduit

final class LAAChatDesignTests: XCTestCase {

    func testPeopleRolesAndParentheses() {
        XCTAssertEqual(LAAChatPerson.name("Morgan（CFO）"), "Morgan")
        XCTAssertEqual(LAAChatPerson.role(profile: "laa-monet"), "秘書・統括")
        XCTAssertNil(LAAChatPerson.role(profile: "laa-monet-dots"), "the contractors left Chat")
        XCTAssertEqual(LAAChatPerson.role(profile: "laa-argus"), "トレード")
        XCTAssertEqual(LAAChatPerson.role(profile: nil, name: "Ada"), "Dev / Infra")
        XCTAssertEqual(LAAChatPerson.role(profile: "laa-cfo", existingRole: "Finance"), "Finance")
        XCTAssertNil(LAAChatPerson.role(profile: "unknown"))
    }

    func testTranscriptHidesWorkButPreservesConversationContent() {
        XCTAssertFalse(LAAChatVisibility.shows(ChatMessage(id: "reason", role: .reasoning, content: "private work", timestamp: "")))
        XCTAssertFalse(LAAChatVisibility.shows(ChatMessage(id: "tool", role: .tool, content: "execution", timestamp: "")))
        XCTAssertTrue(LAAChatVisibility.shows(ChatMessage(id: "reply", role: .assistant, content: "本文", timestamp: "")))
        XCTAssertTrue(LAAChatVisibility.shows(ChatMessage(id: "user", role: .user, content: "依頼", timestamp: "")))
        XCTAssertEqual(LAAChatVisibility.reactions, ["❤️", "👍", "👎", "‼️", "😂", "✅"])
    }

    func testReadReceiptRequiresResponseEvidenceAndOnlyMarksLatestOwnerMessage() {
        let first = ChatMessage(id: "one", role: .user, content: "依頼", timestamp: "1")
        let reply = ChatMessage(id: "reply", role: .assistant, content: "回答", timestamp: "2")
        let next = ChatMessage(id: "two", role: .user, content: "次の依頼", timestamp: "3")
        XCTAssertFalse(LAAChatReadReceipt.wasRead("one", messages: [first]))
        XCTAssertTrue(LAAChatReadReceipt.wasRead("one", messages: [first, reply]))
        XCTAssertFalse(LAAChatReadReceipt.wasRead("one", messages: [first, reply, next]))
        XCTAssertFalse(LAAChatReadReceipt.wasRead("two", messages: [first, reply, next]))
        XCTAssertTrue(LAAChatReadReceipt.wasRead("two", messages: [first, reply, next], hasLiveResponse: true))
    }

    /// A hold on a message's text selects the word under the finger, with
    /// handles and the system's Copy, as in Safari (owner, 2026-11-16): the
    /// text view keeps every gesture of its own, the host adds none, and a
    /// drawn host mounts that same text view for the touch.
    @MainActor
    func testHoldOnAMessageBelongsToTheTextsOwnSelection() throws {
        let text = SelectableTextView.makeTextView()
        let hold = UILongPressGestureRecognizer()
        text.addGestureRecognizer(hold)
        let host = SelectableTextViewHostView(textView: text)
        XCTAssertTrue(hold.isEnabled)
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        XCTAssertFalse(text.isScrollEnabled)
        XCTAssertTrue((host.gestureRecognizers ?? []).isEmpty, "the host takes no hold of its own")

        // The bubble as the chat draws it: drawn until touched, then a real,
        // selectable text view whose own holds are all on.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        let controller = UIHostingController(rootView:
            MarkdownText(source: "午前は予定を確認し、午後は資料を仕上げましょう。")
                .environment(\.selectableTextDrawsUntilTouched, true)
                .environment(\.markdownJoinsProseRuns, true)
                .frame(width: 360))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let hosts = Self.views(of: SelectableTextViewHostView.self, in: controller.view)
        let drawn = try XCTUnwrap(hosts.first)
        let mounted = drawn.mountTextViewForTouch()
        XCTAssertTrue(mounted.isSelectable)
        XCTAssertFalse(mounted.isEditable)
        XCTAssertTrue((drawn.gestureRecognizers ?? []).isEmpty)
        for gesture in mounted.gestureRecognizers ?? [] where gesture is UILongPressGestureRecognizer {
            XCTAssertTrue(gesture.isEnabled, "\(gesture) is off")
        }
        XCTAssertTrue(mounted.text.contains("午後は資料"))
    }

    private static func views<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(of: type, in: $0) }
    }

    /// The message's text view copies the part chosen, not the whole message.
    @MainActor
    func testSelectedPartOfAMessageCopiesOnlyThatPart() {
        let text = SelectableTextView.makeTextView()
        text.text = "社長の指示はこの部分だけ写す"
        XCTAssertFalse(text.isEditable)
        XCTAssertTrue(text.isSelectable)
        let saved = UIPasteboard.general.items
        defer { UIPasteboard.general.items = saved }
        text.selectedRange = NSRange(location: 6, length: 4)
        text.copy(nil)
        XCTAssertEqual(UIPasteboard.general.string, "この部分")
    }

    func testConversationActionsUseJapaneseWithoutExposingInternalNames() {
        XCTAssertEqual(LAAChatLabels.text("Sending…"), "Sending")
        XCTAssertEqual(LAAChatLabels.groupAction("Disband Group"), "Disband Group")
        XCTAssertEqual(LAAChatLabels.text("Expand editor"), "Expand Composer")
        XCTAssertEqual(LAAChatLabels.text("Dictation with Hermes needs a connection to Hermes."), "音声入力にはMacとの接続が必要です。")
    }

    func testDateSectionsUseCalendarDaysAndSkipMissingDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 1)))
        let sameDay = try XCTUnwrap(calendar.date(byAdding: .hour, value: 2, to: day))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .hour, value: -2, to: day))

        XCTAssertTrue(LAAChatDay.startsSection(day, after: nil, calendar: calendar))
        XCTAssertFalse(LAAChatDay.startsSection(sameDay, after: day, calendar: calendar))
        XCTAssertTrue(LAAChatDay.startsSection(day, after: yesterday, calendar: calendar))
        XCTAssertFalse(LAAChatDay.startsSection(nil, after: day, calendar: calendar))
        XCTAssertEqual(LAAChatDay.label(day, now: sameDay, calendar: calendar), "Today")
        XCTAssertEqual(LAAChatDay.label(yesterday, now: day, calendar: calendar), "Yesterday")
    }

    func testDateSectionUsesPreviousVisibleRow() throws {
        var cache = ChatMessageScrollTargetCache()
        let older = "2026-10-29T12:00:00Z"
        let newer = "2026-10-30T12:00:00Z"
        cache.update(for: [
            ChatMessage(id: "one", role: .user, content: "first", timestamp: older),
            ChatMessage(id: "hidden", role: .assistant, content: "hidden", timestamp: newer),
            ChatMessage(id: "three", role: .assistant, content: "visible", timestamp: newer)
        ])
        let visible = [cache.targets[0], cache.targets[2]]
        XCTAssertNil(LAAChatDay.previousDate(before: visible[0].order, in: visible))
        XCTAssertEqual(LAAChatDay.previousDate(before: visible[1].order, in: visible),
                       try XCTUnwrap(MessageTimestampFormatter.date(from: older)))
    }

    func testLinkIndicatorsKeepCopiesAndMentionsIntact() throws {
        let source = NSMutableAttributedString(string: "Read Notes, then News and @Monet.")
        let plain = source.string as NSString
        source.addAttribute(.link, value: try XCTUnwrap(URL(string: "https://example.com/notes")), range: plain.range(of: "Notes"))
        source.addAttribute(.link, value: try XCTUnwrap(URL(string: "https://example.com/news")), range: plain.range(of: "News"))
        source.addAttribute(.link, value: try XCTUnwrap(URL(string: "conduit-mention://agent/monet")), range: plain.range(of: "@Monet"))
        let displayed = LAALinkDecoration.addingIndicators(to: source)
        // No trailing chevron (rule 21): the link is underlined instead.
        XCTAssertEqual(displayed.string, source.string)
        XCTAssertEqual(MarkdownProseRun.copyableText(displayed).string, source.string)
        let notes = (displayed.string as NSString).range(of: "Notes")
        XCTAssertEqual(displayed.attribute(.underlineStyle, at: notes.location, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)
        let mention = (displayed.string as NSString).range(of: "@Monet")
        XCTAssertNil(displayed.attribute(.underlineStyle, at: mention.location, effectiveRange: nil) as? Int)

        let rendered = try XCTUnwrap(MarkdownSelectionFormatter.attributedText(
            for: MarkdownParser.parse("Read [Notes](https://example.com/notes) now."),
            foregroundStyle: LAAColor.text, usesAccentSurface: false, newestCharacterOpacities: [],
            usesLAARichContentStyle: true
        ))
        XCTAssertEqual(rendered.string, "Read Notes now.")
        XCTAssertEqual(MarkdownProseRun.copyableText(rendered).string, "Read Notes now.")
    }

    func testRichContentDefaultsToNeutralTokensOutsideChat() {
        let environment = EnvironmentValues()
        XCTAssertTrue(environment.laaRichContentStyle)
        XCTAssertFalse(environment.laaChatDesign)
        let highlighted = SyntaxHighlighter.highlight("let count = 2", language: "swift", usesLAARichContentStyle: true)
        XCTAssertEqual(highlighted.runs.first?.foregroundColor, LAAColor.link)
    }

    func testNeutralTextAndLinksHaveContrastOnPaperAndCards() {
        func luminance(_ color: UIColor, traits: UITraitCollection) -> CGFloat {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            XCTAssertTrue(color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        for scheme in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: scheme)
            for foreground in [LAAColor.text, LAAColor.link, LAAColor.secondaryText] {
                for background in [LAAColor.background, LAAColor.surface, LAAColor.subtleSurface] {
                    let a = luminance(UIColor(foreground), traits: traits)
                    let b = luminance(UIColor(background), traits: traits)
                    let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(scheme) contrast ratio: \(ratio)")
                }
            }
        }
    }

    @MainActor
    func testMarkdownCacheKeepsLAAAndOriginalColorsSeparate() {
        let source = "Same text with **bold** and [link](https://example.com)"
        let original = MarkdownRenderCache.rendering(source: source, recognizesGatewayMedia: false,
            foregroundStyle: .primary, usesAccentSurface: false, isStreaming: false, chatTextSize: .default)
        let laa = MarkdownRenderCache.rendering(source: source, recognizesGatewayMedia: false,
            foregroundStyle: LAAColor.text, usesAccentSurface: false, isStreaming: false,
            chatTextSize: .default, usesLAARichContentStyle: true)
        XCTAssertFalse(original === laa)
        guard let text = laa.selectableText else { return XCTFail("missing selectable text") }
        let range = (text.string as NSString).range(of: "link")
        let color = text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor
        let traits = UITraitCollection(userInterfaceStyle: .light)
        XCTAssertEqual(color?.resolvedColor(with: traits), UIColor(LAAColor.link).resolvedColor(with: traits))
    }

    @MainActor
    func testAllStaffRoleLabelsMentionStyleAndHeaderShowcaseDecoupling() throws {
        // 1. Single-source clear role labels for all 9 staff
        let expectedRoles: [(String, String)] = [
            ("laa-monet", "秘書・統括"),
            ("laa-argus", "トレード"),
            ("laa-cfo", "会計・税務"),
            ("laa-cio", "市場・情報"),
            ("laa-cos", "業務・進行"),
            ("laa-cso", "Security"),
            ("laa-cto", "Dev / Infra"),
            ("laa-researcher", "調査・検証"),
            ("laa-design", "Design"),
        ]
        for (profile, role) in expectedRoles {
            XCTAssertEqual(LAAChatPerson.role(profile: profile), role, "role mismatch for \(profile)")
        }

        // 2. @Mention rendering: no square background box in BOTH rich-text & plain/owner-verbatim paths, and 1.25x icon scale
        let font = UIFont.systemFont(ofSize: 16)
        XCTAssertEqual(LAAMentionIconCache.iconSide(for: font.pointSize), 20, "1.25x of 16pt = 20pt")
        let mentionGroup = LAAGroup(
            id: LAAGroup.allStaffID,
            kind: .allStaff,
            name: "All Staff",
            members: ["laa-monet", "laa-cio", "laa-design", "laa-cto", "laa-cos", "laa-cfo", "laa-argus", "laa-cso", "laa-researcher"],
            main: "laa-monet",
            context: "",
            sessionID: "ses-all-staff-mention-test"
        )
        let mentionMarkdown = LAAGroupChatMentions.linkingMarkdown("@Merlin と @Ada に確認を依頼しました。", group: mentionGroup)
        let rendered = try XCTUnwrap(MarkdownSelectionFormatter.attributedText(
            for: MarkdownParser.parse(mentionMarkdown),
            foregroundStyle: LAAColor.text, usesAccentSurface: false, newestCharacterOpacities: [],
            usesLAARichContentStyle: true
        ))
        let merlinRange = (rendered.string as NSString).range(of: "@Merlin")
        XCTAssertNotEqual(merlinRange.location, NSNotFound)
        XCTAssertNil(rendered.attribute(.backgroundColor, at: merlinRange.location, effectiveRange: nil),
                     "@mention must not draw a forced square background box in SelectableTextView")
        XCTAssertNotNil(rendered.attribute(.foregroundColor, at: merlinRange.location, effectiveRange: nil))

        let verbatim = OwnerVerbatimText.attributed(mentionMarkdown, font: font, color: UIColor(LAAColor.text))
        let adaRange = (verbatim.string as NSString).range(of: "@Ada")
        XCTAssertNotEqual(adaRange.location, NSNotFound)
        XCTAssertNil(verbatim.attribute(.backgroundColor, at: adaRange.location, effectiveRange: nil),
                     "@mention must not draw a forced square background box in OwnerVerbatimText")
        XCTAssertNotNil(verbatim.attribute(.foregroundColor, at: adaRange.location, effectiveRange: nil))

        // 3. Top 3D mascot 1.15x scale (~90pt), shared name-pill overlap, and
        // decoupled 4-member All Staff showcase defaulting to Shannon (laa-cio)
        XCTAssertEqual(LAAConversationHeaderLayout.mascotSize, 90)
        XCTAssertEqual(LAAConversationHeaderLayout.compactMascotSize, 76)
        XCTAssertEqual(LAAConversationHeaderLayout.nameOverlap(compact: false), 16)
        XCTAssertEqual(LAAConversationHeaderLayout.nameOverlap(compact: true), 13)
        XCTAssertEqual(
            LAAGroupHeader.allStaffShowcaseProfiles,
            ["laa-monet", "laa-cio", "laa-design", "laa-cto"]
        )
        XCTAssertEqual(LAAGroupHeader.defaultAllStaffShowcaseProfile, "laa-cio")
        XCTAssertEqual(LAAGroupHeader.legacyAllStaffShowcaseStorageKey, "laa.allStaff.headerShowcaseProfile")
        XCTAssertEqual(LAAGroupHeader.allStaffShowcaseStorageKey, "laa.allStaff.headerShowcaseProfile.v2")
        XCTAssertEqual(LAAGroupHeader.nextShowcaseProfile(from: "laa-monet", offset: 1), "laa-cio")
        XCTAssertEqual(LAAGroupHeader.nextShowcaseProfile(from: "laa-cio", offset: 1), "laa-design")
        XCTAssertEqual(LAAGroupHeader.nextShowcaseProfile(from: "laa-cio", offset: -1), "laa-monet")
        XCTAssertEqual(LAAGroupHeader.nextShowcaseProfile(from: "laa-cto", offset: 1), "laa-monet")
        XCTAssertEqual(LAAGroupHeader.normalizedShowcaseProfile("laa-argus"), "laa-cio")
        XCTAssertEqual(LAAGroupHeader.normalizedShowcaseProfile("  LAA-DESIGN "), "laa-design")

        // Existing devices with stale "laa-monet" under the legacy key land on Shannon (laa-cio)
        // while All Staff chair & default addressee routing remain Monet (laa-monet).
        let legacyShowcaseDefaults = makeScratchDefaults("AllStaffLegacyShowcase")
        legacyShowcaseDefaults.set(LAAGroup.monet, forKey: LAAGroupHeader.legacyAllStaffShowcaseStorageKey)
        XCTAssertEqual(LAAGroupHeader.resolvedShowcaseProfile(in: legacyShowcaseDefaults), "laa-cio")
        legacyShowcaseDefaults.set("laa-cto", forKey: LAAGroupHeader.allStaffShowcaseStorageKey)
        XCTAssertEqual(LAAGroupHeader.resolvedShowcaseProfile(in: legacyShowcaseDefaults), "laa-cto")
        legacyShowcaseDefaults.set("laa-argus", forKey: LAAGroupHeader.allStaffShowcaseStorageKey)
        XCTAssertEqual(LAAGroupHeader.resolvedShowcaseProfile(in: legacyShowcaseDefaults), "laa-cio")
        LAAGroupsStore.shared.resetAddressee(mentionGroup)
        XCTAssertEqual(mentionGroup.main, LAAGroup.monet)
        XCTAssertEqual(mentionGroup.defaultAddressee, LAAGroup.monet)
        XCTAssertEqual(LAAGroupsStore.shared.addressee(in: mentionGroup), LAAGroup.monet)

        // 4. Unified Owner Confirmation queue (Decision Board owner items + approval-locked Followups, no new ledger).
        // Completion confirmation lives in the Request List only (owner, 2026-12-06).
        let ownerDecision = LAADecision(
            id: "dec_1111222233334444",
            title: "実口座テスト開始の最終承認",
            summary: "資金上限と損失ガードを確認のうえ開始します。",
            options: [
                .init(label: "推奨案で承認", detail: "上限10万円・1日最大損失1%で開始", recommended: true),
                .init(label: "保留にする", detail: "条件を再調整", recommended: false),
            ],
            impact: "【必ず社長：実口座の売買】",
            category: "owner"
        )
        let monetDelegable = LAADecision(
            id: "dec_aaaabbbbccccdddd",
            title: "ATR幅制御の白紙検証へ進めるか",
            summary: "Monetと社員で自律判断する実務項目",
            impact: "【任せられる】",
            category: "delegable"
        )
        let pendingOwnerFollowup = LAAAllStaffFollowup(
            id: "fup_owner000001",
            title: "All Staff最終最適化の成果物確認",
            instruction: "UI・報告漏れゼロ化・音声補正の確認",
            status: .completedPendingOwner,
            completionSummary: "全テスト合格・Light/Dark検証済み"
        )
        let activeProgressFollowup = LAAAllStaffFollowup(
            id: "fup_active00002",
            title: "進行中の通常依頼",
            instruction: "通常作業",
            status: .inProgress
        )
        let lockedFollowup = LAAAllStaffFollowup(
            id: "fup_locked00003",
            title: "本番リリース着手承認",
            instruction: "社長承認ロック付き依頼",
            status: .ready,
            requiresOwnerApproval: true
        )
        let unified = LAAOwnerConfirmationQueue.items(
            decisions: [ownerDecision, monetDelegable],
            followups: [pendingOwnerFollowup, activeProgressFollowup, lockedFollowup]
        )
        XCTAssertEqual(unified.map(\.id), [
            "decision:dec_1111222233334444",
            "followup:fup_locked00003",
        ])
        XCTAssertEqual(
            LAAOwnerConfirmationQueue.nextID(after: "decision:dec_1111222233334444", in: unified),
            "followup:fup_locked00003"
        )
        XCTAssertEqual(
            LAAOwnerConfirmationQueue.nextID(after: "followup:fup_locked00003", in: unified),
            "decision:dec_1111222233334444"
        )
        XCTAssertNil(LAAOwnerConfirmationQueue.nextID(after: "decision:dec_1111222233334444", in: [.decision(ownerDecision)]))

        // 5. All Staff composer: the three buttons show a presence dot, never a count.
        let allFollowups = [pendingOwnerFollowup, activeProgressFollowup, lockedFollowup]
        XCTAssertTrue(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [ownerDecision, monetDelegable], followups: allFollowups))
        XCTAssertFalse(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [monetDelegable], followups: [pendingOwnerFollowup, activeProgressFollowup]))
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: allFollowups))
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: [activeProgressFollowup, lockedFollowup]))
        XCTAssertEqual(LAACopy.OwnerConfirmation.buttonHint, "社長の判断・承認待ちで止まっている依頼を確認します")
        XCTAssertEqual(LAACopy.OwnerConfirmation.emptyNote, "社長の判断待ちで止まっている依頼はありません。完了の確認は依頼一覧で行います。")
        XCTAssertEqual(LAACopy.OwnerConfirmation.badgeValue(2), "社長確認待ち2件")
        XCTAssertFalse(LAAChromeIconSurface(systemName: "checklist").badgeDot, "Other chrome buttons stay numeric by default")
        XCTAssertGreaterThan(LAAButtonMetrics.dotDiameter, 0)
        XCTAssertLessThan(LAAButtonMetrics.dotDiameter, LAAButtonMetrics.chromeIcon.visual / 3)
    }

    @MainActor
    func testAllStaffInstantAndTasksLightDarkSnapshots() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
                                  "No UIWindowScene available for snapshot rendering")
        let shotsDir = ProcessInfo.processInfo.environment["LAA_WRITE_SHOTS_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let shotsDir {
            try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
        }

        func capture<V: View>(name: String, width: Int = 440, height: Int = 956,
                              style: UIUserInterfaceStyle, wrapNav: Bool = true, @ViewBuilder content: () -> V) throws {
            let previous = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.userInterfaceStyle = style
            if wrapNav {
                window.rootViewController = UIHostingController(rootView: NavigationStack { content() })
            } else {
                window.rootViewController = UIHostingController(rootView: content())
            }
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            XCTAssertEqual(image.cgImage?.width, width)
            XCTAssertEqual(image.cgImage?.height, height)
            if let shotsDir, let data = image.pngData() {
                try data.write(to: shotsDir.appendingPathComponent("\(name).png"))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let defaults = makeScratchDefaults("AllStaffSnapshots")
        let appState = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            clearSessionPresentationCache: {},
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        let bridge = LAABridgeSession(statusForTesting: .unpaired, readCredentials: { nil })
        let decisionBoard = LAADecisionBoard()
        let sampleOwnerDecision = LAADecision(
            id: "dec_9999888877776666",
            title: "All Staff最終最適化のTestFlight配信承認",
            summary: "報告漏れゼロ化・Instant統合・iPhone UI最適化・社長確認枠を検証済みです。配信を承認するとTestFlight・Mac miniへ反映します。",
            options: [
                .init(label: "推奨案で承認して配信", detail: "全テスト合格・Light/Dark検証済みの現行ビルドをそのまま配信", recommended: true),
                .init(label: "軽微調整後に配信", detail: "追加の確認項目を添えて差し戻す", recommended: false),
            ],
            impact: "【必ず社長：最終確認】",
            category: "owner",
            relatedFollowups: [
                .init(id: "fup_snap0000001", title: "All Staff最終最適化のTestFlight配信", status: "ready"),
                .init(id: "fup_snap0000002", title: "Mac mini導入版の照合", status: "waiting"),
            ]
        )
        decisionBoard.setForTesting([sampleOwnerDecision])
        let allStaff = LAAGroup(
            id: LAAGroup.allStaffID,
            kind: .allStaff,
            name: "All Staff",
            members: ["laa-monet", "laa-cio", "laa-design", "laa-cto", "laa-cos", "laa-cfo", "laa-argus", "laa-cso", "laa-researcher"],
            main: "laa-monet",
            context: "",
            sessionID: "ses-all-staff-snap"
        )
        LAAGroupsStore.shared.pick("laa-cto", in: allStaff)

        // (1) Instant screen (Light + Dark)
        let projectStore = LAAChatProjectStore(fileURL: nil)
        let firstProject = try XCTUnwrap(projectStore.projects.first)
        try projectStore.selectRoute(model: "gemini-4-neon", provider: "laa-agy", effort: "xhigh", in: firstProject.id)
        try projectStore.updateContext("結論から簡潔に日本語で回答してください。", in: firstProject.id)
        let dummyRuntime = SnapshotChatProjectRuntime()
        for (suffix, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            try capture(name: "instant-\(suffix)", style: style) {
                LAAChatProjectDetail(store: projectStore, id: firstProject.id, runtime: dummyRuntime, appState: appState)
            }
        }

        // (2) All Staff screen (440x956 Light + Dark, plus 375x812 narrow with Stop visible)
        @ViewBuilder func allStaffPreview(showStop: Bool) -> some View {
            VStack(spacing: 0) {
                // Header with Back / 90pt 4-member 3D showcase / Call clearance
                HStack(alignment: .center) {
                    LAAChromeIconSurface(systemName: "chevron.left", tint: LAAColor.text)
                    Spacer(minLength: 4)
                    LAAGroupHeader(group: allStaff, status: "All Staff · 待機中", compact: false)
                        .defaultAppStorage(defaults)
                    Spacer(minLength: 4)
                    LAAChromeIconSurface(systemName: "phone.fill", tint: LAAColor.link)
                }
                .padding(.horizontal, LAASpacing.x4)
                .padding(.top, LAASpacing.x2)
                .padding(.bottom, LAASpacing.x2)
                Divider()

                // Transcript sample with role labels, boxless @mentions (1.25x icon), compact Copy/Reply/Like bar
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.x4) {
                        // Staff message 1 (Monet)
                        VStack(alignment: .leading, spacing: LAASpacing.x1) {
                            HStack(spacing: LAASpacing.x2) {
                                Text(verbatim: "Monet").laaTextStyle(.rowTitle).foregroundStyle(LAAColor.text)
                                Text(verbatim: LAAChatPerson.role(profile: "laa-monet") ?? "")
                                    .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                            }
                            MarkdownText(source: LAAGroupChatMentions.linkingMarkdown("了解しました。@Merlin に報告漏れゼロ化の検証を、@Ada にInstantのモデル選択統合を、@Iris にAll Staff UIの仕上げを依頼します。", group: allStaff))
                                .environment(\.laaRichContentStyle, true)
                            HStack {
                                Text(verbatim: "21:40").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                                Spacer()
                                LAAMessageActionBar(
                                    text: "サンプル",
                                    onQuote: nil,
                                    onReply: {},
                                    onReact: { _ in },
                                    liked: true,
                                    onLike: {},
                                    onRead: nil,
                                    selectedStamps: [LAAStampSet.good],
                                    multiStamp: true,
                                    wideTargets: true
                                )
                            }
                        }
                        .padding(LAASpacing.x3)
                        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        // Staff message 2 (Ada)
                        VStack(alignment: .leading, spacing: LAASpacing.x1) {
                            HStack(spacing: LAASpacing.x2) {
                                Text(verbatim: "Ada").laaTextStyle(.rowTitle).foregroundStyle(LAAColor.text)
                                Text(verbatim: LAAChatPerson.role(profile: "laa-cto") ?? "")
                                    .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                            }
                            MarkdownText(source: LAAGroupChatMentions.linkingMarkdown("@Monet 完了しました。Gemini 4 Neon XHigh 親 + Claude Mythos 5.2 助言へ切り替え済みです。", group: allStaff))
                                .environment(\.laaRichContentStyle, true)
                            HStack {
                                Text(verbatim: "21:42").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                                Spacer()
                                LAAMessageActionBar(
                                    text: "サンプル2",
                                    onQuote: nil,
                                    onReply: {},
                                    onReact: { _ in },
                                    liked: false,
                                    onLike: {},
                                    onRead: nil,
                                    selectedStamps: [],
                                    multiStamp: true,
                                    wideTargets: true
                                )
                            }
                        }
                        .padding(LAASpacing.x3)
                        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .padding(LAASpacing.x4)
                }

                // Bottom composer with + & 社長確認 (left) + single-staff toggle + Stock & 依頼一覧 (+ optional Stop) & Send (right)
                VStack(spacing: LAASpacing.x2) {
                    Text(verbatim: "メッセージを入力...")
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, LAASpacing.x4)
                        .padding(.vertical, LAASpacing.x2)
                    LAAComposerControlsRow {
                        HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                            LAAChromeIconSurface(systemName: "plus", tint: LAAColor.text)
                            LAAOwnerConfirmationButton()
                        }
                        LAAGroupAddresseePicker(group: allStaff, dashboardID: nil, appState: appState)
                        HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                            LAAGroupStockButton(groupID: allStaff.id, check: .ready(text: "サンプル", imageCount: 0), onStock: {}, onBlocked: { _ in })
                            LAAAllStaffFollowupButton()
                            if showStop {
                                LAAChromeIconSurface(systemName: "stop.fill", tint: LAAColor.attention)
                            }
                            LAAChromeIconSurface(systemName: "arrow.up", tint: LAAColor.link)
                        }
                    }
                    .padding(.horizontal, LAASpacing.x3)
                    .padding(.bottom, LAASpacing.x3)
                }
                .background(LAAColor.surface)
                .overlay(alignment: .top) { Divider() }
            }
            .background(LAAColor.background)
            .environmentObject(appState)
            .environmentObject(bridge)
            .environmentObject(decisionBoard)
        }

        for (suffix, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            try capture(name: "allstaff-\(suffix)", style: style) {
                allStaffPreview(showStop: false)
            }
        }
        try capture(name: "allstaff-narrow-stop-light", width: 375, height: 812, style: .light) {
            allStaffPreview(showStop: true)
        }
        for (suffix, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            try capture(name: "owner-confirm-\(suffix)", style: style, wrapNav: false) {
                LAAOwnerConfirmationSheet(onClose: {})
                    .environmentObject(appState)
                    .environmentObject(bridge)
                    .environmentObject(decisionBoard)
            }
        }

        // (3) Tasks UI (Light + Dark)
        let sampleTasksJSON = #"""
        [
          {"id":"11111111-1111-1111-1111-111111111111","identifier":"LAA-401","title":"All Staff 最終最適化のテスト検証","priority":1,"status":"started","stateName":"In Progress","dueDate":"2026-12-06","updatedAt":"2026-12-05T12:00:00Z"},
          {"id":"22222222-2222-2222-2222-222222222222","identifier":"LAA-402","title":"TestFlight ビルド配信と実機確認","priority":2,"status":"unstarted","stateName":"Todo","dueDate":"2026-12-07","updatedAt":"2026-12-05T11:30:00Z"},
          {"id":"33333333-3333-3333-3333-333333333333","identifier":"LAA-403","title":"Campanula 音声辞書の同期確認","priority":3,"status":"unstarted","stateName":"Todo","updatedAt":"2026-12-05T11:00:00Z"}
        ]
        """#
        let sampleTasks = try JSONDecoder().decode([LAALinearTask].self, from: Data(sampleTasksJSON.utf8))
        let rows = sampleTasks.map { LAATaskRowModel(task: $0, genre: .app, shortTitle: false, now: Date()) }
        for (suffix, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            try capture(name: "tasks-\(suffix)", style: style) {
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.x4) {
                        VStack(alignment: .leading, spacing: LAASpacing.x2) {
                            HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x3) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: "TASKS")
                                        .laaTextStyle(.note)
                                        .fontWeight(.medium)
                                        .tracking(1.1)
                                        .foregroundStyle(LAAColor.secondaryText)
                                    Text(verbatim: "タスク")
                                        .font(LAAType.title("タスク"))
                                        .foregroundStyle(LAAColor.text)
                                }
                                Spacer(minLength: LAASpacing.x2)
                                HStack(alignment: .firstTextBaseline, spacing: 2) {
                                    Text(verbatim: "\(rows.count)")
                                        .font(LAAType.title("\(rows.count)"))
                                        .monospacedDigit()
                                        .foregroundStyle(LAAColor.link)
                                    Text(verbatim: "件")
                                        .laaTextStyle(.secondary)
                                        .foregroundStyle(LAAColor.secondaryText)
                                }
                            }
                            Rectangle().fill(LAAColor.separator).frame(height: 0.5)
                        }
                        .padding(.horizontal, LAASpacing.x4)
                        .padding(.top, LAASpacing.x3)

                        let activeSection = LAATaskSection(id: "active", title: "進行中 · 優先", symbol: "bolt.fill", tint: LAAColor.link, staff: nil, rows: [rows[0]])
                        let todoSection = LAATaskSection(id: "todo", title: "未着手", symbol: "circle", tint: LAAColor.secondaryText, staff: nil, rows: [rows[1], rows[2]])
                        VStack(alignment: .leading, spacing: 0) {
                            LAATaskSectionHeader(section: activeSection, folded: false, toggle: {})
                                .padding(.horizontal, LAASpacing.x4)
                            LAATaskRow(row: rows[0], showsGenre: false, picked: false, selected: false, desktop: false)
                                .padding(.horizontal, LAASpacing.x4)
                            LAATaskSectionHeader(section: todoSection, folded: false, toggle: {})
                                .padding(.horizontal, LAASpacing.x4)
                                .padding(.top, LAASpacing.x3)
                            LAATaskRow(row: rows[1], showsGenre: false, picked: true, selected: false, desktop: false)
                                .padding(.horizontal, LAASpacing.x4)
                            LAATaskRow(row: rows[2], showsGenre: false, picked: false, selected: false, desktop: false)
                                .padding(.horizontal, LAASpacing.x4)
                        }
                    }
                }
                .background(LAAColor.background)
            }
        }
    }
}

private final class SnapshotChatProjectRuntime: LAAChatProjectRuntime {
    func create(_ request: LAAChatProjectCreate) async throws {}
    func submit(_ request: LAAChatProjectSubmit) -> AsyncThrowingStream<LAAChatProjectEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }
    func replay(conversationID: UUID, turnID: UUID) async throws -> [LAAChatProjectEvent] { [] }
}
#endif
