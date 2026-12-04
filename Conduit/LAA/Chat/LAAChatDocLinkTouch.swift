#if LAA_BUILD
import UIKit

/// Touch and scroll for Chat → Doc links (LAAChatDocLinks).
enum LAAChatDocLinkTouch {
    /// The glyph rects of every run carrying `key` (`.link`, or a Doc
    /// link's own attribute) in `textView`, in `space`'s coordinates. Uses
    /// UITextInput geometry, which keeps a TextKit 2 view on TextKit 2.
    static func linkRects(in textView: UITextView, space: UIView,
                          key: NSAttributedString.Key = .link) -> [(rect: CGRect, url: URL)] {
        let text = textView.attributedText ?? NSAttributedString()
        guard text.length > 0 else { return [] }
        var result: [(rect: CGRect, url: URL)] = []
        text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)),
                  let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                  let end = textView.position(from: start, offset: range.length),
                  let textRange = textView.textRange(from: start, to: end) else { return }
            for selection in textView.selectionRects(for: textRange) where !selection.rect.isEmpty {
                result.append((rect: textView.convert(selection.rect, to: space), url: url))
            }
        }
        return result
    }

    /// Whether the text holds a Doc link at all: cheap enough for hit tests.
    static func hasDocLink(_ text: NSAttributedString?) -> Bool {
        guard let text, text.length > 0 else { return false }
        var found = false
        text.enumerateAttribute(LAAChatDocLinks.attribute, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }

    // MARK: Heading

    /// Scrolls the editor around `view` so the heading `anchor` sits at the
    /// top. Looks through every Markdown text view of the scroll view (a
    /// table splits a note into several). False until one is laid out.
    @MainActor
    static func revealHeading(_ anchor: String, near view: UIView) -> Bool {
        guard let scroll = enclosingScrollView(of: view) else { return false }
        for textView in textViews(in: scroll) {
            let text = textView.text ?? ""
            guard let offset = LAAChatDocLinks.headingOffset(in: text, anchor: anchor) ?? plainHeadingOffset(in: text, anchor: anchor),
                  let position = textView.position(from: textView.beginningOfDocument, offset: offset) else { continue }
            textView.layoutIfNeeded()
            let caret = textView.caretRect(for: position)
            guard !caret.isNull, !caret.isInfinite else { continue }
            let rect = textView.convert(caret, to: scroll)
            let top = -scroll.adjustedContentInset.top
            let maxY = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let y = min(max(top, rect.minY - 16 - scroll.adjustedContentInset.top), maxY)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
            return true
        }
        return false
    }

    /// A heading drawn without its `#` marks: the first line equal to it.
    private static func plainHeadingOffset(in text: String, anchor: String) -> Int? {
        let wanted = anchor.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping.lowercased()
        var offset = 0
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).precomposedStringWithCanonicalMapping.lowercased() == wanted {
                return offset
            }
            offset += (line as NSString).length + 1
        }
        return nil
    }

    private static func enclosingScrollView(of view: UIView) -> UIScrollView? {
        var current = view.superview
        while let candidate = current {
            if let scroll = candidate as? UIScrollView, !(scroll is UITextView) { return scroll }
            current = candidate.superview
        }
        return nil
    }

    private static func textViews(in root: UIView) -> [UITextView] {
        var found: [UITextView] = []
        var stack: [UIView] = [root]
        while let view = stack.popLast() {
            if let textView = view as? UITextView { found.append(textView); continue }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found.sorted { $0.convert(CGPoint.zero, to: root).y < $1.convert(CGPoint.zero, to: root).y }
    }
}

/// A text host that can show Doc links (SelectableTextViewHostView).
@MainActor protocol LAAChatDocLinkHost: UIView {
    /// The laid-out text view, mounted if needed; nil when it has no Doc link.
    func docLinkTextView() -> UITextView?
    func openDocLink(_ url: URL)
}

/// One tap recognizer per window, driven by this shared handler. A tap on a
/// Doc link's glyphs, or within its 44 pt band, opens the note in Doc; a tap
/// on another link's glyphs stays the text view's own. On
/// the window because a one-line text's view is shorter than 44 pt and
/// SwiftUI hit-tests only inside its frame.
@MainActor
final class LAAChatDocLinkTapRecognizer: NSObject, UIGestureRecognizerDelegate {
    static let shared = LAAChatDocLinkTapRecognizer()
    private let hosts = NSHashTable<UIView>.weakObjects()
    private var pending: (host: LAAChatDocLinkHost, url: URL)?

    static func register(_ host: LAAChatDocLinkHost) {
        shared.hosts.add(host)
        guard let window = host.window,
              !(window.gestureRecognizers ?? []).contains(where: { $0.delegate === shared }) else { return }
        let tap = UITapGestureRecognizer(target: shared, action: #selector(fire(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = shared
        window.addGestureRecognizer(tap)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        pending = nil
        guard let window = gestureRecognizer.view else { return false }
        let point = gestureRecognizer.location(in: window)
        for case let host as LAAChatDocLinkHost in hosts.allObjects where host.window === window && !host.isHidden && host.alpha > 0.01 {
            let frame = host.convert(host.bounds, to: window)
            guard LAAChatDocLinks.touchArea(frame).contains(point) || frame.insetBy(dx: 0, dy: -22).contains(point),
                  let textView = host.docLinkTextView() else { continue }
            // A tap on another link's glyphs belongs to that text view.
            let links = LAAChatDocLinkTouch.linkRects(in: textView, space: window)
            if links.contains(where: { $0.rect.contains(point) }) { return false }
            let docLinks = LAAChatDocLinkTouch.linkRects(in: textView, space: window, key: LAAChatDocLinks.attribute)
            if let url = LAAChatDocLinks.url(near: point, links: docLinks) {
                pending = (host, url)
                return true
            }
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func fire(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let pending else { return }
        self.pending = nil
        pending.host.openDocLink(pending.url)
    }
}

extension SelectableTextViewHostView: LAAChatDocLinkHost {
    func docLinkTextView() -> UITextView? {
        guard LAAChatDocLinkTouch.hasDocLink(textView?.attributedText ?? canvas?.text) else { return nil }
        return mountTextViewForTouch()
    }

    /// Always Doc, wherever the text is drawn (a surface's own link
    /// handler would read a vault-relative path against its own folder).
    func openDocLink(_ url: URL) {
        guard let target = LAAChatDocLinks.target(for: url) else { return }
        LAASearchRouter.shared.openDoc(target)
    }
}
#endif
