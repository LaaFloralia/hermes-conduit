#if LAA_BUILD
import SwiftUI
import SafariServices

/// A strictly scheme-locked in-app Drive file link extracted from decision copy.
struct LAADecisionDriveLinkMatch: Equatable, Identifiable, Sendable {
    let link: LAADriveDeepLink
    let url: URL
    let label: String?

    var id: String {
        "\(link.account?.rawValue ?? ""):\(link.itemID ?? url.absoluteString)"
    }
}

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
        let rawMarkdownLabel: String?
        let url: URL
    }

    /// Supported web (`http(s)`) and in-app (`hortensia://`, `laa://`) addresses in `text`, without duplicates.
    static func urls(in text: String) -> [URL] {
        var seen = Set<URL>()
        return matches(in: text).map(\.url).filter { seen.insert($0).inserted }
    }

    /// Strictly scheme-locked validator for direct in-app Drive file links.
    /// Only `hortensia://drive` or `laa://drive` with explicit `account`, `itemID`,
    /// and `kind != .folder` qualify (never `https://`, never missing `account`, never folders).
    static func validatedDirectDriveFileLink(_ url: URL) -> LAADriveDeepLink? {
        guard let scheme = url.scheme?.lowercased(), scheme == "hortensia" || scheme == "laa" else { return nil }
        guard (url.host ?? "").lowercased() == "drive",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        guard let link = LAADriveDeepLink(url: url),
              link.account != nil,
              link.itemID != nil,
              link.kind != .folder else { return nil }
        return link
    }

    /// Extracts validated direct in-app Drive file links (`hortensia://drive` / `laa://drive`
    /// with explicit `account`, `itemID`, and `kind != .folder`), deduplicated by `(account, itemID)`
    /// while preserving sanitized Markdown labels (neutralizing spoofed or invisible-character labels).
    static func driveFileLinks(in text: String) -> [LAADecisionDriveLinkMatch] {
        var seen = Set<String>()
        var results: [LAADecisionDriveLinkMatch] = []
        for match in matches(in: text) {
            guard let link = validatedDirectDriveFileLink(match.url),
                  let account = link.account,
                  let itemID = link.itemID else { continue }
            let key = "\(account.rawValue):\(itemID)"
            guard seen.insert(key).inserted else { continue }
            let cleanLabel = match.rawMarkdownLabel.flatMap(sanitizedDirectLabel)
            results.append(LAADecisionDriveLinkMatch(link: link, url: match.url, label: cleanLabel))
        }
        return results
    }

    /// Returns a clean label for a direct Drive file link, or `nil` when the label looks like
    /// an address or contains invisible/bidi control characters.
    static func sanitizedDirectLabel(_ raw: String) -> String? {
        guard !LAADecisionTextFormatter.looksLikeAddress(raw) else { return nil }
        let cleaned = LAADecisionTextFormatter.withoutInvisible(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Whether `url` can be handed to `LAAWorkLinkRequest.shared.open(_:)`.
    static func canRouteAppLink(_ url: URL) -> Bool {
        if LAADriveDeepLink(url: url) != nil { return true }
        guard let scheme = url.scheme?.lowercased(), scheme == "hortensia" || scheme == "laa" else { return false }
        let host = (url.host ?? "").lowercased()
        let rootAlias = ["assets", "drive"].contains(host) && (url.path.isEmpty || url.path == "/") && url.query == nil
        return rootAlias || ["work", "today", "brain", "chat"].contains(host)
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
                let rawLabel = ns.substring(with: match.range(at: 1))
                let rawURL = ns.substring(with: match.range(at: 2))
                guard let url = URL(string: rawURL), isSupportedURL(url) else { continue }
                let safeLabel = LAADecisionTextFormatter.markdownLinkLabel(rawLabel, for: url)
                found.append(Match(range: match.range, displayLabel: safeLabel, rawMarkdownLabel: rawLabel, url: url))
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
                    : LAADecisionTextFormatter.withoutInvisible(token)
                found.append(Match(range: range, displayLabel: label, rawMarkdownLabel: nil, url: url))
            }
        }
        return found
    }
}

/// A link waiting for the in-app browser.
struct LAADecisionBrowserPage: Identifiable { let id = UUID(); let url: URL }

/// Opens a decision's links: validated in-app Drive file links present directly in place
/// via `onDriveFile` without dismissing the decision or switching tabs; other in-app links
/// dismiss any modal sheet first and schedule routing on the next main-actor tick;
/// web links open in SFSafariViewController on iPhone.
struct LAADecisionLinkOpener: ViewModifier {
    @Binding var page: LAADecisionBrowserPage?
    var onDriveFile: ((LAADriveDeepLink, URL) -> Void)? = nil
    var onAppLink: (() -> Void)? = nil

    /// The one rule for every way a link is opened (tap and VoiceOver action).
    @MainActor
    static func open(
        _ url: URL,
        page: Binding<LAADecisionBrowserPage?>,
        onDriveFile: ((LAADriveDeepLink, URL) -> Void)? = nil,
        onAppLink: (() -> Void)? = nil
    ) -> OpenURLAction.Result {
        if let onDriveFile, let driveFile = LAADecisionLinks.validatedDirectDriveFileLink(url) {
            onDriveFile(driveFile, url)
            return .handled
        }
        if LAADecisionLinks.isSupportedAppLink(url), LAADecisionLinks.canRouteAppLink(url) {
            onAppLink?()
            // Schedule tab routing on the next main-actor tick so sheet teardown finishes
            // before tab transition and never races `LAAAssetsView`'s deep-link resolution.
            Task { @MainActor in
                _ = LAAWorkLinkRequest.shared.open(url)
            }
            return .handled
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
            .environment(\.openURL, OpenURLAction { url in Self.open(url, page: $page, onDriveFile: onDriveFile, onAppLink: onAppLink) })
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
    func laaDecisionLinks(
        _ page: Binding<LAADecisionBrowserPage?>,
        onDriveFile: ((LAADriveDeepLink, URL) -> Void)? = nil,
        onAppLink: (() -> Void)? = nil
    ) -> some View {
        modifier(LAADecisionLinkOpener(page: page, onDriveFile: onDriveFile, onAppLink: onAppLink))
    }
}
#endif
