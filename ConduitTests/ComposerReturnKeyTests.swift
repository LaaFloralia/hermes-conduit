//
//  ComposerReturnKeyTests.swift
//  ConduitTests
//
//  Covers the optional hardware-keyboard Return shortcut in the chat
//  composer: the pure decision policy, the composer-action gate, the
//  UIKit text-view branch that consumes (or forwards) the Return press,
//  and the preference's default (on for a Mac) and persistence. UIPress/UIKey have
//  no public initializers, so the pressesBegan branch is exercised through
//  the extracted handleReturnKeyPress(shiftPressed:) entry point, with the
//  modifier classification pinned directly and consumption additionally
//  gated on the composer's callback reporting that it acted.
//

import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

@MainActor
final class ComposerReturnKeyTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: ComposerReturnKey.preferenceKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: ComposerReturnKey.preferenceKey)
        super.tearDown()
    }

    // MARK: - Decision policy

    func testSettingOffPlainReturnInsertsNewline() {
        // Existing users must keep the default: Return never submits.
        XCTAssertEqual(
            ComposerReturnKey.decision(returnKeySends: false, shiftPressed: false, hasMarkedText: false, canSubmit: true),
            .insertNewline
        )
    }

    func testSettingOnPlainReturnWithSubmittableComposerSubmits() {
        XCTAssertEqual(
            ComposerReturnKey.decision(returnKeySends: true, shiftPressed: false, hasMarkedText: false, canSubmit: true),
            .submit
        )
    }

    func testSettingOnShiftReturnInsertsNewline() {
        // Shift-Return must never send, even with a submittable composer.
        XCTAssertEqual(
            ComposerReturnKey.decision(returnKeySends: true, shiftPressed: true, hasMarkedText: false, canSubmit: true),
            .insertNewline
        )
    }

    func testSettingOnPlainReturnWithNonSubmittableComposerInsertsNewline() {
        // Synchronizing, disabled, stop-only, or empty states must not get
        // Return swallowed: fall back to the default newline behavior.
        XCTAssertEqual(
            ComposerReturnKey.decision(returnKeySends: true, shiftPressed: false, hasMarkedText: false, canSubmit: false),
            .insertNewline
        )
    }

    func testSettingOnPlainReturnWithMarkedTextInsertsNewline() {
        // IME composition owns Return while marked text is active (Japanese/
        // Chinese candidates confirm on Return). The shortcut must decline
        // even with everything else favorable, leaving the key to UIKit's
        // normal multistage text input.
        XCTAssertEqual(
            ComposerReturnKey.decision(returnKeySends: true, shiftPressed: false, hasMarkedText: true, canSubmit: true),
            .insertNewline
        )
    }

    // MARK: - Composer action gate

    func testReturnCanSubmitOnlyForTypedMessageActions() {
        XCTAssertTrue(ComposerReturnKey.canSubmit(action: .send))
        XCTAssertTrue(ComposerReturnKey.canSubmit(action: .steer))
        XCTAssertTrue(ComposerReturnKey.canSubmit(action: .interrupt))
        XCTAssertTrue(ComposerReturnKey.canSubmit(action: .queue))
        // A running response with an empty composer is stop-only; Return
        // must never act as the Stop button.
        XCTAssertFalse(ComposerReturnKey.canSubmit(action: .stop))
        // Synchronizing/reconnecting/unsupported gateways are unavailable.
        XCTAssertFalse(ComposerReturnKey.canSubmit(action: .unavailable))
    }

    // MARK: - Text view press branch

    func testTextViewConsumesPlainReturnAsSubmitWhenEnabledAndSubmittable() {
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = true
        var submitCount = 0
        view.onSubmitFromReturn = { submitCount += 1; return true }

        XCTAssertTrue(view.handleReturnKeyPress(shiftPressed: false))
        XCTAssertEqual(submitCount, 1)
    }

    func testTextViewShiftReturnNeverSubmits() {
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = true
        var submitCount = 0
        view.onSubmitFromReturn = { submitCount += 1; return true }

        // A false return means the press was not consumed and falls through
        // to the default newline insertion.
        XCTAssertFalse(view.handleReturnKeyPress(shiftPressed: true))
        XCTAssertEqual(submitCount, 0)
    }

    func testTextViewReturnDoesNotSubmitWhenComposerCannotAct() {
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = false
        var submitCount = 0
        view.onSubmitFromReturn = { submitCount += 1; return true }

        XCTAssertFalse(view.handleReturnKeyPress(shiftPressed: false))
        XCTAssertEqual(submitCount, 0)
    }

    func testTextViewReturnKeepsLegacyNewlineBehaviorWhenSettingOff() {
        let view = ImagePasteTextView()
        view.returnKeySends = false
        view.canSubmitFromReturn = true
        var submitCount = 0
        view.onSubmitFromReturn = { submitCount += 1; return true }

        XCTAssertFalse(view.handleReturnKeyPress(shiftPressed: false))
        XCTAssertEqual(submitCount, 0)
    }

    func testDeclinedComposerCallbackForwardsPressInsteadOfConsuming() {
        // Even when the policy classifies submit, a declined composer action
        // must report the press as NOT consumed so pressesBegan forwards it
        // and the default newline insertion still happens.
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = true
        var submitCount = 0
        view.onSubmitFromReturn = { submitCount += 1; return false }

        XCTAssertFalse(view.handleReturnKeyPress(shiftPressed: false))
        XCTAssertEqual(submitCount, 1)
    }

    func testMissingCallbackReportsPressAsNotConsumed() {
        // Defensive: with no callback wired (plain UITextView-style use),
        // a submit classification must not report consumption.
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = true

        XCTAssertFalse(view.handleReturnKeyPress(shiftPressed: false))
    }

    func testShiftClassificationIsFalseWhenNoEventAndNoKey() {
        // Pins the nil-safety of the modifier sources: with neither the
        // presses event nor the key reporting modifiers, Shift is not held.
        XCTAssertFalse(ImagePasteTextView.shiftIsPressed(event: nil, key: nil))
    }

    func testMarkedTextForwardsReturnInsteadOfSubmitting() {
        // IME composition: with marked text active, a plain Return on a
        // submittable composer must NOT submit and must report the press as
        // NOT consumed, so pressesBegan forwards it to UIKit's normal
        // text-input handling (candidate confirmation). A live IME session
        // cannot be synthesized in unit tests, so the marked-text state is
        // passed through the same decision seam pressesBegan uses.
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = true
        var submitCount = 0
        view.onSubmitFromReturn = { submitCount += 1; return true }

        XCTAssertFalse(view.handleReturnKeyPress(shiftPressed: false, hasMarkedText: true))
        XCTAssertEqual(submitCount, 0)
    }

    // MARK: - Return key command (the route on a Mac)

    func testKeyCommandIsPlainReturnWithPriorityOverTheTextSystem() {
        // On a Mac the text view's own Return handling runs before
        // pressesBegan; only a priority key command gets there first.
        let command = ImagePasteTextView().keyCommands?.first { $0.input == "\r" }
        XCTAssertNotNil(command)
        XCTAssertEqual(command?.modifierFlags, [])
        XCTAssertEqual(command?.wantsPriorityOverSystemBehavior, true)
    }

    func testKeyCommandTakesReturnOnlyWhenTheComposerWouldSend() {
        let view = ImagePasteTextView()
        view.onSubmitFromReturn = { true }
        view.canSubmitFromReturn = true

        view.returnKeySends = false
        XCTAssertFalse(view.returnKeyCommandApplies(hasMarkedText: false))

        view.returnKeySends = true
        XCTAssertTrue(view.returnKeyCommandApplies(hasMarkedText: false))
        // The IME's Return confirms its candidate.
        XCTAssertFalse(view.returnKeyCommandApplies(hasMarkedText: true))

        view.canSubmitFromReturn = false
        XCTAssertFalse(view.returnKeyCommandApplies(hasMarkedText: false))

        view.canSubmitFromReturn = true
        view.onSubmitFromReturn = nil
        XCTAssertFalse(view.returnKeyCommandApplies(hasMarkedText: false))
    }

    func testShiftedKeyCommandNeverSends() {
        // On a Mac no Shift press may reach the view; the command's own
        // modifiers keep Shift-Return a newline.
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = true
        view.onSubmitFromReturn = { true }
        let shifted = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(ReturnKeyTextView.returnKeyCommandPressed))

        XCTAssertFalse(view.canPerformAction(#selector(ReturnKeyTextView.returnKeyCommandPressed), withSender: shifted))
    }

    func testKeyCommandSendsThroughTheComposer() {
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = true
        var submitCount = 0
        view.onSubmitFromReturn = { submitCount += 1; return true }

        view.returnKeyCommandPressed()
        XCTAssertEqual(submitCount, 1)
        XCTAssertEqual(view.text, "")
    }

    func testDeclinedKeyCommandStillInsertsTheNewline() {
        let view = ImagePasteTextView()
        view.returnKeySends = true
        view.canSubmitFromReturn = true
        view.onSubmitFromReturn = { false }

        view.returnKeyCommandPressed()
        XCTAssertEqual(view.text, "\n")
    }

    func testRoomAndFullEditorFieldsTakeTheShortcut() {
        // A group room's field and the full editor use the same text view,
        // so the same Return key command reaches them.
        let command = ReturnKeyTextView().keyCommands?.first { $0.input == "\r" }
        XCTAssertEqual(command?.wantsPriorityOverSystemBehavior, true)
    }

    // MARK: - Room and full editor field: text sync

    func testFullEditorInputSizeChangeWaitsForMarkedTextToCommit() {
        var editor = ReturnKeyTextEditor(
            text: .constant(""), isFocused: .constant(false), accessibilityLabel: "Message",
            inputTextSize: .smallest, canSubmitFromReturn: false, onSubmitFromReturn: { false }
        )
        let field = ReturnKeyTextView()
        editor.updateTypography(field)
        let originalFont = field.font
        field.setMarkedText("にほん", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(field.markedTextRange)
        let originalText = field.text
        let originalSelection = field.selectedRange

        editor.inputTextSize = .largest
        editor.updateTypography(field)
        XCTAssertEqual(field.font, originalFont)
        XCTAssertEqual(field.text, originalText)
        XCTAssertEqual(field.selectedRange, originalSelection)

        field.unmarkText()
        editor.makeCoordinator().textDidChange(in: field, hasMarkedText: false)
        XCTAssertGreaterThan(field.font!.pointSize, originalFont!.pointSize)
        XCTAssertEqual(field.text, originalText)
    }

    func testFullEditorIgnoresStaleBindingDuringComposition() {
        var stored = "old"
        let editor = ReturnKeyTextEditor(
            text: Binding(get: { stored }, set: { stored = $0 }), isFocused: .constant(true),
            accessibilityLabel: "Message", programmaticRevision: 7,
            canSubmitFromReturn: false, onSubmitFromReturn: { false }
        )
        let coordinator = editor.makeCoordinator()
        let field = ReturnKeyTextView()
        field.text = "old"
        field.setMarkedText("にほん", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(field.markedTextRange)
        let originalText = field.text
        let originalSelection = field.selectedRange

        coordinator.apply(text: "stale", to: field, hasMarkedText: true)
        XCTAssertNil(coordinator.pendingText)
        XCTAssertEqual(field.text, originalText)
        XCTAssertEqual(field.selectedRange, originalSelection)
        field.unmarkText()
        coordinator.textDidChange(in: field, hasMarkedText: false)
        XCTAssertEqual(stored, originalText)
    }

    func testFullEditorDefersIntentionalReplacementDuringComposition() {
        var stored = "old"
        var editor = ReturnKeyTextEditor(
            text: Binding(get: { stored }, set: { stored = $0 }), isFocused: .constant(true),
            accessibilityLabel: "Message", programmaticRevision: 7,
            canSubmitFromReturn: false, onSubmitFromReturn: { false }
        )
        let coordinator = editor.makeCoordinator()
        let field = ReturnKeyTextView()
        field.text = "old"
        field.setMarkedText("にほん", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(field.markedTextRange)
        let originalText = field.text
        let originalSelection = field.selectedRange
        editor.programmaticRevision = 8
        coordinator.parent = editor
        coordinator.apply(text: "replacement", to: field, hasMarkedText: true)
        XCTAssertEqual(field.text, originalText)
        XCTAssertEqual(field.selectedRange, originalSelection)
        coordinator.apply(text: "stale echo", to: field, hasMarkedText: true)
        XCTAssertEqual(coordinator.pendingText, "replacement")
        field.unmarkText()
        coordinator.textDidChange(in: field, hasMarkedText: false)
        XCTAssertEqual(field.text, "replacement")
        XCTAssertEqual(stored, "replacement")
    }

    private func editorCoordinator(text: Binding<String>) -> ReturnKeyTextEditor.Coordinator {
        ReturnKeyTextEditor(
            text: text,
            isFocused: .constant(true),
            accessibilityLabel: "Message",
            canSubmitFromReturn: false,
            onSubmitFromReturn: { false }
        ).makeCoordinator()
    }

    func testFieldTakesAChangeMadeElsewhereWithTheCursorAfterIt() {
        var stored = ""
        let coordinator = editorCoordinator(text: Binding(get: { stored }, set: { stored = $0 }))
        let field = ReturnKeyTextView()
        field.text = "Hi"

        coordinator.apply(text: "Hi @bot ", to: field, hasMarkedText: false)
        XCTAssertEqual(field.text, "Hi @bot ")
        XCTAssertEqual(field.selectedRange, NSRange(location: 8, length: 0))
    }

    func testTypingReachesTheBinding() {
        var stored = ""
        let coordinator = editorCoordinator(text: Binding(get: { stored }, set: { stored = $0 }))
        let field = ReturnKeyTextView()
        field.text = "typed"

        coordinator.textDidChange(in: field, hasMarkedText: false)
        XCTAssertEqual(stored, "typed")
    }

    func testLaggingBindingNeverRewritesTyping() {
        // The binding still holds the field's last report while a newer
        // keystroke is in flight: that's an echo, not a change to apply.
        var stored = ""
        let coordinator = editorCoordinator(text: Binding(get: { stored }, set: { stored = $0 }))
        let field = ReturnKeyTextView()
        field.text = "Hel"
        coordinator.textDidChange(in: field, hasMarkedText: false)
        field.text = "Hell"

        coordinator.apply(text: "Hel", to: field, hasMarkedText: false)
        XCTAssertEqual(field.text, "Hell")
    }

    func testChangeAlreadyInPlaceWhenCompositionEndsDoesNotLinger() {
        var stored = ""
        let coordinator = editorCoordinator(text: Binding(get: { stored }, set: { stored = $0 }))
        let field = ReturnKeyTextView()
        field.text = "にほ"
        coordinator.apply(text: "日本", to: field, hasMarkedText: true)

        field.text = "日本"
        coordinator.textDidChange(in: field, hasMarkedText: false)
        XCTAssertNil(coordinator.pendingText)

        field.text = "日本語"
        coordinator.textDidChange(in: field, hasMarkedText: false)
        XCTAssertEqual(field.text, "日本語")
        XCTAssertEqual(stored, "日本語")
    }

    func testChangeMadeDuringCompositionLandsWhenItEnds() {
        // A quote or dictation write while the IME composes isn't dropped:
        // it waits, then lands once the composition ends.
        var stored = "にほ"
        let coordinator = editorCoordinator(text: Binding(get: { stored }, set: { stored = $0 }))
        let field = ReturnKeyTextView()
        field.text = "にほ"

        coordinator.apply(text: "> quote\n", to: field, hasMarkedText: true)
        XCTAssertEqual(field.text, "にほ")
        XCTAssertEqual(coordinator.pendingText, "> quote\n")

        field.text = "日本"
        coordinator.textDidChange(in: field, hasMarkedText: false)
        XCTAssertEqual(field.text, "> quote\n")
        XCTAssertEqual(stored, "> quote\n")
        XCTAssertNil(coordinator.pendingText)
    }

#if LAA_BUILD
    func testOpeningCompositionHandoffRunsAfterCommittedTextIsStored() {
        var stored = ""
        var changes: [(Bool, String)] = []
        var editor = ReturnKeyTextEditor(text: Binding(get: { stored }, set: { stored = $0 }),
            isFocused: .constant(true), accessibilityLabel: "メッセージ",
            canSubmitFromReturn: false, onSubmitFromReturn: { false })
        editor.onCompositionChanged = { changes.append(($0, stored)) }
        let coordinator = editor.makeCoordinator()
        let field = ReturnKeyTextView()
        field.text = "にほん"
        coordinator.textDidChange(in: field, hasMarkedText: true)
        field.text = "日本語"
        coordinator.textDidChange(in: field, hasMarkedText: false)
        XCTAssertEqual(changes.map { $0.0 }, [true, false])
        XCTAssertEqual(changes.last?.1, "日本語")
    }
#endif

    func testTextViewDefaultsPreserveLegacyReturnBehavior() {
        // Fresh text views (and every existing construction site that does
        // not know about the shortcut) must behave exactly as before.
        let view = ImagePasteTextView()
        XCTAssertFalse(view.returnKeySends)
        XCTAssertFalse(view.canSubmitFromReturn)
        XCTAssertNil(view.onSubmitFromReturn)
    }

    func testRepresentableDefaultsPreserveLegacyReturnBehavior() {
        var storedText = ""
        let view = ComposerPasteTextView(
            text: Binding(get: { storedText }, set: { storedText = $0 }),
            isFocused: .constant(false),
            measuredHeight: .constant(44),
            enabled: true,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: UUID()
        )
        XCTAssertFalse(view.returnKeySends)
        XCTAssertFalse(view.canSubmitFromReturn)
        XCTAssertNil(view.onSubmitFromReturn)
    }

#if LAA_BUILD
    func testEndingEditingReleasesJapaneseCompositionRoute() {
        var changes: [Bool] = []
        var editor = ReturnKeyTextEditor(text: .constant("下書き"), isFocused: .constant(true),
            accessibilityLabel: "メッセージ", accessibilityIdentifier: nil,
            canSubmitFromReturn: false, onSubmitFromReturn: { false })
        editor.onCompositionChanged = { changes.append($0) }
        let coordinator = editor.makeCoordinator()
        let field = UITextView()
        field.text = "下書き"
        coordinator.textDidChange(in: field, hasMarkedText: true)
        coordinator.textViewDidEndEditing(field)
        XCTAssertEqual(changes, [true, false])
    }
#endif

    // MARK: - Held-Shift chord state (begin / end / cancel)

    func testCancelledShiftPressReleasesTrackedState() {
        // pressesCancelled must clear a held Shift exactly like pressesEnded,
        // or the shortcut would keep believing Shift is held after the system
        // cancels the press sequence.
        var held = ImagePasteTextView.updatedShiftState(
            [],
            keyCodes: [.keyboardLeftShift],
            isPressed: true
        )
        XCTAssertEqual(held, [.keyboardLeftShift])

        held = ImagePasteTextView.updatedShiftState(held, keyCodes: [.keyboardLeftShift], isPressed: false)
        XCTAssertTrue(held.isEmpty)
    }

    func testSecondShiftSurvivesReleasingOneKey() {
        // Left and right Shift are tracked independently: releasing one while
        // the other is still physically held keeps the chord active.
        var held = ImagePasteTextView.updatedShiftState(
            [],
            keyCodes: [.keyboardLeftShift, .keyboardRightShift],
            isPressed: true
        )
        XCTAssertEqual(held, [.keyboardLeftShift, .keyboardRightShift])

        held = ImagePasteTextView.updatedShiftState(held, keyCodes: [.keyboardLeftShift], isPressed: false)
        XCTAssertEqual(held, [.keyboardRightShift])
    }

    func testShiftStateIgnoresNonShiftKeyCodes() {
        var held = ImagePasteTextView.updatedShiftState(
            [],
            keyCodes: [.keyboardA, .keyboardReturnOrEnter],
            isPressed: true
        )
        XCTAssertTrue(held.isEmpty)

        held = ImagePasteTextView.updatedShiftState(held, keyCodes: [.keyboardA], isPressed: false)
        XCTAssertTrue(held.isEmpty)
    }

    // MARK: - Preference default and persistence

    func testPreferenceHasNoStoredValueUntilChosen() {
        UserDefaults.standard.removeObject(forKey: ComposerReturnKey.preferenceKey)

        // @AppStorage in ComposerBar and the Chat settings row falls back to
        // `sendsByDefault` only while nothing is stored, so a choice someone
        // already made is kept on every device.
        XCTAssertNil(UserDefaults.standard.object(forKey: ComposerReturnKey.preferenceKey))
    }

    func testReturnSendsByDefaultOnlyOnAMac() {
        XCTAssertTrue(ComposerReturnKey.sendsByDefault(onMac: true))
#if LAA_BUILD
        // LAA: Return sends on every device (owner, 2026-11-23).
        XCTAssertTrue(ComposerReturnKey.sendsByDefault(onMac: false))
        XCTAssertTrue(ComposerReturnKey.sendsByDefault)
#else
        XCTAssertFalse(ComposerReturnKey.sendsByDefault(onMac: false))
        XCTAssertEqual(
            ComposerReturnKey.sendsByDefault,
            ProcessInfo.processInfo.isMacCatalystApp
        )
#endif
    }

    /// Settings says where the preference starts, so a Mac user can tell
    /// why it's already on (#1088).
    func testSettingsSaysTheDefaultForEachDevice() {
        XCTAssertEqual(
            ComposerReturnKey.defaultFootnote(onMac: true),
            AppLocalization.string("On by default on a Mac. Turn it off to make Return insert a new line.")
        )
#if LAA_BUILD
        XCTAssertEqual(ComposerReturnKey.defaultFootnote(onMac: false),
                       "LAAでは最初からオンです。オフにすると、Returnで改行します。")
#else
        XCTAssertEqual(
            ComposerReturnKey.defaultFootnote(onMac: false),
            AppLocalization.string("Off by default on iPhone and iPad.")
        )
#endif
    }

    func testPreferenceRestoresStoredValue() {
        UserDefaults.standard.set(true, forKey: ComposerReturnKey.preferenceKey)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: ComposerReturnKey.preferenceKey))

        UserDefaults.standard.set(false, forKey: ComposerReturnKey.preferenceKey)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: ComposerReturnKey.preferenceKey))
    }

    // MARK: - Hosted ReturnKeyTextEditor responder lifecycle

    private final class HostedReturnKeyModel: ObservableObject {
        @Published var shown = true
        @Published var text = "draft"
        @Published var isFocused = false
        @Published var enabled = true
        var onFocusWrite: ((Bool, [String]) -> Void)?
    }

    private struct HostedReturnKeyView: View {
        @ObservedObject var model: HostedReturnKeyModel
        var body: some View {
            if model.shown {
                ReturnKeyTextEditor(
                    text: $model.text,
                    isFocused: Binding(
                        get: { model.isFocused },
                        set: { value in
                            model.onFocusWrite?(value, Thread.callStackSymbols)
                            model.isFocused = value
                        }
                    ),
                    enabled: model.enabled,
                    accessibilityLabel: "Message",
                    canSubmitFromReturn: model.enabled,
                    onSubmitFromReturn: { false }
                )
                .frame(width: 320, height: 60)
            } else {
                Color.clear.frame(width: 320, height: 60)
            }
        }
    }

    private func findReturnKeyTextView(in root: UIView) -> ReturnKeyTextView? {
        if let match = root as? ReturnKeyTextView { return match }
        for child in root.subviews {
            if let match = findReturnKeyTextView(in: child) { return match }
        }
        return nil
    }

    func testReturnKeyTextEditorDisablingFocusedFieldDefersResignOutsideUpdateUIView() throws {
        let model = HostedReturnKeyModel()
        let host = UIHostingController(rootView: HostedReturnKeyView(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let field = try XCTUnwrap(findReturnKeyTextView(in: host.view))
        XCTAssertTrue(field.becomeFirstResponder())
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(field.isFirstResponder)
        XCTAssertTrue(field.isEditable)

        var syncResignDuringUpdate = false
        var syncFocusWriteDuringUpdate = false
        let token = NotificationCenter.default.addObserver(
            forName: UITextView.textDidEndEditingNotification,
            object: field,
            queue: nil
        ) { _ in
            if Thread.callStackSymbols.contains(where: { $0.contains("ReturnKeyTextEditor") && $0.contains("updateUIView") }) {
                syncResignDuringUpdate = true
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        model.onFocusWrite = { _, stack in
            if stack.contains(where: { $0.contains("ReturnKeyTextEditor") && $0.contains("updateUIView") }) {
                syncFocusWriteDuringUpdate = true
            }
        }

        model.enabled = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        XCTAssertFalse(syncResignDuringUpdate)
        XCTAssertFalse(syncFocusWriteDuringUpdate)

        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertFalse(field.isFirstResponder)
        XCTAssertFalse(field.isEditable)
        XCTAssertFalse(model.isFocused)
    }

    func testReturnKeyTextEditorRapidDisableThenReenableAndDismissStaySafe() throws {
        let model = HostedReturnKeyModel()
        let host = UIHostingController(rootView: HostedReturnKeyView(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let field = try XCTUnwrap(findReturnKeyTextView(in: host.view))
        XCTAssertTrue(field.becomeFirstResponder())
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        var endEditingCount = 0
        let token = NotificationCenter.default.addObserver(
            forName: UITextView.textDidEndEditingNotification,
            object: field,
            queue: nil
        ) { _ in
            endEditingCount += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        model.enabled = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        model.enabled = true
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(endEditingCount, 0)
        XCTAssertTrue(field.isFirstResponder)
        XCTAssertTrue(field.isEditable)

        // Dismantle while focused must not resign synchronously inside dismantleUIView.
        model.shown = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNil(field.delegate)
    }
}
