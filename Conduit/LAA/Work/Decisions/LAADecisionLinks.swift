#if LAA_BUILD
import SwiftUI
import SafariServices

/// D-17: web addresses in a decision's summary, option detail and impact are
/// links. Only http(s) is detected; the text itself is never parsed as
/// Markdown, so an agent's words show exactly as written.
enum LAADecisionLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let appLinkPattern = try! NSRegularExpression(pattern: #"(?:hortensia|laa)://[A-Za-z0-9_\-./?=&%+]+"#)
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "。", "、", "，", "；", "：", "！", "？", "）", "」", "』"]

    /// Supported web (`http(s)`) and in-app (`hortensia://`, `laa://`) addresses in `text`, without duplicates.
    static func urls(in text: String) -> [URL] {
        var seen = Set<URL>()
        return matches(in: text).map(\.url).filter { seen.insert($0).inserted }
    }

    /// `text` with each address carrying `.link`, accent colour, and an underline.
    static func attributed(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for match in matches(in: text) {
            guard let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].link = match.url
            result[lower..<upper].underlineStyle = .single
            result[lower..<upper].foregroundColor = LAAColor.link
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

    /// VoiceOver's name for one link: 「リンクを開く example.com」.
    static func actionName(_ url: URL) -> String { "リンクを開く \(url.host() ?? url.absoluteString)" }

    private static func matches(in text: String) -> [(range: NSRange, url: URL)] {
        guard !text.isEmpty else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        var found: [(range: NSRange, url: URL)] = detector?.matches(in: text, range: whole).compactMap { match in
            guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  url.host()?.isEmpty == false else { return nil }
            return (match.range, url)
        } ?? []
        let ns = text as NSString
        for match in appLinkPattern.matches(in: text, range: whole) {
            var range = match.range
            var token = ns.substring(with: range)
            while let last = token.last, trailingPunctuation.contains(last) {
                token.removeLast()
                range.length -= 1
            }
            guard let url = URL(string: token), isSupportedAppLink(url) else { continue }
            found.append((range, url))
        }
        return found.sorted { $0.range.location < $1.range.location }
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
