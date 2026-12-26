#if LAA_BUILD
import SwiftUI
import LAAKit

/// One reading on a provider card: a quota window (`5h`, `7d`, `Monthly`,
/// Claude's `Mythos`) or an amount (a balance, credits, a benefit meter).
/// A window has `remainingPercent`; an amount has `amount` text and its own
/// `fraction`. Nil is unknown (「未取得」 over an empty track), never zero.
struct LAAUsageCardWindow: Equatable, Identifiable {
    let id: String
    let label: String
    let remainingPercent: Double?
    let resetsAt: Date?
    /// An amount's value text (`$160.24`, `183,158 AI credits`); nil for a window.
    var amount: String? = nil
    /// An amount's meter: what is left of its grant, cap or level.
    var amountFraction: Double? = nil
    /// The line under the bar for an amount (expiry, fetch time).
    var note: String? = nil
    /// True when a daily reading missed its next run (`staleReadingAge`) so the UI highlights it.
    var isStale: Bool = false
    /// What an unknown value says in place of 「未取得」 when the reason is known
    /// (「規約同意待ち」, 「更新待ち」…); nil keeps 「未取得」 for a plain failed read.
    var unreadLabel: String? = nil

    /// Known value: a window's share or an amount's text.
    var isKnown: Bool { remainingPercent != nil || amount != nil }
    var fraction: Double? { amount != nil ? amountFraction : remainingPercent.map { $0 / 100 } }
}

/// What each Usage card shows, decided away from the view so it is testable.
enum LAAUsageCardModel {
    /// The provider's quota item from the usage feed.
    /// For Muse, accepts both the consolidated `provider.muse.quota` entry and legacy `group == "muse"` items.
    static func item(_ provider: String, in items: [LAAUsageItem]) -> LAAUsageItem? {
        if let direct = items.first(where: { $0.id.hasPrefix("provider.\(provider).") && $0.kind == "quota" && $0.source == "codexbar-usage-proxy" }) {
            return direct
        }
        if provider == "muse" {
            let groupItems = accounts(items, group: "muse")
            return LAAWidgetUsageBuilder.activeAccount(groupItems)
                ?? groupItems.first(where: { $0.availability == "available" })
                ?? groupItems.first
        }
        return nil
    }

    /// A grouped service's accounts in deterministic display order:
    /// Google Ultra seats (`ultra`, `ultra2`, `ultra3`, ...) numerically,
    /// then legacy pool accounts (`sub2`, `sub3`, `sub4`), then any other by id.
    static func accounts(_ items: [LAAUsageItem], group: String = LAAWidgetUsageBuilder.googleGroup) -> [LAAUsageItem] {
        let filtered = items.filter { $0.group == group && $0.kind == "quota" && $0.source == "codexbar-usage-proxy" }
        if group == LAAWidgetUsageBuilder.googleGroup {
            return filtered.sorted {
                LAAWidgetUsageBuilder.googleAccountSortKey(forItemID: $0.id) < LAAWidgetUsageBuilder.googleAccountSortKey(forItemID: $1.id)
            }
        }
        return filtered.sorted { $0.id < $1.id }
    }

    /// The account a card's top rows speak for: AI Ultra's primary `ultra` account
    /// (never a pool account), Muse's account in use.
    static func displayedAccount(_ accounts: [LAAUsageItem], provider: String) -> LAAUsageItem? {
        if provider == LAAWidgetUsageBuilder.googleGroup { return LAAWidgetUsageBuilder.ultraAccount(accounts) }
        return LAAWidgetUsageBuilder.activeAccount(accounts) ?? accounts.first
    }

    /// All Google AI Ultra accounts (`ultra`, `ultra2`, `ultra3`, ...) in seat order.
    static func ultraAccounts(_ accounts: [LAAUsageItem]) -> [LAAUsageItem] {
        accounts.filter(LAAWidgetUsageBuilder.isUltraAccount)
            .sorted {
                LAAWidgetUsageBuilder.googleAccountSortKey(forItemID: $0.id) < LAAWidgetUsageBuilder.googleAccountSortKey(forItemID: $1.id)
            }
    }

    /// Additional Ultra accounts beyond primary `ultra` (`ultra2`, `ultra3`, ...),
    /// rendered as top-level sibling cards beside the primary AI Ultra card.
    static func additionalUltraAccounts(_ accounts: [LAAUsageItem]) -> [LAAUsageItem] {
        ultraAccounts(accounts).filter { (LAAWidgetUsageBuilder.ultraSeatNumber(forItemID: $0.id) ?? 0) >= 2 }
    }

    /// Legacy Google AI Pro accounts were completely retired (owner 2026-12-20):
    /// only AI Ultra seats (`ultra`, `ultra2`, ...) are shown.
    static func poolAccounts(_ accounts: [LAAUsageItem]) -> [LAAUsageItem] {
        []
    }

    /// Card provider identifier for a Google account item:
    /// `ultra` -> `"google-ai-pro"`, `ultra2` -> `"google-ai-pro-ultra2"`.
    static func cardProviderID(for item: LAAUsageItem) -> String {
        if let seat = LAAWidgetUsageBuilder.ultraSeatNumber(forItemID: item.id) {
            return LAAWidgetUsageBuilder.ultraProviderID(seat: seat)
        }
        if let aid = LAAWidgetUsageBuilder.googleAccountID(for: item.id) {
            return "\(LAAWidgetUsageBuilder.googleGroup)-\(aid)"
        }
        return item.group ?? LAAWidgetUsageBuilder.googleGroup
    }

    /// The code-owned name keyed strictly by ID: `AI Ultra`, `AI Ultra 2`…;
    /// never an address, upstream feed label, or `"Gemini"` for a Google account.
    static func accountName(_ item: LAAUsageItem) -> String {
        if let known = LAAWidgetUsageBuilder.googleAccountName(forItemID: item.id) { return known }
        if item.group == LAAWidgetUsageBuilder.googleGroup { return LAAWidgetUsageBuilder.aiUltraName }
        return item.label.isEmpty ? item.id : item.label
    }

    /// Routing priority label (`#1`, `#2`, ...) for Google AI Ultra accounts
    /// when multiple Ultra seats are present; nil for a single-seat setup.
    static func ultraPriorityLabel(for item: LAAUsageItem?, in accounts: [LAAUsageItem]) -> String? {
        guard let item else { return nil }
        let ultras = ultraAccounts(accounts)
        guard ultras.count > 1, let index = ultras.firstIndex(where: { $0.id == item.id }) else { return nil }
        return "#\(index + 1)"
    }

    /// Active routing status label for a Google AI Ultra account.
    /// Reports `"Active"` when Gemini routes through this seat, or `"3p Active"`
    /// when only Antigravity 3p routes through this seat while Gemini uses another.
    static func activeStatusLabel(for item: LAAUsageItem?) -> String? {
        guard let item else { return nil }
        if item.active == true { return LAACopy.Usage.inUse }
        if item.detail?.active3p == true { return LAACopy.Usage.inUse3p }
        return nil
    }

    /// The windows a card draws. Codex and Google show the 5h and 7d windows
    /// their reading has (both, unknown, when there is none); Claude always
    /// shows 5h and 7d, then Mythos on the next row; Muse has only its weekly
    /// Free allowance.
    static func windows(provider: String, item: LAAUsageItem?, now: Date) -> [LAAUsageCardWindow] {
        let usable = item.map { $0.availability == "available" } ?? false
        func window(_ period: LAAWidgetUsageBuilder.Period) -> LAAUsageCardWindow? {
            guard let item, usable else { return nil }
            let remaining: Double?
            let reset: String?
            if period == .fable {
                guard let fable = item.fableWeekly(at: now) else { return nil }
                remaining = fable.remainingPercent; reset = fable.resetsAt
            } else {
                guard let found = item.ordinaryWindow(minutes: period.minutes) else { return nil }
                remaining = found.remainingPercent; reset = found.resetsAt
            }
            let resetDate = LAAUsageItem.date(reset)
            // A window whose reset has passed no longer holds that share.
            let current = resetDate.map { now < $0 } ?? true
            guard current, let remaining, remaining.isFinite, (0...100).contains(remaining) else {
                return unknown(period)
            }
            return LAAUsageCardWindow(id: period.rawValue, label: period.abbreviation, remainingPercent: remaining, resetsAt: resetDate)
        }
        func unknown(_ period: LAAWidgetUsageBuilder.Period) -> LAAUsageCardWindow {
            LAAUsageCardWindow(id: period.rawValue, label: period.abbreviation, remainingPercent: nil, resetsAt: nil)
        }
        if provider == "claude" {
            return [LAAWidgetUsageBuilder.Period.fiveHour, .weekly].map { window($0) ?? unknown($0) }
        }
        if provider == "muse" || provider == "grok-bot" { return [window(.weekly) ?? unknown(.weekly)] }
        if provider == "opencode-go" {
            return [window(.fiveHour) ?? unknown(.fiveHour), window(.weekly) ?? unknown(.weekly), monthly(item, now: now)]
        }
        let present = [LAAWidgetUsageBuilder.Period.fiveHour, .weekly].compactMap(window)
        var rows = present.isEmpty ? [unknown(.fiveHour), unknown(.weekly)] : present
        let isGoogleProvider = provider == LAAWidgetUsageBuilder.googleGroup
            || provider.hasPrefix("\(LAAWidgetUsageBuilder.googleGroup)-")
        if isGoogleProvider, let item, usable {
            let tp = item.thirdPartyWindows(at: now)
            if !tp.isEmpty {
                let byID = Dictionary(uniqueKeysWithValues: tp.compactMap { entry in entry.id.map { ($0, entry) } })
                // Emit only active/fetched 3p windows (never synthesize 「未取得」 when Antigravity
                // marks 3p-5h disabled because 3p-weekly is exhausted, matching Gemini's compactMap).
                for (wid, label) in [(LAAUsageItem.thirdPartyFiveHourID, "Claude (3p) 5h"),
                                     (LAAUsageItem.thirdPartyWeeklyID, "Claude (3p) 7d")] {
                    if let entry = byID[wid], let remaining = entry.remainingPercent {
                        let resetDate = LAAUsageItem.date(entry.resetsAt)
                        if resetDate.map({ now < $0 }) ?? true {
                            rows.append(LAAUsageCardWindow(id: wid, label: label, remainingPercent: remaining, resetsAt: resetDate))
                        }
                    }
                }
            }
        }
        return rows
    }

    /// OpenCode's monthly window (43 200 minutes).
    private static func monthly(_ item: LAAUsageItem?, now: Date) -> LAAUsageCardWindow {
        let unknown = LAAUsageCardWindow(id: "monthly", label: "Monthly", remainingPercent: nil, resetsAt: nil)
        guard let item, item.availability == "available",
              let found = item.ordinaryWindows.first(where: { $0.windowMinutes == 43_200 }),
              let remaining = found.remainingPercent, remaining.isFinite, (0...100).contains(remaining) else { return unknown }
        let reset = LAAUsageItem.date(found.resetsAt)
        guard reset.map({ now < $0 }) ?? true else { return unknown }
        return LAAUsageCardWindow(id: "monthly", label: "Monthly", remainingPercent: remaining, resetsAt: reset)
    }

    // MARK: Amount cards

    /// Daily readings (06:00 JST, retried up to three times half an hour apart) are stale once
    /// they miss the next day's run: 30 hours, not 24, so a reading taken at 06:38 is not
    /// called stale before the next morning's run lands (owner 2026-12-11: 「Stale」が残る).
    static let staleReadingAge: TimeInterval = 30 * 3600

    static func isStaleReading(_ item: LAAUsageItem?, now: Date) -> Bool {
        guard let item, item.availableValue != nil, let observed = LAAUsageItem.date(item.observedAt) else { return false }
        return !(now.timeIntervalSince(observed) < staleReadingAge)
    }

    /// When a reading was fetched, always shown on amount rows: the age.
    static func fetched(_ item: LAAUsageItem?, now: Date) -> String? {
        guard let item, item.availableValue != nil, let observed = LAAUsageItem.date(item.observedAt) else { return nil }
        return LAAUsageAge.text(observed, at: now)
    }

    /// Claude API and Refuseless: one USD balance on the card, counting down
    /// from its level after the last top-up; Claude API notes its expiry, and
    /// an unconfigured Refuseless key renders an explicit waiting-for-key state
    /// without fabricating a balance or triggering billing.
    static func amount(provider: String, items: [LAAUsageItem], now: Date) -> LAAUsageCardWindow {
        let item = items.first {
            $0.id == "provider.\(provider).balance" && $0.source == "codexbar-usage-proxy"
        }
        let lapsed = item?.isExpired(now: now) == true
        let value = lapsed ? nil : item?.availableValue
        let granted = item?.detail?.grantedAmount ?? item?.detail?.monthlyGrantedAmount
        let fraction = LAAUsageMeterRule.balanceFraction(remaining: value, granted: granted)
        let expiry = lapsed ? LAACopy.Usage.lapsed : LAAUsageValueText.expiry(item?.detail?.expiresOnUtc)
        let unreadNote: String? = {
            guard value == nil, !lapsed else { return nil }
            if provider == "refuseless", item?.nullReason == "not_configured" {
                return "APIキー未設定（設定後に残高を表示）"
            }
            return Self.unreadHint(item)
        }()
        return LAAUsageCardWindow(id: "balance", label: "Balance",
                                  remainingPercent: nil, resetsAt: nil,
                                  amount: LAAUsageValueText.text(value, unit: "usd"), amountFraction: fraction,
                                  note: expiry ?? unreadNote,
                                  unreadLabel: value == nil && !lapsed ? Self.unreadLabel(item) : nil)
    }

    /// AI Ultra (Others): the subscription's metered extras (owner 2026-12-07:
    /// Prepaid and Monthly cap removed; owner 2026-12-14: Colab hidden here
    /// because Colab has its own dedicated card; Flow/Flow Music meter against
    /// monthly maximums).
    static let benefitRows: [(key: String, label: String)] = [
        ("api-credit", "API credit"),
        ("flow", "Flow"),
        ("flow-music", "Flow Music"),
        ("storage", "Storage"),
    ]

    /// Canonical monthly maximums from HQ benefits.json for metered Ultra extras.
    static let benefitMonthlyMax: [String: Double] = [
        "flow": 25_000,
        "flow-music": 30_000,
        "colab": 2_000,
    ]

    /// AI Ultra (Others) cards open by default (2026-12-11): a card is closed
    /// only when the owner closed it (`collapsed`, comma-separated card ids).
    static func benefitsOpen(_ id: String, collapsed: String) -> Bool {
        !collapsed.split(separator: ",").contains { $0 == id }
    }

    /// The `collapsed` list after the owner taps a benefits card's chevron.
    static func toggledBenefits(_ id: String, collapsed: String) -> String {
        var closed = Set(collapsed.split(separator: ",").map(String.init))
        if closed.contains(id) { closed.remove(id) } else { closed.insert(id) }
        return closed.sorted().joined(separator: ",")
    }

    /// Why an unread extra is empty, in plain Japanese under its 「Unknown」
    /// (owner 2026-12-11: 「flowとかUltra2はusageにない」). Bridge's reason code
    /// first, then the feed's null reason; nil for a plain fetch failure.
    static func unreadHint(_ item: LAAUsageItem?) -> String? {
        guard let item, item.availableValue == nil else { return nil }
        switch item.detail?.reasonCode {
        case "flow_terms_pending": return "Flowの利用規約に未同意（このアカウントで同意後に計測）"
        case "music_single_session": return "AI Ultra側で計測（ブラウザで1アカウントのみ）"
        case "prepaid_not_enabled": return "前払い未設定"
        case "console_signed_out": return "ログアウト中"
        case "gemini_web_refresh_pending": return geminiWebRefreshHint
        default: break
        }
        switch item.nullReason {
        case "auth_required": return "要ログイン"
        case "not_configured": return "未設定"
        case "freshness_unknown": return "8日以上未更新"
        default: return nil
        }
    }

    /// The short word an unknown value shows instead of 「未取得」 when Bridge or the
    /// feed says why (owner 2026-12-11: 「未取得」が残る); nil for a plain failed read.
    static func unreadLabel(_ item: LAAUsageItem?) -> String? {
        guard let item, item.availableValue == nil else { return nil }
        switch item.detail?.reasonCode {
        case "flow_terms_pending": return "規約同意待ち"
        case "music_single_session": return "Ultra 1で計測"
        case "prepaid_not_enabled": return "前払い未設定"
        case "console_signed_out": return "要ログイン"
        case "gemini_web_refresh_pending": return "更新待ち"
        default: break
        }
        switch item.nullReason {
        case "auth_required": return "要ログイン"
        case "not_configured": return "未設定"
        case "freshness_unknown": return "更新待ち"
        default: return nil
        }
    }

    /// Why a Web Gemini window has no number: its reading is past the window's age or reset,
    /// and the usage routine reads it again within the hour.
    static let geminiWebRefreshHint = "リセット後の再取得待ち（1時間以内に更新）"

    /// Web Gemini (2026-12-11): the Gemini app's Task meter of the card's Ultra account,
    /// 5-hour window and weekly cap, as Bridge's `gemini-web-*` quota items.
    static let geminiWebRows: [(key: String, label: String)] = [
        ("gemini-web-5h", "Gemini Web 5h"),
        ("gemini-web-weekly", "Gemini Web 7d"),
    ]

    /// The card's Web Gemini rows, only those the feed carries: remaining percent with
    /// the reset the page named, or the reason it waits (never a stale number, never 0).
    static func geminiWeb(_ items: [LAAUsageItem], now: Date,
                          group: String = LAAWidgetUsageBuilder.benefitsGroup) -> [LAAUsageCardWindow] {
        geminiWebRows.compactMap { row in
            guard let item = items.first(where: {
                $0.id == "provider.\(group).\(row.key)" && $0.source == "codexbar-usage-proxy"
            }) else { return nil }
            let window = item.ordinaryWindows.first
            let reset = LAAUsageItem.date(window?.resetsAt)
            let current = reset.map { now < $0 } ?? true
            if item.availability == "available", current,
               let remaining = window?.remainingPercent ?? item.value, remaining.isFinite, (0...100).contains(remaining) {
                let checked = LAAUsageItem.date(item.observedAt).map { LAAUsageAge.text($0, at: now) }
                return LAAUsageCardWindow(id: row.key, label: row.label, remainingPercent: remaining, resetsAt: reset,
                                          note: reset == nil ? checked : nil)
            }
            // A window whose reset passed since Bridge's last read waits like Bridge's own refresh code.
            return LAAUsageCardWindow(id: row.key, label: row.label, remainingPercent: nil, resetsAt: nil,
                                      note: unreadHint(item) ?? (current ? nil : geminiWebRefreshHint),
                                      unreadLabel: unreadLabel(item) ?? (current ? nil : "更新待ち"))
        }
    }

    /// On Hold cards stand only while the feed lists their service: ChatGPT (Pi) and
    /// Refuseless no longer read (2026-12-11), and Bridge leaves them out until they do.
    static func listedOnHoldSlots(_ items: [LAAUsageItem]) -> [LAAWidgetUsageBuilder.Slot] {
        LAAWidgetUsageBuilder.onHoldCardSlots.filter { slot in
            items.contains { $0.id.hasPrefix("provider.\(slot.provider).") && $0.source == "codexbar-usage-proxy" }
        }
    }

    /// The Ultra seats whose extras the feed carries beyond the first
    /// (`google-ai-ultra2-others`, ...), in seat order: one AI Ultra N (Others)
    /// card each after AI Ultra (Others) (2026-12-09).
    static func additionalBenefitSeats(_ items: [LAAUsageItem]) -> [Int] {
        Array(Set(items.compactMap { item -> Int? in
            guard item.source == "codexbar-usage-proxy", item.id.hasPrefix("provider.") else { return nil }
            let group = item.id.dropFirst("provider.".count).split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
            guard let seat = LAAWidgetUsageBuilder.benefitsSeat(forGroup: group), seat >= 2 else { return nil }
            return seat
        })).sorted()
    }

    /// One row per benefit, known or not: every bar measures what remains relative
    /// to its monthly grant/cap (or free / total for storage). A reading that missed its next daily run (30h) is flagged as stale.
    /// `group` picks the Ultra account: `google-ai-ultra-others` or `google-ai-ultra<N>-others`.
    static func benefits(_ items: [LAAUsageItem], now: Date,
                         group: String = LAAWidgetUsageBuilder.benefitsGroup) -> [LAAUsageCardWindow] {
        benefitRows.map { row in
            let item = items.first {
                $0.id == "provider.\(group).\(row.key)" && $0.source == "codexbar-usage-proxy"
            }
            let lapsed = item?.isExpired(now: now) == true
            let value = lapsed ? nil : item?.availableValue
            let granted = item?.detail?.grantedAmount ?? benefitMonthlyMax[row.key]
            let unit = item?.detail?.creditUnit ?? item?.unit ?? ""
            var text = LAAUsageValueText.text(value, unit: unit)
            var fraction = LAAUsageMeterRule.grantFraction(remaining: value, granted: granted)
            switch row.key {
            case "flow", "flow-music":
                if let remaining = value, let cap = granted, cap > 0,
                   let leftNum = LAAUsageValueText.text(remaining, unit: "count"),
                   let capNum = LAAUsageValueText.text(cap, unit: unit) {
                    text = "\(leftNum) / \(capNum)"
                    fraction = LAAUsageMeterRule.grantFraction(remaining: remaining, granted: cap)
                }
            case "storage":
                if let used = value, let total = item?.detail?.totalBytes, total.isFinite, total > 0, total < 1e18,
                   used.isFinite, used >= 0, used <= total {
                    text = "Free " + LAACapacityBytes.text(total - used) + " / " + LAACapacityBytes.text(total)
                    fraction = 1 - used / total
                } else {
                    text = nil; fraction = nil
                }
            default:
                break
            }
            let stale = text != nil && isStaleReading(item, now: now)
            let ageNote = text == nil ? nil : fetched(item, now: now).map { stale ? LAACopy.Usage.stale + " · " + $0 : $0 }
            let notes = [lapsed ? LAACopy.Usage.lapsed : LAAUsageValueText.expiry(item?.detail?.expiresOnUtc),
                         ageNote, text == nil && !lapsed ? unreadHint(item) : nil].compactMap { $0 }
            return LAAUsageCardWindow(id: row.key, label: row.label, remainingPercent: nil, resetsAt: nil,
                                      amount: text, amountFraction: text == nil ? nil : fraction,
                                      note: notes.isEmpty ? nil : notes.joined(separator: " · "),
                                      isStale: stale, unreadLabel: text == nil && !lapsed ? unreadLabel(item) : nil)
        } + geminiWeb(items, now: now, group: group)
    }

    // MARK: Pi Google AI Ultra pool status (no fabricated percentage meter)

    static let piGoogleItemID = "provider.pi-google.status"

    static func piGoogleItem(in items: [LAAUsageItem]) -> LAAUsageItem? {
        items.first { $0.id == piGoogleItemID && $0.kind == "status" && $0.source == "codexbar-usage-proxy" }
    }

    static func piGoogleReasonText(_ code: String?, kind: String? = nil) -> String? {
        for raw in [code, kind] {
            switch raw {
            case "monthly_third_party_allowance_exhausted": return "月次サードパーティ枠到達"
            case "daily_quota", "daily_limit": return "日次上限到達"
            case "quota_exhausted", "pi_google_exhausted": return "利用上限到達"
            case "burst_rate_limit", "burst_429": return "レート制限（429）"
            case "provider_overloaded", "overload_503": return "一時過負荷（503）"
            case "pi_google_not_signed_in": return "OAuth再ログインが必要"
            case "pi_google_disabled": return "設定により停止中"
            default: continue
            }
        }
        return nil
    }

    static func piGoogleAccountLabel(_ id: String) -> String {
        if id == "ultra" { return LAAWidgetUsageBuilder.aiUltraName }
        if id.hasPrefix("ultra"), let seat = Int(id.dropFirst("ultra".count)), seat >= 2 {
            return "\(LAAWidgetUsageBuilder.aiUltraName) \(seat)"
        }
        return LAAWidgetUsageBuilder.aiUltraName
    }

    /// Honest operational state for Pi Google AI Ultra (`provider.pi-google.status`).
    /// Returns nil when the feed does not include the row (older Bridge compatibility).
    /// Never synthesizes or guesses a remaining percentage.
    static func piGoogleStatus(in items: [LAAUsageItem], now: Date) -> LAAPiGoogleStatusDisplay? {
        guard let item = piGoogleItem(in: items) else { return nil }
        let ageText: String? = LAAUsageFreshness.isPast(item, at: now)
            ? LAAUsageItem.date(item.observedAt).map { LAAUsageAge.text($0, at: now) }
            : nil
        guard item.availability == "available", let detail = item.detail, let rawStatus = detail.status else {
            return LAAPiGoogleStatusDisplay(
                badgeText: LAAWidgetUsageBuilder.notFetched,
                tone: .muted,
                summaryText: "Pi Google の状態は未取得です",
                fallbackText: nil,
                resetsAt: nil,
                meterNote: "残量% APIなし（状態・実行枠・解除予定を表示）",
                accounts: [],
                ageText: ageText
            )
        }

        let rawAccounts = detail.accounts?.value ?? []
        let accounts: [LAAPiGoogleAccountDisplay] = rawAccounts.map { acct in
            let label = piGoogleAccountLabel(acct.id)
            let active = max(0, acct.activeSessions ?? 0)
            let cap = max(1, acct.perAccountCap ?? detail.perAccountCap ?? 3)
            let sessionsText = "実行 \(active)/\(cap)"
            let until = LAAUsageItem.date(acct.cooldownUntil)
            let cooldownActive = until.map { now < $0 } ?? false
            let cooldownExpired = until.map { !(now < $0) } ?? false

            let stateText: String
            let tone: LAAPiGoogleTone
            var cooldownNote: String? = nil
            var shownReset: Date? = nil

            switch acct.state {
            case "exhausted":
                if cooldownExpired {
                    stateText = "解除確認中"
                    tone = .caution
                    cooldownNote = "解除時刻経過（次回更新で反映）"
                } else {
                    stateText = "上限到達"
                    tone = .critical
                    cooldownNote = piGoogleReasonText(acct.cooldownReason, kind: acct.cooldownKind)
                    shownReset = cooldownActive ? until : nil
                }
            case "cooling":
                if cooldownExpired {
                    stateText = "解除確認中"
                    tone = .caution
                    cooldownNote = "解除時刻経過（次回更新で反映）"
                } else {
                    stateText = "待機中"
                    tone = .caution
                    cooldownNote = piGoogleReasonText(acct.cooldownReason, kind: acct.cooldownKind)
                    shownReset = cooldownActive ? until : nil
                }
            case "auth_required":
                stateText = "要ログイン"
                tone = .caution
                cooldownNote = "7日OAuth再認証が必要"
            case "at_cap":
                stateText = "枠満杯"
                tone = .caution
            default:
                stateText = active > 0 ? "使用中" : "稼働可能"
                tone = .active
            }
            return LAAPiGoogleAccountDisplay(
                id: acct.id,
                label: label,
                stateText: stateText,
                tone: tone,
                sessionsText: sessionsText,
                cooldownNote: cooldownNote,
                resetsAt: shownReset
            )
        }

        let anyReady = rawAccounts.contains { $0.ready == true }
        let activeTotal = max(0, detail.activeSessions ?? Int(item.value ?? 0))
        let concurrencyCap = max(0, detail.concurrencyCap ?? detail.maxConcurrent ?? 6)
        let topReset = LAAUsageItem.date(detail.resetsAt)
        let activeReset = topReset.flatMap { now < $0 ? $0 : nil }
        let resetExpired = topReset.map { !(now < $0) } ?? false

        let badgeText: String
        let tone: LAAPiGoogleTone
        switch rawStatus {
        case "open":
            badgeText = "稼働中"
            tone = .active
        case "cooling":
            badgeText = anyReady ? "一部待機中" : "クールダウン中"
            tone = .caution
        case "exhausted":
            badgeText = resetExpired ? "解除確認中" : "上限到達"
            tone = resetExpired ? .caution : .critical
        case "auth_required":
            badgeText = "要再ログイン"
            tone = .caution
        default:
            badgeText = "停止中"
            tone = .muted
        }

        let reasonText = piGoogleReasonText(detail.reasonCode)
        let summaryText: String
        let fallbackText: String?
        if detail.fallbackActive == true {
            if detail.fallbackAvailable == false {
                fallbackText = "Antigravity も残量不足（回復待ち）"
            } else {
                fallbackText = "Antigravity へ自動フォールバック中"
            }
            if resetExpired {
                summaryText = "クールダウン解除時刻を経過（次回更新で確認）"
            } else if let reasonText {
                summaryText = reasonText
            } else {
                summaryText = "全枠クールダウン中"
            }
        } else {
            fallbackText = nil
            if rawStatus == "cooling", anyReady {
                summaryText = "残り枠で Pi Google 継続中 · 実行 \(activeTotal)/\(concurrencyCap)枠"
            } else {
                summaryText = "Pi Google 優先ルート稼働中 · 実行 \(activeTotal)/\(concurrencyCap)枠"
            }
        }

        return LAAPiGoogleStatusDisplay(
            badgeText: badgeText,
            tone: tone,
            summaryText: summaryText,
            fallbackText: fallbackText,
            resetsAt: activeReset,
            meterNote: detail.meterAvailable == true ? nil : "残量% APIなし（状態・実行枠・解除予定を表示）",
            accounts: accounts,
            ageText: ageText
        )
    }

    /// Honest per-account Pi Google operational state nested inside each
    /// AI Ultra card (owner 2026-12-14). Prefers `item.detail.piGoogle`
    /// attached directly to the Ultra seat item and falls back to the legacy
    /// `provider.pi-google.status` accounts array for older Bridges.
    /// Returns nil when neither source carries Pi Google state.
    static func piGoogleSeat(
        seat: Int,
        item: LAAUsageItem?,
        items: [LAAUsageItem],
        now: Date
    ) -> LAAPiGoogleSeatDisplay? {
        let targetID = seat == 1 ? "ultra" : "ultra\(seat)"
        let poolItem = piGoogleItem(in: items)
        let poolDetail = poolItem?.detail
        let nested = item?.detail?.piGoogle?.value
        let poolAccount = poolDetail?.accounts?.value?.first(where: { $0.id == targetID })
        let account = nested ?? poolAccount

        guard let account else {
            // If `provider.pi-google.status` exists but could not be read, show an honest
            // unavailable nested row on primary AI Ultra (and seats listed nowhere else).
            guard let poolItem, poolItem.availability != "available" else { return nil }
            let ageText: String? = LAAUsageFreshness.isPast(poolItem, at: now)
                ? LAAUsageItem.date(poolItem.observedAt).map { LAAUsageAge.text($0, at: now) }
                : nil
            return LAAPiGoogleSeatDisplay(
                id: targetID,
                stateText: LAAWidgetUsageBuilder.notFetched,
                tone: .muted,
                sessionsText: nil,
                cooldownNote: "状態未取得",
                fallbackText: nil,
                resetsAt: nil,
                meterNote: "残量% APIなし",
                ageText: ageText
            )
        }

        let active = max(0, account.activeSessions ?? 0)
        let cap = max(1, account.perAccountCap ?? poolDetail?.perAccountCap ?? 3)
        let sessionsText = "実行 \(active)/\(cap)"
        let until = LAAUsageItem.date(account.cooldownUntil)
        let cooldownActive = until.map { now < $0 } ?? false
        let cooldownExpired = until.map { !(now < $0) } ?? false

        let stateText: String
        let tone: LAAPiGoogleTone
        var cooldownNote: String? = nil
        var shownReset: Date? = nil

        switch account.state {
        case "exhausted":
            if cooldownExpired {
                stateText = "解除確認中"
                tone = .caution
                cooldownNote = "解除時刻経過（次回更新で反映）"
            } else {
                stateText = "上限到達"
                tone = .critical
                cooldownNote = piGoogleReasonText(account.cooldownReason, kind: account.cooldownKind)
                shownReset = cooldownActive ? until : nil
            }
        case "cooling":
            if cooldownExpired {
                stateText = "解除確認中"
                tone = .caution
                cooldownNote = "解除時刻経過（次回更新で反映）"
            } else {
                stateText = "待機中"
                tone = .caution
                cooldownNote = piGoogleReasonText(account.cooldownReason, kind: account.cooldownKind)
                shownReset = cooldownActive ? until : nil
            }
        case "auth_required":
            stateText = "要ログイン"
            tone = .caution
            cooldownNote = "7日OAuth再認証が必要"
        case "at_cap":
            stateText = "枠満杯"
            tone = .caution
        case "disabled":
            stateText = "停止中"
            tone = .muted
            cooldownNote = piGoogleReasonText(account.cooldownReason, kind: account.cooldownKind)
        default:
            stateText = active > 0 ? "使用中" : "稼働可能"
            tone = .active
        }

        let fallbackActive = account.fallbackActive ?? poolDetail?.fallbackActive ?? false
        let fallbackAvailable = account.fallbackAvailable ?? poolDetail?.fallbackAvailable
        let fallbackText: String? = fallbackActive
            ? (fallbackAvailable == false
                ? "Antigravity も残量不足（回復待ち）"
                : "Antigravity へ自動フォールバック中")
            : nil

        let meterAvailable = account.meterAvailable ?? poolDetail?.meterAvailable ?? false
        let meterNote: String? = meterAvailable ? nil : "残量% APIなし"

        let ageText: String? = {
            if let updated = LAAUsageItem.date(account.updatedAt), now.timeIntervalSince(updated) > 15 * 60 {
                return LAAUsageAge.text(updated, at: now)
            }
            if let poolItem, LAAUsageFreshness.isPast(poolItem, at: now),
               let observed = LAAUsageItem.date(poolItem.observedAt) {
                return LAAUsageAge.text(observed, at: now)
            }
            return nil
        }()

        return LAAPiGoogleSeatDisplay(
            id: account.id.isEmpty ? targetID : account.id,
            stateText: stateText,
            tone: tone,
            sessionsText: sessionsText,
            cooldownNote: cooldownNote,
            fallbackText: fallbackText,
            resetsAt: shownReset,
            meterNote: meterNote,
            ageText: ageText
        )
    }
}

enum LAAPiGoogleTone: Equatable {
    case active, caution, critical, muted
}

struct LAAPiGoogleAccountDisplay: Equatable, Identifiable {
    let id: String
    let label: String
    let stateText: String
    let tone: LAAPiGoogleTone
    let sessionsText: String
    let cooldownNote: String?
    let resetsAt: Date?
}

struct LAAPiGoogleSeatDisplay: Equatable, Identifiable {
    let id: String
    let stateText: String
    let tone: LAAPiGoogleTone
    let sessionsText: String?
    let cooldownNote: String?
    let fallbackText: String?
    let resetsAt: Date?
    let meterNote: String?
    let ageText: String?
}

struct LAAPiGoogleStatusDisplay: Equatable {
    let badgeText: String
    let tone: LAAPiGoogleTone
    let summaryText: String
    let fallbackText: String?
    let resetsAt: Date?
    let meterNote: String?
    let accounts: [LAAPiGoogleAccountDisplay]
    let ageText: String?
}

/// Amounts on the cards, in the screen's locale and units.
enum LAAUsageValueText {
    static func text(_ number: Double?, unit: String, locale: Locale = LAADateText.locale) -> String? {
        guard let number, number.isFinite else { return nil }
        if unit == "usd" { return LAAUsageMoney.text(number, locale: locale) }
        if unit == "percent", number > 0, number < 0.01 { return "<0.01%" }
        if unit == "percent", number < 100, number > 99.99 { return ">99.99%" }
        let maxDigits = unit == "percent" ? 2 : (unit == "jpy" ? 0 : 6)
        let digits = number.formatted(.number.locale(locale).precision(.fractionLength(0...maxDigits)))
        let shown = number > 0 && number < 0.000001 && unit != "percent" ? "<0.000001" : digits
        switch unit {
        case "percent": return shown + "%"
        case "jpy": return shown.hasPrefix("<") ? "<¥1" : "¥" + shown
        case "credits": return shown + " credits"
        case "count", "": return shown
        default: return shown + " " + unit
        }
    }

    /// The day a credit lapses, as its billing page names it (a UTC date),
    /// including the year so multi-year credits never read as past dates.
    static func expiry(_ text: String?) -> String? {
        guard let text, text.count == 10 else { return nil }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2],
              (2000...2999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        return LAACopy.Usage.expires + " \(year)/\(month)/\(day)"
    }
}

/// Bytes for the benefit storage row, as Storage counts them.
/// Storage sold in decimal units (Google One's "30 TB"), so it reads as sold,
/// never as 27.28 TiB.
enum LAACapacityBytes {
    static func text(_ value: Double) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .decimal
        formatter.allowedUnits = [.useMB, .useGB, .useTB]
        // A feed value past Int64 would trap the conversion; it reads as unknown.
        guard let bytes = Int64(exactly: value.rounded()), bytes >= 0 else { return LAAWidgetUsageBuilder.notFetched }
        return formatter.string(fromByteCount: bytes)
    }
}

/// An Orca-style provider card (`component.card.provider`, class
/// `provider-card`): `surface`, radius 16, a 1px `rule` outline, padding 16,
/// gap 12. A header (mark 18 + name 16/500), then the windows in two columns
/// (one at accessibility sizes). The screen's one refresh lives in its
/// header; a card never carries its own.
struct LAAUsageProviderCard<Accessory: View, Extra: View>: View {
    let provider: String
    let name: String
    var role: String? = nil
    let windows: [LAAUsageCardWindow]
    let note: String?
    var noteIsStale: Bool = false
    let now: Date
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        let tokens = LAAComponentToken.ProviderCard.self
        VStack(alignment: .leading, spacing: tokens.gap) {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                if LAAUsageProviderMark.exists(for: provider) { LAAUsageProviderMark(provider: provider) }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: name).laaFont(tokens.headerName, weight: .medium).foregroundStyle(LAAColor.text)
                            .accessibilityAddTraits(.isHeader)
                            .fixedSize()
                        if let role {
                            Text(verbatim: role)
                                .laaFont(tokens.windowLabel)
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name).laaFont(tokens.headerName, weight: .medium).foregroundStyle(LAAColor.text)
                            .accessibilityAddTraits(.isHeader)
                        if let role {
                            Text(verbatim: role)
                                .laaFont(tokens.windowLabel)
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: LAASpacing.x2)
                if let note {
                    Text(verbatim: note).laaTextStyle(.note).monospacedDigit()
                        .fontWeight(noteIsStale ? .medium : .regular)
                        .foregroundStyle(noteIsStale ? LAAColor.caution : LAAColor.secondaryText).lineLimit(1)
                }
                accessory()
            }
            if !windows.isEmpty {
                LAAUsageWindowGrid(windows: windows, now: now)
            }
            extra()
        }
        .padding(tokens.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: tokens.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: tokens.radius, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: tokens.outline)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.card.\(provider)")
    }
}

extension LAAUsageProviderCard where Extra == EmptyView {
    init(provider: String, name: String, role: String? = nil, windows: [LAAUsageCardWindow], note: String?, noteIsStale: Bool = false, now: Date,
         @ViewBuilder accessory: @escaping () -> Accessory) {
        self.init(provider: provider, name: name, role: role, windows: windows, note: note, noteIsStale: noteIsStale, now: now,
                  accessory: accessory, extra: { EmptyView() })
    }
}

/// The windows in a 2-column grid (column gap 12, row gap 8); a third window
/// starts the next row. One column at accessibility text sizes.
struct LAAUsageWindowGrid: View {
    let windows: [LAAUsageCardWindow]
    let now: Date
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let tokens = LAAComponentToken.ProviderCard.self
        let columns = typeSize.isAccessibilitySize ? 1 : tokens.windowColumns
        Grid(alignment: .topLeading, horizontalSpacing: tokens.windowColumnGap, verticalSpacing: tokens.windowRowGap) {
            ForEach(Array(stride(from: 0, to: windows.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(windows[start..<min(start + columns, windows.count)]) { window in
                        LAAUsageWindowCell(window: window, now: now)
                    }
                    if columns == 2, start + 1 >= windows.count {
                        Color.clear.frame(height: 0).gridCellUnsizedAxes([.vertical])
                    }
                }
            }
        }
    }
}

/// One window: label 12 muted and the value 13/500 in tabular digits on a
/// line, the 4pt square bar, and the reset 12 muted below. Unknown draws
/// the empty track and 「未取得」, never 0%.
struct LAAUsageWindowCell: View {
    let window: LAAUsageCardWindow
    let now: Date

    var body: some View {
        let tokens = LAAComponentToken.ProviderCard.self
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                Text(verbatim: window.label).laaFont(tokens.windowLabel).foregroundStyle(LAAColor.secondaryText)
                Spacer(minLength: LAASpace.s4)
                if let amount = window.amount {
                    Text(verbatim: amount)
                        .laaFont(tokens.windowValue, weight: .medium).monospacedDigit().foregroundStyle(valueColor)
                        .lineLimit(1).minimumScaleFactor(0.8)
                } else if let remaining = window.remainingPercent {
                    Text(verbatim: LAAEmployeeUsageText.percent(remaining))
                        .laaFont(tokens.windowValue, weight: .medium).monospacedDigit().foregroundStyle(valueColor)
                } else {
                    Text(verbatim: window.unreadLabel ?? LAAWidgetUsageBuilder.notFetched)
                        .laaFont(tokens.windowLabel).foregroundStyle(LAAColor.secondaryText)
                }
            }
            LAAUsageMeterTrack(fraction: window.fraction)
            if let reset = window.resetsAt {
                Text(verbatim: LAAUsageResetText.full(reset, now: now))
                    .laaFont(tokens.windowLabel).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
            } else if let note = window.note {
                Text(verbatim: note)
                    .laaFont(tokens.windowLabel, weight: window.isStale ? .medium : .regular)
                    .monospacedDigit()
                    .foregroundStyle(window.isStale ? LAAColor.caution : LAAColor.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: window.label))
        .accessibilityValue(Text(verbatim: accessibilityValue))
        .accessibilityIdentifier("laa.usage.window.\(window.id)")
    }

    private var valueColor: Color {
        switch LAAMeterLevel(remaining: window.fraction) {
        case .critical: LAAColor.critical
        case .caution: LAAColor.caution
        case .normal, .unknown: LAAColor.text
        }
    }

    private var accessibilityValue: String {
        if let amount = window.amount { return window.note.map { amount + ", " + $0 } ?? amount }
        guard let value = window.remainingPercent else {
            let unknown = window.unreadLabel ?? LAAWidgetUsageBuilder.notFetched
            return window.note.map { unknown + ", " + $0 } ?? unknown
        }
        let text = LAAEmployeeUsageText.percent(value)
        return window.resetsAt.map { text + ", Reset " + LAAUsageResetText.full($0, now: now) } ?? text
    }
}

/// Percent text shared by the cards: two decimals at most, never rounded
/// to 0% or 100% when it is not.
enum LAAEmployeeUsageText {
    static func percent(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "<0.01%" }
        if value < 100 && value > 99.99 { return ">99.99%" }
        return value.formatted(.number.locale(Locale(identifier: "ja_JP")).precision(.fractionLength(0...2))) + "%"
    }
}

/// Compact per-account Pi Google operational status section nested inside
/// each AI Ultra / AI Ultra 2 card (owner 2026-12-14). Displays seat state,
/// active/cap sessions, cooldown lift time, and Antigravity fallback notice
/// without fabricating a remaining percentage bar.
struct LAAPiGoogleNestedSection: View {
    let display: LAAPiGoogleSeatDisplay
    let now: Date

    private var footerText: String? {
        let parts = [display.meterNote, display.ageText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        let tokens = LAAComponentToken.ProviderCard.self
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Rectangle().fill(LAAColor.separator).frame(height: 1)
                .padding(.bottom, LAASpace.s4)
            HStack(alignment: .center, spacing: LAASpace.s8) {
                if LAAUsageProviderMark.exists(for: "pi-google") {
                    LAAUsageProviderMark(provider: "pi-google", size: 16)
                }
                Text(verbatim: "Pi Google")
                    .laaFont(tokens.windowLabel, weight: .medium)
                    .foregroundStyle(LAAColor.text)
                if let sessions = display.sessionsText {
                    Text(verbatim: sessions)
                        .laaFont(tokens.windowLabel)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: LAASpace.s4)
                HStack(spacing: LAASpace.s4) {
                    Circle().fill(toneColor(display.tone)).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(verbatim: display.stateText)
                        .laaFont(tokens.windowLabel, weight: .semibold)
                        .foregroundStyle(toneColor(display.tone))
                }
                .accessibilityIdentifier("laa.usage.piGoogle.seat.\(display.id).badge")
            }

            if let fallback = display.fallbackText {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                    Image(systemName: "arrow.triangle.branch")
                        .laaFont(tokens.windowLabel, weight: .semibold)
                        .foregroundStyle(LAAColor.caution)
                        .accessibilityHidden(true)
                    Text(verbatim: fallback)
                        .laaFont(tokens.windowLabel, weight: .medium)
                        .foregroundStyle(LAAColor.text)
                }
                .accessibilityIdentifier("laa.usage.piGoogle.seat.\(display.id).fallback")
            }

            if let reset = display.resetsAt {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                    if let note = display.cooldownNote {
                        Text(verbatim: note)
                            .laaFont(tokens.windowLabel)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    Spacer(minLength: LAASpace.s4)
                    Text(verbatim: "解除 \(LAAUsageResetText.full(reset, now: now))")
                        .laaFont(tokens.windowLabel)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                }
            } else if let note = display.cooldownNote {
                Text(verbatim: note)
                    .laaFont(tokens.windowLabel)
                    .foregroundStyle(LAAColor.secondaryText)
            }

            if let footer = footerText {
                Text(verbatim: footer)
                    .laaFont(tokens.windowLabel)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.piGoogle.seat.\(display.id)")
    }

    private func toneColor(_ tone: LAAPiGoogleTone) -> Color {
        switch tone {
        case .active: LAAColor.link
        case .caution: LAAColor.caution
        case .critical: LAAColor.critical
        case .muted: LAAColor.secondaryText
        }
    }
}
#endif
