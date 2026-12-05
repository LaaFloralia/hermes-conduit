#if LAA_BUILD
import SwiftUI
import SafariServices

/// D-17: web (`http(s)`) and in-app (`hortensia://`, `laa://`) addresses in a
/// decision's summary, option detail, impact, and answer are tappable links.
/// Supports both bare URLs and explicit Markdown `[label](url)` links without
/// altering surrounding prose.
enum LAADecisionLinks {
    /// RFC-3986 ASCII URL characters only so adjacent Japanese/CJK prose or fullwidth
    /// punctuation never gets swallowed into a bare URL.
    private static let linkPattern = try! NSRegularExpression(
        pattern: #"\[([^\]\n]+)\]\(((?i:https?|hortensia|laa)://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)\)|((?i:https?|hortensia|laa)://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)"#
    )
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "。", "、", "，", "；", "：", "！", "？", "）", "」", "』"]

    private struct Match {
        let range: NSRange
        let displayLabel: String
        let url: URL
    }

    /// Supported web (`http(s)`) and in-app (`hortensia://`, `laa://`) addresses in `text`, without duplicates.
    static func urls(in text: String) -> [URL] {
        var seen = Set<URL>()
        return matches(in: text).map(\.url).filter { seen.insert($0).inserted }
    }

    /// The exact visible plain text produced by `attributed(_:)` (resolving Markdown `[label](url)`
    /// to `label`) so layout-mirroring layers wrap identically without exposing duplicate links.
    static func plainDisplayText(_ text: String) -> String {
        let found = matches(in: text)
        guard !found.isEmpty else { return text }
        let ns = text as NSString
        var output = ""
        var cursor = 0
        for match in found {
            if match.range.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            output += match.displayLabel
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length {
            output += ns.substring(from: cursor)
        }
        return output
    }

    /// `text` with each address carrying `.link`, accent colour, and an underline.
    static func attributed(_ text: String) -> AttributedString {
        let found = matches(in: text)
        guard !found.isEmpty else { return AttributedString(text) }
        let ns = text as NSString
        var result = AttributedString()
        var cursor = 0
        for match in found {
            if match.range.location > cursor {
                let plain = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                result.append(AttributedString(plain))
            }
            var linkText = AttributedString(match.displayLabel)
            linkText.link = match.url
            linkText.underlineStyle = .single
            linkText.foregroundColor = LAAColor.link
            result.append(linkText)
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length {
            result.append(AttributedString(ns.substring(from: cursor)))
        }
        return result
    }

    /// Whether `url` is a supported in-app Hortensia / LAA deep link.
    static func isSupportedAppLink(_ url: URL) -> Bool {
        if LAADriveDeepLink(url: url) != nil { return true }
        guard let scheme = url.scheme?.lowercased(), scheme == "hortensia" || scheme == "laa" else { return false }
        let host = (url.host ?? "").lowercased()
        return ["drive", "assets", "work", "today", "brain", "chat"].contains(host)
    }

    /// Whether `url` is a supported web (`http(s)`) or in-app (`hortensia://`, `laa://`) link.
    static func isSupportedURL(_ url: URL) -> Bool {
        if isSupportedAppLink(url) { return true }
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return url.host()?.isEmpty == false
    }

    /// VoiceOver's name for one link: 「リンクを開く example.com」.
    static func actionName(_ url: URL) -> String { "リンクを開く \(url.host() ?? url.absoluteString)" }

    private static func matches(in text: String) -> [Match] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var found: [Match] = []
        for match in linkPattern.matches(in: text, range: whole) {
            if match.range(at: 1).location != NSNotFound, match.range(at: 2).location != NSNotFound {
                let label = ns.substring(with: match.range(at: 1))
                let rawURL = ns.substring(with: match.range(at: 2))
                guard let url = URL(string: rawURL), isSupportedURL(url) else { continue }
                found.append(Match(range: match.range, displayLabel: label, url: url))
            } else if match.range(at: 3).location != NSNotFound {
                var range = match.range(at: 3)
                var token = ns.substring(with: range)
                while let last = token.last, trailingPunctuation.contains(last) {
                    if last == ")" && token.filter({ $0 == "(" }).count >= token.filter({ $0 == ")" }).count { break }
                    token.removeLast()
                    range.length -= 1
                }
                guard let url = URL(string: token), isSupportedURL(url) else { continue }
                let label = LAADriveDeepLink(url: url) != nil
                    ? LAADecisionTextFormatter.compactLinkLabel(for: url)
                    : token
                found.append(Match(range: range, displayLabel: label, url: url))
            }
        }
        return found
    }
}

/// A link waiting for the in-app browser.
struct LAADecisionBrowserPage: Identifiable { let id = UUID(); let url: URL }

/// Opens a decision's links: in-app Drive/app deep links dismiss any modal sheet and route
/// directly inside Hortensia; web links open in SFSafariViewController on iPhone.
struct LAADecisionLinkOpener: ViewModifier {
    @Binding var page: LAADecisionBrowserPage?
    var onAppLink: (() -> Void)? = nil

    /// The one rule for every way a link is opened (tap and VoiceOver action).
    @MainActor
    static func open(_ url: URL, page: Binding<LAADecisionBrowserPage?>, onAppLink: (() -> Void)? = nil) -> OpenURLAction.Result {
        if LAADecisionLinks.isSupportedAppLink(url) {
            if LAAWorkLinkRequest.shared.open(url) {
                onAppLink?()
                return .handled
            }
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return .discarded }
        #if targetEnvironment(macCatalyst)
        return .systemAction(url)
        #else
        page.wrappedValue = LAADecisionBrowserPage(url: url)
        return .handled
        #endif
    }

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in Self.open(url, page: $page, onAppLink: onAppLink) })
            .sheet(item: $page) { page in
                LAADecisionBrowser(url: page.url) { self.page = nil }
                    .presentationDetents([.large]).presentationDragIndicator(.visible)
            }
    }
}

private struct LAADecisionBrowser: UIViewControllerRepresentable {
    let url: URL
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.dismissButtonStyle = .close
        controller.delegate = context.coordinator
        controller.preferredControlTintColor = UIColor(LAAColor.link)
        // UI tests assert the presentation, never the page.
        controller.view.accessibilityIdentifier = "work.decision.browser"
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { onDone() }
    }
}

extension View {
    func laaDecisionLinks(_ page: Binding<LAADecisionBrowserPage?>, onAppLink: (() -> Void)? = nil) -> some View {
        modifier(LAADecisionLinkOpener(page: page, onAppLink: onAppLink))
    }
}
#endif
