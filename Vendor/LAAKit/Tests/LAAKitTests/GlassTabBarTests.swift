import SwiftUI
import Testing
#if canImport(AppKit)
import AppKit
#endif
@testable import LAAKit

struct GlassTabBarTests {
    /// Five tabs and the owner control fit the smallest iPhone width (375: SE, mini) without dropping below the
    /// 44 pt hit area, and stop growing at the token maximum on the 440 pt Pro Max.
    @Test func widthBudget() {
        for width in [375.0, 390, 402, 414, 440] {
            let margin = LAAGlassTabBarLayout.margin(forWidth: width)
            let (bar, item) = LAAGlassTabBarLayout.widths(count: 5, available: width - 2 * margin)
            #expect(bar <= width - 2 * margin)
            #expect(item >= LAAControl.IPhone.hitArea)
            #expect(item <= LAATabBarToken.itemMax)
        }
        let wide = LAAGlassTabBarLayout.widths(count: 5, available: 900)
        #expect(wide.item == LAATabBarToken.itemMax)
        #expect(wide.bar == LAATabBarToken.gap + LAATabBarToken.appCapsule + 2 * LAATabBarToken.inset + 5 * LAATabBarToken.itemMax)
    }

    @Test func compactMarginBelow390() {
        #expect(LAAGlassTabBarLayout.margin(forWidth: 375) == LAATabBarToken.marginCompact)
        #expect(LAAGlassTabBarLayout.margin(forWidth: 440) == LAATabBarToken.margin)
    }

    /// The bar floats 12 pt into the home-indicator area like the system bar, and never sits on the edge.
    @Test func bottomPlacement() {
        #expect(LAAGlassTabBarLayout.bottomPadding(safeBottom: 34) == 22)
        #expect(LAAGlassTabBarLayout.bottomPadding(safeBottom: 0) == LAATabBarToken.bottomMin)
        #expect(LAAGlassTabBarLayout.contentClearance == LAATabBarToken.height + LAATabBarToken.bottomFromSafeArea + 8)
        // Content ends 8 pt above the bar's top on both kinds of screen (iPhone SE: 667 − 12 − 56 − 8).
        for safeBottom in [0.0, 21, 34] {
            let barTop = LAATabBarToken.height + LAAGlassTabBarLayout.bottomPadding(safeBottom: safeBottom)
            #expect(LAAGlassTabBarLayout.contentClearance(safeBottom: safeBottom) + safeBottom == barTop + 8)
        }
        #expect(LAAGlassTabBarLayout.contentClearance(safeBottom: 0) == 76)
    }

    /// The right capsule is the owner's picture, never the app icon (D-21): the deprecated icon entry points
    /// are accepted but draw the profile (the initial when the app passes none).
    @available(*, deprecated)
    @Test func identityShowsProfileNotAppIcon() {
        let plain = LAAAppIdentity.main(name: "Hortensia")
        #expect(plain.profile == nil)
        #expect(plain.name == "Hortensia")
        let legacy = LAAAppIdentity.main(name: "Triteleia", icon: Image(systemName: "app"))
        #expect(legacy.profile == nil)
        let made = LAAAppIdentity(name: "Console", version: "1", icon: Image(systemName: "app"))
        #expect(made.profile == nil)
        #expect(LAAAppIdentity.ownerName == "LAA")
    }

    /// A finger anywhere over a slot picks that slot; past either end it stays on the end tab.
    @Test(arguments: [2, 3, 5]) func slideIndexAcrossTabs(count: Int) {
        let item = 64.0, inset = LAATabBarToken.inset
        for index in 0..<count {
            let left = inset + Double(index) * item
            #expect(LAAGlassTabBarLayout.tabIndex(atX: left + 0.5, count: count, itemWidth: item) == index)
            #expect(LAAGlassTabBarLayout.tabIndex(atX: left + item / 2, count: count, itemWidth: item) == index)
            #expect(LAAGlassTabBarLayout.tabIndex(atX: left + item - 0.5, count: count, itemWidth: item) == index)
        }
        // Boundaries belong to the slot that starts there.
        #expect(LAAGlassTabBarLayout.tabIndex(atX: inset + item, count: count, itemWidth: item) == 1)
        // Edges and beyond clamp.
        #expect(LAAGlassTabBarLayout.tabIndex(atX: 0, count: count, itemWidth: item) == 0)
        #expect(LAAGlassTabBarLayout.tabIndex(atX: -200, count: count, itemWidth: item) == 0)
        #expect(LAAGlassTabBarLayout.tabIndex(atX: 2 * inset + Double(count) * item, count: count, itemWidth: item) == count - 1)
        #expect(LAAGlassTabBarLayout.tabIndex(atX: 5_000, count: count, itemWidth: item) == count - 1)
        #expect(LAAGlassTabBarLayout.tabIndex(atX: .nan, count: count, itemWidth: item) == 0)
    }

    @Test func slideIndexDegenerate() {
        #expect(LAAGlassTabBarLayout.tabIndex(atX: 100, count: 0, itemWidth: 64) == 0)
        #expect(LAAGlassTabBarLayout.tabIndex(atX: 100, count: 3, itemWidth: 0) == 0)
    }

    /// The lens follows the finger exactly between the end tabs' centres, then gives a little (never more
    /// than a quarter slot) and grows stiffer the further the finger goes.
    @Test(arguments: [2, 3, 5]) func lensFollowsFingerWithRubberBand(count: Int) {
        let item = 64.0
        let low = LAAGlassTabBarLayout.centerX(ofIndex: 0, itemWidth: item)
        let high = LAAGlassTabBarLayout.centerX(ofIndex: count - 1, itemWidth: item)
        #expect(low == LAATabBarToken.inset + item / 2)
        #expect(high == LAATabBarToken.inset + (Double(count) - 0.5) * item)
        for x in stride(from: low, through: high, by: 7) {
            #expect(LAAGlassTabBarLayout.clampedCenterX(x, count: count, itemWidth: item) == x)
        }
        let limit = item * LAAGlassTabBarLayout.edgeGiveFraction
        var previous = high
        for over in [1.0, 10, 40, 200, 10_000] {
            let right = LAAGlassTabBarLayout.clampedCenterX(high + over, count: count, itemWidth: item)
            #expect(right > previous)
            #expect(right < high + limit)
            #expect(right - high < over) // it lags the finger
            previous = right
            let left = LAAGlassTabBarLayout.clampedCenterX(low - over, count: count, itemWidth: item)
            #expect(left < low && left > low - limit)
        }
        #expect(LAAGlassTabBarLayout.clampedCenterX(.infinity, count: count, itemWidth: item) == low)
    }

    @MainActor @Test(arguments: [40.0, 48.0, 56.0, 64.0]) func lensProportions(item: Double) {
        let bar = LAATabBarToken.height
        let rest = LAATabLens(item: item, center: 90, lift: 0, stretch: 0.1)
        #expect(Double(rest.size.width) == item)
        #expect(Double(rest.size.height) == bar - 2 * LAATabBarToken.inset)
        let lifted = LAATabLens(item: item, center: 90, lift: 1, stretch: 0)
        #expect(Double(lifted.size.height) == bar + 2 * LAATabBarToken.inset)
        #expect(lifted.size.width >= lifted.size.height)
        let fast = LAATabLens(item: item, center: 90, lift: 1, stretch: 0.1)
        #expect(fast.size.height > bar)
        #expect(fast.size.width > item)
        #expect(LAAGlassTabBarLayout.trackSpace == "laa.tabbar.track")
    }

    @Test func axisLocksUntilLiftAndRejectsAccidentalTabChanges() {
        var pull = LAATabBarPull()
        pull.update(CGSize(width: 3, height: -4), opening: true)
        #expect(pull.axis == .pending)
        pull.update(CGSize(width: 2, height: -15), opening: true)
        #expect(pull.axis == .vertical)
        #expect(!pull.commits(projectedDistance: 120))
        pull.update(CGSize(width: 60, height: -32), opening: true)
        #expect(pull.axis == .vertical)
        #expect(pull.commits(projectedDistance: 64))
        #expect(!pull.commits(projectedDistance: 8))
        pull.update(CGSize(width: 60, height: 5), opening: true)
        #expect(pull.axis == .vertical)
        #expect(pull.progress(reduceMotion: false) == 0)
        #expect(!pull.commits(projectedDistance: 50))

        var scrub = LAATabBarPull()
        scrub.update(CGSize(width: -12, height: -3), opening: true)
        scrub.update(CGSize(width: -20, height: -100), opening: true)
        #expect(scrub.axis == .horizontal)
        #expect(!scrub.commits(projectedDistance: 150))
        #expect(scrub.progress(reduceMotion: false) == 0)
        #expect(scrub.stretch(velocity: 500, item: 60, reduceMotion: false) == 0.05)
        #expect(scrub.stretch(velocity: -5_000, item: 60, reduceMotion: false) == 0.1)
        #expect(scrub.stretch(velocity: 500, item: 60, reduceMotion: true) == 0)
        #expect(scrub.stretch(velocity: .nan, item: 60, reduceMotion: false) == 0)
        #expect(pull.stretch(velocity: 500, item: 60, reduceMotion: false) == 0)
    }

    @Test(arguments: [true, false]) func pullAndDismissAreSymmetricAndMotionIsOptional(opening: Bool) {
        var pull = LAATabBarPull()
        let sign: CGFloat = opening ? -1 : 1
        pull.update(CGSize(width: 0, height: -sign * 50), opening: opening)
        #expect(!pull.commits(projectedDistance: 100))
        var previous = 0.0
        for distance in [22.0, 44, 56, 120, 1_000] {
            pull.update(CGSize(width: 0, height: sign * distance), opening: opening)
            let progress = pull.progress(reduceMotion: false)
            #expect(progress > previous && progress < 1)
            #expect(pull.progress(reduceMotion: true) == 0)
            #expect(pull.commits(projectedDistance: distance) == (distance >= 44))
            previous = progress
        }
    }

    /// The right capsule, the card header and the sidebar entry show the owner (D-30), never the app's name.
    @MainActor @Test func identityShowsOwnerNeverAppName() throws {
        let store = LAAOwnerProfileStore(appGroup: nil, directory: OwnerProfileStoreTests.temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        for appName in ["Triteleia", "Console", "Hortensia"] {
            let app = LAAAppIdentity(name: appName, version: "1.0", profile: nil)
            #expect(app.displayedOwnerName(store: store) == "LAA")
            #expect(app.displayedInitial(store: store) == "L")
            #expect(app.displayedProfile(store: store) == nil)
            #expect(app.settingsAccessibilityLabel(store: store) == "LAA, Settings")
            #expect(!app.settingsAccessibilityLabel(store: store).contains(appName))
        }
        store.saveDisplayName("  saya  ")
        let app = LAAAppIdentity.main(name: "Triteleia")
        #expect(app.displayedOwnerName(store: store) == "saya")
        #expect(app.displayedInitial(store: store) == "S")
        // `.owner(store:)` reads the store live, not a snapshot.
        let live = LAAAppIdentity.owner(store: store, version: "2.0")
        #expect(live.version == "2.0")
        #expect(live.displayedOwnerName() == "saya")
        store.saveDisplayName("Monet")
        #expect(live.displayedOwnerName() == "Monet")
        // The store's picture is drawn when the host passes none; an explicit one wins.
        try store.saveAvatar(imageData: OwnerProfileStoreTests.jpeg(width: 40, height: 30))
        #expect(live.displayedProfile() != nil)
        let explicit = LAAAppIdentity(name: "Hortensia", version: "", profile: Image(systemName: "person"),
                                      ownerName: "Owner", ownerStore: store)
        #expect(explicit.displayedOwnerName() == "Owner")
        #expect(explicit.displayedInitial() == "O")
        #expect(explicit.displayedProfile() != nil)
        // A blank explicit name falls back to the store.
        let blank = LAAAppIdentity(name: "Console", version: "", profile: nil, ownerName: "  ", ownerStore: store)
        #expect(blank.displayedOwnerName() == "Monet")
    }

    @Test func customGlyphsUseTheirOwnRegularAndSelectedArtwork() {
        let doc = Image("Brain")
        let docSelected = Image("BrainFilled")
        let chat = Image("Monet")
        let chatSelected = Image("MonetFilled")
        let tabs = [
            LAAGlassTab("doc", title: "Doc", image: doc, selectedImage: docSelected),
            LAAGlassTab("chat", title: "Chat", image: chat, selectedImage: chatSelected),
        ]
        #expect(tabs.allSatisfy { $0.icon == nil })
        #expect(tabs.map { $0.artwork(selected: false) } == [doc, chat])
        #expect(tabs.map { $0.artwork(selected: true) } == [docSelected, chatSelected])

        let settings = LAAGlassTab("settings", title: "Settings", icon: .settings)
        #expect(settings.icon == .settings)
        #expect(settings.artwork(selected: false) == nil)
        #expect(settings.artwork(selected: true) == nil)
    }

    /// `selectedAccent` is opt-in: nil unless the host passes it, and it never replaces the artwork itself.
    @Test func selectedAccentIsOptIn() {
        let ink = Image("Ink"), filled = Image("InkFilled"), part = Image("Part")
        #expect(LAAGlassTab("a", title: "A", icon: .chat).selectedAccent == nil)
        #expect(LAAGlassTab("a", title: "A", image: ink, selectedImage: filled).selectedAccent == nil)
        let tab = LAAGlassTab("a", title: "A", image: ink, selectedImage: filled, selectedAccent: part, badge: 2)
        #expect(tab.selectedAccent == part)
        #expect(tab.artwork(selected: false) == ink)
        #expect(tab.artwork(selected: true) == filled)
        #expect(tab.badge == 2)
    }

    /// The destination tab waits for the lens: instant under Reduce Motion or without a selection change,
    /// 0.18 s for an adjacent hop and 0.22 s for two or more hops.
    @Test func lensArrivalDelayMatchesHopDistance() {
        #expect(LAAGlassTabBarLayout.lensArrivalDelay(from: 0, to: 1, reduceMotion: true) == 0)
        #expect(LAAGlassTabBarLayout.lensArrivalDelay(from: 2, to: 0, reduceMotion: true) == 0)
        #expect(LAAGlassTabBarLayout.lensArrivalDelay(from: 1, to: 1, reduceMotion: false) == 0)
        #expect(LAAGlassTabBarLayout.lensArrivalDelay(from: 1, to: 1, reduceMotion: true) == 0)
        #expect(LAAGlassTabBarLayout.lensArrivalDelay(from: 0, to: 1, reduceMotion: false) == 0.18)
        #expect(LAAGlassTabBarLayout.lensArrivalDelay(from: 3, to: 2, reduceMotion: false) == 0.18)
        #expect(LAAGlassTabBarLayout.lensArrivalDelay(from: 2, to: 0, reduceMotion: false) == 0.22)
        #expect(LAAGlassTabBarLayout.lensArrivalDelay(from: 0, to: 4, reduceMotion: false) == 0.22)
    }

    /// A horizontal scrub that already moved the lens shortens the wait by the elapsed time, never below zero,
    /// and bad elapsed values (negative, NaN, infinite) cannot extend or corrupt it.
    @Test func remainingLensArrivalDelayClampsAndHandlesBadElapsed() {
        let base = LAAGlassTabBarLayout.lensArrivalDelay(from: 0, to: 1, reduceMotion: false)
        #expect(base == 0.18)
        #expect(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 1, elapsed: 0, reduceMotion: false) == base)
        #expect(abs(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 1, elapsed: 0.05, reduceMotion: false) - (base - 0.05)) < 1e-9)
        #expect(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 1, elapsed: 0.5, reduceMotion: false) == 0)
        #expect(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 1, elapsed: 5, reduceMotion: false) == 0)
        #expect(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 1, elapsed: -1, reduceMotion: false) == base)
        #expect(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 1, elapsed: .nan, reduceMotion: false) == base)
        #expect(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 1, elapsed: .infinity, reduceMotion: false) == base)
        #expect(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 1, elapsed: 0.1, reduceMotion: true) == 0)
        #expect(abs(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 0, to: 4, elapsed: 0.05, reduceMotion: false) - 0.17) < 1e-9)
        #expect(LAAGlassTabBarLayout.remainingLensArrivalDelay(from: 1, to: 1, elapsed: 0.05, reduceMotion: false) == 0)
    }

    /// The lens counts as arrived only once its live animated center is within 12% of a slot width of the target;
    /// degenerate geometry stays safe (true) so a tab can never stick neutral.
    @Test func lensHasReachedRequiresGeometricProximity() {
        #expect(!LAAGlassTabBarLayout.lensHasReached(center: 36, target: 100, itemWidth: 64))
        #expect(!LAAGlassTabBarLayout.lensHasReached(center: 80, target: 100, itemWidth: 64))
        #expect(!LAAGlassTabBarLayout.lensHasReached(center: 92.0, target: 100, itemWidth: 64))
        #expect(LAAGlassTabBarLayout.lensHasReached(center: 92.5, target: 100, itemWidth: 64))
        #expect(LAAGlassTabBarLayout.lensHasReached(center: 100, target: 100, itemWidth: 64))
        #expect(LAAGlassTabBarLayout.lensHasReached(center: 103, target: 100, itemWidth: 64))
        #expect(LAAGlassTabBarLayout.lensHasReached(center: 50, target: 100, itemWidth: 0))
        #expect(LAAGlassTabBarLayout.lensHasReached(center: 50, target: 100, itemWidth: -64))
        #expect(LAAGlassTabBarLayout.lensHasReached(center: .nan, target: 100, itemWidth: 64))
        #expect(LAAGlassTabBarLayout.lensHasReached(center: 100, target: .infinity, itemWidth: 64))
        #expect(LAAGlassTabBarLayout.lensHasReached(center: .infinity, target: 100, itemWidth: 64))
    }

    /// The arrival tracker never accepts the pre-animation target snapshot: a new serial must first be observed
    /// away from its target before a reached frame can complete arrival. Mid-flight frames stay unlit and the
    /// 12% tolerance still decides the arrival frame.
    @Test func arrivalTrackerBlocksPreAnimationTargetSnapshot() {
        var tracker = LAAGlassTabBarArrivalTracker()
        #expect(tracker.armedSerial == 0)
        #expect(!tracker.sawAwayFromTarget)
        // Frame 0: selection changed, body evaluated with the final target center before interpolation starts.
        var arrived = tracker.observe(serial: 1, center: 100, target: 100, itemWidth: 64)
        #expect(!arrived)
        #expect(tracker.armedSerial == 1)
        #expect(!tracker.sawAwayFromTarget)
        // Departure frame: the lens is still at the previous tab.
        arrived = tracker.observe(serial: 1, center: 36, target: 100, itemWidth: 64)
        #expect(!arrived)
        #expect(tracker.sawAwayFromTarget)
        // Mid-flight frames stay unlit.
        arrived = tracker.observe(serial: 1, center: 60, target: 100, itemWidth: 64)
        #expect(!arrived)
        arrived = tracker.observe(serial: 1, center: 80, target: 100, itemWidth: 64)
        #expect(!arrived)
        arrived = tracker.observe(serial: 1, center: 92.0, target: 100, itemWidth: 64)
        #expect(!arrived)
        // Arrival within the 12% tolerance lights the tab.
        arrived = tracker.observe(serial: 1, center: 92.5, target: 100, itemWidth: 64)
        #expect(arrived)
        arrived = tracker.observe(serial: 1, center: 100, target: 100, itemWidth: 64)
        #expect(arrived)
    }

    /// Serial 0 (no pending arrival) never fires, and a rapid double-tap mid-flight resets the tracker so the
    /// new serial's frame-0 target snapshot is blocked until the lens is observed away from the new target.
    @Test func arrivalTrackerIgnoresZeroSerialAndResetsOnRapidRetarget() {
        var tracker = LAAGlassTabBarArrivalTracker()
        var arrived = tracker.observe(serial: 0, reached: true)
        #expect(!arrived)
        arrived = tracker.observe(serial: -1, reached: true)
        #expect(!arrived)
        #expect(tracker.armedSerial == 0)
        #expect(!tracker.sawAwayFromTarget)
        // Serial 1: away, then reached.
        arrived = tracker.observe(serial: 1, reached: false)
        #expect(!arrived)
        arrived = tracker.observe(serial: 1, reached: true)
        #expect(arrived)
        // Rapid double-tap mid-flight: serial 2 arms fresh and blocks a frame-0 target snapshot.
        arrived = tracker.observe(serial: 2, reached: true)
        #expect(!arrived)
        #expect(tracker.armedSerial == 2)
        #expect(!tracker.sawAwayFromTarget)
        // Still blocked until the lens is observed away from the new target.
        arrived = tracker.observe(serial: 2, reached: true)
        #expect(!arrived)
        arrived = tracker.observe(serial: 2, reached: false)
        #expect(!arrived)
        #expect(tracker.sawAwayFromTarget)
        arrived = tracker.observe(serial: 2, reached: true)
        #expect(arrived)
        // The fallback safety net stays long enough for a mount stall plus the spring travel.
        #expect(LAAGlassTabBarLayout.lensArrivalFallbackDelay == 1.20)
    }

    /// The accent is drawn in `second` over the selected tab only, and a bar without one draws no `second`.
    /// Ink fills the left part of each glyph, the accent the right part. This is a still: the rule that two
    /// frames of a glyph never cross-fade is a transaction and is judged on a recording.
    #if canImport(AppKit)
    @MainActor @Test(arguments: [true, false]) func selectedAccentIsDrawnOnlyOnTheSelectedTab(dark: Bool) throws {
        let scale = 2.0, pad = 16.0, available = 300.0, size = LAATabBarToken.icon
        let palette = LAAPalette(theme: LAAThemeSets.set(id: nil), dark: dark)

        func square(x: CGFloat) throws -> Image {
            let context = try #require(CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: x, y: 16, width: 40, height: 64))
            return Image(decorative: try #require(context.makeImage()), scale: 1)
        }
        let ink = try square(x: 4), part = try square(x: 52)

        func bitmap<V: View>(_ view: V) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: view)
            renderer.scale = scale
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }
        func rgb(_ rep: NSBitmapImageRep, _ x: Double, _ y: Double) throws -> [Double] {
            let color = try #require(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
            return [color.redComponent, color.greenComponent, color.blueComponent].map(Double.init)
        }
        func distance(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { abs($0 - $1) }.max() ?? 1 }

        /// Colours at the ink and at the accent place of both tabs; the first tab is selected.
        func glyphs(accent: Image?) throws -> [(ink: [Double], part: [Double])] {
            let tabs = ["a", "b"].map {
                LAAGlassTab($0, title: $0, image: ink, selectedImage: ink, selectedAccent: accent)
            }
            let rep = try bitmap(LAAGlassTabBar(tabs: tabs, selection: .constant("a"), isExpanded: .constant(false),
                                                app: LAAAppIdentity(name: "Kit", version: "", profile: nil, ownerName: "LAA"),
                                                available: available) { EmptyView() }
                .padding(pad)
                .background(palette.bg)
                .environment(\.laaPalette, palette)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.laaForceReduceTransparency, true)
                .environment(\.laaForceReduceMotion, true))
            let item = LAAGlassTabBarLayout.widths(count: 2, available: available).item
            let y = pad + LAATabBarToken.height / 2
            return try [0, 1].map { index in
                let x = pad + LAAGlassTabBarLayout.centerX(ofIndex: index, itemWidth: item)
                return (try rgb(rep, x - size / 4, y), try rgb(rep, x + size / 4, y))
            }
        }

        let swatches = try bitmap(HStack(spacing: 0) {
            palette.accent.frame(width: 10, height: 10)
            palette.second.frame(width: 10, height: 10)
        })
        let accentColor = try rgb(swatches, 5, 5), secondColor = try rgb(swatches, 15, 5)
        // Far enough apart that the tolerance below cannot take one for the other.
        let tolerance = 0.06
        #expect(distance(accentColor, secondColor) > 3 * tolerance)

        let with = try glyphs(accent: part)
        #expect(distance(with[0].ink, accentColor) < tolerance, "\(with[0].ink) \(accentColor)")
        #expect(distance(with[0].part, secondColor) < tolerance, "\(with[0].part) \(secondColor)")
        #expect(distance(with[1].part, secondColor) > tolerance)

        let without = try glyphs(accent: nil)
        #expect(distance(without[0].ink, accentColor) < tolerance)
        #expect(distance(without[0].part, secondColor) > tolerance)
        #expect(distance(without[1].part, with[1].part) < 0.01)
    }
    #endif

    /// The owner circle and the Close circle are the bar's own sizes (tokens `tabBar.iphone.appIcon` 56 / 36,
    /// the bar's height, the tab icon 24), not the generic icon button's 36 / 20 (Kit 0.5.0 drew those).
    @Test(arguments: [LAAPlatform.iphone, .mac])
    func roundControlsUseTheTabBarTokens(platform: LAAPlatform) {
        #expect(LAATabBarToken.appCapsule == 56)
        #expect(LAATabBarToken.appImage == 36)
        #expect(LAATabBarToken.appCapsule == LAATabBarToken.height)
        #expect(LAATabBarToken.icon == 24)
        #expect(LAATabBarToken.appImage < LAATabBarToken.appCapsule)
        #expect(LAATabBarToken.icon < LAATabBarToken.height)
        // The circle is its own hit frame on both platforms: never smaller than the platform's hit area.
        #expect(platform.controlHitArea <= LAATabBarToken.appCapsule)
        #expect(platform.controlHitArea <= LAATabBarToken.height)
    }

    /// The count is anchored by its leading edge, 2 pt inside the icon's trailing edge: "99+" (three 12 pt
    /// semibold glyphs, at most 8 pt each) stays clear of the next tab's glyph at the narrowest tab width.
    @Test func badgeGrowsAwayFromTheIcon() {
        #expect(LAAGlassTabBarLayout.badgeLeadingInset == 2)
        let margin = LAAGlassTabBarLayout.margin(forWidth: 375)
        let item = LAAGlassTabBarLayout.widths(count: 5, available: 375 - 2 * margin).item
        let gapToNextIcon = item - LAATabBarToken.icon
        #expect(3 * 8 - LAAGlassTabBarLayout.badgeLeadingInset < gapToNextIcon)
    }

    /// The compact badge (18 pt pill + 3 pt separation ring = 21 pt) clears the top edge of the 56 pt glass
    /// capsule while sitting above the icon's vertical center.
    @Test func badgeFitsInsideTabCapsuleWithoutClipping() {
        #expect(LAAGlassTabBarLayout.badgeTopOverlap == 7)
        let slotHeight = LAATabBarToken.height - 2 * LAATabBarToken.inset
        let iconTop = LAATabBarToken.inset + (slotHeight - LAATabBarToken.icon) / 2
        let badgeHeight = 18.0 + 3.0
        let badgeBottom = iconTop + LAAGlassTabBarLayout.badgeTopOverlap
        let badgeTop = badgeBottom - badgeHeight
        #expect(badgeTop >= 0)
        #expect(badgeBottom < iconTop + LAATabBarToken.icon)
    }

    /// The bar hides for a real software keyboard only: a hardware keyboard's assistant bar, an off-screen
    /// frame and an empty frame do not count.
    @Test func keyboardCountsOnlyWhenItCoversTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 393, height: 852)
        #expect(LAAKeyboardState.covers(endFrame: CGRect(x: 0, y: 552, width: 393, height: 300), screen: screen))
        #expect(!LAAKeyboardState.covers(endFrame: CGRect(x: 0, y: 792, width: 393, height: 60), screen: screen))
        // A full-height keyboard frame parked below the screen with only its assistant bar showing.
        #expect(!LAAKeyboardState.covers(endFrame: CGRect(x: 0, y: 783, width: 393, height: 336), screen: screen))
        #expect(!LAAKeyboardState.covers(endFrame: CGRect(x: 0, y: 852, width: 393, height: 300), screen: screen))
        #expect(!LAAKeyboardState.covers(endFrame: .zero, screen: screen))
        #expect(LAAKeyboardState.minimumHeight == 120)
    }

    /// Regression (owner 2026-11-28, tab icons glitching on selection): each icon keeps one pairing identity
    /// whatever is selected, the identities differ per tab, and the Close circle pairs with the selected tab.
    @Test func tabIconIdentityDoesNotFollowTheSelection() {
        let tabs = ["chart", "today", "chains"]
        for tab in tabs {
            let ids = tabs.map { LAAGlassTabBarLayout.iconMorphID(tab: tab, selection: $0) }
            #expect(ids.allSatisfy { $0 != nil })
            #expect(Set(ids.compactMap { $0 }).count == 1)
        }
        let perTab = tabs.map { LAAGlassTabBarLayout.iconMorphID(tab: $0, selection: "chart") }
        #expect(Set(perTab.compactMap { $0 }).count == tabs.count)
        for selected in tabs {
            #expect(LAAGlassTabBarLayout.iconMorphID(tab: selected, selection: selected)
                    == LAAGlassTabBarLayout.iconMorphID(tab: selected, selection: "chart"))
        }
    }

    @Test func atMostFiveTabs() {
        #expect(LAATabBarToken.maxTabs == 5)
    }

    @Test func canonicalThemeRowSwatchBudgetFitsCompactCardAndPopover() {
        let totalSwatchWidth = Double(LAAThemeSets.all.count) * LAASettingsCardThemeRow.swatchHitWidth
        #expect(LAAThemeSets.all.count == 5)
        #expect(LAASettingsCardThemeRow.swatchHitWidth == LAAPlatform.current.controlHitArea)
        let cardInnerWidth = 320.0 - 2 * LAATabBarToken.Card.padding
        #expect(totalSwatchWidth <= cardInnerWidth)
        #if os(iOS) && !targetEnvironment(macCatalyst)
        #expect(totalSwatchWidth >= 220)
        #elseif os(macOS) || targetEnvironment(macCatalyst)
        #expect(cardInnerWidth - totalSwatchWidth >= 140)
        #endif
    }

    @MainActor @Test func canonicalThemeRowBindsThemeStoreAndNormalizesIDs() {
        let suite = "laa.kit.themerow.\(UUID().uuidString)"
        let store = LAAThemeStore(appGroup: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        store.select("ayame")
        var picked: String?
        let row = LAASettingsCardThemeRow(store: store) { id in
            picked = id
            store.select(id)
        }
        #expect(picked == nil)
        _ = row.body
        store.select("laa")
        #expect(store.themeID == LAAThemeSets.defaultID)
    }

    #if canImport(AppKit)
    @MainActor @Test func canonicalSettingsCardRendersNonEmptyLightAndDark() throws {
        let suite = "laa.kit.cardrender.\(UUID().uuidString)"
        let store = LAAThemeStore(appGroup: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        func render<V: View>(_ view: V, dark: Bool) throws -> Data {
            let palette = LAAPalette(theme: store.theme, dark: dark)
            let wrapped = VStack(alignment: .leading, spacing: 0) {
                view
            }
            .padding(LAATabBarToken.Card.padding)
            .frame(width: 320)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                    .strokeBorder(palette.rule, lineWidth: LAAStroke.rule)
            }
            .padding(16)
            .background(palette.bg)
            .environment(\.laaPalette, palette)
            .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: wrapped)
            renderer.scale = 2
            let cg = try #require(renderer.cgImage)
            let rep = NSBitmapImageRep(cgImage: cg)
            return try #require(rep.representation(using: .png, properties: [:]))
        }

        let beforeData = try render(
            VStack(alignment: .leading, spacing: 0) {
                LAASettingsCardRow("Mode", icon: .appearance) {
                    LAASettingsCardChoice("Mode", selection: .constant("system"), options: [
                        .init("system", "Auto"), .init("light", "Light"), .init("dark", "Dark"),
                    ])
                }
                LAASettingsCardDivider()
                LAASettingsCardEntry(action: {})
            },
            dark: false
        )
        let afterLight = try render(
            VStack(alignment: .leading, spacing: 0) {
                LAASettingsCardModeRow(selection: .constant("system"), system: "system", light: "light", dark: "dark")
                LAASettingsCardDivider()
                LAASettingsCardThemeRow(store: store)
                LAASettingsCardDivider()
                LAASettingsCardEntry(action: {})
            },
            dark: false
        )
        let afterDark = try render(
            VStack(alignment: .leading, spacing: 0) {
                LAASettingsCardModeRow(selection: .constant("dark"), system: "system", light: "light", dark: "dark")
                LAASettingsCardDivider()
                LAASettingsCardThemeRow(store: store)
                LAASettingsCardDivider()
                LAASettingsCardEntry(action: {})
            },
            dark: true
        )
        #expect(beforeData.count > 2_000)
        #expect(afterLight.count > 2_000)
        #expect(afterDark.count > 2_000)
        if let dir = ProcessInfo.processInfo.environment["LAA_KIT_SHOTS_OUT"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try beforeData.write(to: url.appendingPathComponent("before-settings-card-light.png"))
            try afterLight.write(to: url.appendingPathComponent("after-settings-card-light.png"))
            try afterDark.write(to: url.appendingPathComponent("after-settings-card-dark.png"))
        }
    }

    /// Regression (iPhone 16 Pro Max 440 pt real-device build 2612102035): `LAAGlassTabBar` must keep the
    /// Work tab badge anchored to the icon's top-right corner instead of dropping it over the icon center
    /// (SwiftUI drops alignment guides wrapped in an `if count > 0` Optional inside `.overlay(alignment:)`).
    @MainActor @Test func tabBarBadgeSitsClearOfIconCenter() throws {
        let phoneWidth = 440.0
        let margin = LAAGlassTabBarLayout.margin(forWidth: phoneWidth)
        let available = phoneWidth - 2 * margin
        let widths = LAAGlassTabBarLayout.widths(count: 5, available: available)
        let padX = 16.0
        let padY = 16.0
        let scale = 2.0
        let palette = LAAPalette(theme: LAAThemeSets.set(id: nil), dark: true)

        func makeTabs(workBadge: Int) -> [LAAGlassTab<String>] {
            [
                LAAGlassTab("chat", title: "Chat", icon: .chat),
                LAAGlassTab("work", title: "Work", icon: .work, badge: workBadge),
                LAAGlassTab("plan", title: "Plan", icon: .calendar),
                LAAGlassTab("doc", title: "Doc", icon: .brain),
                LAAGlassTab("studio", title: "Astrantia", icon: .studio),
            ]
        }

        func renderBar(workBadge: Int, selected: String = "chat", dark: Bool = true) throws -> (CGImage, Data) {
            let p = LAAPalette(theme: LAAThemeSets.set(id: nil), dark: dark)
            let bar = LAAGlassTabBar(
                tabs: makeTabs(workBadge: workBadge),
                selection: .constant(selected),
                isExpanded: .constant(false),
                app: LAAAppIdentity(name: "Hortensia", version: "", profile: nil, ownerName: "LAA"),
                available: available
            ) {
                EmptyView()
            }
            .padding(.horizontal, padX)
            .padding(.vertical, padY)
            .background(p.bg)
            .environment(\.laaPalette, p)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.laaForceReduceTransparency, true)
            .environment(\.laaForceReduceMotion, true)

            let renderer = ImageRenderer(content: bar)
            renderer.scale = scale
            let cg = try #require(renderer.cgImage)
            let rep = NSBitmapImageRep(cgImage: cg)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            return (cg, png)
        }

        func rgbaBytes(_ cg: CGImage) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let ctx = try #require(CGContext(
                data: &bytes,
                width: cg.width,
                height: cg.height,
                bitsPerComponent: 8,
                bytesPerRow: cg.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return bytes
        }

        let (baseImage, _) = try renderBar(workBadge: 0)
        let (badgedImage, badgedDarkPNG) = try renderBar(workBadge: 3)
        let (_, selectedDarkPNG) = try renderBar(workBadge: 3, selected: "work", dark: true)
        let (_, badgedLightPNG) = try renderBar(workBadge: 3, selected: "chat", dark: false)

        if let dir = ProcessInfo.processInfo.environment["LAA_KIT_SHOTS_OUT"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try badgedDarkPNG.write(to: url.appendingPathComponent("tabbar-work-badge-dark.png"))
            try selectedDarkPNG.write(to: url.appendingPathComponent("tabbar-work-selected-dark.png"))
            try badgedLightPNG.write(to: url.appendingPathComponent("tabbar-work-badge-light.png"))
        }

        #expect(baseImage.width == badgedImage.width)
        #expect(baseImage.height == badgedImage.height)
        let baseBytes = try rgbaBytes(baseImage)
        let badgedBytes = try rgbaBytes(badgedImage)
        let w = badgedImage.width
        let h = badgedImage.height
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let dr = abs(Int(badgedBytes[i]) - Int(baseBytes[i]))
                let dg = abs(Int(badgedBytes[i + 1]) - Int(baseBytes[i + 1]))
                let db = abs(Int(badgedBytes[i + 2]) - Int(baseBytes[i + 2]))
                if dr + dg + db > 24 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        #expect(maxX > minX)
        #expect(maxY > minY)

        // Convert rendered pixel bounds back to points in the padded bar canvas.
        let badgeMinXPt = Double(minX) / scale
        let badgeMaxXPt = Double(maxX + 1) / scale
        let badgeMinYPt = Double(minY) / scale
        let badgeMaxYPt = Double(maxY + 1) / scale
        let badgeCenterXPt = (badgeMinXPt + badgeMaxXPt) / 2
        let badgeCenterYPt = (badgeMinYPt + badgeMaxYPt) / 2

        let iconCenterXPt = padX + LAAGlassTabBarLayout.centerX(ofIndex: 1, itemWidth: widths.item)
        let iconCenterYPt = padY + LAATabBarToken.height / 2
        let iconTrailingPt = iconCenterXPt + LAATabBarToken.icon / 2
        let iconTopPt = iconCenterYPt - LAATabBarToken.icon / 2

        // The badge must sit outward to the right of the icon's trailing edge and above the icon's center,
        // while staying inside the 56 pt glass capsule top edge.
        #expect(badgeCenterXPt > iconTrailingPt, "badge center X (\(badgeCenterXPt)) fell inside icon trailing edge (\(iconTrailingPt))")
        #expect(badgeMinXPt >= iconTrailingPt - LAAGlassTabBarLayout.badgeLeadingInset - 2.0)
        #expect(badgeCenterYPt < iconTopPt, "badge center Y (\(badgeCenterYPt)) fell below icon top edge (\(iconTopPt))")
        #expect(badgeMinYPt >= padY - 0.5, "badge top Y (\(badgeMinYPt)) clipped above capsule top (\(padY))")
        _ = palette
    }
    #endif

    @Test("Top-search opt-in keeps glass tab bar visible while keyboard is focused")
    func tabBarVisibilityDuringSearchKeyboardFocus() {
        #expect(LAAGlassTabBarLayout.isBarHidden(isHidden: false, keyboardVisible: true) == true)
        #expect(LAAGlassTabBarLayout.isBarHidden(
            isHidden: false, keyboardVisible: true, keepsVisibleDuringKeyboard: true
        ) == false)
        #expect(LAAGlassTabBarLayout.isBarHidden(
            isHidden: true, keyboardVisible: true, keepsVisibleDuringKeyboard: true
        ) == true)
        #expect(LAAGlassTabBarLayout.reservesClearance(
            visible: true, keyboardVisible: true, keepsVisibleDuringKeyboard: false
        ) == false)
        #expect(LAAGlassTabBarLayout.reservesClearance(
            visible: true, keyboardVisible: true, keepsVisibleDuringKeyboard: true
        ) == true)
    }

    @Test("Keyboard keep tokens reference-count across concurrent views and offscreen keyboard frames are ignored")
    @MainActor func keyboardKeepTokenLifecycleAndOffscreenFrames() {
        let state = LAAKeyboardState.shared
        let first = UUID()
        let second = UUID()
        defer {
            state.setKeepTabBarVisible(false, token: first)
            state.setKeepTabBarVisible(false, token: second)
        }
        #expect(!state.keepsTabBarVisible)
        state.setKeepTabBarVisible(true, token: first)
        state.setKeepTabBarVisible(true, token: second)
        #expect(state.keepsTabBarVisible)
        state.setKeepTabBarVisible(false, token: first)
        #expect(state.keepsTabBarVisible)
        state.setKeepTabBarVisible(false, token: second)
        #expect(!state.keepsTabBarVisible)

        let screen = CGRect(x: 0, y: 0, width: 440, height: 956)
        #expect(LAAKeyboardState.covers(endFrame: CGRect(x: 0, y: 600, width: 440, height: 356), screen: screen))
        #expect(!LAAKeyboardState.covers(endFrame: CGRect(x: 0, y: 956, width: 440, height: 356), screen: screen))
        #expect(!LAAKeyboardState.covers(endFrame: CGRect(x: 0, y: 880, width: 440, height: 76), screen: screen))
    }
}
