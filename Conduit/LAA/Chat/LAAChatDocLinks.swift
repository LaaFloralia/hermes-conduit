#if LAA_BUILD
import CoreGraphics
import Foundation

/// The two document roots Doc manages: the owner's Brain vault and HQ.
enum LAADocRoot: String, Equatable, Hashable, CaseIterable {
    case brain
    case hq

    /// The top-level folder name Doc shows for the root.
    var folderName: String { self == .brain ? "Brain" : "HQ" }
}

/// A Doc note a chat link names: its root, its path inside that root, and an
/// optional heading. Only built through `LAAChatDocLinks`, which refuses
/// traversal, hidden parts and anything outside Brain and HQ.
struct LAADocTarget: Equatable, Hashable {
    let root: LAADocRoot
    /// Root-relative, NFC, never empty, never `..`, `.` or a hidden part.
    let path: String
    let anchor: String?

    var basename: String { (path as NSString).lastPathComponent }
}

/// Chat → Doc file links (owner 2026-12-04: a Brain/HQ file named in a chat
/// opens in the Doc tab). Recognises `file:///Users/<name>/Brain/…`,
/// `/Users/<name>/hq/…`, `~/Brain/…`, vault-relative `Brain/…` and `HQ/…`
/// paths, this layer's `laa://doc` link and the chat's own `conduit://file`
/// path links, with an optional `#heading`. Everything else (web pages,
/// other folders, traversal) is left to the existing routes.
enum LAAChatDocLinks {
    static let scheme = "laa"
    static let host = "doc"
    static let maxPathLength = 1024
    static let noteTypes: Set<String> = ["md", "markdown"]
    /// A drawn Doc link carries its URL here instead of `.link`: the text
    /// view's link style underlines every link or none, and a Doc link alone
    /// takes the 1 px underline. LAAChatDocLinkTapRecognizer opens it.
    static let attribute = NSAttributedString.Key("LAAChatDocLink")

    // MARK: Reading a link

    /// The Doc note `url` names, or nil when it is not a managed note.
    static func target(for url: URL) -> LAADocTarget? {
        let scheme = url.scheme?.lowercased()
        switch scheme {
        case "http", "https", "mailto", "tel", "sms":
            return nil
        case .some(Self.scheme):
            guard url.host?.lowercased() == host,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let rawRoot = components.queryItems?.first(where: { $0.name == "root" })?.value,
                  let root = LAADocRoot(rawValue: rawRoot.lowercased()),
                  let path = components.queryItems?.first(where: { $0.name == "path" })?.value else { return nil }
            return validated(root: root, relative: path, anchor: anchor(fromFragment: components.fragment))
        case "conduit":
            // The chat's own path links (`WorkspacePathLinks`): a Brain/HQ
            // path opens in Doc instead of the Folder tab.
            guard url.host?.lowercased() == "file",
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let path = components.queryItems?.first(where: { $0.name == "path" })?.value else { return nil }
            return target(forPath: path, fragment: components.fragment)
        case "file":
            guard url.host == nil || url.host == "" || url.host?.lowercased() == "localhost" else { return nil }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            return target(forPath: url.path, fragment: components?.fragment)
        case nil:
            // A Markdown link written as a bare path: `[x](Brain/a.md#見出し)`.
            guard url.host == nil else { return nil }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = components?.path.removingPercentEncoding ?? url.path
            return target(forPath: path, fragment: components?.fragment)
        default:
            return nil
        }
    }

    /// The Doc note a written path names (`/Users/<name>/Brain/a.md`,
    /// `~/hq/b.md`, `Brain/a.md#見出し`, `file://…`), or nil.
    static func target(forPath raw: String, fragment: String? = nil) -> LAADocTarget? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxPathLength else { return nil }
        var fragment = fragment
        if text.lowercased().hasPrefix("file://") {
            text = String(text.dropFirst("file://".count))
            if text.lowercased().hasPrefix("localhost/") { text = String(text.dropFirst("localhost".count)) }
        }
        if fragment == nil, let hash = text.firstIndex(of: "#") {
            fragment = String(text[text.index(after: hash)...])
            text = String(text[..<hash])
        }
        // Percent escapes from a `file://` link or a Markdown destination.
        if text.contains("%") {
            guard let decoded = text.removingPercentEncoding else { return nil }
            text = decoded
        }
        var parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.first == "~" {
            parts.removeFirst()
        } else if parts.first == "" {
            // Absolute: only a home folder, `/Users/<name>/…`.
            guard parts.count > 3, parts[1] == "Users", isSafePart(parts[2]) else { return nil }
            parts.removeFirst(3)
        }
        guard parts.count >= 2, let root = root(named: parts[0]) else { return nil }
        return validated(root: root, relative: parts.dropFirst().joined(separator: "/"), anchor: anchor(fromFragment: fragment))
    }

    private static func root(named name: String) -> LAADocRoot? {
        switch name.lowercased() {
        case "brain": return .brain
        case "hq": return .hq
        default: return nil
        }
    }

    /// The root-relative path, refused when it climbs, hides, or is not a note.
    static func validated(root: LAADocRoot, relative raw: String, anchor: String?) -> LAADocTarget? {
        let relative = raw.precomposedStringWithCanonicalMapping
        guard !relative.isEmpty, relative.count <= maxPathLength,
              !relative.hasPrefix("/"), !relative.contains("\\"),
              relative.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy(isSafePart) else { return nil }
        let ext = (relative as NSString).pathExtension.lowercased()
        guard noteTypes.contains(ext), (parts.last?.count ?? 0) > ext.count + 1 else { return nil }
        return LAADocTarget(root: root, path: relative, anchor: anchor)
    }

    private static func isSafePart(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".." && !part.hasPrefix(".")
            && part.trimmingCharacters(in: .whitespaces) == part
    }

    /// `#見出し` → `見出し`; a line fragment (`#L42`) is not a heading.
    static func anchor(fromFragment fragment: String?) -> String? {
        guard let fragment, !fragment.isEmpty else { return nil }
        let decoded = (fragment.removingPercentEncoding ?? fragment).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty, decoded.count <= 256 else { return nil }
        if decoded.hasPrefix("L"), decoded.dropFirst().allSatisfy({ $0.isNumber || $0 == "C" }), decoded.count > 1 { return nil }
        if decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return nil }
        return decoded
    }

    // MARK: Writing a link

    /// `laa://doc?root=brain&path=Inbox/a.md#見出し`.
    static func url(for target: LAADocTarget) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "root", value: target.root.rawValue),
                                 URLQueryItem(name: "path", value: target.path)]
        components.fragment = target.anchor
        // `+` reads as a space on some query parsers; keep it literal.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// What the link shows: the file name, and the heading after it.
    static func label(for target: LAADocTarget) -> String {
        guard let anchor = target.anchor else { return target.basename }
        return target.basename + " › " + anchor
    }

    // MARK: Finding paths in chat text

    struct Match: Equatable {
        let range: NSRange
        let target: LAADocTarget
    }

    /// A Brain/HQ note path in prose. Unicode file names are allowed (the
    /// owner's notes are Japanese); a path never starts after an ASCII word
    /// or another folder, and ends at `.md`/`.markdown` before an ASCII word
    /// character. Japanese sentence marks and brackets end it.
    private static let stop = #"\s`"'<>()\[\]{}|（）「」『』【】〈〉《》、。，,；;！!？?"#
    private static let pathPattern = try! NSRegularExpression(pattern:
        #"(?<![A-Za-z0-9_./~:%@\-])((?:file://)?(?:/Users/[A-Za-z0-9_.\-]+/|~/)?(?:Brain|brain|HQ|hq)/[^"# + stop + #"]+?\.(?:md|markdown))(?:#([^"# + stop + #"#]+))?(?![A-Za-z0-9_])"#)

    /// The managed notes plain text names, in order.
    static func matches(in text: String) -> [Match] {
        guard mightContainPath(text) else { return [] }
        let ns = text as NSString
        var found: [Match] = []
        for match in pathPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let path = ns.substring(with: match.range(at: 1))
            let anchorRange = match.range(at: 2)
            let fragment = anchorRange.location == NSNotFound ? nil : ns.substring(with: anchorRange)
            guard let target = target(forPath: path, fragment: fragment) else { continue }
            found.append(Match(range: match.range, target: target))
        }
        return found
    }

    /// A cheap test before any regular expression runs: chat rows call the
    /// linkifier on every render, so text without a root name costs a scan.
    static func mightContainPath(_ text: String) -> Bool {
        text.range(of: "brain/", options: .caseInsensitive) != nil || text.range(of: "hq/", options: .caseInsensitive) != nil
    }

    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 512
        return cache
    }()

    /// The Markdown with every managed note it names made a Doc link,
    /// labelled with the file name in a code span. Fenced code, other links,
    /// autolinks and the chat's `MEDIA:`/`::preview` lines stay as written; a
    /// code span holding only a note path and a Markdown link to a note take
    /// the Doc link. Only the copy handed to the renderer changes.
    static func linkified(_ text: String) -> String {
        guard mightContainPath(text) else { return text }
        let key = text as NSString
        if let cached = cache.object(forKey: key) { return cached as String }
        var fence: (character: Character, length: Int)?
        let result = text.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.replacingOccurrences(of: #"^\s*(?:>\s?)*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let run = trimmed.prefix { $0 == marker }.count
                if run >= 3 {
                    if let open = fence {
                        if open.character == marker, run >= open.length,
                           trimmed.dropFirst(run).allSatisfy({ $0 == " " }) { fence = nil }
                    } else {
                        fence = (marker, run)
                    }
                    return line
                }
            }
            if fence != nil || !mightContainPath(line) || line.contains("MEDIA:") || line.contains("::preview{") { return line }
            return linkifiedLine(line)
        }.joined(separator: "\n")
        cache.setObject(result as NSString, forKey: key)
        return result
    }

    /// Markdown links (with their destination), autolinks and code spans.
    private static let protected = try! NSRegularExpression(pattern:
        #"(!?\[[^\]\n]*\]\(([^)\n]*)\))|(<[^>\n]+>)|(`+)([^`\n]*?)\4"#)

    private static func markdownLink(_ target: LAADocTarget) -> String? {
        guard let url = url(for: target) else { return nil }
        let label = label(for: target).replacingOccurrences(of: "`", with: "'")
        return "[`\(label)`](\(url.absoluteString))"
    }

    private static func linkifiedLine(_ line: String) -> String {
        let ns = line as NSString
        var result = ""
        var cursor = 0
        func plain(_ range: NSRange) {
            guard range.length > 0 else { return }
            let text = ns.substring(with: range)
            let sub = text as NSString
            var at = 0
            for match in matches(in: text) {
                result += sub.substring(with: NSRange(location: at, length: match.range.location - at))
                result += markdownLink(match.target) ?? sub.substring(with: match.range)
                at = NSMaxRange(match.range)
            }
            result += sub.substring(from: at)
        }
        for match in protected.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            plain(NSRange(location: cursor, length: match.range.location - cursor))
            let token = ns.substring(with: match.range)
            if match.range(at: 1).location != NSNotFound, !token.hasPrefix("!") {
                // A Markdown link to a note keeps its label and takes the Doc link.
                let destination = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                if let target = linkTarget(destination), let url = url(for: target) {
                    let labelEnd = token.range(of: "](", options: .backwards)?.lowerBound ?? token.endIndex
                    result += String(token[..<labelEnd]) + "](\(url.absoluteString))"
                } else {
                    result += token
                }
            } else if match.range(at: 5).location != NSNotFound,
                      let target = target(forPath: ns.substring(with: match.range(at: 5))),
                      let link = markdownLink(target) {
                result += link
            } else {
                result += token
            }
            cursor = NSMaxRange(match.range)
        }
        plain(NSRange(location: cursor, length: ns.length - cursor))
        return result
    }

    private static func linkTarget(_ destination: String) -> LAADocTarget? {
        if let url = URL(string: destination), let target = target(for: url) { return target }
        // A destination with Japanese or spaces is not a URL until encoded.
        guard !destination.contains("://") || destination.lowercased().hasPrefix("file://") else { return nil }
        return target(forPath: destination)
    }

    // MARK: Opening in Doc

    /// Where Doc reads a target, given what it has open.
    enum Resolution: Equatable {
        /// A note in the folder or Bridge listing already open.
        case note(path: String)
        /// HQ read-only through the Bridge (`/v1/search/doc`).
        case remoteHQ(path: String)
        /// Mac: switch the local folder to this root first, then open `path`.
        case switchLocation(LAADocRoot, path: String)
        case unavailable
    }

    /// `localRootName` is the selected folder's own name (Brain, HQ, or the
    /// folder holding both); `localExists` answers for a vault-relative path.
    /// The Bridge serves Brain; HQ comes through its read-only HQ reader.
    static func resolve(_ target: LAADocTarget, usesLocal: Bool, localRootName: String?,
                        canSwitchLocation: Bool, remoteAvailable: Bool,
                        localExists: (String) -> Bool) -> Resolution {
        if usesLocal {
            for candidate in localCandidates(target, rootName: localRootName) where localExists(candidate) {
                return .note(path: candidate)
            }
            if canSwitchLocation, localRootName.flatMap(root(named:)) != target.root {
                return .switchLocation(target.root, path: target.path)
            }
            return .unavailable
        }
        guard remoteAvailable else { return .unavailable }
        switch target.root {
        case .brain: return .note(path: target.path)
        case .hq: return .remoteHQ(path: target.path)
        }
    }

    /// Doc's notice when a linked note is not in the folder Doc reads.
    static func missingMessage(_ target: LAADocTarget) -> String {
        "\(target.root.folderName)/\(target.path) を開けません。Docで読むフォルダにこのファイルがあるか確認してください。"
    }

    /// The vault-relative paths a target can have under the selected folder:
    /// itself when the folder is the root, `Brain/…`/`HQ/…` (either case)
    /// when it holds both.
    static func localCandidates(_ target: LAADocTarget, rootName: String?) -> [String] {
        var result: [String] = []
        if let rootName, root(named: rootName) == target.root { result.append(target.path) }
        let names = target.root == .brain ? ["Brain", "brain"] : ["HQ", "hq"]
        for name in names where !result.contains(name + "/" + target.path) { result.append(name + "/" + target.path) }
        return result
    }

    /// The Bridge's HQ document id (`bf_` + base64url of `hq/<path>`).
    static func hqDocumentID(path: String) -> String {
        "bf_" + Data(("hq/" + path.precomposedStringWithCanonicalMapping).utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Where a heading's line starts in `text` (UTF-16), by Doc's own heading
    /// match (`LAABrainDocument.section`), or nil.
    static func headingOffset(in text: String, anchor: String) -> Int? {
        guard text.contains("#") else { return nil }
        var offset = 0
        var fence: (Character, Int)?
        for line in text.components(separatedBy: "\n") {
            defer { offset += (line as NSString).length + 1 }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let active = fence {
                if trimmed.count >= active.1 && trimmed.allSatisfy({ $0 == active.0 }) { fence = nil }
                continue
            }
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let length = trimmed.prefix { $0 == marker }.count
                if length >= 3 { fence = (marker, length); continue }
            }
            // The same heading match Doc uses (`LAABrainDocument.section`).
            if trimmed.hasPrefix("#"), LAABrainDocument(trimmed).section(anchor) != nil { return offset }
        }
        return nil
    }

    // MARK: Touch

    /// A tap on a Doc link's glyphs, or within the 44 pt band around them
    /// (Iris: links stay easy to hit on iPhone). A tap on another link's
    /// glyphs is the text view's own.
    static func url(near point: CGPoint, links: [(rect: CGRect, url: URL)], minimumHeight: CGFloat = 44,
                    horizontalSlop: CGFloat = 6) -> URL? {
        if let hit = links.first(where: { $0.rect.contains(point) }) {
            return target(for: hit.url) != nil ? hit.url : nil
        }
        var best: (distance: CGFloat, url: URL)?
        for link in links where target(for: link.url) != nil {
            let grow = max(0, (minimumHeight - link.rect.height) / 2)
            let area = link.rect.insetBy(dx: -horizontalSlop, dy: -grow)
            guard area.contains(point) else { continue }
            let distance = abs(point.y - link.rect.midY)
            if best == nil || distance < best!.distance { best = (distance, link.url) }
        }
        return best?.url
    }

    /// The band around `rect` a tap still counts for.
    static func touchArea(_ rect: CGRect, minimumHeight: CGFloat = 44, horizontalSlop: CGFloat = 6) -> CGRect {
        rect.insetBy(dx: -horizontalSlop, dy: -max(0, (minimumHeight - rect.height) / 2))
    }
}

/// Chat → Drive direct links (2026-12-08): a bare `hortensia://drive?…` or
/// `laa://drive?…` address in a 1:1 Chat or All Staff message is drawn as a
/// link, as Work already does (`LAAFileLinks`), and its address is kept as
/// written (account, id, path, kind) so a tap opens that file in the app's
/// Drive (`LAAWorkLinkRequest`) instead of Google's web page. A Markdown link
/// to such an address keeps its label; its destination is re-encoded so the
/// Markdown parser cannot drop it. Only the copy handed to the renderer changes.
enum LAAChatDriveLinks {
    /// The app's Drive address, or nil when `raw` is not one Drive can open.
    static func url(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard let scheme = text.split(separator: ":", maxSplits: 1).first?.lowercased(),
              scheme == "hortensia" || scheme == "laa",
              let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: encodable).flatMap(URL.init(string:)),
              url.host?.lowercased() == "drive", LAADriveDeepLink(url: url) != nil,
              !url.absoluteString.contains(")"), !url.absoluteString.contains(" ") else { return nil }
        return url
    }

    /// What a bare address shows: the file's name when the link names a path.
    static func label(for url: URL) -> String {
        if let path = LAADriveDeepLink(url: url)?.path, let name = path.split(separator: "/").last, !name.isEmpty {
            return String(name)
        }
        return "Google Drive"
    }

    private static let encodable: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.insert(charactersIn: "%")
        return set
    }()

    /// A cheap test before any regular expression runs.
    static func mightContainLink(_ text: String) -> Bool {
        text.range(of: "://drive", options: .caseInsensitive) != nil
    }

    /// The broad address (a raw Japanese path value included) and its ASCII
    /// prefix, tried when Japanese prose follows the address directly.
    private static let candidate = try! NSRegularExpression(pattern:
        #"(?<![A-Za-z0-9_.+\-])(?:hortensia|laa)://drive[^\s`"'<>()\[\]{}|（）「」『』【】〈〉《》、。，；！？]*"#, options: [.caseInsensitive])
    private static let asciiPrefix = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_\-./?=&%+:~]+"#)

    struct Match: Equatable {
        let range: NSRange
        let url: URL
    }

    /// The Drive addresses plain text names, in order.
    static func matches(in text: String) -> [Match] {
        guard mightContainLink(text) else { return [] }
        let ns = text as NSString
        var found: [Match] = []
        for match in candidate.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var tries = [ns.substring(with: match.range)]
            if let ascii = asciiPrefix.firstMatch(in: tries[0], range: NSRange(location: 0, length: (tries[0] as NSString).length)) {
                let prefix = (tries[0] as NSString).substring(with: ascii.range)
                if prefix != tries[0] { tries.append(prefix) }
            }
            for var token in tries {
                while let last = token.last, ".,;:!?".contains(last) { token.removeLast() }
                if let url = url(token) {
                    found.append(Match(range: NSRange(location: match.range.location, length: (token as NSString).length), url: url))
                    break
                }
            }
        }
        return found
    }

    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 512
        return cache
    }()

    /// The Markdown with every Drive address it names made a link. Fenced
    /// code, autolinks and the chat's `MEDIA:`/`::preview` lines stay as
    /// written; a code span holding only a Drive address takes the link.
    static func linkified(_ text: String) -> String {
        guard mightContainLink(text) else { return text }
        let key = text as NSString
        if let cached = cache.object(forKey: key) { return cached as String }
        var fence: (character: Character, length: Int)?
        let result = text.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.replacingOccurrences(of: #"^\s*(?:>\s?)*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let run = trimmed.prefix { $0 == marker }.count
                if run >= 3 {
                    if let open = fence {
                        if open.character == marker, run >= open.length,
                           trimmed.dropFirst(run).allSatisfy({ $0 == " " }) { fence = nil }
                    } else {
                        fence = (marker, run)
                    }
                    return line
                }
            }
            if fence != nil || !mightContainLink(line) || line.contains("MEDIA:") || line.contains("::preview{") { return line }
            return linkifiedLine(line)
        }.joined(separator: "\n")
        cache.setObject(result as NSString, forKey: key)
        return result
    }

    /// Markdown links (with their destination), autolinks and code spans.
    private static let protected = try! NSRegularExpression(pattern:
        #"(!?\[[^\]\n]*\]\(([^)\n]*)\))|(<[^>\n]+>)|(`+)([^`\n]*?)\4"#)

    private static func markdownLink(_ url: URL) -> String {
        "[`\(label(for: url).replacingOccurrences(of: "`", with: "'"))`](\(url.absoluteString))"
    }

    private static func linkifiedLine(_ line: String) -> String {
        let ns = line as NSString
        var result = ""
        var cursor = 0
        func plain(_ range: NSRange) {
            guard range.length > 0 else { return }
            let sub = ns.substring(with: range) as NSString
            var at = 0
            for match in matches(in: sub as String) {
                result += sub.substring(with: NSRange(location: at, length: match.range.location - at))
                result += markdownLink(match.url)
                at = NSMaxRange(match.range)
            }
            result += sub.substring(from: at)
        }
        for match in protected.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            plain(NSRange(location: cursor, length: match.range.location - cursor))
            let token = ns.substring(with: match.range)
            if match.range(at: 1).location != NSNotFound, !token.hasPrefix("!"),
               let url = url(ns.substring(with: match.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))) {
                // A Markdown link to Drive keeps its label; the address is re-encoded.
                let labelEnd = token.range(of: "](", options: .backwards)?.lowerBound ?? token.endIndex
                result += String(token[..<labelEnd]) + "](\(url.absoluteString))"
            } else if match.range(at: 5).location != NSNotFound,
                      let url = url(ns.substring(with: match.range(at: 5))) {
                result += markdownLink(url)
            } else {
                result += token
            }
            cursor = NSMaxRange(match.range)
        }
        plain(NSRange(location: cursor, length: ns.length - cursor))
        return result
    }
}

/// Chat → Work direct links (2026-12-09): a bare or Markdown `laa://work/…` or
/// `hortensia://work/…` address in 1:1 Chat or All Staff (e.g. sessions, projects,
/// decisions) becomes a 1-tap link that opens the target directly inside the Work tab
/// via `LAAWorkLinkRequest.shared.open(_:)`. Only the copy handed to the renderer changes.
enum LAAChatWorkLinks {
    private static let safeSessionID = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_-]{1,200}$"#)
    private static let safeProjectID = try! NSRegularExpression(pattern: #"^prj_[0-9a-f]{12}$"#)
    private static let safeDecisionID = try! NSRegularExpression(pattern: #"^(?:dec_[0-9a-f]{16}|ses_[0-9a-f]{16})$"#)
    private static let safeProposalID = try! NSRegularExpression(pattern: #"^tpr_[0-9a-f]{16}$"#)

    private static func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(location: 0, length: (value as NSString).length)
        return regex.firstMatch(in: value, range: range) != nil
    }

    /// Validated Work deep link URL, or nil when `raw` is not an allowlisted Work route.
    static func url(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard let scheme = text.split(separator: ":", maxSplits: 1).first?.lowercased(),
              scheme == "laa" || scheme == "hortensia",
              let url = URL(string: text),
              url.host?.lowercased() == "work",
              !url.absoluteString.contains(")"), !url.absoluteString.contains(" ") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch parts.count {
        case 0:
            return url
        case 1:
            return parts[0] == "decisions" ? url : nil
        case 2:
            switch parts[0] {
            case "sessions":
                return matches(safeSessionID, parts[1]) ? url : nil
            case "projects":
                return matches(safeProjectID, parts[1]) ? url : nil
            case "decisions":
                return (parts[1] == "proposals" || matches(safeDecisionID, parts[1])) ? url : nil
            default:
                return nil
            }
        case 3:
            return (parts[0] == "decisions" && parts[1] == "proposals" && matches(safeProposalID, parts[2])) ? url : nil
        default:
            return nil
        }
    }

    static func label(for url: URL) -> String {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let first = parts.first else { return "Work" }
        switch first {
        case "sessions": return "Work Session"
        case "projects": return "Work プロジェクト"
        case "decisions":
            return parts.count >= 2 && parts[1] == "proposals" ? "ツール提案" : "判断ボード"
        default: return "Work"
        }
    }

    static func mightContainLink(_ text: String) -> Bool {
        text.range(of: "://work", options: .caseInsensitive) != nil
    }

    private static let candidate = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_.+\-])(?:laa|hortensia)://work(?:/[A-Za-z0-9_\-./]*)?"#,
        options: [.caseInsensitive]
    )

    struct Match: Equatable {
        let range: NSRange
        let url: URL
    }

    static func matches(in text: String) -> [Match] {
        guard mightContainLink(text) else { return [] }
        let ns = text as NSString
        var found: [Match] = []
        for match in candidate.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var token = ns.substring(with: match.range)
            while let last = token.last, ".,;:!?/".contains(last) { token.removeLast() }
            if let valid = url(token) {
                found.append(Match(range: NSRange(location: match.range.location, length: (token as NSString).length), url: valid))
            }
        }
        return found
    }

    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 512
        return cache
    }()

    static func linkified(_ text: String) -> String {
        guard mightContainLink(text) else { return text }
        let key = text as NSString
        if let cached = cache.object(forKey: key) { return cached as String }
        var fence: (character: Character, length: Int)?
        let result = text.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.replacingOccurrences(of: #"^\s*(?:>\s?)*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let run = trimmed.prefix { $0 == marker }.count
                if run >= 3 {
                    if let open = fence {
                        if open.character == marker, run >= open.length,
                           trimmed.dropFirst(run).allSatisfy({ $0 == " " }) { fence = nil }
                    } else {
                        fence = (marker, run)
                    }
                    return line
                }
            }
            if fence != nil || !mightContainLink(line) || line.contains("MEDIA:") || line.contains("::preview{") { return line }
            return linkifiedLine(line)
        }.joined(separator: "\n")
        cache.setObject(result as NSString, forKey: key)
        return result
    }

    private static let protected = try! NSRegularExpression(pattern:
        #"(!?\[[^\]\n]*\]\(([^)\n]*)\))|(<[^>\n]+>)|(`+)([^`\n]*?)\4"#)

    private static func markdownLink(_ url: URL) -> String {
        "[`\(label(for: url))`](\(url.absoluteString))"
    }

    private static func linkifiedLine(_ line: String) -> String {
        let ns = line as NSString
        var result = ""
        var cursor = 0
        func plain(_ range: NSRange) {
            guard range.length > 0 else { return }
            let sub = ns.substring(with: range) as NSString
            var at = 0
            for match in matches(in: sub as String) {
                result += sub.substring(with: NSRange(location: at, length: match.range.location - at))
                result += markdownLink(match.url)
                at = NSMaxRange(match.range)
            }
            result += sub.substring(from: at)
        }
        for match in protected.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            plain(NSRange(location: cursor, length: match.range.location - cursor))
            let token = ns.substring(with: match.range)
            if match.range(at: 1).location != NSNotFound, !token.hasPrefix("!"),
               let valid = url(ns.substring(with: match.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))) {
                let labelEnd = token.range(of: "](", options: .backwards)?.lowerBound ?? token.endIndex
                result += String(token[..<labelEnd]) + "](\(valid.absoluteString))"
            } else if match.range(at: 5).location != NSNotFound,
                      let valid = url(ns.substring(with: match.range(at: 5))) {
                result += markdownLink(valid)
            } else {
                result += token
            }
            cursor = NSMaxRange(match.range)
        }
        plain(NSRange(location: cursor, length: ns.length - cursor))
        return result
    }
}

/// Every link Chat and All Staff draw from a message's own text: Brain/HQ
/// notes (Doc), the app's Drive addresses (Drive), and Work deep links (Work).
enum LAAChatLinks {
    static func linkified(_ text: String) -> String {
        LAAChatDocLinks.linkified(LAAChatDriveLinks.linkified(LAAChatWorkLinks.linkified(text)))
    }
}
#endif
