#if LAA_BUILD
import LAAKit
import LAATokens
import SwiftUI
import XCTest
import UIKit
@testable import Conduit

@MainActor
final class LAABackgroundAndGroupTests: XCTestCase {
    private var directory: URL!
    private let dashboard = UUID(uuidString: "C50C7E30-75D0-41A2-97AB-B7CCFE185932")!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func key(_ conversation: String = "one", profile: String = "laa-monet", surface: LAABackgroundKey.Surface = .chat,
                     dashboard: UUID? = nil) -> LAABackgroundKey {
        LAABackgroundKey(dashboard: dashboard ?? self.dashboard, profile: profile, conversation: conversation, surface: surface)
    }

    func testConversationGlassRespectsAccessibilityAndPhotoLight() {
        XCTAssertTrue(LAAChatReadingTone.usesGlass(.glass, reduced: false, increasedContrast: false))
        XCTAssertFalse(LAAChatReadingTone.usesGlass(.standard, reduced: false, increasedContrast: false))
        XCTAssertFalse(LAAChatReadingTone.usesGlass(.glass, reduced: true, increasedContrast: false))
        XCTAssertFalse(LAAChatReadingTone.usesGlass(.glass, reduced: false, increasedContrast: true))
    }

    /// The photos the owner may choose, by what each appearance reads worst
    /// against, and no photo at all.
    private func grounds(dark: Bool) -> [Double?] {
        let photos = [(1.0, 0.0), (1.0, 0.12), (0.9, 0.45), (1.0, 0.8), (0.3, 0.02)].map { brightest, darkest in
            LAABackground(kind: .photo, brightestComponent: brightest, darkestRegion: darkest)
        }
        return photos.map { LAAWallpaperReadability.ground($0, dark: dark) } + [nil]
    }

    /// Names, roles, times, status words and links keep 4.5:1 on every
    /// surface, in every theme, over dark, busy and bright photos.
    func testEveryInkKeepsContrastOnEverySurfaceOverAnyPhoto() {
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let palette = LAAPalette(theme: theme, dark: dark)
                for ground in grounds(dark: dark) {
                    let behind = LAAWallpaperReadability.behind(palette, ground: ground)
                    for tone in LAAChatReadingTone.allCases {
                        let opacity = tone.opacity(palette, ground: ground)
                        XCTAssertLessThan(opacity, 1, "\(theme.id) dark=\(dark) \(tone) is no longer glass")
                        let face = behind.mixed(with: tone.plate(palette), opacity)
                        for ink in tone.inks(palette) {
                            XCTAssertGreaterThanOrEqual(ink.contrast(with: face), 4.5,
                                "\(theme.id) dark=\(dark) \(tone) ink=\(ink.hex) ground=\(String(describing: ground))")
                        }
                    }
                }
            }
        }
    }

    /// The ground a photo can put under the ink at one of the 256 levels:
    /// the darkest region in light, the brightest pixel after the automatic
    /// dimming in dark (a raw 0...1 ground cannot occur under dark ink).
    private static func ground(level: Int, dark: Bool) -> Double? {
        let value = dark
            ? LAABackground(kind: .photo, dim: 0, brightestComponent: Double(level) / 255)
            : LAABackground(kind: .photo, dim: 0, brightestComponent: 1, darkestRegion: Double(level) / 255, fitMode: .fill)
        return LAAWallpaperReadability.ground(value, dark: dark)
    }

    /// The name and the quiet ink (time, role, status) keep 4.5:1 over every
    /// ground a photo can produce, in every theme and both appearances.
    func testWallpaperInkMeetsContrastFloorAcrossAllThemesAndGrounds() {
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let palette = LAAPalette(theme: theme, dark: dark)
                for level in 0...255 {
                    let ground = Self.ground(level: level, dark: dark)
                    let behind = LAAWallpaperReadability.behind(palette, ground: ground)
                    for ink in [LAAWallpaperInk.name, .quiet] {
                        XCTAssertGreaterThanOrEqual(ink.ink(palette, onPhoto: true).contrast(with: behind), 4.5,
                            "\(theme.id) dark=\(dark) \(ink) level=\(level) ground=\(String(describing: ground))")
                    }
                }
            }
        }
    }

    /// The selected reaction chip is a reading tone of its own: no controls,
    /// and its inks keep the 4.6:1 floor over every ground.
    func testSelectedToneKeepsItsContrastWithoutHoldingControls() {
        let selected = LAAChatReadingTone.selected
        XCTAssertFalse(selected.holdsControls)
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let palette = LAAPalette(theme: theme, dark: dark)
                for level in 0...255 {
                    let ground = Self.ground(level: level, dark: dark)
                    let behind = LAAWallpaperReadability.behind(palette, ground: ground)
                    let face = behind.mixed(with: selected.plate(palette), selected.opacity(palette, ground: ground))
                    for ink in selected.inks(palette) {
                        XCTAssertGreaterThanOrEqual(ink.contrast(with: face), 4.6,
                            "\(theme.id) dark=\(dark) ink=\(ink.hex) level=\(level) ground=\(String(describing: ground))")
                    }
                }
            }
        }
    }

    /// An action bar with no text and no handlers draws nothing.
    func testMessageActionBarEmptyHasNoVisibleActions() {
        XCTAssertFalse(LAAMessageActionBar.hasVisibleActions(hasText: false, onQuote: nil, onReply: nil, onReact: nil,
                                                             liked: nil, onLike: nil, onRead: nil, onHandoff: nil))
        XCTAssertTrue(LAAMessageActionBar.hasVisibleActions(hasText: true, onQuote: nil, onReply: nil, onReact: nil,
                                                            liked: nil, onLike: nil, onRead: nil, onHandoff: nil))
        XCTAssertTrue(LAAMessageActionBar.hasVisibleActions(hasText: false, onQuote: nil, onReply: nil, onReact: { _ in },
                                                            liked: nil, onLike: nil, onRead: nil, onHandoff: nil))
        XCTAssertTrue(LAAMessageActionBar.hasVisibleActions(hasText: false, onQuote: nil, onReply: nil, onReact: nil,
                                                            liked: true, onLike: {}, onRead: nil, onHandoff: nil))
        XCTAssertTrue(LAAMessageActionBar.hasVisibleActions(hasText: true, onQuote: nil, onReply: nil, onReact: nil,
                                                            liked: nil, onLike: nil, onRead: {}, onHandoff: nil))
        XCTAssertTrue(LAAMessageActionBar.hasVisibleActions(hasText: true, onQuote: nil, onReply: nil, onReact: nil,
                                                            liked: nil, onLike: nil, onRead: nil, onHandoff: {}))
        XCTAssertFalse(LAAMessageActionBar.hasVisibleActions(hasText: false, onQuote: nil, onReply: {}, onReact: nil,
                                                             liked: nil, onLike: nil, onRead: nil, onHandoff: nil))
    }

    /// "Thinking" between two sweeps of its shimmer, the dimmest it gets.
    func testThinkingKeepsContrastBetweenSweeps() {
        let base = LAAShimmerTextModifier().baseOpacity
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let palette = LAAPalette(theme: theme, dark: dark), tone = LAAChatReadingTone.metadata
                for ground in grounds(dark: dark) {
                    let behind = LAAWallpaperReadability.behind(palette, ground: ground)
                    for opacity in [tone.opacity(palette, ground: ground), 1] {
                        let face = behind.mixed(with: tone.plate(palette), opacity)
                        XCTAssertGreaterThanOrEqual(face.mixed(with: palette.raw.text, base).contrast(with: face), 4.5,
                                                    "\(theme.id) dark=\(dark) ground=\(String(describing: ground))")
                    }
                }
            }
        }
    }

    /// Reduce Transparency and Increase Contrast draw the same plate opaque.
    func testOpaqueFallbackKeepsContrastAndTheTint() {
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let palette = LAAPalette(theme: theme, dark: dark)
                for tone in LAAChatReadingTone.allCases {
                    for ink in tone.inks(palette) {
                        XCTAssertGreaterThanOrEqual(ink.contrast(with: tone.plate(palette)), 4.5,
                                                    "\(theme.id) dark=\(dark) \(tone) ink=\(ink.hex)")
                    }
                }
                let tinted = [LAAChatReadingTone.owner, .reply, .completion, .urgent, .neutral].map { $0.plate(palette) }
                XCTAssertEqual(Set(tinted).count, tinted.count, "\(theme.id) dark=\(dark): senders and notices share a tint")
            }
        }
    }

    /// A photo with one bright spot is still dark under dark ink: the plate
    /// follows the darkest region in light mode, the brightest pixel in dark.
    func testBusyPhotoIsJudgedByTheRegionEachInkReadsWorstAgainst() throws {
        let busy = LAABackground(kind: .photo, brightestComponent: 1, darkestRegion: 0.05)
        let bright = LAABackground(kind: .photo, brightestComponent: 1, darkestRegion: 0.9)
        let light = LAAPalette(dark: false), dark = LAAPalette(dark: true)
        let busyLight = try XCTUnwrap(LAAWallpaperReadability.ground(busy, dark: false))
        let brightLight = try XCTUnwrap(LAAWallpaperReadability.ground(bright, dark: false))
        XCTAssertLessThan(busyLight, 0.1)
        for tone in [LAAChatReadingTone.owner, .reply, .completion, .urgent] {
            XCTAssertGreaterThan(tone.opacity(light, ground: busyLight), tone.opacity(light, ground: brightLight))
        }
        XCTAssertEqual(LAAWallpaperReadability.ground(busy, dark: true), LAAWallpaperReadability.ground(bright, dark: true))
        XCTAssertGreaterThan(LAAWallpaperReadability.veil(light, ground: busyLight),
                             LAAWallpaperReadability.veil(light, ground: brightLight))
        XCTAssertLessThanOrEqual(LAAWallpaperReadability.veil(light, ground: 0), 0.75)
        XCTAssertEqual(LAAWallpaperReadability.veil(dark, ground: nil), LAAWallpaperReadability.surfaceOpacity(dark: true))
        XCTAssertNil(LAAWallpaperReadability.ground(LAABackground(kind: .paper), dark: false))
    }

    #if DEBUG
    /// The portrait fixture removes the fitted margins, not the extremes
    /// that exercise the real wallpaper and glass contrast policies.
    func testBusyPortraitKeepsBothContrastExtremesAfterPhotoImport() throws {
        for portrait in [false, true] {
            let data = try XCTUnwrap(LAABackgroundFixturePhoto.data(busy: true, portrait: portrait))
            let saved = try LAABackgroundPhoto.prepare(data)
            let image = try XCTUnwrap(UIImage(data: saved.data))
            let fitted = LAABackgroundCanvas.shouldUseNaturalFit(
                imageSize: image.size, viewSize: CGSize(width: 390, height: 844), fitMode: .auto
            )
            XCTAssertEqual(fitted, !portrait)
            XCTAssertLessThan(saved.darkestRegion, 0.1)
            XCTAssertGreaterThan(saved.maxComponent, 0.95)

            // Above the first chimney: a flat field plus a few dark blocks
            // would pass the whole-image extrema but lose the fine detail.
            let pixels = try XCTUnwrap(image.cgImage)
            let strip = try XCTUnwrap(pixels.cropping(to: CGRect(
                x: 0, y: 0, width: pixels.width, height: pixels.width / 8
            )))
            XCTAssertLessThan(LAABackgroundPhoto.darkestRegion(strip), 0.3)
        }
    }
    #endif

    /// The automatic dimming is for light ink; under dark ink it only greyed
    /// the photo. The owner's own dimming applies to both.
    func testAutomaticDimmingIsForTheDarkAppearanceOnly() {
        let photo = LAABackground(kind: .photo, dim: 0.1, brightestComponent: 1)
        XCTAssertEqual(photo.appliedDim(dark: false), 0.1, accuracy: 0.0001)
        XCTAssertEqual(photo.appliedDim(dark: true), photo.safeDim, accuracy: 0.0001)
        XCTAssertGreaterThan(photo.appliedDim(dark: true), 0.1)
        XCTAssertEqual(LAABackground(kind: .paper, dim: 0.4).appliedDim(dark: true), 0)
    }

    func testDarkestRegionIsSampledOnSaveAndOnceForOlderRecords() throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
            UIColor.black.setFill(); context.fill(CGRect(x: 200, y: 200, width: 80, height: 80))
        }
        let store = LAABackgroundStore(directory: directory)
        try store.savePhoto(XCTUnwrap(photo.pngData()), for: key(), dim: 0, blur: 0)
        let saved = store.setting(for: key())
        XCTAssertLessThan(try XCTUnwrap(saved.darkestRegion), 0.1)
        XCTAssertGreaterThan(saved.brightestComponent, 0.95)

        var older = saved
        older.darkestRegion = nil
        try store.save(older, for: key())
        XCTAssertLessThan(try XCTUnwrap(LAABackgroundStore(directory: directory).setting(for: key()).darkestRegion), 0.1)
        let record = try String(contentsOf: directory.appendingPathComponent(key().fileID + ".json"), encoding: .utf8)
        XCTAssertTrue(record.contains("darkestRegion"), "the sample is kept, not taken again on every launch")
    }

    func testPhotoAlwaysProvidesOneReadingPlateEvenWithStandardBubbles() {
        var environment = EnvironmentValues()
        for kind in LAABackground.Kind.allCases {
            for bubble in LAABackground.Bubble.allCases {
                environment.laaBackgroundKind = kind
                environment.laaBubble = bubble
                environment.laaInsideChatPlate = false
                XCTAssertEqual(environment.laaNeedsReadingPlate, kind == .photo || bubble == .glass)
                environment.laaInsideChatPlate = true
                XCTAssertFalse(environment.laaNeedsReadingPlate, "never stack \(kind) \(bubble) plates")
            }
        }
    }

    func testOnlyCardsMakeTheirControlsOpaque() {
        XCTAssertEqual(LAAChatReadingTone.allCases.filter(\.holdsControls), [.completion, .urgent, .neutral])
    }

    func testStorageIsScopedAndSurvivesNewStore() throws {
        let store = LAABackgroundStore(directory: directory)
        try store.save(LAABackground(kind: .tealNight), for: key())
        try store.save(LAABackground(kind: .ink), for: key(surface: .group))
        try store.save(LAABackground(kind: .tealNight), for: key("two", surface: .group))
        let reopened = LAABackgroundStore(directory: directory)
        XCTAssertEqual(reopened.setting(for: key()).kind, .tealNight)
        XCTAssertEqual(reopened.setting(for: key(surface: .group)).kind, .ink)
        XCTAssertEqual(reopened.setting(for: key("two", surface: .group)).kind, .tealNight)
        XCTAssertEqual(reopened.setting(for: key("three", surface: .group)).kind, .paper)
        XCTAssertEqual(reopened.setting(for: key("two")).kind, .paper)
        XCTAssertEqual(reopened.setting(for: key(profile: "laa-cto")).kind, .paper)
        XCTAssertEqual(reopened.setting(for: key(dashboard: UUID())).kind, .paper)
    }

    func testBubblesFollowTheBackgroundUntilChosenAndTheChoiceIsScoped() throws {
        let store = LAABackgroundStore(directory: directory)
        XCTAssertEqual(store.setting(for: key()).bubble, .standard)
        XCTAssertNil(store.setting(for: key()).bubbleChoice)
        try store.save(LAABackground(kind: .paper, bubbleChoice: .glass), for: key())
        XCTAssertEqual(LAABackgroundStore(directory: directory).setting(for: key()).bubble, .glass)
        XCTAssertEqual(store.setting(for: key("two")).bubble, .standard)
        XCTAssertEqual(store.setting(for: key(profile: "laa-cto")).bubble, .standard)
        // A photo chosen afterwards keeps the choice, and so does its loss.
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.gray.setFill(); context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData()!
        try store.savePhoto(photo, for: key(), dim: 0, blur: 0)
        let saved = store.setting(for: key())
        XCTAssertEqual(saved.kind, .photo)
        XCTAssertEqual(saved.bubble, .glass)
        try FileManager.default.removeItem(at: directory.appendingPathComponent(try XCTUnwrap(saved.photoID) + ".jpg"))
        XCTAssertEqual(store.setting(for: key()).kind, .paper)
        XCTAssertEqual(store.setting(for: key()).bubble, .glass)

        // With no choice a picture brings the glass and paper takes it away;
        // the owner's "いまの見た目" over a picture stays.
        try store.savePhoto(photo, for: key("three"), dim: 0, blur: 0)
        XCTAssertEqual(store.setting(for: key("three")).bubble, .glass)
        try store.save(LAABackground(kind: .ink), for: key("three"))
        XCTAssertEqual(store.setting(for: key("three")).bubble, .standard)
        try store.save(LAABackground(kind: .paper, bubbleChoice: .standard), for: key("four"))
        try store.savePhoto(photo, for: key("four"), dim: 0, blur: 0)
        XCTAssertEqual(store.setting(for: key("four")).kind, .photo)
        XCTAssertEqual(store.setting(for: key("four")).bubble, .standard)
    }

    func testRecordsSavedBeforeTheChoiceFollowTheBackground() throws {
        let old = #"{"kind":"tealNight","dim":0,"blur":0,"brightestComponent":1}"#
        XCTAssertEqual(try JSONDecoder().decode(LAABackground.self, from: Data(old.utf8)),
                       LAABackground(kind: .tealNight))
        // 2611151632 wrote "bubble" on every save: its "standard" over a
        // picture is not a choice and becomes glass, its "glass" stays.
        let firstBuildPhoto = #"{"kind":"photo","dim":0,"blur":0,"brightestComponent":1,"bubble":"standard"}"#
        let decoded = try JSONDecoder().decode(LAABackground.self, from: Data(firstBuildPhoto.utf8))
        XCTAssertNil(decoded.bubbleChoice)
        XCTAssertEqual(decoded.bubble, .glass)
        let firstBuildGlass = #"{"kind":"paper","dim":0,"blur":0,"brightestComponent":1,"bubble":"glass"}"#
        XCTAssertEqual(try JSONDecoder().decode(LAABackground.self, from: Data(firstBuildGlass.utf8)).bubbleChoice, .glass)
        let unknown = #"{"kind":"ink","dim":0,"blur":0,"brightestComponent":1,"bubbleChoice":"frosted"}"#
        XCTAssertNil(try JSONDecoder().decode(LAABackground.self, from: Data(unknown.utf8)).bubbleChoice)
        for choice in [LAABackground.Bubble.standard, .glass] {
            let value = LAABackground(kind: .photo, bubbleChoice: choice)
            XCTAssertEqual(try JSONDecoder().decode(LAABackground.self, from: JSONEncoder().encode(value)), value)
        }
    }

    func testPhotoIsDownscaledPersistsAndMissingFallsBackToPaper() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2200, height: 1100)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2200, height: 1100))
        }
        let store = LAABackgroundStore(directory: directory)
        try store.savePhoto(XCTUnwrap(image.pngData()), for: key(), dim: 0.2, blur: 12)
        let reopened = LAABackgroundStore(directory: directory)
        let saved = reopened.setting(for: key())
        XCTAssertEqual(saved.kind, .photo)
        XCTAssertEqual(saved.dim, 0.2, accuracy: 0.001)
        XCTAssertEqual(saved.blur, 12, accuracy: 0.001)
        XCTAssertEqual(saved.brightestComponent, 1.0, accuracy: 0.00001)
        XCTAssertLessThanOrEqual(try XCTUnwrap(reopened.image(for: key())).size.width, 1600)
        try FileManager.default.removeItem(at: directory.appendingPathComponent(try XCTUnwrap(saved.photoID) + ".jpg"))
        XCTAssertEqual(reopened.setting(for: key()).kind, .paper)
    }

    func testReplacingAndResettingPhotosKeepsSharedReferences() throws {
        let store = LAABackgroundStore(directory: directory)
        let first = key("first"), second = key("second", surface: .group)
        let white = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 30, height: 30))
        }.pngData()!
        let red = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 30, height: 30))
        }.pngData()!
        try store.savePhoto(white, for: first, dim: 0, blur: 0)
        let whiteID = try XCTUnwrap(store.setting(for: first).photoID)
        let whiteURL = directory.appendingPathComponent(whiteID + ".jpg")
        try store.savePhoto(white, for: second, dim: 0, blur: 0)
        XCTAssertEqual(store.setting(for: second).photoID, whiteID)
        try store.save(LAABackground(kind: .paper, photoID: whiteID), for: first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: whiteURL.path))
        XCTAssertNil(store.setting(for: first).photoID)
        try store.savePhoto(red, for: second, dim: 0, blur: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: whiteURL.path))
        let redID = try XCTUnwrap(store.setting(for: second).photoID)
        let redURL = directory.appendingPathComponent(redID + ".jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: redURL.path))
        try store.save(LAABackground(kind: .ink), for: second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: redURL.path))
    }

    func testRemovingDashboardKeepsOtherDashboardAndExcludesBackup() throws {
        let store = LAABackgroundStore(directory: directory)
        let other = UUID()
        let first = key("first"), second = key("second", surface: .group, dashboard: other)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData()!
        try store.savePhoto(image, for: first, dim: 0, blur: 0)
        try store.savePhoto(image, for: second, dim: 0, blur: 0)
        let photoID = try XCTUnwrap(store.setting(for: first).photoID)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        try store.removeAll(dashboardID: dashboard)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(first.fileID + ".json").path))
        XCTAssertEqual(store.setting(for: second).kind, .photo)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(photoID + ".jpg").path))
        try store.removeAll(dashboardID: other)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(photoID + ".jpg").path))
    }

    func testAppStateRemovingDashboardRemovesOnlyItsBackgrounds() throws {
        let one = SavedDashboard(id: UUID(), label: "One", normalizedURL: "https://background-one.invalid")
        let two = SavedDashboard(id: UUID(), label: "Two", normalizedURL: "https://background-two.invalid")
        let first = key("one", dashboard: one.id), second = key("two", dashboard: two.id)
        let store = LAABackgroundStore(directory: directory)
        let white = UIGraphicsImageRenderer(size: CGSize(width: 29, height: 23)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 29, height: 23))
        }
        let red = UIGraphicsImageRenderer(size: CGSize(width: 29, height: 23)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 29, height: 23))
        }
        try store.savePhoto(XCTUnwrap(white.pngData()), for: first, dim: 0, blur: 0)
        try store.savePhoto(XCTUnwrap(red.pngData()), for: second, dim: 0, blur: 0)
        let removedPhotoID = try XCTUnwrap(store.setting(for: second).photoID)
        let photoURL = directory.appendingPathComponent(removedPhotoID + ".jpg")
        let suite = "LAABackgroundDashboardTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, loadSavedConnection: false,
            dashboardRegistry: SavedDashboardRegistry(activeDashboardID: one.id, dashboards: [one, two]),
            clearSessionPresentationCache: {})
        state.laaBackgroundStore = store
        state.removeDashboard(two.id)
        XCTAssertEqual(store.setting(for: second).kind, .paper)
        XCTAssertFalse(FileManager.default.fileExists(atPath: photoURL.path))
        XCTAssertEqual(store.setting(for: first).kind, .photo)
        XCTAssertNotNil(store.image(for: first))
    }

    func testCorruptRecordsPreventDeletingUnknownReferences() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = LAABackgroundStore(directory: directory)
        let photoID = String(repeating: "a", count: 64)
        let photo = directory.appendingPathComponent(photoID + ".jpg")
        try Data([1]).write(to: photo)
        try Data("broken".utf8).write(to: directory.appendingPathComponent("unknown.json"))
        try store.save(LAABackground(kind: .paper), for: key())
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.path))
    }

    func testWallpaperVeilKeepsPhotoVisibleAndThemeInkLegibleOnPaper() {
        for dark in [false, true] {
            let alpha = LAAWallpaperReadability.surfaceOpacity(dark: dark)
            // The old 0.92/0.97 veil was effectively opaque. The replacement
            // keeps a real paper veil while leaving a substantial part of the
            // owner's photograph visible (owner requirement, 2026-12-01).
            XCTAssertGreaterThanOrEqual(alpha, 0.5)
            XCTAssertLessThanOrEqual(alpha, 0.75)
            XCTAssertGreaterThanOrEqual(1 - alpha, 0.25)
        }
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let roles = theme.colors(dark: dark)
                for ink in [roles.text, roles.textMuted, roles.accent] {
                    let ratio = (max(ink.luminance, roles.surface.luminance) + 0.05)
                        / (min(ink.luminance, roles.surface.luminance) + 0.05)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(theme.id) dark=\(dark) ink=\(ink.hex)")
                }
            }
        }
    }

    func testContrastDimmingForEveryBrightnessAndClamping() {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        for i in 0...255 {
            let brightest = Double(i) / 255
            let photo = LAABackground(kind: .photo, dim: 0, blur: 0, brightestComponent: brightest)
            let after = brightest * (1 - photo.safeDim)
            let contrast = 1.05 / (linear(after) + 0.05)
            XCTAssertGreaterThanOrEqual(contrast, 4.5 - 0.00001, "brightness \(i)")
            XCTAssertLessThanOrEqual(photo.safeDim, 0.6)
        }
        var value = LAABackground(kind: .photo, dim: 4, blur: -3)
        value.normalize()
        XCTAssertEqual(value.dim, 0.6)
        XCTAssertEqual(value.blur, 0)
    }

    func testMemberSelectionAcceptsAllSevenCompanySeatsAndCapsTheRoster() {
        let orderedSeats = ["monet", "cmo", "cfo", "cpo", "cto", "clo", "cso", "design", "researcher", "reviewer", "argus", "cro"]
            .map { "laa-\($0)" }
        let companySeats = Set(orderedSeats)
        XCTAssertEqual(LAAGroupCandidates.all.map { "laa-\($0.rawValue)" }, orderedSeats)
        XCTAssertEqual(Set(LAAGroupCandidates.all.map { "laa-\($0.rawValue)" }), companySeats)
        var selection = LAAGroupSelection(available: companySeats.union(["overflow"]))
        selection.toggle("not-an-employee")
        XCTAssertTrue(selection.selected.isEmpty)
        selection.toggle("laa-monet")
        XCTAssertFalse(selection.canCreate(name: "Group"))
        selection.toggle("laa-cto")
        XCTAssertTrue(selection.canCreate(name: "Group"))
        XCTAssertFalse(selection.canCreate(name: "  "))
        selection.toggle("laa-monet")
        XCTAssertFalse(selection.selected.contains("laa-monet"))
        for seat in orderedSeats where !selection.selected.contains(seat) {
            selection.toggle(seat)
        }
        let cappedSelection = selection.selected
        XCTAssertEqual(cappedSelection.count, LAAGroupSelection.maximumMembers)
        XCTAssertTrue(cappedSelection.isSubset(of: companySeats))
        XCTAssertTrue(selection.canCreate(name: "All hands"))
        selection.toggle("overflow")
        XCTAssertEqual(selection.selected, cappedSelection)
    }

    func testEditedCreateInputsMintANewIdButRetryKeepsIt() {
        let first = GroupCreateAttempt.Inputs(name: "One", members: ["laa-monet", "laa-cfo"])
        let edited = GroupCreateAttempt.Inputs(name: "One", members: ["laa-monet", "laa-cto"])
        let id = GroupCreateAttempt.mintRoomID()
        XCTAssertEqual(GroupCreateAttempt.roomID(for: first, current: id, attempted: first), id)
        XCTAssertNotEqual(GroupCreateAttempt.roomID(for: edited, current: id, attempted: first), id)
    }

    func testBackgroundFitModeBackwardCompatNormalizationAndNaturalFit() throws {
        // Legacy JSON missing fitMode, photoScale, photoOffsetY decodes with defaults.
        let legacyJSON = #"{"kind":"photo","dim":0.35,"blur":4,"bubble":"frosted","brightestComponent":0.8}"#
        let decoded = try JSONDecoder().decode(LAABackground.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.fitMode, .auto)
        XCTAssertEqual(decoded.photoScale, 1.0)
        XCTAssertEqual(decoded.photoOffsetY, 0.0)

        var clamped = LAABackground(kind: .photo, fitMode: .fit, photoScale: 9.0, photoOffsetY: -2.0)
        clamped.normalize()
        XCTAssertEqual(clamped.photoScale, 3.0)
        XCTAssertEqual(clamped.photoOffsetY, -0.5)

        // Landscape photo on portrait phone screen triggers natural fit in `.auto` (ratio ~3.9 > 1.25).
        let phone = CGSize(width: 390, height: 844)
        let landscape = CGSize(width: 1600, height: 900)
        let matchingPortrait = CGSize(width: 900, height: 1950)
        XCTAssertTrue(LAABackgroundCanvas.shouldUseNaturalFit(imageSize: landscape, viewSize: phone, fitMode: .auto))
        XCTAssertFalse(LAABackgroundCanvas.shouldUseNaturalFit(imageSize: matchingPortrait, viewSize: phone, fitMode: .auto))
        XCTAssertTrue(LAABackgroundCanvas.shouldUseNaturalFit(imageSize: matchingPortrait, viewSize: phone, fitMode: .fit))
        XCTAssertFalse(LAABackgroundCanvas.shouldUseNaturalFit(imageSize: landscape, viewSize: phone, fitMode: .fill))
    }

    @MainActor func testBackgroundStoreCachesSettingAndImageAndInvalidatesOnSaveAndDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LAABgCacheTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LAABackgroundStore(directory: dir)
        let key = LAABackgroundKey(dashboard: UUID(), profile: "laa-monet", conversation: "s-1", surface: .chat)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
        let image = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let imageData = try XCTUnwrap(image.pngData())
        try store.savePhoto(imageData, for: key, dim: 0.35, blur: 0, fitMode: .fit, photoScale: 1.4, photoOffsetY: 0.1)
        let loadedSetting = store.setting(for: key)
        XCTAssertEqual(loadedSetting.kind, .photo)
        XCTAssertEqual(loadedSetting.fitMode, .fit)
        XCTAssertEqual(loadedSetting.photoScale, 1.4, accuracy: 0.001)
        let firstImage = store.image(for: key)
        let cachedImage = store.image(for: key)
        XCTAssertNotNil(firstImage)
        XCTAssertTrue(firstImage === cachedImage, "repeated reads return cached UIImage instance")

        // Updating setting keeps/refreshes cache cleanly.
        try store.save(LAABackground(kind: .tealNight), for: key)
        XCTAssertEqual(store.setting(for: key).kind, .tealNight)
        XCTAssertNil(store.image(for: key))

        // Saving a photo again then removing the jpg externally invalidates gracefully.
        try store.savePhoto(imageData, for: key, dim: 0.35, blur: 0)
        let photoID = try XCTUnwrap(store.setting(for: key).photoID)
        XCTAssertNotNil(store.image(for: key))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("\(photoID).jpg"))
        XCTAssertEqual(store.setting(for: key).kind, .paper)
        XCTAssertNil(store.image(for: key))
    }

    // MARK: - MentionSuggestionList layout

    private func mentionCandidates(_ count: Int) -> [MentionAutocomplete.Candidate] {
        (0..<count).map { MentionAutocomplete.Candidate(tag: "member\($0)", title: "Member \($0)") }
    }

    private func hostedMentionListHeight(candidates: [MentionAutocomplete.Candidate], typeSize: DynamicTypeSize) -> CGFloat {
        let view = MentionSuggestionList(candidates: candidates, onSelected: { _ in })
            .environment(\.dynamicTypeSize, typeSize)
            .environment(\.displayScale, 2)
            .frame(width: 320)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        for _ in 0..<3 {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date())
        }
        let height = host.sizeThatFits(in: CGSize(width: 320, height: 2_000)).height
        window.isHidden = true
        window.rootViewController = nil
        return height
    }

    func testMentionSuggestionListRowHeightAndScrollRules() {
        XCTAssertGreaterThanOrEqual(MentionSuggestionList.minimumRowHeight, 44)
        for count in 0...5 {
            XCTAssertFalse(MentionSuggestionList.scrolls(candidateCount: count), "\(count) candidates fit without scrolling")
        }
        for count in 6...10 {
            XCTAssertTrue(MentionSuggestionList.scrolls(candidateCount: count), "\(count) candidates scroll")
        }

        let measured = MentionSuggestionList.scrollViewportHeight(measuredRowHeight: 50, fallbackRowHeight: 44, displayScale: 3)
        XCTAssertEqual(measured, 50 * 5 + 4 * (1.0 / 3.0), accuracy: 0.001)

        let fallback = MentionSuggestionList.scrollViewportHeight(measuredRowHeight: 0, fallbackRowHeight: 44, displayScale: 2)
        XCTAssertEqual(fallback, 44 * 5 + 4 * 0.5, accuracy: 0.001)

        let floor = MentionSuggestionList.scrollViewportHeight(measuredRowHeight: 10, fallbackRowHeight: 10, displayScale: 1)
        XCTAssertEqual(floor, MentionSuggestionList.minimumRowHeight * 5 + 4, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(floor, MentionSuggestionList.minimumRowHeight * 5)
    }

    func testMentionSuggestionListHostedLayoutHugsRowsAndCapsAtFive() {
        let hairline: CGFloat = 0.5 // matches .environment(\.displayScale, 2) above
        for typeSize in [DynamicTypeSize.large, .accessibility5] {
            let one = hostedMentionListHeight(candidates: mentionCandidates(1), typeSize: typeSize)
            let three = hostedMentionListHeight(candidates: mentionCandidates(3), typeSize: typeSize)
            let seven = hostedMentionListHeight(candidates: mentionCandidates(7), typeSize: typeSize)

            XCTAssertGreaterThanOrEqual(one, 44, "Every row keeps a >=44pt tap target at \(typeSize)")
            XCTAssertEqual(three, 3 * one + 2 * hairline, accuracy: 1.5,
                           "3 rows hug their content with no trailing dead space at \(typeSize)")
            XCTAssertLessThan(three - 3 * one, 8,
                              "No >=8pt trailing blank space below the last row at \(typeSize)")
            XCTAssertLessThan(seven, 7 * one,
                              "7 candidates are capped to the 5-row scroll viewport at \(typeSize)")
            XCTAssertEqual(seven, 5 * one + 4 * hairline, accuracy: 2.0,
                           "The scroll viewport is exactly 5 measured rows plus 4 hairlines at \(typeSize)")
        }
    }
}
#endif
