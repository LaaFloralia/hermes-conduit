#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

/// A campaign-hunt ledger entry. Only verified, live rows are shown. Kinds
/// and categories are open; `browse` is a deal without an application.
struct LAACampaign: Codable, Equatable, Identifiable, Sendable {
    struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        let rawValue: String
        init(rawValue: String) { self.rawValue = rawValue }
        static let site = Kind(rawValue: "site")
        static let x = Kind(rawValue: "x")
        static let grant = Kind(rawValue: "grant")
        static let deal = Kind(rawValue: "deal")
    }

    /// The owner's grouping (2026-11-15 19:05): prizes, sign-up rewards,
    /// grants, features a condition unlocks, and offers of services in use.
    struct Category: RawRepresentable, Codable, Hashable, Sendable {
        let rawValue: String
        init(rawValue: String) { self.rawValue = rawValue }
        static let prize = Category(rawValue: "prize")
        static let signup = Category(rawValue: "signup")
        static let grant = Category(rawValue: "grant")
        static let unlock = Category(rawValue: "unlock")
        static let perk = Category(rawValue: "perk")
        static let deal = Category(rawValue: "deal")
        static let known: [Category] = [.prize, .signup, .grant, .unlock, .perk, .deal]
    }

    let key: String
    let kind: Kind
    let action: String?
    let category: Category
    /// Version 3 of the ledger: the category's own name, a genre (AI・開発,
    /// 通信, 食品…), a perk's service, and when the row was first listed.
    var categoryLabel: String? = nil
    var genre: String? = nil
    var service: String? = nil
    var addedAt: String? = nil
    let status: String
    let eligible: Bool
    let title: String
    let organizer: String?
    let benefit: String?
    let deadline: String?
    let reason: String?
    let conditions: String?
    let nextStep: String?
    let gbizid: Bool?
    let url: String
    let at: String?
    let decidedAt: String?

    var id: String { "\(kind.rawValue):\(key)" }
    /// The ledger's action, or the one an older Bridge implied by the kind.
    var act: String {
        if let action { return action }
        switch kind {
        case .x: return "self"
        case .grant: return "draft"
        case .site: return "agent_apply"
        case .deal: return "browse"
        default: return "proceed"
        }
    }
    var waiting: Bool { kind != .deal && (status == "needs_owner" || status == "candidate") }
    var applied: Bool { status == "applied" }
    var listed: Bool { kind == .deal && status == "listed" }
    var approved: Bool { status == "approved" }
    /// A drafted grant has been acted on; the ledger no longer takes a change.
    var changeable: Bool { status == "approved" || status == "declined" }

    /// Only truly important items surface notification badges/labels:
    /// grants, explicit owner-action (`needs_owner`) rows, or deadlines within 3 days.
    func isImportant(now: Date = Date()) -> Bool {
        guard waiting else { return false }
        if category == .grant || kind == .grant || status == "needs_owner" { return true }
        return LAACampaignSchedule.isUrgent(deadline, withinDays: 3, now: now)
    }

    private enum CodingKeys: String, CodingKey {
        case key, kind, action, category, categoryLabel, genre, service, addedAt, status, eligible, title, organizer, benefit, prize, deadline, reason, conditions, nextStep, gbizid, url, at, decidedAt
    }

    init(key: String, kind: Kind, action: String? = nil, category: Category? = nil, status: String, eligible: Bool = false, title: String, organizer: String?, benefit: String?, deadline: String?,
         reason: String?, conditions: String?, nextStep: String?, gbizid: Bool?, url: String, at: String?, decidedAt: String?) {
        self.key = key; self.kind = kind; self.action = action
        self.category = category ?? (kind == .grant ? .grant : kind == .deal ? .deal : .prize)
        self.status = status; self.eligible = eligible; self.title = title; self.organizer = organizer
        self.benefit = benefit; self.deadline = deadline; self.reason = reason; self.conditions = conditions
        self.nextStep = nextStep; self.gbizid = gbizid; self.url = url; self.at = at; self.decidedAt = decidedAt
    }

    /// A Bridge from before the kinds sends site rows only, with `prize`.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .site
        self.init(key: try values.decode(String.self, forKey: .key),
                  kind: kind,
                  action: try values.decodeIfPresent(String.self, forKey: .action),
                  category: try values.decodeIfPresent(Category.self, forKey: .category),
                  status: try values.decode(String.self, forKey: .status),
                  eligible: try values.decodeIfPresent(Bool.self, forKey: .eligible) ?? false,
                  title: try values.decode(String.self, forKey: .title),
                  organizer: try values.decodeIfPresent(String.self, forKey: .organizer),
                  benefit: try values.decodeIfPresent(String.self, forKey: .benefit)
                      ?? values.decodeIfPresent(String.self, forKey: .prize),
                  deadline: try values.decodeIfPresent(String.self, forKey: .deadline),
                  reason: try values.decodeIfPresent(String.self, forKey: .reason),
                  conditions: try values.decodeIfPresent(String.self, forKey: .conditions),
                  nextStep: try values.decodeIfPresent(String.self, forKey: .nextStep),
                  gbizid: try values.decodeIfPresent(Bool.self, forKey: .gbizid),
                  url: try values.decode(String.self, forKey: .url),
                  at: try values.decodeIfPresent(String.self, forKey: .at),
                  decidedAt: try values.decodeIfPresent(String.self, forKey: .decidedAt))
        categoryLabel = try values.decodeIfPresent(String.self, forKey: .categoryLabel)
        genre = try values.decodeIfPresent(String.self, forKey: .genre)
        service = try values.decodeIfPresent(String.self, forKey: .service)
        addedAt = try values.decodeIfPresent(String.self, forKey: .addedAt) ?? at
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(key, forKey: .key); try values.encode(kind, forKey: .kind)
        try values.encodeIfPresent(action, forKey: .action); try values.encode(category, forKey: .category); try values.encode(status, forKey: .status)
        try values.encode(eligible, forKey: .eligible); try values.encode(title, forKey: .title); try values.encodeIfPresent(organizer, forKey: .organizer)
        try values.encodeIfPresent(benefit, forKey: .benefit); try values.encodeIfPresent(deadline, forKey: .deadline)
        try values.encodeIfPresent(reason, forKey: .reason); try values.encodeIfPresent(conditions, forKey: .conditions)
        try values.encodeIfPresent(nextStep, forKey: .nextStep); try values.encodeIfPresent(gbizid, forKey: .gbizid)
        try values.encode(url, forKey: .url); try values.encodeIfPresent(at, forKey: .at)
        try values.encodeIfPresent(decidedAt, forKey: .decidedAt)
        try values.encodeIfPresent(categoryLabel, forKey: .categoryLabel); try values.encodeIfPresent(genre, forKey: .genre)
        try values.encodeIfPresent(service, forKey: .service); try values.encodeIfPresent(addedAt, forKey: .addedAt)
    }

    func with(status: String, decidedAt: String?) -> LAACampaign {
        var copy = LAACampaign(key: key, kind: kind, action: action, category: category, status: status, eligible: eligible, title: title,
                               organizer: organizer, benefit: benefit, deadline: deadline, reason: reason, conditions: conditions,
                               nextStep: nextStep, gbizid: gbizid, url: url, at: at, decidedAt: decidedAt)
        copy.categoryLabel = categoryLabel; copy.genre = genre; copy.service = service; copy.addedAt = addedAt
        return copy
    }
}

struct LAACampaignPage: Decodable, Sendable {
    let count: Int
    let items: [LAACampaign]
}

struct LAACampaignDecision: Decodable, Sendable {
    let key: String
    let kind: LAACampaign.Kind?
    let status: String
    let decidedAt: String?
}

/// The list is a calendar in words (owner, 2026-11-15 17:17): waiting rows
/// grouped by deadline day, soonest first, then the ones without a date. A row
/// whose deadline day has passed is gone from the list (2026-11-15 19:05).
/// The default is by category, then genre (the owner, 2026-11-15 via the
/// ledger's version 3); the owner may instead order by deadline or by when a
/// row was added.
enum LAACampaignSchedule {
    enum Order: String, CaseIterable, Identifiable {
        case category, deadline, newest
        var id: String { rawValue }
    }

    struct Group: Identifiable, Equatable {
        let id: String
        let title: String
        let urgent: Bool
        let items: [LAACampaign]
    }

    static let tokyoTimeZone: TimeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyoTimeZone
        return calendar
    }()

    private static let formatterLock = NSLock()
    private static let deadlineDayFormatter: DateFormatter = {
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = tokyoTimeZone
        format.locale = Locale(identifier: "ja_JP")
        format.dateFormat = "M月d日（E）"
        return format
    }()
    private static let addedMonthDayFormatter: DateFormatter = {
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = tokyoTimeZone
        format.locale = Locale(identifier: "ja_JP")
        format.dateFormat = "M月d日"
        return format
    }()

    static func formatDeadlineDay(_ date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return deadlineDayFormatter.string(from: date)
    }

    static func formatAddedMonthDay(_ date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return addedMonthDayFormatter.string(from: date)
    }

    /// `2026-11-30`, `2026-11-30 23:59` or `11月30日` → that day; anything else
    /// (`通年`, `投稿で確認`) has no day.
    static func day(_ deadline: String?, now: Date = Date()) -> Date? {
        guard let deadline else { return nil }
        let calendar = calendar
        let digits = deadline.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        if deadline.range(of: #"^\d{4}-\d{1,2}-\d{1,2}"#, options: .regularExpression) != nil, digits.count >= 3 {
            return calendar.date(from: DateComponents(year: digits[0], month: digits[1], day: digits[2]))
        }
        if deadline.range(of: #"^\d{1,2}月\d{1,2}日"#, options: .regularExpression) != nil, digits.count >= 2 {
            let year = calendar.component(.year, from: now)
            return calendar.date(from: DateComponents(year: year, month: digits[0], day: digits[1]))
        }
        return nil
    }

    /// Comparing with `<` only (PROJECT-RULES: no Date <= or >=).
    static func expired(_ item: LAACampaign, now: Date = Date()) -> Bool {
        guard let day = day(item.deadline, now: now) else { return false }
        return day < calendar.startOfDay(for: now)
    }

    /// True when `deadline` lands before `today + withinDays + 1` (strict `<`, never `<=`).
    static func isUrgent(_ deadline: String?, withinDays: Int = 3, now: Date = Date()) -> Bool {
        guard let target = day(deadline, now: now) else { return false }
        let today = calendar.startOfDay(for: now)
        if target < today { return false }
        guard let cutoff = calendar.date(byAdding: .day, value: withinDays + 1, to: today) else { return false }
        return target < cutoff
    }

    static func groups(_ waiting: [LAACampaign], order: Order = .category, now: Date = Date()) -> [Group] {
        let live = waiting.filter { !expired($0, now: now) }
        switch order {
        case .deadline: return byDeadline(live, now: now)
        case .newest:
            let items = live.sorted { ($0.addedAt ?? $0.at ?? "") > ($1.addedAt ?? $1.at ?? "") }
            return items.isEmpty ? [] : [Group(id: "newest", title: "追加順", urgent: false, items: items)]
        case .category:
            let soonest: (LAACampaign, LAACampaign) -> Bool = { a, b in
                switch (day(a.deadline, now: now), day(b.deadline, now: now)) {
                case let (x?, y?): x < y
                case (.some, nil): true
                default: false
                }
            }
            let order = categories(in: live)
            // Within a category, one group per genre by name; rows without a genre last.
            return order.flatMap { category -> [Group] in
                let rows = live.filter { $0.category == category }
                var genres: [String?] = Set(rows.compactMap(\.genre)).sorted().map { $0 }
                if rows.contains(where: { $0.genre == nil }) { genres.append(nil) }
                let name = rows.first.map { LAACampaignCopy.category($0) } ?? LAACampaignCopy.category(category)
                return genres.map { genre in
                    Group(id: "category-\(category.rawValue)-\(genre ?? "")", title: genre.map { "\(name) · \($0)" } ?? name,
                          urgent: false, items: rows.filter { $0.genre == genre }.sorted(by: soonest))
                }
            }
        }
    }

    static func categories(in items: [LAACampaign]) -> [LAACampaign.Category] {
        let present = Set(items.map(\.category))
        return LAACampaign.Category.known.filter(present.contains)
            + present.subtracting(LAACampaign.Category.known).sorted { $0.rawValue < $1.rawValue }
    }

    private static func byDeadline(_ live: [LAACampaign], now: Date) -> [Group] {
        let calendar = calendar
        let today = calendar.startOfDay(for: now)
        var dated: [Date: [LAACampaign]] = [:]
        var undated: [LAACampaign] = []
        for item in live {
            guard let day = day(item.deadline, now: now) else { undated.append(item); continue }
            dated[day, default: []].append(item)
        }
        var out = dated.keys.sorted().map { day -> Group in
            let isToday = day == today
            let isTomorrow = calendar.date(byAdding: .day, value: 1, to: today) == day
            let suffix = isToday ? " 今日まで" : isTomorrow ? " 明日まで" : "まで"
            return Group(id: "day-\(Int(day.timeIntervalSince1970))", title: Self.formatDeadlineDay(day) + suffix,
                         urgent: isToday || isTomorrow, items: dated[day] ?? [])
        }
        if !undated.isEmpty { out.append(Group(id: "undated", title: "締切なし・要確認", urgent: false, items: undated)) }
        return out
    }
}

enum LAACampaignCopy {
    static let section = "Campaigns"
    static let heading = "応募の判断"
    static let decided = "Decided"
    static let applied = "応募済み"
    static let appliedFilter = "応募済"
    static let decline = "見送る"
    static let open = "Open"
    static let empty = "該当する応募・特典はありません"
    static let unsupported = "Macのアップデート待ちです"
    static let unsupportedDetail = "MacのLAA Bridgeを更新すると、応募の判断を表示します。"

    static func order(_ order: LAACampaignSchedule.Order) -> String {
        switch order {
        case .category: "種類・ジャンル順"
        case .deadline: "期限順"
        case .newest: "追加が新しい順"
        }
    }

    static func category(_ category: LAACampaign.Category) -> String {
        switch category {
        case .prize: "懸賞"
        case .signup: "登録特典"
        case .grant: "助成金・補助金"
        case .unlock: "機能追加"
        case .perk: "利用者特典"
        case .deal: "セール"
        default: "その他"
        }
    }

    /// What 「はい」 means for the row's action: the routine applies, the owner
    /// applies, the routine drafts the application, or the routine proceeds.
    static func approve(_ action: String) -> String {
        switch action {
        case "agent_apply": "応募させる"
        case "self": "応募した"
        case "draft": "申請する"
        default: "進める"
        }
    }

    /// The quiet button on a declined row.
    static func reopen(_ action: String) -> String {
        switch action {
        case "agent_apply": "応募に変える"
        case "self": "応募したに変える"
        case "draft": "申請に変える"
        default: "進めるに変える"
        }
    }

    static func approvedNote(_ action: String) -> String {
        switch action {
        case "agent_apply": "次の11:00の定期実行で応募します。"
        case "self": "応募済みとして記録しました。"
        case "draft": "申請書の下書きをエージェントが作ります。提出とGビズIDの取得は社長が行います。"
        default: "次の定期実行でエージェントが進めます。"
        }
    }

    /// The ledger's name for the row's category, or the app's own.
    static func category(_ item: LAACampaign) -> String { item.categoryLabel ?? category(item.category) }

    /// Short English category label for `LAADecisionCard` (`SPEC.md` §A).
    static func englishCategory(_ category: LAACampaign.Category) -> String {
        switch category {
        case .prize: return "Prize"
        case .signup: return "Signup"
        case .grant: return "Grant"
        case .unlock: return "Unlock"
        case .perk: return "Perk"
        case .deal: return "Deal"
        default:
            let trimmed = category.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Other" : trimmed.capitalized
        }
    }

    /// Card deadline text and urgency (`▲` within 3 days or passed) using `<` only.
    static func cardDeadline(_ item: LAACampaign, now: Date = Date()) -> (text: String, urgent: Bool)? {
        guard let raw = item.deadline?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard let target = LAACampaignSchedule.day(raw, now: now) else { return (raw, false) }
        let calendar = LAACampaignSchedule.calendar
        let today = calendar.startOfDay(for: now)
        if target < today { return ("期限を過ぎています", true) }
        let days = calendar.dateComponents([.day], from: today, to: target).day ?? 0
        if days == 0 { return ("今日まで", true) }
        if days < 4 { return ("あと\(days)日", true) }
        if days < 7 { return ("あと\(days)日", false) }
        return (LAADateText.string(target, .monthDay) + "まで", false)
    }

    static func accessibilityLabel(_ item: LAACampaign, failure: String? = nil, now: Date = Date()) -> String {
        var parts = ["応募", category(item), item.title]
        if let benefit = item.benefit?.trimmingCharacters(in: .whitespacesAndNewlines), !benefit.isEmpty {
            parts.append("特典 \(benefit)")
        }
        if !item.waiting && !item.listed {
            parts.append(decision(item))
        } else if let dl = cardDeadline(item, now: now) {
            parts.append(dl.text)
        }
        if let source = item.organizer ?? item.service {
            parts.append(source)
        }
        if let failure, !failure.isEmpty { parts.append(failure) }
        return parts.joined(separator: "、")
    }

    /// `追加 11月15日`: when the row was first listed.
    static func added(_ item: LAACampaign) -> String? {
        guard let date = LAAWorkFreshness.date(item.addedAt ?? item.at) else { return nil }
        return "追加 " + LAACampaignSchedule.formatAddedMonthDay(date)
    }

    /// Every row says its category, what it gives, its deadline and when it
    /// was added (the owner, 2026-11-15); X posts retain their source mark.
    /// Under a category heading the category is not repeated (`category: false`).
    static func meta(_ item: LAACampaign, category showsCategory: Bool = true) -> String {
        [showsCategory ? category(item) : nil, item.kind == .x ? "X" : nil, item.organizer, item.service == item.organizer ? nil : item.service, item.benefit,
         item.deadline.map { "締切 \($0)" }, added(item), item.gbizid == true ? "GビズID要" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Why it waits, then the entry conditions (an X post has only these).
    static func body(_ item: LAACampaign) -> String? {
        let parts = [item.reason, item.conditions.map { "条件: \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// Normalizes verbose multi-line campaign summaries (e.g. long generated descriptions)
    /// into a clean, scannable preview capped at `maxChars` without mutating raw `body`.
    static func formattedSummary(_ text: String, maxChars: Int = 140) -> (preview: String, full: String, truncated: Bool) {
        let normalizedLines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let full = normalizedLines.joined(separator: "\n")
        let collapsed = normalizedLines.joined(separator: " / ")
        if collapsed.count <= maxChars && normalizedLines.count <= 2 {
            return (full, full, false)
        }
        let head = String(collapsed.prefix(maxChars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (head + "…", full, true)
    }

    /// `応募させる · 11月15日（日） 17:30`: what was chosen and when.
    static func decision(_ item: LAACampaign) -> String {
        let choice = item.applied ? applied : item.status == "drafted" ? "下書き済み" : item.approved ? approve(item.act) : decline
        guard let date = LAAWorkFreshness.date(item.applied ? item.at : item.decidedAt) else { return choice }
        return choice + " · " + LAADateText.string(date, .dayTime)
    }

    static func error(_ error: Error) -> String {
        if let error = error as? LAABridgeHTTPError {
            switch error.code {
            case "campaign_not_found": return "この応募は台帳に見つかりません。読み直してください。"
            case "campaign_not_pending": return "この応募はすでに処理されています。読み直してください。"
            case "campaign_kind_required": return "種類を特定できませんでした。読み直してください。"
            default: return LAAWorkHTTP.message(error)
            }
        }
        if let error = error as? LAABridgeError { return error.japaneseText }
        return "送信の結果を確認できません。読み直してください。"
    }
}

/// The list's state, shared by the Work hub (the segment's count) and the list.
@MainActor final class LAACampaignBoard: ObservableObject {
    enum Phase: Equatable { case idle, loaded, unsupported, failed(String) }

    @Published private(set) var items: [LAACampaign] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var loading = false
    @Published private(set) var sending: String?
    @Published private(set) var failures: [String: String] = [:]
    private var loadedAt: Date?
    private var visibleLoadCount = 0
    private var now: () -> Date = { Date() }

    /// Expiration also advances locally between reads from the Bridge.
    var current: [LAACampaign] {
        let date = now()
        return items.filter { $0.eligible && !LAACampaignSchedule.expired($0, now: date) }
    }
    var waiting: [LAACampaign] { current.filter(\.waiting) }
    func waiting(_ kind: LAACampaign.Kind) -> [LAACampaign] { waiting.filter { $0.kind == kind } }
    var categories: [LAACampaign.Category] { LAACampaignSchedule.categories(in: current) }
    var count: Int { waiting.count }
    /// Important-only count for the Campaigns tab notification badge (grants, urgent deadlines, needs_owner).
    var importantCount: Int {
        let date = now()
        return waiting.filter { $0.isImportant(now: date) }.count
    }

    func visible(category: LAACampaign.Category?, appliedOnly: Bool, query: String) -> [LAACampaign] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return current.filter { item in
            guard category == nil || category == item.category else { return false }
            if appliedOnly && !item.applied { return false }
            if term.isEmpty { return appliedOnly || !item.applied }
            return [item.title, item.organizer, item.benefit, LAACampaignCopy.category(item), item.genre, item.service, item.url,
                    item.applied ? LAACampaignCopy.applied : nil].compactMap { $0 }.contains {
                $0.range(of: term, options: [.caseInsensitive, .widthInsensitive]) != nil
            }
        }
    }

    func reset() { items = []; phase = .idle; loadedAt = nil; failures = [:] }

    func refreshIfStale(_ bridge: LAABridgeSession, quiet: Bool = false) async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 5, phase == .loaded { return }
        await load(bridge, quiet: quiet)
    }

    func load(_ bridge: LAABridgeSession, quiet: Bool = false) async {
        guard bridge.status == .paired else {
            if !items.isEmpty { items = [] }
            if phase != .idle { phase = .idle }
            return
        }
        let showLoading = LAADecisionDesktopSelection.showsVisibleLoading(
            isLoaded: phase == .loaded,
            hasItems: !items.isEmpty,
            quiet: quiet
        )
        if showLoading {
            visibleLoadCount += 1
            if !loading { loading = true }
        }
        defer {
            if showLoading {
                visibleLoadCount = max(0, visibleLoadCount - 1)
                if visibleLoadCount == 0 && loading { loading = false }
            }
        }
        do {
            let page: LAACampaignPage = try await bridge.read("/v1/campaigns?kind=all&status=all")
            if page.items != items { items = page.items }
            if phase != .loaded { phase = .loaded }
            loadedAt = Date()
        } catch is CancellationError {
        } catch let error as LAABridgeError {
            if case .other(status: 404, code: _) = error {
                if !items.isEmpty { items = [] }
                if phase != .unsupported { phase = .unsupported }
            } else {
                let nextPhase: Phase = .failed(error.japaneseText)
                if phase != nextPhase { phase = nextPhase }
            }
        } catch {
            let nextPhase: Phase = .failed(LAABridgeError.invalidResponse.japaneseText)
            if phase != nextPhase { phase = nextPhase }
        }
    }

    /// Records the owner's choice. The same choice twice records the same
    /// state, so a failure simply allows another tap.
    func decide(_ item: LAACampaign, approve: Bool, bridge: LAABridgeSession) async {
        guard sending == nil, let live = current.first(where: { $0.id == item.id }), live.waiting || live.changeable else { return }
        struct Body: Encodable { let choice: String; let kind: String }
        sending = item.id
        failures[item.id] = nil
        defer { sending = nil }
        do {
            let body = try JSONEncoder().encode(Body(choice: approve ? "approve" : "decline", kind: item.kind.rawValue))
            let result: LAACampaignDecision = try await LAAWorkHTTP.write(
                bridge, path: "/v1/campaigns/\(item.key)/decide", body: body, key: LAABridgeIdempotencyKey())
            if let index = items.firstIndex(where: { $0.id == item.id }), result.key == item.key {
                items[index] = items[index].with(status: result.status, decidedAt: result.decidedAt)
            }
        } catch is CancellationError {
        } catch {
            failures[item.id] = LAACampaignCopy.error(error)
        }
    }

    #if DEBUG
    func setForTesting(_ items: [LAACampaign], phase: Phase = .loaded, failures: [String: String] = [:], now: Date? = nil) {
        self.items = items; self.phase = phase; self.failures = failures
        if let now { self.now = { now } }
    }
    #endif
}

/// Work › Campaigns: eligible opportunities and choices. Applied entries
/// stay out of the default list but match searches or the 応募済 filter.
struct LAACampaignBoardView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaDesktop) private var laaDesktop
    @ObservedObject var board: LAACampaignBoard
    @State private var categoryRaw = ""
    @State private var appliedOnly = false
    @State private var query = ""
    @State private var selectedPhone: LAACampaign?
    @State private var selectedDesktopID: String?
    @State private var userClearedSelection = false
    @State private var browser: LAADecisionBrowserPage?
    @FocusState private var searching: Bool
    @FocusState private var listFocused: Bool
    @AppStorage("laa.work.campaigns.order") private var orderRaw = LAACampaignSchedule.Order.category.rawValue
    #if DEBUG
    var loadsOnAppear = true
    #endif

    static func macCommandAvailability(paired: Bool, loading: Bool, hasItems: Bool) -> (search: Bool, reload: Bool) {
        (search: hasItems, reload: paired && !loading)
    }

    private var visibleRows: [LAACampaign] {
        board.visible(category: selectedCategory, appliedOnly: appliedOnly, query: query)
    }

    private var activeGroups: [LAACampaignSchedule.Group] {
        LAACampaignSchedule.groups(visibleRows.filter { $0.waiting || $0.listed }, order: order)
    }

    private var decidedRows: [LAACampaign] {
        visibleRows.filter { !$0.waiting && !$0.listed && !$0.applied }
            .sorted { ($0.decidedAt ?? "") > ($1.decidedAt ?? "") }
    }

    private var appliedRows: [LAACampaign] {
        visibleRows.filter(\.applied).sorted { ($0.at ?? "") > ($1.at ?? "") }
    }

    private var orderedVisibleIDs: [String] {
        activeGroups.flatMap { $0.items.map(\.id) } + decidedRows.map(\.id) + appliedRows.map(\.id)
    }

    private var selectedDesktopItem: LAACampaign? {
        guard let selectedDesktopID else { return nil }
        return board.current.first { $0.id == selectedDesktopID }
            ?? board.items.first { $0.id == selectedDesktopID }
    }

    var body: some View {
        let commands = Self.macCommandAvailability(paired: bridge.status == .paired, loading: board.loading, hasItems: !board.items.isEmpty)
        content
            .background(LAAColor.background)
            .tint(LAAColor.link)
            .laaDecisionLinks($browser)
            .task(id: bridge.revision) {
                #if DEBUG
                guard loadsOnAppear else { return }
                #endif
                await board.refreshIfStale(bridge, quiet: true)
            }
            .onChange(of: orderedVisibleIDs, initial: true) { _, ids in selectFirstIfNeeded(ids) }
            .laaPhoneDetail(desktop: laaDesktop, item: $selectedPhone) { item in
                NavigationStack {
                    LAACampaignDetailView(
                        item: board.items.first { $0.id == item.id } ?? item,
                        board: board
                    ) {
                        selectedPhone = nil
                    }
                }
                .environmentObject(bridge)
                .laaSheetSize(.page)
            }
            .laaMacSectionCommands(LAAMacSectionCommands(
                canCreate: false,
                canSearch: commands.search,
                focusSearch: { searching = true },
                canReload: commands.reload,
                reload: { Task { await board.load(bridge) } }
            ))
            .accessibilityIdentifier("work.campaigns")
    }

    @ViewBuilder private var content: some View {
        switch board.phase {
        case .unsupported:
            message(LAACampaignCopy.unsupported, detail: LAACampaignCopy.unsupportedDetail, identifier: "work.campaigns.unsupported")
        case .failed(let text) where board.items.isEmpty:
            message("応募の判断を読めません", detail: text, identifier: "work.campaigns.failure", retry: true)
        case .idle where board.loading:
            LAALoadingDots().padding(LAASpacing.x6)
        default:
            if board.items.isEmpty && !board.loading {
                message(LAACampaignCopy.empty, identifier: "work.campaigns.empty")
            } else if laaDesktop {
                desktopBoard
            } else {
                phoneBoard
            }
        }
    }

    private var phoneBoard: some View {
        let rows = visibleRows
        let groups = activeGroups
        let decided = decidedRows
        let applied = appliedRows
        return VStack(alignment: .leading, spacing: 0) {
            controls
                .padding(.horizontal, LAADecisionCardMetrics.phoneMargin)
                .padding(.bottom, LAASpace.s8)
            List {
                if case .failed(let text) = board.phase {
                    Section {
                        loadFailureRow(text)
                            .listRowInsets(EdgeInsets(top: LAASpace.s8, leading: LAADecisionCardMetrics.phoneMargin,
                                                      bottom: LAASpace.s8, trailing: LAADecisionCardMetrics.phoneMargin))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                if rows.isEmpty {
                    Section {
                        Text(verbatim: LAACampaignCopy.empty)
                            .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                            .padding(.vertical, LAASpace.s16)
                            .listRowInsets(EdgeInsets(top: 0, leading: LAADecisionCardMetrics.phoneMargin,
                                                      bottom: 0, trailing: LAADecisionCardMetrics.phoneMargin))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .accessibilityIdentifier("work.campaigns.no-results")
                    }
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.items) { item in phoneCardRow(item) }
                    } header: {
                        LAADecisionSectionHeader(title: group.title, count: group.items.count, urgent: group.urgent)
                            .padding(.horizontal, LAADecisionCardMetrics.phoneMargin)
                            .padding(.top, group.id == groups.first?.id ? LAASpace.s8 : LAASpace.s16 + LAASpace.s4)
                            .padding(.bottom, LAADecisionCardMetrics.headerToCard)
                            .listRowInsets(EdgeInsets())
                            .background(LAAColor.background)
                            .accessibilityIdentifier("work.campaigns.group.\(group.id)")
                    }
                }
                if !decided.isEmpty {
                    Section {
                        ForEach(decided) { item in phoneCardRow(item) }
                    } header: {
                        LAADecisionSectionHeader(title: LAACampaignCopy.decided, count: decided.count)
                            .padding(.horizontal, LAADecisionCardMetrics.phoneMargin)
                            .padding(.top, groups.isEmpty ? LAASpace.s8 : LAASpace.s16 + LAASpace.s4)
                            .padding(.bottom, LAADecisionCardMetrics.headerToCard)
                            .listRowInsets(EdgeInsets())
                            .background(LAAColor.background)
                    }
                }
                if !applied.isEmpty {
                    Section {
                        ForEach(applied) { item in phoneCardRow(item) }
                    } header: {
                        LAADecisionSectionHeader(title: LAACampaignCopy.applied, count: applied.count)
                            .padding(.horizontal, LAADecisionCardMetrics.phoneMargin)
                            .padding(.top, appliedOnly || (groups.isEmpty && decided.isEmpty) ? LAASpace.s8 : LAASpace.s16 + LAASpace.s4)
                            .padding(.bottom, LAADecisionCardMetrics.headerToCard)
                            .listRowInsets(EdgeInsets())
                            .background(LAAColor.background)
                    }
                }
            }
            .listStyle(.plain)
            .textCase(nil)
            .listSectionSpacing(0)
            .scrollIndicators(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
            .scrollContentBackground(.hidden)
            .refreshable { await board.load(bridge) }
            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: board.items)
        }
    }

    private func phoneCardRow(_ item: LAACampaign) -> some View {
        cardRow(item, selected: false)
            .listRowInsets(EdgeInsets(top: 0, leading: LAADecisionCardMetrics.phoneMargin,
                                      bottom: LAADecisionCardMetrics.cardGap, trailing: LAADecisionCardMetrics.phoneMargin))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private var desktopBoard: some View {
        let scale = LAADecisionCardMetrics.scale
        let rows = visibleRows
        let groups = activeGroups
        let decided = decidedRows
        let applied = appliedRows
        return LAADecisionListDetail {
            VStack(spacing: 0) {
                controls
                    .padding(.leading, LAADecisionCardMetrics.macListLeading)
                    .padding(.trailing, LAADecisionCardMetrics.macListTrailing)
                    .padding(.top, LAASpace.s8 * scale)
                    .padding(.bottom, LAASpace.s8 * scale)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: LAADecisionCardMetrics.cardGap) {
                            if case .failed(let text) = board.phase {
                                loadFailureRow(text)
                            }
                            if rows.isEmpty {
                                Text(verbatim: LAACampaignCopy.empty)
                                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                                    .padding(.vertical, LAASpace.s16 * scale)
                                    .accessibilityIdentifier("work.campaigns.no-results")
                            }
                            ForEach(groups) { group in
                                LAADecisionSectionHeader(title: group.title, count: group.items.count, urgent: group.urgent)
                                    .padding(.top, group.id == groups.first?.id ? 0 : LAASpace.s16 * scale)
                                    .accessibilityIdentifier("work.campaigns.group.\(group.id)")
                                ForEach(group.items) { item in
                                    cardRow(item, selected: selectedDesktopID == item.id).id(item.id)
                                }
                            }
                            if !decided.isEmpty {
                                LAADecisionSectionHeader(title: LAACampaignCopy.decided, count: decided.count)
                                    .padding(.top, groups.isEmpty ? 0 : LAASpace.s16 * scale)
                                ForEach(decided) { item in
                                    cardRow(item, selected: selectedDesktopID == item.id).id(item.id)
                                }
                            }
                            if !applied.isEmpty {
                                LAADecisionSectionHeader(title: LAACampaignCopy.applied, count: applied.count)
                                    .padding(.top, appliedOnly || (groups.isEmpty && decided.isEmpty) ? 0 : LAASpace.s16 * scale)
                                ForEach(applied) { item in
                                    cardRow(item, selected: selectedDesktopID == item.id).id(item.id)
                                }
                            }
                        }
                        .padding(.leading, LAADecisionCardMetrics.macListLeading)
                        .padding(.trailing, LAADecisionCardMetrics.macListTrailing)
                        .padding(.top, LAASpace.s12 * scale)
                        .padding(.bottom, LAASpace.s32 * scale)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: board.items)
                    }
                    .onChange(of: selectedDesktopID) { _, id in
                        guard let id else { return }
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { proxy.scrollTo(id) }
                    }
                }
            }
            .background(LAAColor.background)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.return) {
                if let next = LAADecisionDesktopSelection.returnSelection(current: selectedDesktopID, navigableIDs: orderedVisibleIDs) {
                    userClearedSelection = false
                    selectedDesktopID = next
                }
                return .handled
            }
            .accessibilityIdentifier("work.campaigns.list")
        } detail: {
            if let item = selectedDesktopItem {
                LAACampaignDetailView(item: item, board: board) {}
                    .id(item.id + ":" + item.status)
            } else {
                LAAMacEmptyDetail(symbol: "megaphone", title: "応募を選んでください。")
            }
        }
        .onKeyPress(.escape) {
            guard selectedDesktopID != nil else { return .ignored }
            userClearedSelection = true
            selectedDesktopID = nil
            return .handled
        }
        .accessibilityIdentifier("work.campaigns.desktop")
    }

    private func loadFailureRow(_ text: String) -> some View {
        HStack(spacing: LAASpacing.x3) {
            Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            Spacer(minLength: 0)
            Button { Task { await board.load(bridge) } } label: { Text(verbatim: "Retry") }
                .buttonStyle(.plain).foregroundStyle(LAAColor.link)
        }
    }

    private var order: LAACampaignSchedule.Order { LAACampaignSchedule.Order(rawValue: orderRaw) ?? .category }
    private var selectedCategory: LAACampaign.Category? { board.categories.first { $0.rawValue == categoryRaw } }
    private func categoryName(_ category: LAACampaign.Category) -> String {
        board.current.first { $0.category == category }.map(LAACampaignCopy.category) ?? LAACampaignCopy.category(category)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: LAASpacing.x4) {
                Menu {
                    Picker(selection: $categoryRaw) {
                        Text(verbatim: "All Types").tag("")
                        ForEach(board.categories, id: \.self) { category in
                            Text(verbatim: categoryName(category)).tag(category.rawValue)
                        }
                    } label: { Text(verbatim: "Type") }
                    .pickerStyle(.inline)
                } label: {
                    menuLabel(selectedCategory.map(categoryName) ?? "All Types")
                }
                .accessibilityIdentifier("work.campaigns.category")
                Spacer(minLength: 0)
                Menu {
                    Picker(selection: $appliedOnly) {
                        Text(verbatim: "通常").tag(false)
                        Text(verbatim: LAACampaignCopy.appliedFilter).tag(true)
                    } label: { Text(verbatim: "Status") }
                    .pickerStyle(.inline)
                    Divider()
                    Picker(selection: $orderRaw) {
                        ForEach(LAACampaignSchedule.Order.allCases) { Text(verbatim: LAACampaignCopy.order($0)).tag($0.rawValue) }
                    } label: { Text(verbatim: "Sort Order") }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: appliedOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.link)
                        .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: "Filter and Sort"))
                .accessibilityValue(Text(verbatim: appliedOnly ? LAACampaignCopy.appliedFilter : ""))
                .accessibilityIdentifier("work.campaigns.display")
                if laaDesktop {
                    LAAChromeIconButton(systemName: "arrow.clockwise", label: "再読み込み", identifier: "work.campaigns.reload") {
                        Task { await board.load(bridge) }
                    }
                    .disabled(board.loading)
                }
            }
            LAASearchField(placeholder: "Search", text: $query,
                           identifier: "work.campaigns.search", focus: $searching)
        }
    }

    private func menuLabel(_ title: String) -> some View {
        Label { Text(verbatim: title) } icon: { Image(systemName: "chevron.down") }
            .laaTextStyle(.secondary).fontWeight(.semibold).foregroundStyle(LAAColor.link)
            .frame(minHeight: LAASpacing.minimumTouchTarget)
            .contentShape(Rectangle())
    }

    private func cardRow(_ item: LAACampaign, selected: Bool) -> some View {
        let isSettled = !item.waiting && !item.listed
        let failure = board.failures[item.id]
        let deadline = isSettled ? nil : LAACampaignCopy.cardDeadline(item)
        let urgent = failure != nil || (item.waiting && deadline?.urgent == true)
        return LAADecisionCard(
            shape: isSettled ? .solidCircle : .solidSquare,
            category: LAACampaignCopy.englishCategory(item.category),
            ref: nil,
            trailingStatus: Self.cardTrailingStatus(item, deadline: deadline),
            title: item.title,
            titleWeight: isSettled ? .regular : .strong,
            summary: Self.cardSummary(item),
            keyLine: Self.cardKeyLine(item),
            source: Self.cardSource(item),
            showsImageGlyph: false,
            note: Self.cardNote(item, failure: failure),
            needsAttention: urgent,
            selected: selected,
            desktop: laaDesktop,
            open: { show(item) },
            accessibilityLabel: LAACampaignCopy.accessibilityLabel(item, failure: failure),
            accessibilityIdentifier: "work.campaign.\(item.id)",
            contextMenu: { rowMenu(item) }
        )
    }

    @ViewBuilder private func rowMenu(_ item: LAACampaign) -> some View {
        Button { show(item) } label: { Text(verbatim: "Open") }
        Button { openLink(item) } label: { Text(verbatim: "Open Link") }
        if item.waiting {
            Button { Task { await board.decide(item, approve: true, bridge: bridge) } } label: {
                Text(verbatim: LAACampaignCopy.approve(item.act))
            }
            .disabled(board.sending != nil)
            Button { Task { await board.decide(item, approve: false, bridge: bridge) } } label: {
                Text(verbatim: LAACampaignCopy.decline)
            }
            .disabled(board.sending != nil)
        } else if item.changeable {
            Button { Task { await board.decide(item, approve: !item.approved, bridge: bridge) } } label: {
                Text(verbatim: item.approved ? "見送りに変える" : LAACampaignCopy.reopen(item.act))
            }
            .disabled(board.sending != nil)
        }
    }

    private func show(_ item: LAACampaign) {
        if laaDesktop {
            userClearedSelection = false
            selectedDesktopID = item.id
        } else {
            selectedPhone = item
        }
    }

    private func openLink(_ item: LAACampaign) {
        guard let url = URL(string: item.url) else { return }
        #if targetEnvironment(macCatalyst)
        openURL(url)
        #else
        if let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            browser = LAADecisionBrowserPage(url: url)
        } else {
            openURL(url)
        }
        #endif
    }

    private func selectFirstIfNeeded(_ ids: [String]) {
        guard laaDesktop else { return }
        let next = LAADecisionDesktopSelection.reconcile(
            current: selectedDesktopID,
            availableIDs: ids,
            navigableIDs: ids,
            userCleared: userClearedSelection
        )
        guard next != selectedDesktopID else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            selectedDesktopID = next
        }
    }

    private func move(_ delta: Int) {
        guard let next = LAADecisionDesktopSelection.step(
            current: selectedDesktopID,
            navigableIDs: orderedVisibleIDs,
            delta: delta
        ) else { return }
        userClearedSelection = false
        selectedDesktopID = next
    }

    static func cardTrailingStatus(_ item: LAACampaign, deadline: (text: String, urgent: Bool)? = nil,
                                   now: Date = Date()) -> LAADecisionCardTrailingStatus? {
        if !item.waiting && !item.listed {
            return .init(kind: .settled, text: LAACampaignCopy.decision(item))
        }
        guard let dl = deadline ?? LAACampaignCopy.cardDeadline(item, now: now) else { return nil }
        return .init(kind: (item.waiting && dl.urgent) ? .urgent : .plain, text: dl.text)
    }

    static func cardSummary(_ item: LAACampaign) -> String? {
        if let reason = LAADecisionCardMetrics.compactPreview(item.reason) { return reason }
        return LAADecisionCardMetrics.compactPreview(item.conditions)
    }

    static func cardKeyLine(_ item: LAACampaign) -> LAADecisionCardKeyLine? {
        let isSettled = !item.waiting && !item.listed
        if let benefit = item.benefit?.trimmingCharacters(in: .whitespacesAndNewlines), !benefit.isEmpty {
            return .init(checked: isSettled, key: "特典", value: benefit)
        }
        if isSettled {
            return .init(checked: true, key: "回答", value: LAACampaignCopy.decision(item))
        }
        return nil
    }

    static func cardSource(_ item: LAACampaign) -> String? {
        if let organizer = item.organizer?.trimmingCharacters(in: .whitespacesAndNewlines), !organizer.isEmpty {
            return organizer
        }
        if let service = item.service?.trimmingCharacters(in: .whitespacesAndNewlines), !service.isEmpty {
            return service
        }
        return item.kind == .x ? "X" : nil
    }

    static func cardNote(_ item: LAACampaign, failure: String?) -> LAADecisionCardNote? {
        if let failure, !failure.isEmpty {
            return .init(warning: "届いていません", text: failure, action: nil)
        }
        if item.approved {
            return .init(warning: nil, text: LAACampaignCopy.approvedNote(item.act), action: nil)
        }
        return nil
    }

    private func message(_ title: String, detail: String? = nil, identifier: String, retry: Bool = false) -> some View {
        VStack(spacing: LAASpacing.x3) {
            Text(verbatim: title).laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText).multilineTextAlignment(.center)
            if let detail {
                Text(verbatim: detail).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText).multilineTextAlignment(.center)
            }
            if retry {
                Button { Task { await board.load(bridge) } } label: { Text(verbatim: "Retry") }.laaGlassButton()
            }
        }
        .padding(LAASpacing.x8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(identifier)
    }
}

/// Detail view for one campaign entry: shown in the right pane on Mac and a sheet on iPhone.
private struct LAACampaignDetailView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.openURL) private var openURL
    @Environment(\.laaDesktop) private var laaDesktop
    @ObservedObject var board: LAACampaignBoard
    let onFinished: () -> Void

    @State private var item: LAACampaign
    @State private var browser: LAADecisionBrowserPage?

    init(item: LAACampaign, board: LAACampaignBoard, onFinished: @escaping () -> Void) {
        _item = State(initialValue: item)
        self.board = board
        self.onFinished = onFinished
    }

    private var sending: Bool { board.sending == item.id }

    var body: some View {
        Group {
            if laaDesktop {
                scrollBody.laaReadableWidth(LAADesktopMetrics.documentWidth)
            } else {
                scrollBody.safeAreaInset(edge: .bottom) {
                    if item.waiting { phoneActionBar }
                }
            }
        }
        .background { if !laaDesktop { LAAColor.background.ignoresSafeArea() } }
        .foregroundStyle(LAAColor.text)
        .tint(LAAColor.link)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !laaDesktop {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton { onFinished() }
                        .accessibilityIdentifier("work.campaign.close")
                }
            }
        }
        .laaDecisionLinks($browser)
        .onChange(of: board.items) { _, items in
            if let fresh = items.first(where: { $0.id == item.id }), fresh != item {
                item = fresh
            }
        }
    }

    private var scrollBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s24) {
                header
                if let failure = board.failures[item.id] {
                    Text(verbatim: failure)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                        .accessibilityIdentifier("work.campaign.failure.\(item.id)")
                }
                if !item.waiting && !item.listed {
                    decidedBlock
                }
                detailsSection
                openLinkButton
                if laaDesktop, item.waiting {
                    desktopActionBar
                }
            }
            .padding(.horizontal, laaDesktop ? LAASpacing.x8 : LAASpacing.horizontal)
            .padding(.top, laaDesktop ? LAASpacing.x6 : LAASpacing.x2)
            .padding(.bottom, LAASpacing.x8)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(spacing: LAASpace.s8) {
                Text(verbatim: LAACampaignCopy.englishCategory(item.category))
                    .laaTextStyle(.note)
                    .fontWeight(.medium)
                    .textCase(.uppercase)
                    .tracking(LAAType.sectionSize * 0.11)
                    .foregroundStyle(LAAColor.secondaryText)
                if let genre = item.genre, !genre.isEmpty {
                    Text(verbatim: "· \(genre)")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                }
            }
            Text(verbatim: item.title)
                .laaTextStyle(.heading)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            let metaLine = [
                item.organizer,
                item.service == item.organizer ? nil : item.service,
                item.deadline.map { "締切 \($0)" },
                LAACampaignCopy.added(item),
                item.gbizid == true ? "GビズID要" : nil,
            ].compactMap { $0 }.joined(separator: " · ")
            if !metaLine.isEmpty {
                Text(verbatim: metaLine)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            if let benefit = item.benefit, !benefit.isEmpty {
                detailRow(label: "特典", value: benefit)
            }
            if let reason = item.reason, !reason.isEmpty {
                detailRow(label: "理由", value: reason)
            }
            if let conditions = item.conditions, !conditions.isEmpty {
                detailRow(label: "条件", value: conditions)
            }
            if let next = item.nextStep, !next.isEmpty {
                detailRow(label: "必要な準備", value: next)
            }
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule).accessibilityHidden(true)
            Text(verbatim: label)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .padding(.top, LAASpace.s8)
            Text(verbatim: value)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var openLinkButton: some View {
        Button {
            if let url = URL(string: item.url) {
                #if targetEnvironment(macCatalyst)
                openURL(url)
                #else
                if let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                    browser = LAADecisionBrowserPage(url: url)
                } else {
                    openURL(url)
                }
                #endif
            }
        } label: {
            HStack(spacing: LAASpace.s8) {
                Text(verbatim: LAACampaignCopy.open)
                    .laaTextStyle(.secondary)
                    .fontWeight(.medium)
                    .underline()
                LAAIconImage(.externalLink, size: LAAIconSize.inline * LAADecisionCardMetrics.scale)
            }
            .foregroundStyle(LAAColor.link)
            .frame(minHeight: LAASpacing.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.url)
        .accessibilityHint(Text(verbatim: URL(string: item.url)?.host() ?? item.url))
        .accessibilityIdentifier("work.campaign.open.\(item.id)")
    }

    private var decidedBlock: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(spacing: LAASpace.s12) {
                HStack(spacing: LAASpace.s8) {
                    if item.approved || item.applied {
                        LAAIconImage(.check, size: LAAIconSize.inline * LAADecisionCardMetrics.scale)
                            .foregroundStyle(item.approved ? LAAColor.link : LAAColor.secondaryText)
                    }
                    Text(verbatim: LAACampaignCopy.decision(item))
                        .laaTextStyle(.secondary)
                        .fontWeight(.semibold)
                        .foregroundStyle(item.approved ? LAAColor.link : LAAColor.secondaryText)
                }
                .accessibilityIdentifier("work.campaign.status.\(item.id)")
                Spacer(minLength: 0)
                if item.changeable {
                    Button { Task { await board.decide(item, approve: !item.approved, bridge: bridge) } } label: {
                        Text(verbatim: item.approved ? "見送りに変える" : LAACampaignCopy.reopen(item.act))
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.link)
                            .frame(minHeight: LAASpacing.minimumTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(board.sending != nil)
                    .accessibilityIdentifier("work.campaign.change.\(item.id)")
                }
            }
            if item.approved {
                Text(verbatim: LAACampaignCopy.approvedNote(item.act))
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
    }

    private var desktopActionBar: some View {
        HStack(spacing: LAASpace.s16) {
            approveButton
            declineButton
            Spacer(minLength: 0)
        }
        .padding(.top, LAASpace.s8)
    }

    private var phoneActionBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            HStack(spacing: LAASpace.s16) {
                declineButton
                Spacer(minLength: 0)
                approveButton
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.vertical, LAASpace.s12)
            .background(LAAColor.background)
        }
    }

    private var approveButton: some View {
        let scale = LAADecisionCardMetrics.scale
        return Button { Task { await board.decide(item, approve: true, bridge: bridge) } } label: {
            Group {
                if sending {
                    LAALoadingDots()
                } else {
                    Text(verbatim: LAACampaignCopy.approve(item.act))
                        .laaTextStyle(.body)
                        .fontWeight(.semibold)
                }
            }
            .foregroundStyle(LAAColor.filledButtonText)
            .padding(.horizontal, (laaDesktop ? LAAControl.Mac.primary.paddingH : LAAControl.IPhone.primary.paddingH) * scale)
            .frame(minHeight: (laaDesktop ? LAAControl.Mac.primary.height : LAAControl.IPhone.primary.height) * scale)
            .background(LAAColor.filledButton, in: RoundedRectangle(cornerRadius: LAARadius.button * scale, style: .continuous))
        }
        .buttonStyle(LAADecisionPressStyle())
        .disabled(board.sending != nil)
        .accessibilityIdentifier("work.campaign.approve.\(item.id)")
    }

    private var declineButton: some View {
        Button { Task { await board.decide(item, approve: false, bridge: bridge) } } label: {
            Text(verbatim: LAACampaignCopy.decline)
                .laaTextStyle(.secondary)
                .fontWeight(.medium)
                .foregroundStyle(LAAColor.secondaryText)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(board.sending != nil)
        .accessibilityIdentifier("work.campaign.decline.\(item.id)")
    }
}
#endif
