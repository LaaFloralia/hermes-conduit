//
//  ReturnKeyTextView.swift
//  Conduit
//
//  The hardware-keyboard Return shortcut (Settings > Chat > Keyboard >
//  Return key sends) for every composer: the chat composer's
//  ImagePasteTextView, a group room's field and the full editor. The text
//  view only classifies the keystroke; ComposerReturnKey owns the
//  send-vs-newline decision and the composer owns the action.
//

import SwiftUI
import UIKit

class ReturnKeyTextView: UITextView {
    // Two routes reach the shortcut. A Return key command that takes
    // priority over the text system: on a Mac (the iPad app on macOS) the
    // text view's own Return handling runs before pressesBegan would see
    // the press, so the command is the route there. pressesBegan stays for
    // what the command doesn't cover (keypad Enter, Shift read from the
    // press). The software keyboard's Return key produces neither, so it
    // keeps its newline.
    var returnKeySends = false
    var canSubmitFromReturn = false
    var onSubmitFromReturn: (() -> Bool)?
    /// Ground-truth Shift state folded from the keyboard's own Shift press
    /// events. Some Bluetooth keyboards report chord modifiers with a lag on
    /// the event/key modifier surfaces, so the physical Shift press itself is
    /// tracked as well. Left and right Shift are tracked independently so a
    /// released key cannot clear a still-held second Shift.
    private var heldShiftKeys: Set<UIKeyboardHIDUsage> = []
    private var hardwareShiftHeld: Bool { !heldShiftKeys.isEmpty }
    /// Set while the Return key command has just acted, so the same
    /// keystroke reaching pressesBegan too isn't handled twice.
    private var returnTakenByKeyCommand = false

    private static let returnKeyCommand: UIKeyCommand = {
        // Plain Return only: Shift-Return doesn't match it and keeps the
        // text system's newline.
        let command = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(returnKeyCommandPressed))
        command.wantsPriorityOverSystemBehavior = true
        return command
    }()

    /// Shift-Return while the shortcut is on: a newline put in by the view
    /// itself. Forwarded to the text system, the shifted press inserted
    /// nothing on iOS (2026-11-23, the LAA 16 Pro Max simulator with a
    /// hardware key event), so Return could send but no new line could be
    /// started. With the option off, or while the IME holds marked text, the
    /// command declines and the text system keeps the press.
    private static let shiftReturnKeyCommand: UIKeyCommand = {
        let command = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(shiftReturnKeyCommandPressed))
        command.wantsPriorityOverSystemBehavior = true
        return command
    }()

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [Self.returnKeyCommand, Self.shiftReturnKeyCommand]
    }

    /// Whether Shift-Return is this view's own newline. Internal for tests.
    func shiftReturnInsertsNewline(hasMarkedText: Bool) -> Bool {
        returnKeySends && onSubmitFromReturn != nil && isEditable && !hasMarkedText
    }

    @objc func shiftReturnKeyCommandPressed() {
        returnTakenByKeyCommand = true
        DispatchQueue.main.async { [weak self] in self?.returnTakenByKeyCommand = false }
        insertText("\n")
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(shiftReturnKeyCommandPressed) {
            return shiftReturnInsertsNewline(hasMarkedText: markedTextRange != nil)
        }
        if action == #selector(returnKeyCommandPressed) {
            // Declining hands Return back to the text system: a newline,
            // or the IME confirming its candidate. A Shift the key command
            // carries counts even when no Shift press reached this view.
            if (sender as? UIKeyCommand)?.modifierFlags.contains(.shift) == true { return false }
            return returnKeyCommandApplies
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Whether the Return key command takes this press. Internal so tests
    /// can check the gate without a key event.
    var returnKeyCommandApplies: Bool {
        returnKeyCommandApplies(hasMarkedText: markedTextRange != nil)
    }

    func returnKeyCommandApplies(hasMarkedText: Bool) -> Bool {
        // Only the first responder's commands are asked, so the field
        // being typed in is the one that sends.
        onSubmitFromReturn != nil
            && ComposerReturnKey.decision(
                returnKeySends: returnKeySends,
                shiftPressed: hardwareShiftHeld,
                hasMarkedText: hasMarkedText,
                canSubmit: canSubmitFromReturn
            ) == .submit
    }

    @objc func returnKeyCommandPressed() {
        returnTakenByKeyCommand = true
        DispatchQueue.main.async { [weak self] in self?.returnTakenByKeyCommand = false }
        // The composer turned it down after all: the press is still a
        // newline, as it would have been without the shortcut.
        if !(onSubmitFromReturn?() ?? false) {
            insertText("\n")
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        foldHardwareShift(presses, pressed: true)
        var forwarding = presses
        if let returnPress = presses.first(where: { Self.isReturnKeyPress($0) }) {
            if returnTakenByKeyCommand {
                forwarding.remove(returnPress)
            } else {
                let shiftPressed = hardwareShiftHeld
                    || Self.shiftIsPressed(event: event, key: returnPress.key)
                    || Self.shiftIsHeld(in: event?.allPresses ?? [])
                // Consume only the Return press, and only when the composer
                // actually acted. Every other case (setting off, Shift-Return,
                // marked text / IME composition, non-submittable composer,
                // declined callback) is forwarded with the remaining presses so
                // UIKit's normal text-input behavior is preserved.
                if handleReturnKeyPress(shiftPressed: shiftPressed) {
                    forwarding.remove(returnPress)
                } else if shiftPressed, shiftReturnInsertsNewline(hasMarkedText: markedTextRange != nil) {
                    // The key command did not take it: the same newline here.
                    insertText("\n")
                    forwarding.remove(returnPress)
                }
            }
        }
        if !forwarding.isEmpty {
            super.pressesBegan(forwarding, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        foldHardwareShift(presses, pressed: false)
        if presses.contains(where: { Self.isReturnKeyPress($0) }) { returnTakenByKeyCommand = false }
        // Forward the original set: UIKit tracks press lifecycle across the
        // whole sequence, not just the keys this shortcut cares about.
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // A cancelled sequence (e.g. the system ends chord tracking) must
        // release tracked Shift state exactly like a normal key-up, or the
        // shortcut would keep believing Shift is held.
        foldHardwareShift(presses, pressed: false)
        if presses.contains(where: { Self.isReturnKeyPress($0) }) { returnTakenByKeyCommand = false }
        // Forward the original set: UIKit tracks press lifecycle across the
        // whole sequence, not just the keys this shortcut cares about.
        super.pressesCancelled(presses, with: event)
    }

    /// Whether any currently-down Shift press exists anywhere in the press
    /// event. Covers keyboards that deliver the Shift key-down in a separate,
    /// later event than Return, where the per-press modifiers and the local
    /// fold would not yet show the chord.
    static func shiftIsHeld(in presses: Set<UIPress>) -> Bool {
        presses.contains { press in
            press.key?.keyCode == .keyboardLeftShift || press.key?.keyCode == .keyboardRightShift
        }
    }

    override func resignFirstResponder() -> Bool {
        // A focus change mid-chord means the key-up will go to a different
        // responder; drop the tracked Shift so the next plain Return is not
        // misread as Shift-Return.
        heldShiftKeys.removeAll()
        return super.resignFirstResponder()
    }

    /// Folds physical Shift presses into the tracked chord state. Cancellations
    /// are treated like key-ups: the press is no longer held either way.
    private func foldHardwareShift(_ presses: Set<UIPress>, pressed: Bool) {
        heldShiftKeys = Self.updatedShiftState(
            heldShiftKeys,
            keyCodes: Set(presses.compactMap { $0.key?.keyCode }),
            isPressed: pressed
        )
    }

    /// Pure Shift-chord state transition over key codes, extracted so the
    /// begin/end/cancel bookkeeping is unit-testable without synthesizing
    /// UIPress events. Unknown key codes are ignored; cancellations and
    /// key-ups both release their keys.
    static func updatedShiftState(
        _ held: Set<UIKeyboardHIDUsage>,
        keyCodes: Set<UIKeyboardHIDUsage>,
        isPressed: Bool
    ) -> Set<UIKeyboardHIDUsage> {
        let shiftCodes: Set<UIKeyboardHIDUsage> = [.keyboardLeftShift, .keyboardRightShift]
        let touched = keyCodes.intersection(shiftCodes)
        return isPressed ? held.union(touched) : held.subtracting(touched)
    }

    /// Applies the Return shortcut policy for one Return key press and
    /// reports whether the press was consumed as a submit. While the text
    /// view holds IME marked text, Return belongs to the composition and the
    /// shortcut always declines. Consumption additionally requires the
    /// composer's callback to report that it acted; anything else returns
    /// false so the caller forwards the press. Internal so tests can drive
    /// the exact pressesBegan branch without synthesizing UIPress or UIKey
    /// events (neither exposes an initializer).
    @discardableResult
    func handleReturnKeyPress(shiftPressed: Bool) -> Bool {
        handleReturnKeyPress(shiftPressed: shiftPressed, hasMarkedText: markedTextRange != nil)
    }

    /// Test seam for the same decision path with the marked-text state passed
    /// explicitly, since a live IME composition cannot be synthesized in unit
    /// tests.
    func handleReturnKeyPress(shiftPressed: Bool, hasMarkedText: Bool) -> Bool {
        let decision = ComposerReturnKey.decision(
            returnKeySends: returnKeySends,
            shiftPressed: shiftPressed,
            hasMarkedText: hasMarkedText,
            canSubmit: canSubmitFromReturn
        )
        guard decision == .submit, let onSubmit = onSubmitFromReturn else { return false }
        return onSubmit()
    }

    /// Pure keystroke classification for hardware Return presses. Covers the
    /// main Return key plus the keypad/alternate Enter keys on extended
    /// keyboards, so every physical Enter variant behaves consistently.
    static func isReturnKeyPress(_ press: UIPress) -> Bool {
        guard let keyCode = press.key?.keyCode else { return false }
        return keyCode == .keyboardReturnOrEnter
            || keyCode == .keyboardReturn
            || keyCode == .keypadEnter
    }

    /// Shift detection for a Return press. UIPressesEvent and UIKey can
    /// report modifiers independently, so both sources are consulted; either
    /// reporting Shift means the user wants a newline.
    static func shiftIsPressed(event: UIPressesEvent?, key: UIKey?) -> Bool {
        (event?.modifierFlags.contains(.shift) ?? false)
            || (key?.modifierFlags.contains(.shift) ?? false)
    }
}

/// A plain multi-line field with the Return shortcut, for the composers
/// that had SwiftUI's TextField or TextEditor, which give no way to tell a
/// hardware Return from the on-screen one: a group room's field and the
/// full editor. With `maxLines`, it grows with its text up to that many
/// lines and then scrolls; without, it fills the space it's given.
struct ReturnKeyTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var enabled = true
    var accessibilityLabel: String
    var accessibilityIdentifier: String?
    var textInsets: UIEdgeInsets = .zero
    var maxLines: Int?
    var minLines = 1
#if LAA_BUILD
    var onMeasuredLines: ((Int) -> Void)? = nil
    var onCompositionChanged: ((Bool) -> Void)? = nil
#endif
    var inputTextSize: ChatTextSize = .larger
    /// A revision distinguishes intentional replacements from a lagging
    /// binding echo while UIKit is composing text.
    var programmaticRevision: UInt64? = nil
    @AppStorage(ComposerReturnKey.preferenceKey) private var returnKeySends = ComposerReturnKey.sendsByDefault
    /// Whether the composer's Send (or dictation's Stop in its place) can
    /// act now; Return falls back to a newline when it can't.
    var canSubmitFromReturn: Bool
    /// Sends, and reports whether anything was done.
    var onSubmitFromReturn: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ReturnKeyTextView {
        let view = ReturnKeyTextView()
        view.delegate = context.coordinator
        view.isEditable = enabled
        view.font = ChatTypography.inputFont(for: view.traitCollection, size: inputTextSize)
        view.adjustsFontForContentSizeCategory = false
        view.backgroundColor = .clear
        view.textColor = .label
#if LAA_BUILD
        view.tintColor = UIColor(LAAColor.link)
#else
        view.tintColor = .systemOrange
#endif
        view.textContainer.lineFragmentPadding = 0
        view.textContainerInset = textInsets
        view.keyboardDismissMode = .interactive
        view.text = text
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configure(view, context: context)
        return view
    }

    func updateUIView(_ uiView: ReturnKeyTextView, context: Context) {
        context.coordinator.isUpdatingUIView = true
        defer { context.coordinator.isUpdatingUIView = false }
        context.coordinator.parent = self
        context.coordinator.isActive = true
        context.coordinator.apply(text: text, to: uiView, hasMarkedText: uiView.markedTextRange != nil)
        configure(uiView, context: context)
        context.coordinator.scheduleFocusSync(on: uiView)
    }

    static func dismantleUIView(_ uiView: ReturnKeyTextView, coordinator: Coordinator) {
        coordinator.deactivate(textView: uiView)
    }

    private func configure(_ view: ReturnKeyTextView, context: Context) {
        updateTypography(view)
        view.accessibilityLabel = accessibilityLabel
        view.accessibilityIdentifier = accessibilityIdentifier
        view.returnKeySends = returnKeySends
        view.canSubmitFromReturn = canSubmitFromReturn
        view.onSubmitFromReturn = onSubmitFromReturn
    }

    /// UITextView font assignments can reset attributes under an active IME.
    /// Apply a changed size only after the marked text has committed.
    func updateTypography(_ view: ReturnKeyTextView) {
        guard view.markedTextRange == nil else { return }
        let font = ChatTypography.inputFont(for: view.traitCollection, size: inputTextSize)
        if view.font != font { view.font = font; view.invalidateIntrinsicContentSize() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ReturnKeyTextView, context: Context) -> CGSize? {
        guard let maxLines else { return nil }
        guard let font = uiView.font else { return nil }
        let width = proposal.width ?? uiView.bounds.width
        let insets = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        let minimum = ceil(font.lineHeight * CGFloat(max(1, minLines)) + insets)
        // Not laid out yet: retain the requested minimum.
        guard width > 0 else { return CGSize(width: width, height: minimum) }
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
#if LAA_BUILD
        let lines = max(1, Int(((fitting - insets) / font.lineHeight).rounded()))
        if context.coordinator.measuredLines != lines {
            context.coordinator.measuredLines = lines
            let coordinator = context.coordinator
            DispatchQueue.main.async { [weak coordinator] in
                guard let coordinator, coordinator.isActive else { return }
                coordinator.parent.onMeasuredLines?(lines)
            }
        }
#endif
        let cap = ceil(font.lineHeight * CGFloat(maxLines) + insets)
        let scrolls = fitting > cap
        if uiView.isScrollEnabled != scrolls {
            DispatchQueue.main.async { [weak uiView] in
                uiView?.isScrollEnabled = scrolls
            }
        }
        return CGSize(width: width, height: max(minimum, min(ceil(fitting), cap)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ReturnKeyTextEditor
        var isActive = true
        var isUpdatingUIView = false
        private var focusSyncScheduled = false
#if LAA_BUILD
        var measuredLines = 0
#endif

        /// A change made elsewhere while the IME was composing. It lands
        /// once the composition ends, never replacing it mid-way.
        private(set) var pendingText: String?
        /// The text the field last reported. A binding equal to it is that
        /// report's echo, possibly behind typing still in flight, never a
        /// change made elsewhere (#333).
        private var lastReportedText: String?
        private var appliedRevision: UInt64?
        private var pendingRevision: UInt64?

        init(_ parent: ReturnKeyTextEditor) {
            self.parent = parent
            self.appliedRevision = parent.programmaticRevision
        }

        func scheduleFocusSync(on textView: UITextView) {
            let desiredEnabled = parent.enabled
            let desiredFocus = desiredEnabled && parent.isFocused
            let needsEditability = textView.isEditable != desiredEnabled
            let needsFocus = desiredFocus != textView.isFirstResponder
            guard !focusSyncScheduled, needsEditability || needsFocus else { return }
            focusSyncScheduled = true
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self else { return }
                self.focusSyncScheduled = false
                guard self.isActive, let textView else { return }
                let latestEnabled = self.parent.enabled
                if !latestEnabled {
                    if textView.isFirstResponder {
                        _ = textView.resignFirstResponder()
                    }
                    guard self.isActive else { return }
                    if self.parent.enabled {
                        self.scheduleFocusSync(on: textView)
                        return
                    }
                    if textView.isEditable {
                        textView.isEditable = false
                        textView.invalidateIntrinsicContentSize()
                    }
                    if !textView.isFirstResponder, self.parent.isFocused {
                        self.parent.isFocused = false
                    }
                    return
                }
                if !textView.isEditable {
                    textView.isEditable = true
                    textView.invalidateIntrinsicContentSize()
                }
                if self.parent.isFocused {
                    if !textView.isFirstResponder, textView.window != nil {
                        _ = textView.becomeFirstResponder()
                    }
                } else if textView.isFirstResponder {
                    _ = textView.resignFirstResponder()
                }
            }
        }

        func deactivate(textView: ReturnKeyTextView) {
            isActive = false
            isUpdatingUIView = false
            focusSyncScheduled = false
            pendingText = nil
            pendingRevision = nil
            textView.delegate = nil
            textView.onSubmitFromReturn = nil
            textView.canSubmitFromReturn = false
            if textView.isFirstResponder {
                DispatchQueue.main.async { [weak textView] in
                    guard let textView, textView.isFirstResponder else { return }
                    _ = textView.resignFirstResponder()
                }
            }
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard isActive else { return false }
            if parent.enabled { return true }
            return textView.markedTextRange != nil
        }

        /// A change made elsewhere (dictation, a quote, a mention, a send
        /// clearing the field) goes into the field, the cursor after it.
        /// Internal, with the IME state passed in, for tests.
        func apply(text: String, to textView: UITextView, hasMarkedText: Bool) {
            if let revision = parent.programmaticRevision {
                guard revision != appliedRevision else { return }
                if hasMarkedText {
                    if pendingRevision == revision { return }
                    pendingText = text
                    pendingRevision = revision
                    return
                }
                pendingText = nil
                pendingRevision = nil
                appliedRevision = revision
                guard textView.text != text else { return }
                lastReportedText = text
                textView.text = text
                textView.selectedRange = NSRange(location: (text as NSString).length, length: 0)
                textView.invalidateIntrinsicContentSize()
                return
            }
            guard textView.text != text, text != lastReportedText else { return }
            if hasMarkedText {
                // The binding also echoes the composition itself; only a
                // text that isn't the field's is a change made elsewhere.
                pendingText = text
                return
            }
            pendingText = nil
            lastReportedText = text
            textView.text = text
            textView.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChange(_ textView: UITextView) {
            guard isActive else { return }
            textDidChange(in: textView, hasMarkedText: textView.markedTextRange != nil)
        }

        func textDidChange(in textView: UITextView, hasMarkedText: Bool) {
            guard isActive else { return }
#if LAA_BUILD
            defer { parent.onCompositionChanged?(hasMarkedText) }
#endif
            if !hasMarkedText, let pending = pendingText {
                // The composition ended: the change made meanwhile wins.
                // Spent first, so one already in place can't linger.
                pendingText = nil
                apply(text: pending, to: textView, hasMarkedText: false)
                parent.text = pending
                return
            }
            if !hasMarkedText { pendingText = nil; pendingRevision = nil }
            lastReportedText = textView.text
            parent.text = textView.text
            if !hasMarkedText, let view = textView as? ReturnKeyTextView {
                parent.updateTypography(view)
            }
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            guard isActive else { return }
            publishFocus(true, for: textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            guard isActive else { return }
            publishFocus(false, for: textView)
#if LAA_BUILD
            if isUpdatingUIView {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isActive else { return }
                    self.parent.onCompositionChanged?(false)
                }
            } else {
                parent.onCompositionChanged?(false)
            }
#endif
        }

        private func publishFocus(_ focused: Bool, for textView: UITextView) {
            guard parent.isFocused != focused else { return }
            if isUpdatingUIView {
                DispatchQueue.main.async { [weak self, weak textView] in
                    guard let self, self.isActive, let textView else { return }
                    let liveFocus = textView.isFirstResponder
                    if self.parent.isFocused != liveFocus { self.parent.isFocused = liveFocus }
                }
                return
            }
            parent.isFocused = focused
        }
    }
}
