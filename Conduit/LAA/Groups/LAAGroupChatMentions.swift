#if LAA_BUILD
import Foundation

/// Mention presentation for LAA's own groups (All Staff, 定期実行 and the
/// owner's groups). Routing is unchanged: the text sent to Hermes is never
/// rewritten here. Only the copy handed to the Markdown renderer receives
/// the existing `conduit-mention` links, so recognized names take the shared
/// mention colour and the staff profile on the link lets the text bridge put
/// that employee's existing 3D face immediately after the name.
enum LAAGroupChatMentions {
    /// The group's staff as the hosted-room mention model understands them:
    /// profile and handle make `@laa-cfo`/`@cfo` resolve, the display name
    /// makes `@Morgan` resolve, and the role keeps `@CFO` recognizable for
    /// the officers whose personal name differs from their title.
    static func members(of group: LAAGroup) -> [GroupMember] {
        group.memberStaff.map { staff in
            let profile = LAAGroup.profile(staff)
            var previous: [String] = [staff.role] + staff.legacyRoleAliases
            if staff == .cro { previous.append("Sherlock") }
            return GroupMember(
                memberID: profile,
                profile: profile,
                handle: staff.rawValue,
                displayName: staff.name,
                target: nil,
                extra: [:],
                previousNames: previous
            )
        }
    }

    /// Distinct, high-contrast, WCAG-readable per-staff accent colors so each
    /// employee's `@mention` stands out clearly in both assistant and owner bubbles.
    static let staffTints: [String: CustomAccentColor] = {
        let hexes: [LAAStaff: String] = [
            .monet: "#7A4BB8",
            .monetUncensored: "#9333EA",
            .cmo: "#9D174D",
            .cfo: "#0D7A5F",
            .cpo: "#4338CA",
            .cto: "#2563EB",
            .clo: "#57534E",
            .cso: "#B91C1C",
            .design: "#BE185D",
            .researcher: "#6D28D9",
            .reviewer: "#4D7C0F",
            .argus: "#0E7490",
            .cro: "#B45309",
        ]
        var result: [String: CustomAccentColor] = [:]
        for (staff, hex) in hexes {
            if let color = CustomAccentColor(hex: hex) {
                result[LAAGroup.profile(staff)] = color
            }
        }
        return result
    }()

    /// Matches `@handle` even after Japanese prose/punctuation or bullets
    /// (e.g. `・@Iris`, `• @Iris`, `- @Iris`, `-@Iris`, `、@Iris`, `「@Argus」`,
    /// `まずは@Morganに`), while still excluding email addresses
    /// (`user@example.com`) and ASCII word suffixes (`a@all`). Optionally eats a
    /// trailing parenthetical role label (`@Argus（トレードデスク）`) so the inline
    /// 3D mascot icon replaces the parenthetical role cleanly.
    private static let laaMentionScanRegex = try? NSRegularExpression(
        pattern: #"(?:(?<![A-Za-z0-9._%+-])|(?<=^-)|(?<=\s-))@([a-z0-9][a-z0-9._:-]*)(?:\s*[（(]([^）)\n]{1,32})[）)])?"#,
        options: [.caseInsensitive]
    )

    /// Matches an inline-code span whose entire body is a standalone `@handle`
    /// (optionally padded with spaces, e.g. `` `@Iris` `` or `` `@laa-design` ``).
    private static let standaloneCodeMentionRegex = try? NSRegularExpression(
        pattern: #"^\s*@([a-z0-9][a-z0-9._:-]*)\s*$"#,
        options: [.caseInsensitive]
    )

    /// Markdown link ranges on a single line so standalone backtick mentions
    /// inside an existing `[label](url)` link stay untouched.
    private static let markdownLinkRegex = try? NSRegularExpression(
        pattern: #"\[[^\]\n]+\]\([^\s)\n]+\)"#,
        options: []
    )

    /// Matches bare staff references followed by a parenthetical role label
    /// (`Argus（トレードデスク）`, `Iris（デザイン・見た目確認）`, `Ada(CTO)`), so the
    /// parenthetical role text is replaced inline by that staff member's 3D icon.
    private static let staffParentheticalRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_@])(Monet|Flora|Morgan|Kepler|Ada|Solon|Talos|Iris|Fermi|Veritas|Argus|Shannon|Sherlock)\s*[（(]([^）)\n]{1,32})[）)]"#,
        options: [.caseInsensitive]
    )

    /// Opening self-introduction pattern for speaker attribution fallback when
    /// live/legacy metadata is missing (`Argus（トレードデスク）です。`,
    /// `Iris（デザイン・見た目確認）です。`, `[Argus（トレードデスク）の発言]`).
    private static let openingSpeakerIntroRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:\[)?(Monet|Flora|Morgan|Kepler|Ada|Solon|Talos|Iris|Fermi|Veritas|Argus|Shannon|Sherlock)\s*[（(]([^）)\n]{1,32})[）)]\s*(?:です(?:[。、！!\s]|$)|の発言\])"#,
        options: [.caseInsensitive]
    )

    /// Leading `@handle` detector used to avoid duplicating `@社員名` on owner
    /// messages that already start with an explicit staff mention (plain or
    /// standalone backtick-wrapped).
    private static let leadingMentionRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:@([a-z0-9][a-z0-9._:-]*)|`\s*@([a-z0-9][a-z0-9._:-]*)\s*`)"#,
        options: [.caseInsensitive]
    )

    private static let roleKeywords: [String] = [
        "トレード", "デスク", "デザイン", "見た目", "秘書", "統括", "アドバイザー",
        "リサーチ", "調査", "検証", "反証", "セキュリティ", "防御", "開発", "インフラ",
        "会計", "税務", "資金", "市場", "情報", "リスク", "マーケ", "広報", "企画", "要件",
        "法務", "知財", "契約", "品質", "レビュー", "head trader", "trader",
        "trade", "trading", "design", "research", "secretary", "security", "dev", "infra",
        "coo", "cmo", "cfo", "cpo", "cto", "clo", "ciso", "cso", "cdo", "cko", "cqo", "cio", "cro", "argus", "monet",
    ]

    static func looksLikeRoleLabel(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return roleKeywords.contains { lower.contains($0) }
    }

    /// Infers a validated group speaker profile ONLY when a group reply begins
    /// with an unambiguous staff self-introduction (`Argus（トレードデスク）です。`).
    static func inferredSpeaker(from content: String, inGroupMain groupMain: String? = nil) -> String? {
        guard let regex = openingSpeakerIntroRegex else { return nil }
        let prefix = String(content.prefix(120))
        let range = NSRange(prefix.startIndex..., in: prefix)
        guard let match = regex.firstMatch(in: prefix, range: range),
              let nameRange = Range(match.range(at: 1), in: prefix),
              let roleRange = Range(match.range(at: 2), in: prefix) else {
            return nil
        }
        let roleText = String(prefix[roleRange])
        guard looksLikeRoleLabel(roleText) else { return nil }
        let name = String(prefix[nameRange])
        let legacy: LAAStaff? = name.localizedCaseInsensitiveCompare("Sherlock") == .orderedSame ? .cro : nil
        guard let staff = legacy ?? LAAGroup.eligible.first(where: {
            LAAChatPerson.name($0.name).localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else {
            return nil
        }
        let profile = LAAGroup.profile(staff)
        if let groupMain, profile == groupMain { return profile }
        return LAAGroup.validatedSpeaker(profile)
    }

    /// The display copy with recognized `@mentions` linked in mention accent color
    /// (plus inline 3D icon) and parenthetical role prose like `Argus（トレードデスク）`
    /// replaced with `Argus` + inline 3D icon. Standalone inline-code spans that
    /// contain solely a recognized group member `@mention` (e.g. `` `@Iris` ``)
    /// are unwrapped and rendered as mentions, while unknown tokens, emails, real
    /// code snippets, fenced code blocks, and links stay untouched.
    static func linkingMarkdown(_ text: String, group: LAAGroup?) -> String {
        // Brain/HQ notes a message names open in Doc (1:1 and groups alike).
        let text = LAAChatLinks.linkified(text)
        guard let group else { return text }
        let members = members(of: group)
        guard !members.isEmpty else { return text }
        var fence: MarkdownFence?
        let lines = text.components(separatedBy: "\n").map { line -> String in
            let trimmed = line
                .replacingOccurrences(of: "^\\s*(?:>\\s?)*", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if open.closes(trimmed) { fence = nil }
                return line
            }
            if let open = MarkdownFence.opening(trimmed) {
                fence = open
                return line
            }
            return linkLine(line, members: members, tints: staffTints)
        }
        return lines.joined(separator: "\n")
    }

    private static func linkLine(
        _ line: String,
        members: [GroupMember],
        tints: [String: CustomAccentColor]
    ) -> String {
        func transformProse(_ segment: String) -> String {
            HermesSessionReference.outsideLinks(segment) { prose in
                var updated = linkLAAMentions(prose, members: members, tints: tints)
                updated = replaceParentheticalRoleProse(updated, members: members)
                return updated
            }
        }
        guard line.contains("`") else { return transformProse(line) }

        let linkRanges: [Range<String.Index>] = {
            guard line.contains("]("), let regex = markdownLinkRegex else { return [] }
            let full = NSRange(line.startIndex..., in: line)
            return regex.matches(in: line, range: full).compactMap { Range($0.range, in: line) }
        }()
        func overlapsLink(_ range: Range<String.Index>) -> Bool {
            linkRanges.contains { $0.lowerBound < range.upperBound && range.lowerBound < $0.upperBound }
        }

        var output = ""
        var cursor = line.startIndex
        var scan = line.startIndex
        while scan < line.endIndex {
            guard line[scan] == "`" else {
                scan = line.index(after: scan)
                continue
            }
            var tickEnd = scan
            while tickEnd < line.endIndex, line[tickEnd] == "`" {
                tickEnd = line.index(after: tickEnd)
            }
            let tickCount = line.distance(from: scan, to: tickEnd)
            var closeStart: String.Index?
            var search = tickEnd
            while search < line.endIndex {
                if line[search] == "`" {
                    var runEnd = search
                    while runEnd < line.endIndex, line[runEnd] == "`" {
                        runEnd = line.index(after: runEnd)
                    }
                    if line.distance(from: search, to: runEnd) == tickCount {
                        closeStart = search
                        break
                    }
                    search = runEnd
                } else {
                    search = line.index(after: search)
                }
            }
            guard let matchClose = closeStart else {
                scan = tickEnd
                continue
            }
            let spanEnd = line.index(matchClose, offsetBy: tickCount)
            if cursor < scan {
                output += transformProse(String(line[cursor..<scan]))
            }
            let spanRange = scan..<spanEnd
            let codeBody = String(line[tickEnd..<matchClose])
            if tickCount == 1,
               !overlapsLink(spanRange),
               let mentionLink = standaloneCodeMentionLink(codeBody, members: members, tints: tints) {
                output += mentionLink
            } else {
                output += line[spanRange]
            }
            cursor = spanEnd
            scan = spanEnd
        }
        if cursor < line.endIndex {
            output += transformProse(String(line[cursor...]))
        }
        return output
    }

    private static func mentionMarkdownLink(
        token: String,
        resolved: (kind: GroupRoomMentions.Kind, member: GroupMember?),
        tints: [String: CustomAccentColor]
    ) -> String {
        var target: String
        switch resolved.kind {
        case .agent: target = "agent"
        case .staff: target = "staff"
        case .broadcast: target = "broadcast"
        case .human: target = "human"
        }
        var query: [String] = []
        if let key = resolved.member?.identityKey, let tint = tints[key] {
            query.append("c=" + String(tint.hex.dropFirst()))
        }
        if let profile = resolved.member?.profile?.lowercased(), profile.hasPrefix("laa-") {
            query.append("p=" + profile)
        }
        if !query.isEmpty { target += "?" + query.joined(separator: "&") }
        return "[@\(token)](\(GroupRoomMentions.linkScheme)://\(target))"
    }

    private static func standaloneCodeMentionLink(
        _ codeSpanContent: String,
        members: [GroupMember],
        tints: [String: CustomAccentColor]
    ) -> String? {
        guard codeSpanContent.contains("@"),
              let regex = standaloneCodeMentionRegex else { return nil }
        let full = NSRange(codeSpanContent.startIndex..., in: codeSpanContent)
        guard let match = regex.firstMatch(in: codeSpanContent, range: full),
              let tokenRange = Range(match.range(at: 1), in: codeSpanContent) else { return nil }
        let token = String(codeSpanContent[tokenRange])
        guard let resolved = GroupRoomMentions.resolve(token: token, members: members),
              let profile = resolved.member?.profile?.lowercased(),
              profile.hasPrefix("laa-") else { return nil }
        return mentionMarkdownLink(token: token, resolved: resolved, tints: tints)
    }

    private static func linkLAAMentions(
        _ prose: String,
        members: [GroupMember],
        tints: [String: CustomAccentColor]
    ) -> String {
        guard prose.contains("@"), let regex = laaMentionScanRegex else { return prose }
        var result = prose
        let range = NSRange(prose.startIndex..., in: prose)
        for match in regex.matches(in: prose, range: range).reversed() {
            guard let tokenRange = Range(match.range(at: 1), in: prose) else { continue }
            var token = String(prose[tokenRange])
            var trimmedPunctuation = 0
            while let last = token.last, ".,:;!?".contains(last), token.count > 1 {
                token.removeLast()
                trimmedPunctuation += 1
            }
            guard let resolved = GroupRoomMentions.resolve(token: token, members: members) else { continue }
            let roleMatchRange = match.range(at: 2)
            let consumesRole: Bool
            if trimmedPunctuation == 0,
               roleMatchRange.location != NSNotFound,
               let swiftRoleRange = Range(roleMatchRange, in: prose),
               looksLikeRoleLabel(String(prose[swiftRoleRange])) {
                consumesRole = true
            } else {
                consumesRole = false
            }
            let replaceNSRange: NSRange
            if consumesRole {
                replaceNSRange = match.range
            } else {
                let atStart = match.range.location
                let tokenEnd = NSMaxRange(match.range(at: 1)) - trimmedPunctuation
                replaceNSRange = NSRange(location: atStart, length: tokenEnd - atStart)
            }
            guard let fullRange = Range(replaceNSRange, in: result) else { continue }
            result.replaceSubrange(fullRange, with: mentionMarkdownLink(token: token, resolved: resolved, tints: tints))
        }
        return result
    }

    private static func replaceParentheticalRoleProse(_ prose: String, members: [GroupMember]) -> String {
        guard (prose.contains("（") || prose.contains("(")), let regex = staffParentheticalRegex else { return prose }
        return HermesSessionReference.outsideLinks(prose) { segment in
            var result = segment
            let range = NSRange(segment.startIndex..., in: segment)
            for match in regex.matches(in: segment, range: range).reversed() {
                guard let nameRange = Range(match.range(at: 1), in: segment),
                      let roleRange = Range(match.range(at: 2), in: segment),
                      let fullRange = Range(match.range, in: result) else { continue }
                let roleText = String(segment[roleRange])
                guard looksLikeRoleLabel(roleText) else { continue }
                let name = String(segment[nameRange])
                guard let resolved = GroupRoomMentions.resolve(token: name, members: members),
                      let profile = resolved.member?.profile?.lowercased(),
                      profile.hasPrefix("laa-") else { continue }
                result.replaceSubrange(fullRange, with: "[\(name)](\(GroupRoomMentions.linkScheme)://staff?p=\(profile))")
            }
            return result
        }
    }

    private static func startsWithRecognizedMention(_ text: String, members: [GroupMember]) -> Bool {
        guard let regex = leadingMentionRegex else { return false }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return false }
        let nsRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
        guard let tokenRange = Range(nsRange, in: text) else { return false }
        var token = String(text[tokenRange])
        while let last = token.last, ".,:;!?".contains(last), token.count > 1 {
            token.removeLast()
        }
        return GroupRoomMentions.resolve(token: token, members: members) != nil
    }

    /// Prepends `@社員名 ` to an owner message body in All Staff (or when an
    /// explicit group addressee was captured) unless the body already opens with
    /// a recognized `@mention`. Display-only: never mutates persisted text.
    static func addingOwnerLeadingMention(
        to text: String,
        addressee: String?,
        group: LAAGroup
    ) -> String {
        guard group.isAllStaff || addressee != nil else { return text }
        let targetProfile = LAAGroup.validatedSpeaker(addressee) ?? group.defaultAddressee
        guard let staff = LAAStaff(profile: targetProfile) else { return text }
        let members = members(of: group)
        let prefix = "@\(LAAChatPerson.name(staff.name))"
        if let quoted = ReplyQuoteEnvelope.parse(text) {
            let trimmedBody = quoted.message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty, !startsWithRecognizedMention(trimmedBody, members: members) else {
                return text
            }
            let updatedBody = "\(prefix) \(quoted.message)"
            if let range = text.range(of: quoted.message, options: .backwards) {
                var rebuilt = text
                rebuilt.replaceSubrange(range, with: updatedBody)
                return rebuilt
            }
            return text
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !startsWithRecognizedMention(trimmed, members: members) else { return text }
        return "\(prefix) \(text)"
    }

    private static let legacyGroupPrefixRegex = try? NSRegularExpression(
        pattern: #"^\s*\[LAAグループ「[^」\n]*」での発言です。[^\]]*\](?:\s*\[(?:このグループの前提|議長ルール):[^\]]*\])*\s*"#,
        options: []
    )

    /// Strips any legacy DB-persisted group routing preamble from owner messages
    /// (`[LAAグループ「...」での発言です。...][議長ルール:...]`) when followed by the
    /// owner's actual message text.
    static func strippingLegacyPrefix(_ text: String) -> String {
        guard text.contains("[LAAグループ「"), let regex = legacyGroupPrefixRegex else { return text }
        let full = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: full),
              match.range.location == 0,
              let swiftRange = Range(match.range, in: text) else {
            return text
        }
        let remainder = String(text[swiftRange.upperBound...])
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : remainder
    }

    /// A shallow display copy of `message`; the stored/raw content is not
    /// changed. Strips legacy group prefixes for owner rows, prepends leading
    /// `@社員名` for owner rows in All Staff, and links group mentions /
    /// parenthetical role labels when `group` is non-nil.
    static func presenting(_ message: ChatMessage, group: LAAGroup?) -> ChatMessage {
        var content = message.role == .user ? strippingLegacyPrefix(message.content) : message.content
        if let group {
            if message.role == .user {
                content = addingOwnerLeadingMention(to: content, addressee: message.laaAddressee, group: group)
            }
            content = linkingMarkdown(content, group: group)
        } else {
            content = LAAChatLinks.linkified(content)
        }
        guard content != message.content else { return message }
        var copy = message
        copy.content = content
        return copy
    }
}
#endif
