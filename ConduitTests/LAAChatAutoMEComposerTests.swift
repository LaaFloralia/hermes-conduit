#if LAA_BUILD && DEBUG
import XCTest
@testable import Conduit

/// Pure tests for the opt-in Auto ME composer preview gate and copy.
final class LAAChatAutoMEComposerTests: XCTestCase {
    private let normal = LAAChatAutoMEPolicy.ComposerPreview.Context(
        isEnabled: true,
        isComposerEnabled: true,
        isGroup: false,
        isVoice: false,
        isSessionCurrent: true
    )

    func testPreviewShowsPolicyRecommendationForNormalComposingText() {
        let text = "このバグを修正してテストを足して"
        let preview = LAAChatAutoMEPolicy.ComposerPreview.recommendation(for: text, context: normal)
        let policy = LAAChatAutoMEPolicy.classify(text)

        XCTAssertEqual(preview, Optional(policy))
        XCTAssertEqual(preview?.category, .implementation)
        XCTAssertEqual(preview?.requestTier, .standard)
    }

    func testPreviewSkipsDisabledGroupVoiceBlankCommandAndWrongSession() {
        let text = "ロゴと配色のデザインを直して"

        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(
            for: text,
            context: .init(isEnabled: false, isComposerEnabled: true, isGroup: false, isVoice: false, isSessionCurrent: true)
        ))
        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(
            for: text,
            context: .init(isEnabled: true, isComposerEnabled: false, isGroup: false, isVoice: false, isSessionCurrent: true)
        ))
        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(
            for: text,
            context: .init(isEnabled: true, isComposerEnabled: true, isGroup: true, isVoice: false, isSessionCurrent: true)
        ))
        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(
            for: text,
            context: .init(isEnabled: true, isComposerEnabled: true, isGroup: false, isVoice: true, isSessionCurrent: true)
        ))
        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(
            for: text,
            context: .init(isEnabled: true, isComposerEnabled: true, isGroup: false, isVoice: false, isSessionCurrent: false)
        ))
        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(for: "   \n\t ", context: normal))
        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(for: "/model gpt-6.3-astra", context: normal))
        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(for: "  /review", context: normal))
        XCTAssertNil(LAAChatAutoMEPolicy.ComposerPreview.recommendation(for: "/", context: normal))
    }

    func testPreviewTrimsAndBoundsInput() {
        let trimmed = LAAChatAutoMEPolicy.ComposerPreview.candidateText(for: "  ロゴを直して  \n", context: normal)
        XCTAssertEqual(trimmed, "ロゴを直して")

        let long = String(repeating: "a", count: LAAChatAutoMEPolicy.ComposerPreview.maxInputCharacters) + " ロゴ"
        let candidate = LAAChatAutoMEPolicy.ComposerPreview.candidateText(for: long, context: normal)
        XCTAssertEqual(candidate?.count, LAAChatAutoMEPolicy.ComposerPreview.maxInputCharacters)

        // The design keyword sits beyond the bound, so it is not classified.
        let preview = LAAChatAutoMEPolicy.ComposerPreview.recommendation(for: long, context: normal)
        XCTAssertEqual(preview?.category, .quick)
        XCTAssertEqual(preview?.requestTier, .standard)
    }

    func testPreviewCopyNeverClaimsTheSuggestionWillBeUsed() {
        XCTAssertEqual(
            LAAChatAutoMEPolicy.ComposerPreview.boundaryNote,
            AppLocalization.string("Auto ME is opt-in. On compatible gateways, each Chat message carries this opt-in and the server chooses an eligible approved route for that request. Your manual model and effort selection always wins.")
        )
        XCTAssertEqual(
            LAAChatAutoMEPolicy.ComposerPreview.scopeNote,
            AppLocalization.string("Unsupported gateways keep using your current settings. This switch is a local preference and changes no global settings. Group, voice and command input are not covered.")
        )
        let line = LAAChatAutoMEPolicy.ComposerPreview.previewText(for: .thorough)
        XCTAssertEqual(line, AppLocalization.string("Auto ME: thorough request"))
        XCTAssertFalse(line.contains("GPT 6.3 Astra"))
        XCTAssertFalse(line.contains("High"))
        XCTAssertFalse(line.contains("使用"))
        XCTAssertFalse(line.contains("適用"))

        let standardLine = LAAChatAutoMEPolicy.ComposerPreview.previewText(for: .standard)
        XCTAssertEqual(standardLine, AppLocalization.string("Auto ME: standard request"))

        let label = LAAChatAutoMEPolicy.ComposerPreview.accessibilityLabel(for: .thorough)
        XCTAssertTrue(label.contains(AppLocalization.string("Auto ME: thorough request")))
        XCTAssertTrue(label.contains(AppLocalization.string("Your manual selection wins. Unsupported gateways use your current settings.")))
        XCTAssertFalse(label.contains("GPT 6.3 Astra"))
        XCTAssertFalse(label.contains("High"))
        XCTAssertFalse(label.contains("使用します"))

        XCTAssertTrue(LAAChatAutoMEPolicy.manualOverrideWins)
    }

    func testPreviewRequestTierTitlesAndPolicyMapping() {
        XCTAssertEqual(LAAChatAutoMEPolicy.RequestTier.standard.title, AppLocalization.string("Standard"))
        XCTAssertEqual(LAAChatAutoMEPolicy.RequestTier.thorough.title, AppLocalization.string("Thorough"))

        XCTAssertEqual(LAAChatAutoMEPolicy.classify("このバグを修正してテストを足して").requestTier, .standard)
        XCTAssertEqual(LAAChatAutoMEPolicy.classify("ロゴと配色のデザインを直して").requestTier, .thorough)
        XCTAssertEqual(LAAChatAutoMEPolicy.classify("この変更をレビューして監査して").requestTier, .thorough)
        XCTAssertEqual(LAAChatAutoMEPolicy.classify("Gazaniaの売買ロジックをbacktestして").requestTier, .thorough)
        XCTAssertEqual(LAAChatAutoMEPolicy.classify("認証と権限の脆弱性を点検して").requestTier, .thorough)
        XCTAssertEqual(LAAChatAutoMEPolicy.classify("この原稿を推敲して翻訳もして").requestTier, .standard)
        XCTAssertEqual(LAAChatAutoMEPolicy.classify("   \n ").requestTier, .standard)
    }
}
#endif
