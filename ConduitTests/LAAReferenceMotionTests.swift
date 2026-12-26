#if LAA_BUILD
import LAAKit
import SwiftUI
import XCTest
@testable import Conduit

/// The rules behind the reference motions of 2026-12-22: what may jump, what must end where it began, and what
/// Reduce Motion leaves standing.
@MainActor
final class LAAReferenceMotionTests: XCTestCase {
    // MARK: Pull to refresh

    private func refresh(_ phase: LAAStaffRefreshPhase, _ elapsed: Double, pull: CGFloat = 60, still: Bool = false) -> LAAStaffRefreshPose {
        LAAStaffRefreshMotion.pose(phase, elapsed: elapsed, clock: 0, pull: pull, island: 51, floor: 170, still: still)
    }

    func testRefreshFigureHangsFallsLandsAndLeavesWithoutJumping() {
        XCTAssertEqual(refresh(.idle, 0).opacity, 0)
        XCTAssertEqual(refresh(.pulling, 0, pull: 0).bottom, 51, "it starts inside the island")
        XCTAssertGreaterThan(refresh(.pulling, 0, pull: 120).bottom, refresh(.pulling, 0, pull: 40).bottom)
        let hanging = refresh(.pulling, 0, pull: 120)
        XCTAssertLessThanOrEqual(hanging.bottom, 51 + LAAStaffRefreshMotion.size, "its top stays in the island")

        let from = hanging.bottom
        var last = refresh(.working(from: from), 0)
        XCTAssertEqual(last.bottom, from, accuracy: 0.001)
        for frame in 1...180 {
            let next = refresh(.working(from: from), Double(frame) / 120)
            XCTAssertLessThan(abs(next.bottom - last.bottom), 9, "frame \(frame)")
            XCTAssertLessThanOrEqual(next.bottom, 170.001, "never through the list")
            last = next
        }
        XCTAssertLessThan(refresh(.working(from: from), LAAStaffRefreshMotion.fall + 0.01).stretch, -0.2, "it lands squashed")

        XCTAssertEqual(refresh(.leaving(from: 170), 0).bottom, 170)
        let gone = refresh(.leaving(from: 170), LAAStaffRefreshMotion.exit)
        XCTAssertEqual(gone.opacity, 0)
        XCTAssertLessThan(gone.bottom, 51, "it ends inside the island")
        XCTAssertLessThan(abs(gone.lip), 0.5)
    }

    func testRefreshUnderReduceMotionOnlyAppears() {
        for elapsed in [0, 0.1, 0.3, 1.2] {
            let pose = refresh(.working(from: 80), elapsed, still: true)
            XCTAssertEqual(pose.bottom, 170)
            XCTAssertEqual(pose.stretch, 0)
            XCTAssertEqual(pose.degrees, 0)
            XCTAssertEqual(pose.sparks, 0)
        }
    }

    func testRefreshRunsItsActionOnceAndReturnsToRest() async {
        let model = LAAStaffRefreshModel()
        model.touched(true)
        model.pulled(30)
        XCTAssertEqual(model.phase, .pulling)
        model.touched(false)
        var runs = 0
        await model.run { runs += 1 }
        XCTAssertEqual(runs, 1)
        try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.exit + 0.1))
        XCTAssertEqual(model.phase, .idle)
        // A pull that is let go early never starts a refresh.
        model.touched(true)
        model.pulled(20)
        model.touched(false)
        XCTAssertEqual(model.phase, .pulling)
        model.pulled(0)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(runs, 1)
    }

    func testRefreshHeldPullWaitsForReleaseThenDwellsAndReturnsToIdle() async throws {
        let model = LAAStaffRefreshModel()
        model.touched(true)
        model.pulled(90)
        XCTAssertEqual(model.phase, .pulling)

        let run = Task { @MainActor in await model.run {} }
        // Holding past `shortestStay` keeps the figure hanging; it must not leave mid-air.
        try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.shortestStay + 0.15))
        XCTAssertEqual(model.phase, .pulling)

        let releasedAt = Date()
        model.touched(false)
        var leftAt: Date?
        let leaveDeadline = Date().addingTimeInterval(LAAStaffRefreshMotion.shortestStay + 1.5)
        while Date() < leaveDeadline {
            if case .leaving = model.phase { leftAt = Date(); break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let firstLeaving = try XCTUnwrap(leftAt)
        XCTAssertGreaterThanOrEqual(firstLeaving.timeIntervalSince(releasedAt), LAAStaffRefreshMotion.shortestStay - 0.03)
        await run.value
        let idleDeadline = Date().addingTimeInterval(LAAStaffRefreshMotion.exit + 1.0)
        while model.phase != .idle, Date() < idleDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.phase, .idle)
    }

    // MARK: Call

    func testCallOutlinesAreDrawnInTurnAndRubbedOutCompletely() {
        typealias Model = LAACallSketchModel
        XCTAssertEqual(Set(Model.order), Set(Model.slots.indices))
        for (turn, item) in Model.order.enumerated() {
            let start = Model.interval * Double(turn)
            XCTAssertFalse(Model.pen(for: item, at: start).isInked)
            let whole = Model.pen(for: item, at: start + 0.1 + Model.draw + 0.2)
            XCTAssertEqual(whole.from, 0, accuracy: 0.001)
            XCTAssertEqual(whole.to, 1, accuracy: 0.001)
            XCTAssertEqual(whole.detail, 1, accuracy: 0.001)
            XCTAssertFalse(Model.pen(for: item, at: start + Model.draw + Model.hold + Model.erase + 0.01).isInked)
        }
        XCTAssertEqual(Model.lean(at: 0), .zero)
    }

    func testCallSketchBelongsToConnectingOnly() {
        XCTAssertTrue(LAAEmployeeCallView.isConnecting(.connecting))
        XCTAssertTrue(LAAEmployeeCallView.isConnecting(.reconnecting))
        for phase in [LAAEmployeeCallPhase.connected, .ending, .ended, .failed("")] {
            XCTAssertFalse(LAAEmployeeCallView.isConnecting(phase))
        }
    }

    // MARK: Parcel

    func testParcelStripFoldsUnderTheFinger() {
        let size = CGSize(width: 440, height: 956)
        let band = LAAParcelTape.band(in: size)
        for pull in [CGVector(dx: 90, dy: 60), CGVector(dx: 210, dy: -190), CGVector(dx: 330, dy: 0)] {
            let tape = LAAParcelTape(size: size, pull: pull)
            // The loose end, which began at the left edge, is where the finger is.
            let flap = tape.flap.boundingRect
            XCTAssertTrue(flap.insetBy(dx: -40, dy: -40).contains(CGPoint(x: pull.dx, y: band.midY + pull.dy)))
            // What is stuck begins at the crease and still reaches the right edge.
            XCTAssertGreaterThan(tape.stuck.boundingRect.minX, 0)
            XCTAssertGreaterThanOrEqual(tape.stuck.boundingRect.maxX, size.width)
        }
        XCTAssertLessThanOrEqual(abs(LAAParcelTape.limited(CGVector(dx: 5, dy: 400)).dy), 20)
        XCTAssertEqual(LAAParcelTape.limited(CGVector(dx: -80, dy: 0)).dx, 0)
    }

    func testParcelIsOutOfTheWayInUnderASecond() {
        typealias Time = LAAParcelTiming
        XCTAssertLessThan(Time.tear + Time.open, 0.9)
        let from = CGVector(dx: 140, dy: -40)
        XCTAssertEqual(Time.tearing(from: from, width: 440, at: 0), from)
        let end = LAAParcelTape(size: CGSize(width: 440, height: 956), pull: Time.tearing(from: from, width: 440, at: Time.tear))
        XCTAssertGreaterThan(end.torn, 440)
        XCTAssertEqual(Time.hint(at: 0), .zero)
        XCTAssertEqual(Time.hint(at: Time.hintDelay + Time.hintLength + 0.1), .zero)
    }

    func testParcelArtworkIsInTheApp() {
        for item in LAAParcelSticker.all {
            switch item.art {
            case .landmark(let name): XCTAssertNotNil(UIImage(named: "LAAParcel-\(name)"), name)
            case .staff(let staff):
                let url = StaffAssetResolver.bundled.resolve(profile: "laa-" + staff.rawValue).avatar
                XCTAssertNotNil(url.flatMap(LAAStaffRiseArt.sticker), staff.rawValue)
            }
        }
        XCTAssertNotNil(UIImage(named: "LAAParcelKraft"))
    }

    func testOpeningIsRememberedAndFallsBackToParcel() throws {
        let suite = "laa.launch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LAALaunchStyleStore(defaults: defaults)
        XCTAssertEqual(store.style, .parcel)
        store.select(.off)
        XCTAssertEqual(LAALaunchStyleStore(defaults: defaults).style, .off, "Off round-trips")
        store.select(.rise)
        XCTAssertEqual(LAALaunchStyleStore(defaults: defaults).style, .rise)
        store.select(.parcel)
        XCTAssertEqual(LAALaunchStyleStore(defaults: defaults).style, .parcel)
        defaults.set("gone", forKey: LAALaunchStyleStore.defaultsKey)
        XCTAssertEqual(LAALaunchStyleStore(defaults: defaults).style, .parcel, "unknown stored value falls back to the parcel opening")
    }

    // MARK: Today and the player

    func testTodaySheetsMeetInTheMiddleFirst() {
        typealias Join = LAATodayLiquidJoin
        XCTAssertEqual(Join.height(0), Join.travel)
        XCTAssertEqual(Join.height(1), 0)
        let state = LAATodayLiquidJoinState()
        // A day with nothing to come has no ground to close and no length to spare.
        state.taken(left: 0)
        state.scrolled(to: 0)
        state.scrolled(to: 60)
        XCTAssertEqual(state.progress, 0)
        XCTAssertEqual(state.room, 0)
        state.opened(true)
        // Finding the first hour is not a finger: the sheets stay apart.
        state.scrolled(to: 0)
        state.scrolled(to: 900)
        XCTAssertEqual(state.progress, 0)
        XCTAssertEqual(state.room, 0)
        state.scrolled(to: -20)
        state.taken(left: 900)
        XCTAssertEqual(state.progress, 0)
        state.scrolled(to: -20 + Join.travel / 2)
        XCTAssertEqual(state.progress, 0.5, accuracy: 0.001)
        state.scrolled(to: 4_000)
        XCTAssertEqual(state.progress, 1)
        state.scrolled(to: -200)
        XCTAssertEqual(state.progress, 0)
        // The last event ends while the sheets are joined: nothing keeps pace with ground that is gone.
        state.scrolled(to: 4_000)
        state.opened(false)
        XCTAssertEqual(state.progress, 0)
        XCTAssertEqual(state.room, 0)
    }

    func testTodaySheetsCanMeetFromAnyHour() {
        typealias Join = LAATodayLiquidJoin
        let hours: CGFloat = 1_560, joinedView: CGFloat = 480
        for left in [0, 40, Join.travel, 700] as [CGFloat] {
            let state = LAATodayLiquidJoinState()
            state.opened(true)
            // Apart, the view of the hours is one travel shorter.
            let start = hours - (joinedView - Join.travel) - left
            state.scrolled(to: start)
            state.taken(left: left)
            for step in 0...8 {
                let progress = CGFloat(step) / 8
                let end = hours + state.room - (joinedView - Join.height(progress))
                XCTAssertGreaterThanOrEqual(end + 0.001, start + Join.travel * progress, "\(left) left, at \(progress)")
            }
            state.scrolled(to: start + Join.travel)
            XCTAssertEqual(state.progress, 1, accuracy: 0.001)
        }
    }

    func testSleevesTakeTheShortWayRound() {
        XCTAssertEqual(LAABGMSleeveRibbon.steps(from: 0, to: 1, count: 6), 1)
        XCTAssertEqual(LAABGMSleeveRibbon.steps(from: 0, to: 5, count: 6), -1)
        XCTAssertEqual(LAABGMSleeveRibbon.steps(from: 5, to: 0, count: 6), 1)
        XCTAssertEqual(LAABGMSleeveRibbon.index(slot: -1, count: 6), 5)
    }

    // MARK: Tab icons

    func testSelectedTabArtworkDrawsAtLeastThreeHues() throws {
        for tab in LAATab.destinations {
            let glyph = try XCTUnwrap(LAAFloraData.glyphs[tab.flora], "\(tab.rawValue) has no Floralia glyph")
            XCTAssertGreaterThanOrEqual(try hues(LAAFloraArtwork(glyph, size: 24, selected: true, progress: 1)), 3,
                                        "\(tab.flora) selected artwork must draw at least 3 distinct hues")
        }
    }

    /// The strip waits for the lens to near the tab, then settles inside the 0.9 s UI-test capture window:
    /// positive wait for adjacent and distant hops, instant under Reduce Motion.
    func testTabIconLensArrivalWaitAndSettleFitWithinObservationWindow() {
        let hops = [(from: 0, to: 1), (from: 2, to: 0)]
        for tab in LAATab.destinations {
            let glyph = try? XCTUnwrap(LAAFloraData.glyphs[tab.flora], "\(tab.rawValue) has no Floralia glyph")
            guard let glyph else { XCTFail("\(tab.rawValue) has no Floralia glyph"); continue }
            for hop in hops {
                let delay = LAAGlassTabBarLayout.lensArrivalDelay(from: hop.from, to: hop.to, reduceMotion: false)
                XCTAssertGreaterThan(delay, 0, "\(tab) hop \(hop.from)->\(hop.to)")
                XCTAssertEqual(LAAGlassTabBarLayout.lensArrivalDelay(from: hop.from, to: hop.to, reduceMotion: true), 0,
                               "\(tab) Reduce Motion lights at once")
                // The Floralia glyph plays on the selection change itself, not after the lens arrives, so its own
                // settle is what has to finish inside the 0.9 s UI-test capture window.
                XCTAssertLessThan(glyph.duration, 0.85,
                                  "\(tab) hop \(hop.from)->\(hop.to) settles inside the 0.9 s capture")
            }
        }
    }

    // MARK: Action icons

    func testActionSpecFloraliaGlyphsMatchTheirMeaning() {
        for kind in [LAAMotionActionKind.call, .search, .new, .refresh, .filter, .settings] {
            let flora = LAAMotionActionSpec(kind: kind).flora
            XCTAssertEqual(flora, kind.rawValue)
            XCTAssertNotNil(flora.flatMap { LAAFloraData.glyphs[$0] }, "\(kind.rawValue) has no Floralia glyph")
        }
        XCTAssertEqual(LAAMotionActionSpec(kind: .favorite, selected: true).flora, "favorite")
        XCTAssertEqual(LAAMotionActionSpec(kind: .favorite, selected: false).flora, "favorite-off")
        XCTAssertNotNil(LAAFloraData.glyphs["favorite"])
        XCTAssertNotNil(LAAFloraData.glyphs["favorite-off"])
        XCTAssertEqual(LAAMotionActionSpec(kind: .lock, open: false).flora, "lock")
        XCTAssertEqual(LAAMotionActionSpec(kind: .lock, open: true).flora, "lock-open")
        XCTAssertNotNil(LAAFloraData.glyphs["lock"])
        XCTAssertNotNil(LAAFloraData.glyphs["lock-open"])
        for kind in [LAAMotionActionKind.close, .fast, .share, .back, .next, .send] {
            XCTAssertNil(LAAMotionActionSpec(kind: kind).flora, "\(kind.rawValue) is a sign and stays one colour")
        }
    }

    /// How many distinct hue bins (30° each) carry at least 4 opaque pixels.
    private func hues(_ view: some View) throws -> Int {
        // laa-design:allow hard-colour Neutral black foreground for counting the glyph's own hues.
        let renderer = ImageRenderer(content: view.foregroundStyle(.black))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var bins = [Int](repeating: 0, count: 12)
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 200 {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b), chroma = high - low
            guard chroma > 0.08 else { continue }
            var hue: Double
            if high == r { hue = ((g - b) / chroma).truncatingRemainder(dividingBy: 6) }
            else if high == g { hue = (b - r) / chroma + 2 }
            else { hue = (r - g) / chroma + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
            bins[min(11, Int(hue * 12))] += 1
        }
        return bins.filter { $0 >= 4 }.count
    }
}
#endif
