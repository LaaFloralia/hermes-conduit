#if LAA_BUILD
import XCTest
@testable import Conduit

/// 2026-12-13: a verification run left the owner's app-wide transcript size
/// on 最大 through the Chat Project picker. The launch restore puts it back
/// to the default once and then respects later choices.
final class ChatTypographyRestoreDefaultTests: XCTestCase {
    private func freshDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "ChatTypographyRestore-\(UUID().uuidString)"))
    }

    func testRestoresEnlargedSizeToDefaultOnce() throws {
        let defaults = try freshDefaults()
        defaults.set(ChatTextSize.largest.rawValue, forKey: ChatTypography.preferenceKey)

        XCTAssertTrue(ChatTypography.restoreDefaultSizeOnce(in: defaults))
        XCTAssertEqual(ChatTypography.stored(in: defaults), .default)
        XCTAssertNil(defaults.object(forKey: ChatTypography.preferenceKey))
        XCTAssertEqual(ChatTypography.stored(in: defaults).scale, 1.0)

        // A later deliberate choice survives the next launch.
        defaults.set(ChatTextSize.larger.rawValue, forKey: ChatTypography.preferenceKey)
        XCTAssertFalse(ChatTypography.restoreDefaultSizeOnce(in: defaults))
        XCTAssertEqual(ChatTypography.stored(in: defaults), .larger)
    }

    func testLeavesDefaultAndComposerSizeUntouched() throws {
        let defaults = try freshDefaults()
        defaults.set(ChatTextSize.largest.rawValue, forKey: ChatTypography.inputPreferenceKey)

        XCTAssertFalse(ChatTypography.restoreDefaultSizeOnce(in: defaults))
        XCTAssertTrue(defaults.bool(forKey: ChatTypography.restoreDefaultMarkerKey))
        XCTAssertEqual(ChatTypography.stored(in: defaults), .default)
        XCTAssertEqual(defaults.integer(forKey: ChatTypography.inputPreferenceKey), ChatTextSize.largest.rawValue)
    }

    func testDefaultTranscriptBodyKeepsPreRegressionPointSize() {
        // Default step = scale 1: the body resolves to the reading token at
        // the current Dynamic Type size, exactly as before the picker existed.
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        let base = LAAReadingStyle.bodySize(chatScale: 1, traits: traits)
        XCTAssertEqual(base, LAAReadingStyle.bodySizeToken * LAAReadingStyle.platformScale, accuracy: 0.01)
        XCTAssertEqual(LAAReadingStyle.bodySize(chatScale: ChatTextSize.largest.scale, traits: traits), base * 1.25, accuracy: 0.01)
    }
}
#endif
