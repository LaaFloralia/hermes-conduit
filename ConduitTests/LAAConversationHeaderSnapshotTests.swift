#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

@MainActor
final class LAAConversationHeaderSnapshotTests: XCTestCase {
    func testActivityMorphIsBoundedAndReversibleAtPhoneAndPaneWidths() {
        for typeSize in [DynamicTypeSize.large, .accessibility3, .accessibility5] {
            var layout = LAAHeaderActivityLayout(typeSize: typeSize, progress: 0)
            let slot = LAAHeaderActivityLayout.height(typeSize)
            XCTAssertGreaterThan(slot, LAAHeaderActivityLayout.textSize(typeSize))
            for width: CGFloat in [168, 223, 288, 408, 720] {
                let open = min(width, LAAHeaderActivityLayout.width(typeSize))
                for progress: CGFloat in [0, 0.5, 1, 0.75, 0.25, 0.6, 1, 0, -0.01, 1.01] {
                    layout.animatableData = progress
                    let fraction = min(1, max(0, progress))
                    XCTAssertEqual(layout.revealHeight, fraction * slot, accuracy: 0.01)
                    XCTAssertEqual(layout.width(title: 120, available: width), 120 + (open - 120) * fraction, accuracy: 0.01)
                    XCTAssertEqual(layout.width(title: 800, available: width), width, "Long names stay in their column")
                }
            }
        }
    }

    private func activity(_ motion: LAAStaffMotionState, since start: Date) -> LAAWorkingStatus? {
        let tool = motion == .tool
        let status = LAAChatWorking.status(isBusy: motion == .thinking || tool, startedAt: start,
                                           toolRunning: tool, agents: [])
        return LAAChatTurn(status: status, motion: motion, hasHeader: true, toolName: tool ? "terminal" : nil).header
    }

    func testHeaderGlassFitsOneExtraLineWithoutMovingTheTitleForTools() {
        let start = Date().addingTimeInterval(-42)
        let reasoning = activity(.thinking, since: start)
        let executing = activity(.tool, since: start)
        XCTAssertNil(activity(.idle, since: start))
        XCTAssertEqual(reasoning?.orb, .thinking)
        XCTAssertEqual(executing?.orb, .tool)
        XCTAssertNil(activity(.done, since: start))
        let cases: [(CGFloat, DynamicTypeSize)] = [(168, .xSmall), (223, .large), (288, .large), (408, .accessibility5)]
        for (width, type) in cases {
            for fallback in [false, true] {
                @MainActor func measure(_ status: LAAWorkingStatus?) -> CGSize {
                    let view = LAAConversationHeaderPill(working: status, obscured: false, label: "Ada", value: "",
                                                         identifier: "test.header", action: {}) {
                        Text(verbatim: "Ada").font(.body)
                    }
                    .environment(\.dynamicTypeSize, type)
                    .environment(\.laaForceReduceTransparency, fallback)
                    .environment(\.laaForceReduceMotion, fallback)
                    return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 300))
                }
                let idle = measure(nil)
                let thinking = measure(reasoning)
                let analyzing = measure(.init(word: "解析中…", startedAt: start))
                let jpThinking = measure(.init(word: "シンキング中", startedAt: start))
                let tool = measure(executing)
                XCTAssertLessThanOrEqual(thinking.width, width + 0.5)
                XCTAssertEqual(thinking.width, tool.width, accuracy: 0.5)
                XCTAssertEqual(thinking.height, tool.height, accuracy: 0.5)
                XCTAssertEqual(analyzing.width, jpThinking.width, accuracy: 0.5)
                XCTAssertEqual(analyzing.height, jpThinking.height, accuracy: 0.5)
                XCTAssertEqual(thinking.height, analyzing.height, accuracy: 0.5)
                XCTAssertEqual(thinking.height - idle.height, LAAHeaderActivityLayout.height(type), accuracy: 1)
                let orb = LAAHeaderActivityLayout.orbSize(type)
                XCTAssertGreaterThanOrEqual(orb, LAAHeaderActivityLayout.orbSize(.large))
                XCTAssertLessThanOrEqual(orb, LAAWorkingControlMetrics.orb)
                XCTAssertLessThanOrEqual(orb + LAASpace.s8, LAAHeaderActivityLayout.height(type))
            }
        }
    }

    func testHeaderActivityInReducedMotionLightAndDark() throws {
        let start = Date().addingTimeInterval(-42)
        for dark in [false, true] {
            let preview = VStack(spacing: LAASpace.s16) {
                ForEach([LAAStaffMotionState.thinking, .tool], id: \.self) { motion in
                    LAAConversationHeaderPill(working: self.activity(motion, since: start), obscured: false,
                                              label: "Ada", value: "", identifier: "test.header", action: {}) {
                        Text(verbatim: "Ada").laaTextStyle(.body)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LAAColor.background)
            .laaTheme(nil)
            .environment(\.laaForceReduceMotion, true)
            .preferredColorScheme(dark ? .dark : .light)
            try render(preview, width: 375, height: 320, dark: dark,
                       name: "header-activity-still-\(dark ? "dark" : "light")", shotsDir: nil)
        }
    }

    #if !targetEnvironment(macCatalyst)
    func testCallMenuAndButtonOfferMatchingPhoneSlotsInAFixedToolbarCluster() {
        let controls = HStack(spacing: LAAButtonMetrics.clusterSpacing) {
            LAAChromeIconMenu(icon: .call, label: "Call") { Button("Ada") {} }
            LAAChromeIconButton(icon: .call, label: "Call") {}
        }
        .fixedSize()
        let size = UIHostingController(rootView: controls).sizeThatFits(in: CGSize(width: 320, height: 100))
        XCTAssertEqual(size.width, 88, accuracy: 0.5)
        XCTAssertEqual(size.height, 44, accuracy: 0.5)
    }
    #endif

    func testHeaderMascotHitShapeTrimsOverlapWithoutMovingFrame() {
        let frame = CGRect(x: 0, y: 0, width: 82, height: 82)
        let regular = LAAHeaderMascotHitShape(bottomInset: LAAConversationHeaderLayout.nameOverlap(compact: false)).path(in: frame)
        XCTAssertEqual(regular.boundingRect, CGRect(x: 0, y: 0, width: 82, height: 67))
        XCTAssertTrue(regular.contains(CGPoint(x: 41, y: 30)))
        XCTAssertFalse(regular.contains(CGPoint(x: 41, y: 74)), "Lower overlap passes taps to the pill beneath the mascot")

        let compact = LAAHeaderMascotHitShape(bottomInset: LAAConversationHeaderLayout.nameOverlap(compact: true))
            .path(in: CGRect(x: 0, y: 0, width: 70, height: 70))
        XCTAssertEqual(compact.boundingRect, CGRect(x: 0, y: 0, width: 70, height: 58))

        XCTAssertEqual(LAAHeaderMascotHitShape(bottomInset: -4).path(in: frame).boundingRect, frame)
        XCTAssertEqual(LAAHeaderMascotHitShape(bottomInset: 120).path(in: frame).boundingRect.height, 0)
    }

    func testConnectingLabelRequiresTheCurrentWaitToHaveElapsed() {
        let waiting = LAAConnectionWait.connecting
        let fired = LAAConnectionWait.Key(scope: "first", target: waiting)
        XCTAssertEqual(LAAConnectionWait.delay, .milliseconds(500))
        XCTAssertEqual(LAAConnectionWait.words(waiting, scope: "first", fired: nil), "")
        XCTAssertEqual(LAAConnectionWait.words(waiting, scope: "first", fired: fired), waiting)
        XCTAssertEqual(LAAConnectionWait.words("", scope: "first", fired: fired), "")
        XCTAssertEqual(LAAConnectionWait.words(waiting, scope: "second", fired: fired), "")
    }

    /// fup_2c0cb486111b (owner, 2026-12-06): an idle All Staff pill says only
    /// "All Staff"; a call, a wait or a stall still says so, and a custom
    /// group keeps its addressee and member count.
    func testAllStaffPillDropsIdleSubtitleButKeepsStatus() {
        XCTAssertNil(LAAGroupHeader.subtitle(status: "", isAllStaff: true, addresseeName: "Monet", memberCount: 9))
        for status in ["On Call", "Check Call", LAAConnectionWait.connecting, "Macに接続できません"] {
            XCTAssertEqual(LAAGroupHeader.subtitle(status: status, isAllStaff: true, addresseeName: "Monet", memberCount: 9),
                           status)
            XCTAssertEqual(LAAGroupHeader.subtitle(status: status, isAllStaff: false, addresseeName: "Ada", memberCount: 3),
                           status)
        }
        XCTAssertEqual(LAAGroupHeader.subtitle(status: "", isAllStaff: false, addresseeName: "Ada", memberCount: 3),
                       "@Ada · 3人")
    }

    /// fup_ec38831f0c3d (owner, 2026-12-06): the 3D rises above the control
    /// row, but no further than the transparent top of its frame, so the
    /// art itself never climbs past the controls' top into the status bar,
    /// Dynamic Island or the Mac's window edge.
    func testHeadingRisesAboveTheControlRowWithinTheArtsTopMargin() {
        let lift = LAAConversationHeaderLayout.topLift
        XCTAssertGreaterThan(lift, 0)
        XCTAssertEqual(LAAConversationHeaderLayout.topOverlap, LAAConversationHeaderLayout.controlHeight + lift)
        for size in [LAAConversationHeaderLayout.mascotSize, LAAConversationHeaderLayout.compactMascotSize] {
            XCTAssertLessThanOrEqual(lift, size * 0.2, "art starts about a quarter down its \(size) pt frame")
        }
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(lift, 8)
        #else
        XCTAssertEqual(lift, 14)
        #endif
    }

    /// fup_373b92b7bb74 (owner, 2026-12-06) and req_23be15b3c9e3: the name pill
    /// overlaps the 3D mascot's lower edge by 15 pt at 82 pt (12 pt at the
    /// accessibility 70 pt) via a shared `LAAConversationHeaderLayout`
    /// constant, never enters the 44pt Back/Call control row in regular or
    /// compact mode, and never reaches the mascot's face.
    func testNameOverlapStaysBelowNavigationControlsAndBoundsMascot() {
        let regular = LAAConversationHeaderLayout.nameOverlap(compact: false)
        let compact = LAAConversationHeaderLayout.nameOverlap(compact: true)
        XCTAssertEqual(LAAConversationHeaderLayout.mascotSize, 82)
        XCTAssertEqual(LAAConversationHeaderLayout.compactMascotSize, 70)
        XCTAssertEqual(regular, 15)
        XCTAssertEqual(compact, 12)
        XCTAssertGreaterThan(regular, 0)
        XCTAssertGreaterThan(compact, 0)
        XCTAssertLessThan(compact, regular)
        XCTAssertLessThanOrEqual(regular, LAAConversationHeaderLayout.mascotSize * 0.25)
        XCTAssertLessThanOrEqual(compact, LAAConversationHeaderLayout.compactMascotSize * 0.25)

        let lift = LAAConversationHeaderLayout.topLift
        let regularPillTop = LAAConversationHeaderLayout.mascotSize - lift - regular
        let compactPillTop = LAAConversationHeaderLayout.compactMascotSize - lift - compact
        XCTAssertGreaterThan(regularPillTop, LAAConversationHeaderLayout.controlHeight,
                             "Regular name pill must stay below the Back/Call toolbar row")
        XCTAssertGreaterThanOrEqual(compactPillTop, LAAConversationHeaderLayout.controlHeight,
                                    "Compact name pill must not enter the Back/Call toolbar row")
    }

    /// req_63329dfc28ba a2/a7: every one of the All Staff members (including Veritas) shows
    /// exactly its `LAAStaff.role` (the single source), roles are present and
    /// the roster has no duplicate member; an unresolved profile falls back to
    /// the displayed staff's own role instead of a blank or another member's.
    func testAllStaffHeaderRolesComeFromLAAStaffForAllTwelveMembers() {
        XCTAssertEqual(LAAGroup.eligible.count, 12)
        XCTAssertEqual(Set(LAAGroup.eligible).count, 12, "no duplicate staff in All Staff")
        for staff in LAAGroup.eligible {
            XCTAssertFalse(staff.role.isEmpty, "\(staff) has a role")
            let title = LAAGroupHeader.headerTitle(isAllStaff: true, groupName: "All Staff",
                                                   staff: staff, profile: LAAGroup.profile(staff))
            XCTAssertEqual(title.role, staff.role)
            let fallback = LAAGroupHeader.headerTitle(isAllStaff: true, groupName: "All Staff",
                                                      staff: staff, profile: "laa-unknown-profile")
            XCTAssertEqual(fallback.primary, LAAChatPerson.name(staff.name))
            XCTAssertEqual(fallback.role, staff.role)
        }
    }

    /// fup_373b92b7bb74 (owner, 2026-12-06): All Staff top 3D showcase defaults
    /// to Shannon (`laa-cro`) even on existing devices with stale `laa-monet`
    /// stored under the legacy key, accepts only the full employee roster,
    /// and never changes All Staff's Monet chair/addressee routing.
    func testAllStaffDefaultShowcaseMigratesLegacyMonetToShannonWithoutChangingChair() {
        let defaults = makeScratchDefaults("AllStaffShannonMigration")
        defaults.set(LAAGroup.monet, forKey: LAAGroupHeader.legacyAllStaffShowcaseStorageKey)

        XCTAssertEqual(LAAGroupHeader.allStaffShowcaseProfiles.count, 12)
        XCTAssertEqual(Set(LAAGroupHeader.allStaffShowcaseProfiles), Set(LAAGroup.eligible.map(LAAGroup.profile)))
        XCTAssertEqual(LAAGroupHeader.defaultAllStaffShowcaseProfile, "laa-cro")
        XCTAssertEqual(LAAGroupHeader.resolvedShowcaseProfile(in: defaults), "laa-cro")
        XCTAssertEqual(LAAGroupHeader.normalizedShowcaseProfile("laa-argus"), "laa-argus")
        XCTAssertEqual(LAAGroupHeader.normalizedShowcaseProfile("laa-soap"), "laa-cro")
        XCTAssertEqual(LAAGroupHeader.normalizedShowcaseProfile(""), "laa-cro")

        defaults.set("laa-design", forKey: LAAGroupHeader.allStaffShowcaseStorageKey)
        XCTAssertEqual(LAAGroupHeader.resolvedShowcaseProfile(in: defaults), "laa-design")
        defaults.set("laa-cfo", forKey: LAAGroupHeader.allStaffShowcaseStorageKey)
        XCTAssertEqual(LAAGroupHeader.resolvedShowcaseProfile(in: defaults), "laa-cfo")
        defaults.set("laa-unknown", forKey: LAAGroupHeader.allStaffShowcaseStorageKey)
        XCTAssertEqual(LAAGroupHeader.resolvedShowcaseProfile(in: defaults), "laa-cro")

        let allStaff = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                                members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                                context: "", sessionID: "ses-shannon-migration-check")
        LAAGroupsStore.shared.resetAddressee(allStaff)
        XCTAssertEqual(allStaff.main, LAAGroup.monet)
        XCTAssertEqual(allStaff.defaultAddressee, LAAGroup.monet)
        XCTAssertEqual(LAAGroupsStore.shared.addressee(in: allStaff), LAAGroup.monet)
    }

    func testAllStaffCarouselTraversesBundledRosterInBothDirectionsWithoutChangingMention() throws {
        let roster = LAAGroup.eligible.map(LAAGroup.profile)
        let group = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff", members: roster,
                             main: LAAGroup.monet, context: "", sessionID: "showcase")
        let store = LAAGroupsStore.shared
        store.pick("laa-cfo", in: group)
        defer { store.resetAddressee(group) }
        for direction in [1, -1] {
            var profile = LAAGroupHeader.defaultAllStaffShowcaseProfile
            var seen = Set<String>()
            for _ in roster {
                XCTAssertTrue(seen.insert(profile).inserted)
                let prev = LAAGroupHeader.nextShowcaseProfile(from: profile, offset: -1)
                let next = LAAGroupHeader.nextShowcaseProfile(from: profile, offset: direction)
                XCTAssertNotEqual(prev, profile)
                XCTAssertNotEqual(next, profile)
                XCTAssertNotEqual(LAAGroupHeader.nextShowcaseProfile(from: profile, offset: -1),
                                  LAAGroupHeader.nextShowcaseProfile(from: profile, offset: 1))
                let art = StaffAssetResolver.bundled.resolve(profile: profile)
                XCTAssertNotNil(art.avatar, profile)
                XCTAssertNotNil(art.turn, profile)
                XCTAssertNotNil(art.thinkingLoop, profile)
                XCTAssertEqual(LAAGroupHeader.nextShowcaseProfile(from: next, offset: -direction), profile)
                XCTAssertEqual(store.addressee(in: group), "laa-cfo")
                profile = next
            }
            XCTAssertEqual(seen, Set(roster))
            XCTAssertEqual(profile, LAAGroupHeader.defaultAllStaffShowcaseProfile)
        }
    }

    func testSeparateRowsKeepBothCarouselButtonsOutOfTheNavigationBarAndPill() {
        let layout = LAAConversationHeaderLayout.self
        for desktop in [false, true] {
            for compact in [false, true] {
                let padding = layout.topPadding(compact: compact, desktop: desktop)
                let separate = layout.separateRow(compact: compact, desktop: desktop)
                if !desktop && !compact {
                    XCTAssertFalse(separate)
                    XCTAssertEqual(padding, -layout.topOverlap)
                    continue
                }
                XCTAssertTrue(separate)
                XCTAssertEqual(padding, 0)
                let size = compact ? layout.compactMascotSize : layout.mascotSize
                let stage = LAAGroupHeader.Stage(size: size, separate: separate)
                XCTAssertEqual(stage.side, 44)
                XCTAssertGreaterThan(padding + (size - stage.side) / 2, 0)
                XCTAssertLessThan((size + stage.side) / 2, size - layout.nameOverlap(compact: compact))
                XCTAssertEqual(stage.offset - stage.side / 2, size / 2)
                XCTAssertEqual(stage.offset + stage.side / 2, stage.width / 2)
                XCTAssertLessThan(stage.width, 320 - 2 * LAASpace.s16)
            }
        }
    }

    /// fup_2f64088f61f6 (owner, 2026-12-13): All Staff keeps the compact
    /// three-slot stage (~1 neighbor peeking left and right) tucked into the
    /// navigation control row (`topOverlap`), never adding an extra row below.
    func testAllStaffCompactStageFitsNavigationRowOnNarrowAndProMaxWidths() {
        let stageWidth = LAAConversationHeaderLayout.mascotSize * 1.75
        XCTAssertEqual(LAAConversationHeaderLayout.topOverlap,
                       LAAConversationHeaderLayout.controlHeight + LAAConversationHeaderLayout.topLift)
        XCTAssertGreaterThan(LAAConversationHeaderLayout.topOverlap, LAAConversationHeaderLayout.topLift)
        let narrowNameWidth = LAAConversationHeaderLayout.nameWidth(screenWidth: 375)
        let proMaxNameWidth = LAAConversationHeaderLayout.nameWidth(screenWidth: 440)
        XCTAssertNotNil(narrowNameWidth)
        XCTAssertNotNil(proMaxNameWidth)
        XCTAssertLessThanOrEqual(stageWidth, narrowNameWidth ?? 0)
        XCTAssertLessThanOrEqual(stageWidth, proMaxNameWidth ?? 0)
    }

    /// fup_6e582dd84be4 (owner, 2026-12-13): Horizontal swipes across the compact
    /// All Staff 3D carousel advance in both directions, reject vertical drags and
    /// taps/reversed pulls, share live drag displacement between `.principal` and
    /// `LAAGroupHeader`, and align side tap zones with the peeking side mascots.
    func testAllStaffCompactCarouselSwipeResolutionDragStateAndSwitchTargets() {
        func step(_ dx: CGFloat, _ dy: CGFloat, _ predicted: CGFloat,
                  direction: LayoutDirection = .leftToRight) -> Int {
            LAAGroupHeader.swipeStep(
                translation: CGSize(width: dx, height: dy),
                predictedEndWidth: predicted,
                layoutDirection: direction
            )
        }
        // Taps, micro-jitter, vertical drags, and reversed pulls must not switch.
        XCTAssertEqual(step(0, 0, 0), 0)
        XCTAssertEqual(step(10, 0, 30), 0)
        XCTAssertEqual(step(18, 60, 120), 0)
        XCTAssertEqual(step(-24, 24, -60), 0)
        XCTAssertEqual(step(-18, 0, 30), 0)
        XCTAssertEqual(step(18, 0, -30), 0)
        // Left swipe -> next (+1); right swipe -> previous (-1); flicks use same-sign momentum.
        XCTAssertEqual(step(-14, 2, -45), 1)
        XCTAssertEqual(step(-32, 4, -32), 1)
        XCTAssertEqual(step(14, -2, 45), -1)
        XCTAssertEqual(step(32, 4, 32), -1)
        // RTL reverses horizontal swipe direction.
        XCTAssertEqual(step(-32, 0, -40, direction: .rightToLeft), -1)
        XCTAssertEqual(step(32, 0, 40, direction: .rightToLeft), 1)

        // Shared drag state drives live tracking on iPhone (.principal -> header) and clamps to ±36pt.
        let drag = LAAGroupHeaderDragState.shared
        drag.end(groupID: LAAGroup.allStaffID, reduceMotion: true)
        drag.update(groupID: LAAGroup.allStaffID, translation: CGSize(width: 10, height: 40), reduceMotion: false)
        XCTAssertEqual(drag.offset(for: LAAGroup.allStaffID), 0)
        drag.update(groupID: LAAGroup.allStaffID, translation: CGSize(width: -50, height: 4), reduceMotion: false)
        XCTAssertEqual(drag.offset(for: LAAGroup.allStaffID), -36)
        XCTAssertEqual(drag.offset(for: "other-group"), 0)
        drag.end(groupID: LAAGroup.allStaffID, reduceMotion: true)
        XCTAssertEqual(drag.offset(for: LAAGroup.allStaffID), 0)
        drag.update(groupID: LAAGroup.allStaffID, translation: CGSize(width: 28, height: 0), reduceMotion: true)
        XCTAssertEqual(drag.offset(for: LAAGroup.allStaffID), 0)

        // Side tap targets cover the peeking mascots (centered at ±mascotSize * 0.52 = ±42.64pt).
        let peekOffset = LAAConversationHeaderLayout.mascotSize * 0.52
        let halfCenter = LAAGroupHeaderSwitchTargets.Metrics.centerTapWidth / 2
        let halfStage = LAAGroupHeaderSwitchTargets.Metrics.stageWidth / 2
        XCTAssertEqual(
            LAAGroupHeaderSwitchTargets.Metrics.sideTapWidth * 2 + LAAGroupHeaderSwitchTargets.Metrics.centerTapWidth,
            LAAGroupHeaderSwitchTargets.Metrics.stageWidth,
            accuracy: 0.01
        )
        XCTAssertGreaterThan(peekOffset, halfCenter + 8, "Peeking side mascot center stays comfortably inside side tap zone")
        XCTAssertLessThan(peekOffset, halfStage - 8)
    }

    func testOneOnOneSpecialistHandoffEligibilityAndIdempotentDispatch() async {
        XCTAssertTrue(LAAAllStaffHandoffEligibility.canHandoff(profile: "laa-cto", isAllStaff: false, online: true))
        XCTAssertTrue(LAAAllStaffHandoffEligibility.canHandoff(profile: "laa-design", isAllStaff: false, online: true))
        XCTAssertFalse(LAAAllStaffHandoffEligibility.canHandoff(profile: "laa-cto", isAllStaff: true, online: true))
        XCTAssertFalse(LAAAllStaffHandoffEligibility.canHandoff(profile: "laa-cto", isAllStaff: false, online: false))
        XCTAssertFalse(LAAAllStaffHandoffEligibility.canHandoff(profile: "laa-monet", isAllStaff: false, online: true))
        XCTAssertFalse(LAAAllStaffHandoffEligibility.canHandoff(profile: "laa-monet-uncensored", isAllStaff: false, online: true))
        XCTAssertFalse(LAAAllStaffHandoffEligibility.canHandoff(profile: nil, isAllStaff: false, online: true))

        let formatted = LAAAllStaffHandoffEligibility.formatMessage(fromProfile: "laa-cto", text: "引き継ぎ内容")
        XCTAssertTrue(formatted.hasPrefix("@Monet 【1対1会話（Ada）からの引き継ぎ】"))
        let alreadyMentioned = LAAAllStaffHandoffEligibility.formatMessage(fromProfile: "laa-cto", text: "@Monet 依頼内容")
        XCTAssertTrue(alreadyMentioned.hasPrefix("【1対1会話（Ada）からの引き継ぎ】"))

        let store = LAAAllStaffHandoffStore.shared
        store.resetForTesting()
        defer { store.resetForTesting() }
        var sentCalls = 0
        store.senderForTesting = { profile, _, text in
            sentCalls += 1
            return LAAAllStaffHandoffResponse(
                id: "hnd_0001",
                targetGroup: "all-staff",
                fromProfile: profile,
                staffName: "Ada",
                mentionMonet: true,
                handoffMessage: "@Monet 【1対1会話（Ada）からの引き継ぎ】\n\n\(text)"
            )
        }
        let first = await store.handoff(profile: "laa-cto", messageID: "msg-ada-1", text: "引き継ぎ内容", bridge: nil)
        XCTAssertTrue(first)
        XCTAssertEqual(store.state(profile: "laa-cto", messageID: "msg-ada-1"), .sent)
        XCTAssertEqual(sentCalls, 1)
    }

    /// All Staff top header displays the currently selected staff member's name
    /// and canonical `LAAStaff.role` instead of fixed "All Staff", updates
    /// immediately on showcase switch, and leaves custom & scheduled headers intact.
    func testAllStaffHeaderTitleDisplaysSelectedStaffNameAndRole() {
        for staff in LAAGroup.eligible {
            let profile = LAAGroup.profile(staff)
            let resolved = LAAGroupHeader.headerTitle(isAllStaff: true, groupName: "All Staff",
                                                      staff: staff, profile: profile)
            XCTAssertEqual(resolved.primary, LAAChatPerson.name(staff.name))
            XCTAssertEqual(resolved.role, LAAChatPerson.role(profile: profile, name: staff.name) ?? staff.role)
            XCTAssertNotEqual(resolved.primary, "All Staff")
            XCTAssertFalse((resolved.role ?? "").isEmpty)

            let a11y = LAAGroupHeader.accessibilitySummary(isAllStaff: true, groupName: "All Staff",
                                                           staff: staff, statusLine: nil, profile: profile)
            XCTAssertTrue(a11y.label.contains(LAAChatPerson.name(staff.name)))
            XCTAssertTrue(a11y.label.contains(staff.role))
            XCTAssertEqual(a11y.value, "\(LAAChatPerson.name(staff.name)) · \(staff.role)")
        }

        let shannon = LAAGroupHeader.headerTitle(isAllStaff: true, groupName: "All Staff", staff: .cro)
        XCTAssertEqual(shannon, LAAGroupHeader.HeaderTitle(primary: "Shannon", role: "市場リスク・検証"))

        let nextProfile = LAAGroupHeader.nextShowcaseProfile(from: "laa-cro", offset: 1)
        let nextStaff = LAAStaff(profile: nextProfile)!
        let switched = LAAGroupHeader.headerTitle(isAllStaff: true, groupName: "All Staff",
                                                  staff: nextStaff, profile: nextProfile)
        XCTAssertEqual(switched, LAAGroupHeader.HeaderTitle(primary: "Iris", role: "Design"))

        let custom = LAAGroupHeader.headerTitle(isAllStaff: false, groupName: "開発チーム", staff: .cto)
        XCTAssertEqual(custom, LAAGroupHeader.HeaderTitle(primary: "開発チーム", role: nil))

        let scheduled = LAAGroupHeader.headerTitle(isAllStaff: false, groupName: "定期実行", staff: .monet)
        XCTAssertEqual(scheduled, LAAGroupHeader.HeaderTitle(primary: "定期実行", role: nil))

        let customA11y = LAAGroupHeader.accessibilitySummary(isAllStaff: false, groupName: "開発チーム",
                                                             staff: .cto, statusLine: "@Ada · 3人")
        XCTAssertEqual(customA11y.label, LAACopy.Groups.headerLabel("開発チーム"))
        XCTAssertEqual(customA11y.value, "@Ada · 3人")

        let onCallA11y = LAAGroupHeader.accessibilitySummary(isAllStaff: true, groupName: "All Staff",
                                                             staff: .cro, statusLine: "On Call")
        XCTAssertEqual(onCallA11y.value, "On Call")
    }

    /// The All Staff heading as Chat lays it out on iPhone: pulled over Back
    /// and Call only at regular size; below them for accessibility. Both idle
    /// (one-line pill) and on a call (status kept), at 375 and 440 pt,
    /// default and accessibility text, light and dark. Pre-seeds the legacy
    /// `laa.allStaff.headerShowcaseProfile = "laa-monet"` key to verify
    /// existing-device migration renders Shannon (`laa-cro`) by default.
    func testAllStaffHeadingRaisedAndOneLineLightAndDark() throws {
        let defaults = makeScratchDefaults("HeaderLiftSnapshots")
        defaults.set(LAAGroup.monet, forKey: LAAGroupHeader.legacyAllStaffShowcaseStorageKey)
        let appState = AppState(defaults: defaults, loadSavedConnection: false, clearSessionPresentationCache: {},
                                sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        let allStaff = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                                members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                                context: "", sessionID: "ses-header-lift-snapshot")
        let customGroup = LAAGroup(id: "grp-dev-snapshot", kind: .custom, name: "開発チーム",
                                   members: ["laa-cto", "laa-monet", "laa-design"], main: "laa-cto",
                                   context: "", sessionID: "ses-custom-group-snapshot")
        let shotsDir = ProcessInfo.processInfo.environment["LAA_WRITE_SHOTS_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        for width: CGFloat in [375, 440] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                for dark in [false, true] {
                    for status in ["", "On Call"] {
                        let name = "after-allstaff-\(Int(width))-\(size.isAccessibilitySize ? "accessibility" : "normal")"
                            + "-\(dark ? "dark" : "light")\(status.isEmpty ? "" : "-oncall")"
                        let screen = NavigationStack {
                            LAAColor.background.ignoresSafeArea()
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button {} label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                                    }
                                    ToolbarItem(placement: .topBarTrailing) {
                                        LAAConversationControls { LAAEmployeeCallButton(reason: nil) {} }
                                    }
                                }
                                .safeAreaInset(edge: .top, spacing: 0) {
                                    LAAGroupHeader(group: allStaff, status: status, isObscured: true,
                                                   compact: size.isAccessibilitySize)
                                        .frame(maxWidth: size.isAccessibilitySize ? nil : LAAConversationHeaderLayout.nameWidth(screenWidth: width))
                                        .padding(.horizontal, size.isAccessibilitySize ? LAASpace.s16 : 0)
                                        .frame(maxWidth: .infinity)
                                        .padding(.top, LAAConversationHeaderLayout.topPadding(compact: size.isAccessibilitySize, desktop: false))
                                }
                        }
                        .defaultAppStorage(defaults)
                        .environmentObject(appState)
                        .environment(\.dynamicTypeSize, size)
                        .preferredColorScheme(dark ? .dark : .light)
                        try render(screen, width: width, height: 320, dark: dark, name: name, shotsDir: shotsDir)
                    }
                }
            }
        }
        // Additional visual checks: All Staff Thinking state, custom group, and 1:1 Employee chat (Light & Dark at 440pt).
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let thinkingScreen = NavigationStack {
                LAAColor.background.ignoresSafeArea()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {} label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            LAAConversationControls { LAAEmployeeCallButton(reason: nil) {} }
                        }
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        LAAGroupHeader(group: allStaff, status: "", activity: .lively, motionState: .thinking,
                                       working: LAAWorkingStatus(word: "Thinking", startedAt: Date().addingTimeInterval(-42)),
                                       isObscured: true, compact: false)
                            .frame(maxWidth: LAAConversationHeaderLayout.nameWidth(screenWidth: 440))
                            .frame(maxWidth: .infinity)
                            .padding(.top, -LAAConversationHeaderLayout.topOverlap)
                    }
            }
            .defaultAppStorage(defaults)
            .environmentObject(appState)
            .preferredColorScheme(dark ? .dark : .light)
            try render(thinkingScreen, width: 440, height: 320, dark: dark,
                       name: "after-allstaff-thinking-440-\(mode)", shotsDir: shotsDir)

            let customScreen = NavigationStack {
                LAAColor.background.ignoresSafeArea()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {} label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            LAAConversationControls { LAAEmployeeCallButton(reason: nil) {} }
                        }
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        LAAGroupHeader(group: customGroup, status: "", isObscured: true, compact: false)
                            .frame(maxWidth: LAAConversationHeaderLayout.nameWidth(screenWidth: 440))
                            .frame(maxWidth: .infinity)
                            .padding(.top, -LAAConversationHeaderLayout.topOverlap)
                    }
            }
            .defaultAppStorage(defaults)
            .environmentObject(appState)
            .preferredColorScheme(dark ? .dark : .light)
            try render(customScreen, width: 440, height: 320, dark: dark,
                       name: "after-custom-group-440-\(mode)", shotsDir: shotsDir)

            let directScreen = NavigationStack {
                LAAColor.background.ignoresSafeArea()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {} label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            LAAConversationControls { LAAEmployeeCallButton(reason: nil) {} }
                        }
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        LAAEmployeeHeader(profile: "laa-monet", name: "Monet", status: "", isObscured: true, compact: false)
                            .frame(maxWidth: LAAConversationHeaderLayout.nameWidth(screenWidth: 440))
                            .frame(maxWidth: .infinity)
                            .padding(.top, -LAAConversationHeaderLayout.topOverlap)
                    }
            }
            .environmentObject(appState)
            .preferredColorScheme(dark ? .dark : .light)
            try render(directScreen, width: 440, height: 320, dark: dark,
                       name: "after-employee-monet-440-\(mode)", shotsDir: shotsDir)
        }
    }

    private func render<V: View>(_ view: V, width: CGFloat, height: CGFloat, dark: Bool, name: String,
                                 shotsDir: URL?) throws {
        let host = UIHostingController(rootView: view)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.userInterfaceStyle = dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        if let shotsDir, let data = image.pngData() {
            try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
            try data.write(to: shotsDir.appendingPathComponent("\(name).png"))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testNarrowNamesAndDynamicTypeLightAndDark() throws {
        for width: CGFloat in [375, 440] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                for dark in [false, true] {
                    try capture(width: width, size: size, dark: dark)
                }
            }
        }
    }

    private func capture(width: CGFloat, size: DynamicTypeSize, dark: Bool) throws {
        let available = try XCTUnwrap(LAAConversationHeaderLayout.nameWidth(screenWidth: width))
        XCTAssertLessThanOrEqual(available + 2 * LAAConversationHeaderLayout.sideReserve, width)
        XCTAssertGreaterThanOrEqual(LAAConversationHeaderLayout.controlHeight, 44)
        let screen = NavigationStack {
            LAAColor.background.ignoresSafeArea()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {} label: {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44)
                        }.accessibilityLabel(Text(verbatim: LAACopy.back))
                    }
                    ToolbarItem(placement: .principal) {
                        LAAEmployeeHeader(profile: "laa-monet-uncensored", name: "Monet（無検閲）",
                                          status: "", isObscured: true,
                                          compact: available < 140 || size.isAccessibilitySize)
                            .frame(maxWidth: available)
                            .frame(minHeight: 44)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        LAAConversationControls {
                            LAAEmployeeCallButton(reason: nil) {}
                        }
                    }
                }
        }
        .environment(\.dynamicTypeSize, size)
        .preferredColorScheme(dark ? .dark : .light)
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 956)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.userInterfaceStyle = dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "header-\(Int(width))-\(size.isAccessibilitySize ? "accessibility" : "normal")-\(dark ? "dark" : "light")"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
