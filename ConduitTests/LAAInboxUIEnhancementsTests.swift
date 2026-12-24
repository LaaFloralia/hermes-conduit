#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import XCTest
@testable import Conduit

@MainActor
final class LAAInboxUIEnhancementsTests: XCTestCase {
    // MARK: - #1 Work BGM Style #05 Deck & Player Previous/Elapsed

    func testBGMPlayerPreviousWrapsAroundOfficialTracksAndResetsElapsedOnStop() throws {
        let suite = "LAAInboxUIEnhancementsTests.bgm.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let tracks = [
            LAABGMOfficialTrack(id: "t1", title: "Track One", bpm: 90, durationSec: 240),
            LAABGMOfficialTrack(id: "t2", title: "Track Two", bpm: 84, durationSec: 300),
            LAABGMOfficialTrack(id: "t3", title: "Track Three", bpm: 96, durationSec: 180),
        ]
        let session = BGMFakeVoiceAudioSession()
        let coordinator = VoiceAudioSessionCoordinator(session: session)
        let engine = FakeLAABGMPlaybackEngine()
        let nowPlaying = FakeLAABGMNowPlaying()
        let player = LAABGMPlayer(
            stations: LAABGMCatalog.stations,
            officialTracks: tracks,
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            defaults: defaults,
            interruptionCenter: NotificationCenter(),
            resumeDebounce: .milliseconds(20),
            randomIndex: { _ in 0 }
        )

        player.source = .official
        player.selectedOfficialTrackID = "t1"
        player.previous()
        XCTAssertEqual(player.selectedOfficialTrackID, "t3")

        player.previous()
        XCTAssertEqual(player.selectedOfficialTrackID, "t2")

        player.stop()
        XCTAssertEqual(player.elapsedSeconds, 0)

        let officialDeck = LAABGMDeckItem(track: tracks[0])
        XCTAssertEqual(officialDeck.badgeText, "90 BPM")
        XCTAssertFalse(officialDeck.isLiveStream)

        let stationDeck = LAABGMDeckItem(station: LAABGMCatalog.stations[0])
        XCTAssertEqual(stationDeck.badgeText, "LIVE")
        XCTAssertTrue(stationDeck.isLiveStream)
    }

    // MARK: - #2 LaaFloralia Botanical Orb

    func testFloraliaOrbStylePersistsAndThrottlesPowerStates() throws {
        let suite = "LAAInboxUIEnhancementsTests.orb.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        XCTAssertEqual(LAAOrbStyle.resolve("floralia"), .floralia)

        let store = LAAOrbStyleStore(defaults: defaults)
        store.select(.floralia)
        XCTAssertEqual(store.style, .floralia)
        XCTAssertEqual(LAAOrbStyleStore.storedStyle(in: defaults), .floralia)

        XCTAssertEqual(LAAFloraliaOrbView.targetFPS(lowPower: false, thermalState: .nominal), 60.0)
        XCTAssertEqual(LAAFloraliaOrbView.targetFPS(lowPower: false, thermalState: .fair), 30.0)
        XCTAssertEqual(LAAFloraliaOrbView.targetFPS(lowPower: false, thermalState: .serious), 20.0)
        XCTAssertEqual(LAAFloraliaOrbView.targetFPS(lowPower: true, thermalState: .nominal), 20.0)

        XCTAssertTrue(LAAFloraliaOrbView.shouldAnimate(isOnScreen: true, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: true))
        XCTAssertFalse(LAAFloraliaOrbView.shouldAnimate(isOnScreen: true, reduceMotion: true, scenePhase: .active, visibleActive: true, tabActive: true))
        XCTAssertFalse(LAAFloraliaOrbView.shouldAnimate(isOnScreen: false, reduceMotion: false, scenePhase: .active, visibleActive: true, tabActive: true))

        let renderer = ImageRenderer(
            content: LAAOrbView(state: .thinking, level: 0.4, diameter: 36, isOnScreen: false, styleOverride: .floralia)
        )
        renderer.render { size, _ in
            XCTAssertEqual(size, CGSize(width: 36, height: 36))
        }
    }

    // MARK: - #3 Surgical 1.5pt Stroke Micro-Animated Tab Icons

    func testMotionTabIconMapsPrimaryTabsAndRendersAtExactFrame() {
        // Every destination tab draws a Floralia glyph of its own: none borrows
        // the star or the terminal sign.
        XCTAssertEqual(LAATab.destinations.map(\.flora), ["chat", "work", "today", "focus", "studio"])
        XCTAssertEqual(LAATab.focus.flora, "focus")
        for tab in LAATab.destinations {
            XCTAssertTrue(LAAFloraIcon.has(tab.flora), "\(tab.rawValue) has no Floralia glyph")
            XCTAssertNotNil(LAAFloraData.glyphs[tab.flora], "\(tab.rawValue) has no Floralia glyph")
            XCTAssertNotEqual(tab.flora, "favorite", "\(tab.rawValue) must not borrow the star")
            XCTAssertNotEqual(tab.flora, "terminal", "\(tab.rawValue) must not borrow the terminal")
            let icon = LAAFloraIcon(tab.flora, size: 20, selected: true)
                .environment(\.laaForceReduceMotion, true)
            let renderer = ImageRenderer(content: icon)
            renderer.render { size, _ in
                XCTAssertEqual(size, CGSize(width: 20, height: 20))
            }
        }
    }

    // MARK: - #4 Today Day Liquid-Collapse FOCUS NOW Header & Break Gaps

    func testTodayTimelineRowsInsertBreakGapsAndSelectFocusCandidate() {
        let base = Date(timeIntervalSince1970: 1_766_200_000)
        let e1 = LAATodayFocusEntry(
            id: "1",
            title: "Morning Brief",
            start: base,
            end: base.addingTimeInterval(30 * 60)
        )
        let e2 = LAATodayFocusEntry(
            id: "2",
            title: "Design Review",
            start: base.addingTimeInterval(75 * 60),
            end: base.addingTimeInterval(135 * 60)
        )

        let rows = LAATodayTimelineRow.build(from: [e2, e1], minimumBreakMinutes: 15)
        XCTAssertEqual(rows.count, 3)
        if case .breakGap(_, _, _, let minutes) = rows[1] {
            XCTAssertEqual(minutes, 45)
        } else {
            XCTFail("Expected 45m break gap between events")
        }

        // During e1 -> active focus is e1
        let activePick = LAATodayTimelineRow.focusCandidate(in: [e1, e2], at: base.addingTimeInterval(10 * 60))
        XCTAssertEqual(activePick?.entry.id, "1")
        XCTAssertEqual(activePick?.isNow, true)

        // Between e1 and e2 -> upcoming focus is e2
        let upcomingPick = LAATodayTimelineRow.focusCandidate(in: [e1, e2], at: base.addingTimeInterval(45 * 60))
        XCTAssertEqual(upcomingPick?.entry.id, "2")
        XCTAssertEqual(upcomingPick?.isNow, false)
    }

    // MARK: - #5 SkyDive Dynamic Island Backward-Compatible ContentState

    #if os(iOS) && !targetEnvironment(macCatalyst)
    func testPhoneUseContentStateDecodesLegacyAndSkyDiveStepPayloads() throws {
        let legacyJSON = #"{"phase":"operating","since":1766200000}"#
        let legacy = try JSONDecoder().decode(
            LAAPhoneUseAttributes.ContentState.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertEqual(legacy.usePhase, .operating)
        XCTAssertNil(legacy.stepIndex)
        XCTAssertNil(legacy.actionVerb)

        let stepJSON = #"{"phase":"operating","since":1766200000,"stepIndex":2,"stepTotal":4,"actionVerb":"Cropping photo","activityLevel":0.75}"#
        let extended = try JSONDecoder().decode(
            LAAPhoneUseAttributes.ContentState.self,
            from: Data(stepJSON.utf8)
        )
        XCTAssertEqual(extended.stepIndex, 2)
        XCTAssertEqual(extended.stepTotal, 4)
        XCTAssertEqual(extended.actionVerb, "Cropping photo")
        XCTAssertEqual(extended.activityLevel, 0.75)
    }

    func testPhoneUseAllowPreservesSkyDiveProgressWithoutRestarting() throws {
        let ask = LAAPhoneUseAttributes.ContentState(
            phase: "ask", stepIndex: 2, stepTotal: 4, actionVerb: "Cropping photo", activityLevel: 0.75
        )
        let now = Date(timeIntervalSince1970: 1_766_200_000)
        let operating = try XCTUnwrap(LAAPhoneUseService.operatingState(from: ask, at: now))
        XCTAssertEqual(operating.usePhase, .operating)
        XCTAssertEqual(operating.since, now.timeIntervalSince1970)
        XCTAssertNil(operating.endedAt)
        XCTAssertEqual(operating.stepIndex, ask.stepIndex)
        XCTAssertEqual(operating.stepTotal, ask.stepTotal)
        XCTAssertEqual(operating.actionVerb, ask.actionVerb)
        XCTAssertEqual(operating.activityLevel, ask.activityLevel)
        XCTAssertNil(LAAPhoneUseService.operatingState(from: operating, at: now.addingTimeInterval(1)))
    }

    func testPhoneUseAllowAcceptsLegacyAskButNotFinishedPhases() {
        let now = Date(timeIntervalSince1970: 1_766_200_000)
        let legacy = LAAPhoneUseAttributes.ContentState(phase: "ask")
        XCTAssertEqual(LAAPhoneUseService.operatingState(from: legacy, at: now),
                       LAAPhoneUseAttributes.ContentState(phase: "operating", since: now.timeIntervalSince1970))
        for phase in LAAPhoneUsePhase.allCases where phase.isFinished {
            XCTAssertNil(LAAPhoneUseService.operatingState(from: .init(phase: phase.rawValue), at: now))
        }
    }

    func testSkyDiveDynamicIslandPhasesCopyAndSymbols() {
        for phase in LAAPhoneUsePhase.allCases {
            XCTAssertFalse(LAAPhoneUseView.status(phase).isEmpty, "status copy missing for \(phase)")
            XCTAssertFalse(LAAPhoneUseView.symbol(phase).isEmpty, "symbol missing for \(phase)")
        }
        XCTAssertEqual(LAAPhoneUseView.symbol(.ask), "hand.raised.fill")
        XCTAssertEqual(LAAPhoneUseView.symbol(.operating), "iphone.gen3.radiowaves.left.and.right")
        XCTAssertEqual(LAAPhoneUseView.symbol(.denied), "xmark")
        XCTAssertEqual(LAAPhoneUseView.symbol(.stopped), "xmark")
        XCTAssertEqual(LAAPhoneUseView.symbol(.expired), "clock")
        XCTAssertEqual(LAAPhoneUseView.symbol(.ended), "checkmark")
    }

    func testSkyDiveStepStateProgressAndStaleExpiry() {
        // stepRatio bounds: missing, zero, negative, in-range, over-range.
        XCTAssertEqual(LAASkyDiveStepState(phase: "operating").stepRatio, 0)
        XCTAssertEqual(LAASkyDiveStepState(phase: "operating", stepIndex: 2, stepTotal: 0).stepRatio, 0)
        XCTAssertEqual(LAASkyDiveStepState(phase: "operating", stepIndex: 2, stepTotal: -4).stepRatio, 0)
        XCTAssertEqual(LAASkyDiveStepState(phase: "operating", stepIndex: 2, stepTotal: 4).stepRatio, 0.5, accuracy: 0.0001)
        XCTAssertEqual(LAASkyDiveStepState(phase: "operating", stepIndex: 9, stepTotal: 4).stepRatio, 1.0, accuracy: 0.0001)
        XCTAssertEqual(LAASkyDiveStepState(phase: "operating", stepIndex: -1, stepTotal: 4).stepRatio, 0.0, accuracy: 0.0001)

        // formattedProgressLine: none, step only, verb only, both, empty verb.
        XCTAssertNil(LAASkyDiveStepState(phase: "operating").formattedProgressLine)
        XCTAssertEqual(
            LAASkyDiveStepState(phase: "operating", stepIndex: 2, stepTotal: 4).formattedProgressLine,
            "2/4"
        )
        XCTAssertEqual(
            LAASkyDiveStepState(phase: "operating", actionVerb: "Cropping photo").formattedProgressLine,
            "Cropping photo"
        )
        XCTAssertEqual(
            LAASkyDiveStepState(phase: "operating", stepIndex: 2, stepTotal: 4, actionVerb: "Cropping photo").formattedProgressLine,
            "2/4 · Cropping photo"
        )
        XCTAssertNil(LAASkyDiveStepState(phase: "operating", actionVerb: "").formattedProgressLine)

        // effective: stale ask becomes expired; non-stale ask and operating stay untouched.
        let ask = LAASkyDiveStepState(phase: "ask", stepIndex: 1, stepTotal: 3, actionVerb: "Opening")
        let staleAsk = LAASkyDiveDynamicIslandContent.effective(ask, isStale: true)
        XCTAssertEqual(staleAsk.usePhase, .expired)
        XCTAssertNil(staleAsk.stepIndex)
        XCTAssertNil(staleAsk.actionVerb)
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.effective(ask, isStale: false), ask)

        let operating = LAASkyDiveStepState(
            phase: "operating",
            since: 1_766_200_000,
            stepIndex: 2,
            stepTotal: 4,
            actionVerb: "Cropping photo",
            activityLevel: 0.75
        )
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.effective(operating, isStale: true), operating)
    }

    func testSkyDiveActivityThrottleCadenceAndUrgentBypass() {
        var throttle = LAASkyDiveActivityThrottle()
        let t0 = Date(timeIntervalSince1970: 1_766_200_000)
        let step1 = LAASkyDiveStepState(phase: "operating", stepIndex: 1, stepTotal: 4, actionVerb: "Opening")
        let step2 = LAASkyDiveStepState(phase: "operating", stepIndex: 2, stepTotal: 4, actionVerb: "Cropping photo")
        let step3 = LAASkyDiveStepState(phase: "operating", stepIndex: 3, stepTotal: 4, actionVerb: "Saving")
        let finished = LAASkyDiveStepState(phase: "ended")

        // Immediate send on start.
        XCTAssertEqual(throttle.offer(step1, for: "req-1", at: t0), .now)

        // 2.0s throttle holds intermediate steps and reports the next slot.
        XCTAssertEqual(throttle.offer(step2, for: "req-1", at: t0.addingTimeInterval(0.5)), .at(t0.addingTimeInterval(2.0)))
        XCTAssertEqual(throttle.offer(step3, for: "req-1", at: t0.addingTimeInterval(1.0)), .at(t0.addingTimeInterval(2.0)))
        XCTAssertEqual(throttle.due(for: "req-1", at: t0.addingTimeInterval(2.0)), step3)
        XCTAssertNil(throttle.due(for: "req-1", at: t0.addingTimeInterval(2.1)))

        // Urgent bypass on phase transition sends immediately.
        XCTAssertEqual(throttle.offer(step2, for: "req-1", at: t0.addingTimeInterval(2.5)), .at(t0.addingTimeInterval(4.0)))
        XCTAssertEqual(throttle.offer(finished, for: "req-1", at: t0.addingTimeInterval(2.6)), .now)

        // Urgent bypass on a finished phase even when the phase string is unchanged.
        throttle.started("req-2", showing: finished, at: t0.addingTimeInterval(3.0))
        XCTAssertEqual(
            throttle.offer(LAASkyDiveStepState(phase: "ended", endedAt: 1_766_200_003), for: "req-2", at: t0.addingTimeInterval(3.2)),
            .now
        )

        // Overdue held step is dropped after interval + overdueAfter.
        throttle.started("req-3", showing: step1, at: t0)
        XCTAssertEqual(throttle.offer(step2, for: "req-3", at: t0.addingTimeInterval(0.5)), .at(t0.addingTimeInterval(2.0)))
        XCTAssertNil(throttle.due(for: "req-3", at: t0.addingTimeInterval(2.0 + 4.0 + 0.1)))
    }

    func testSkyDiveDynamicTypeClampingBounds() {
        let di = LAASkyDiveDynamicIslandContent.dynamicIslandMaxScale
        let lock = LAASkyDiveDynamicIslandContent.lockScreenMaxScale
        XCTAssertEqual(di, 1.15, accuracy: 0.0001)
        XCTAssertEqual(lock, 1.35, accuracy: 0.0001)

        let base: CGFloat = 12
        // Below-base scaled values clamp up to base.
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: 8, base: base, maxScale: di), base)
        // In-range scaled values pass through.
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: 13, base: base, maxScale: di), 13)
        // Oversized scaled values clamp to base * maxScale.
        XCTAssertEqual(
            LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: 40, base: base, maxScale: di),
            base * di,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: 40, base: base, maxScale: lock),
            base * lock,
            accuracy: 0.0001
        )
        // Non-finite scaled values fall back to base.
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: .nan, base: base, maxScale: di), base)
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: .infinity, base: base, maxScale: di), base)
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: -.infinity, base: base, maxScale: di), base)
        // Invalid base falls back to 12.
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: 20, base: 0, maxScale: di), 12)
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: 20, base: -4, maxScale: di), 12)
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: 20, base: .nan, maxScale: di), 12)
        // maxScale below 1 never shrinks below base.
        XCTAssertEqual(LAASkyDiveDynamicIslandContent.clampedFontSize(scaled: 20, base: base, maxScale: 0.5), base)
    }
    #endif

    // MARK: - SwiftUI Visual Snapshot Export (440x956 Light & Dark)

    #if canImport(UIKit)
    func testRenderInboxUIEnhancementsSnapshots() throws {
        let suite = "LAAInboxUIEnhancementsTests.shots.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let tracks = [
            LAABGMOfficialTrack(id: "arc-01", title: "Quiet Arc No. 01", bpm: 92, mood: "Deep Work · Ivory Pulse", durationSec: 258),
            LAABGMOfficialTrack(id: "bot-02", title: "Floralia Dusk", bpm: 84, mood: "Reading · Plum Nocturne", durationSec: 302),
            LAABGMOfficialTrack(id: "zen-03", title: "Kyoto Hairline", bpm: 98, mood: "Architecture · Ink Minimal", durationSec: 226),
        ]
        let session = BGMFakeVoiceAudioSession()
        let coordinator = VoiceAudioSessionCoordinator(session: session)
        let engine = FakeLAABGMPlaybackEngine()
        let nowPlaying = FakeLAABGMNowPlaying()
        let player = LAABGMPlayer(
            stations: LAABGMCatalog.stations,
            officialTracks: tracks,
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            defaults: defaults,
            interruptionCenter: NotificationCenter(),
            resumeDebounce: .milliseconds(20),
            randomIndex: { _ in 0 }
        )
        player.source = .official
        player.selectedOfficialTrackID = "arc-01"
        defer { player.stop() }

        let base = Date(timeIntervalSince1970: 1_766_200_000)
        let focusEntry = LAATodayFocusEntry(
            id: "f1",
            title: "Design review — Hortensia UI",
            start: base,
            end: base.addingTimeInterval(90 * 60),
            location: "Studio"
        )
        let deckItems = tracks.map(LAABGMDeckItem.init(track:))

        let outDir = ProcessInfo.processInfo.environment["LAA_UI_ENHANCEMENTS_SHOTS_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }

        let theme = LAAThemeSets.set(id: nil)
        for (suffix, isDark) in [("light", false), ("dark", true)] {
            let palette = LAAPalette(theme: theme, dark: isDark)
            let sheet = VStack(alignment: .leading, spacing: LAASpace.s16) {
                LAATodayLiquidFocusHeader(
                    focus: focusEntry,
                    isNow: true,
                    now: base.addingTimeInterval(15 * 60),
                    collapseProgress: 0
                )
                LAABGMNowPlayingCard(
                    player: player,
                    items: deckItems,
                    activeIndex: 0,
                    elapsedSeconds: 92,
                    onPrevious: {},
                    onTogglePlayPause: {},
                    onNext: {}
                )
                HStack(spacing: LAASpace.s16) {
                    LAAFloraliaOrbView(state: .idle, level: 0.4, diameter: 48, isOnScreen: false)
                    LAAFloraliaOrbView(state: .thinking, level: 0.4, diameter: 48, isOnScreen: false)
                    ForEach(LAAMotionTabKind.allCases) { kind in
                        LAAMotionTabIcon(kind: kind, isSelected: kind == .work, size: 20)
                    }
                }
                .padding(.vertical, LAASpace.s8)
                Spacer(minLength: 0)
            }
            .padding(LAASpace.s16)
            .frame(width: 440, height: 956, alignment: .top)
            .background(palette.bg)
            .environment(\.laaPalette, palette)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.laaForceReduceMotion, true)

            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2.0
            let image = try XCTUnwrap(renderer.uiImage, "Failed to render after-\(suffix)")
            let png = try XCTUnwrap(image.pngData())
            XCTAssertGreaterThan(png.count, 5_000)

            if let outDir {
                try png.write(to: outDir.appendingPathComponent("after-\(suffix).png"))
            }

            let attachment = XCTAttachment(image: image)
            attachment.name = "after-\(suffix)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
    #endif
}
#endif
