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
        XCTAssertEqual(preview?.model, "gemini-helium")
        XCTAssertEqual(preview?.effort, "high")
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
    }

    func testPreviewCopyNeverClaimsTheSuggestionWillBeUsed() {
        XCTAssertEqual(
            LAAChatAutoMEPolicy.ComposerPreview.boundaryNote,
            "入力中の依頼からモデルと推論の強さを提案します。送信には選択中の設定を使います。"
        )
        XCTAssertEqual(
            LAAChatAutoMEPolicy.ComposerPreview.scopeNote,
            "グループ・音声・コマンド入力は対象外です。利用できないモデルが候補に含まれる場合があります。"
        )
        let line = LAAChatAutoMEPolicy.ComposerPreview.previewText(modelName: "GPT 6.3 Astra", effort: "high")
        XCTAssertEqual(line, "提案: GPT 6.3 Astra · High")
        XCTAssertFalse(line.contains("使用"))
        XCTAssertFalse(line.contains("適用"))

        let label = LAAChatAutoMEPolicy.ComposerPreview.accessibilityLabel(modelName: "GPT 6.3 Astra", effort: "max")
        XCTAssertTrue(label.contains("提案"))
        XCTAssertTrue(label.contains("送信には選択中の設定を使います。"))
        XCTAssertFalse(label.contains("使用します"))

        XCTAssertTrue(LAAChatAutoMEPolicy.manualOverrideWins)
    }

    func testPreviewEffortNames() {
        XCTAssertEqual(LAAChatAutoMEPolicy.ComposerPreview.effortName("xhigh"), "XHigh")
        XCTAssertEqual(LAAChatAutoMEPolicy.ComposerPreview.effortName("high"), "High")
        XCTAssertEqual(LAAChatAutoMEPolicy.ComposerPreview.effortName("medium"), "Medium")
        XCTAssertEqual(LAAChatAutoMEPolicy.ComposerPreview.effortName("max"), "Max")
        XCTAssertEqual(LAAChatAutoMEPolicy.ComposerPreview.effortName("custom"), "custom")
    }
}
#endif
