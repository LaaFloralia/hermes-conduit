#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

// MARK: - Tone

/// Semantic colour roles shared by the compute header cell, the Google sheet
/// and the Veritas surfaces. Views map these to `LAAColor` tokens only.
enum LAAWorkTone: Equatable {
    case text
    case secondaryText
    case link
    case attention
    case end

    var color: Color {
        switch self {
        case .text: return LAAColor.text
        case .secondaryText: return LAAColor.secondaryText
        case .link: return LAAColor.link
        case .attention: return LAAColor.attention
        case .end: return LAAColor.end
        }
    }
}

// MARK: - Presentation

/// One styled run inside a single-line compute label.
struct LAAWorkComputeSegment: Equatable {
    let text: String
    let tone: LAAWorkTone
    var medium: Bool = false
}

struct LAAWorkComputeHeader: Equatable {
    let googleFull: [LAAWorkComputeSegment]
    let googleNarrow: [LAAWorkComputeSegment]
    let webFull: String
    let webTone: LAAWorkTone
    let webCompactShape: String
    let webCompactShapeTone: LAAWorkTone
    let colabFull: [LAAWorkComputeSegment]
    let colabNarrow: [LAAWorkComputeSegment]
    let accessibilityValue: String
}

/// Pure, unit-testable formatting for the compute cell and Google sheet.
enum LAAWorkComputePresentation {
    // MARK: Account names

    static func normalizeAccount(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        switch trimmed {
        case "ultra", "ultra1", "ultra 1", "u1":
            return "ultra1"
        case "ultra2", "ultra 2", "u2":
            return "ultra2"
        case "pro", "sub4", "aipro", "ai_pro", "ai-pro", "ai pro":
            return "pro"
        default:
            return trimmed
        }
    }

    static func accountName(_ id: String) -> String {
        switch normalizeAccount(id) {
        case "ultra1": return "Ultra 1"
        case "ultra2": return "Ultra 2"
        case "pro": return "AI Pro"
        case let other?:
            return other
        case nil:
            return "—"
        }
    }

    static func shortAccountName(_ id: String) -> String {
        switch normalizeAccount(id) {
        case "ultra1": return "U1"
        case "ultra2": return "U2"
        case "pro": return "Pro"
        case let other?: return other
        case nil: return "—"
        }
    }

    private static func sortRank(_ id: String) -> Int {
        switch normalizeAccount(id) {
        case "ultra1": return 0
        case "ultra2": return 1
        case "pro": return 2
        default: return 3
        }
    }

    static func sortedAccounts<T>(_ accounts: [T], id: (T) -> String) -> [T] {
        accounts.sorted { lhs, rhs in
            let lRank = sortRank(id(lhs))
            let rRank = sortRank(id(rhs))
            if lRank != rRank { return lRank < rRank }
            return normalizeAccount(id(lhs)) ?? "" < normalizeAccount(id(rhs)) ?? ""
        }
    }

    // MARK: Google

    static func effectivePreferred(_ google: LAAReviewerSnapshot.Compute.Google?) -> String? {
        guard let google else { return nil }
        let preferred = normalizeAccount(google.preferred)
        if let preferred, google.accounts.contains(where: { normalizeAccount($0.id) == preferred }) {
            return preferred
        }
        if let first = sortedAccounts(google.accounts, id: \.id).first {
            return normalizeAccount(first.id)
        }
        return preferred
    }

    static func googleAccounts(_ google: LAAReviewerSnapshot.Compute.Google?,
                               active: String?) -> [LAAReviewerSnapshot.Compute.Google.Account] {
        guard let google else { return [] }
        var accounts = google.accounts.filter { account in
            if normalizeAccount(account.id) == "pro" { return active == "pro" }
            return true
        }
        if active == "pro", !accounts.contains(where: { normalizeAccount($0.id) == "pro" }) {
            accounts.append(.init(id: "pro", endsOn: nil, available: nil, fresh: google.fresh,
                                  activeSessions: nil, fiveHour: nil, weekly: nil))
        }
        return sortedAccounts(accounts, id: \.id)
    }

    /// Google usage windows arrive as 0...100 percentages; `LAAMeter` wants 0...1.
    static func remainingFraction(_ percent: Double?) -> Double? {
        percent.map { min(max($0 / 100.0, 0), 1) }
    }

    static func remainingPercentText(_ percent: Double?) -> String {
        guard let percent else { return "—" }
        return "\(Int(min(max(percent, 0), 100).rounded()))%"
    }

    static func isAccountExhausted(_ account: LAAReviewerSnapshot.Compute.Google.Account) -> Bool {
        if account.available == false { return true }
        if let weekly = account.weekly, weekly.disabled != true,
           let remaining = weekly.remaining, remaining <= 2 { return true }
        return false
    }

    static func allExhausted(_ google: LAAReviewerSnapshot.Compute.Google?) -> Bool {
        guard let google, !google.accounts.isEmpty else { return false }
        return google.accounts.allSatisfy(isAccountExhausted)
    }

    static func googleStatusWords(
        accountId: String,
        active: String?,
        preferred: String?,
        account: LAAReviewerSnapshot.Compute.Google.Account
    ) -> [(text: String, tone: LAAWorkTone)] {
        if active == accountId { return [("In Use", .link)] }
        var words: [(text: String, tone: LAAWorkTone)] = [
            (accountId == preferred ? "Priority" : "Standby", .secondaryText)
        ]
        if isAccountExhausted(account) {
            words.append(("Limited", .text))
        }
        return words
    }

    static func googleHeader(_ google: LAAReviewerSnapshot.Compute.Google?) -> (
        full: [LAAWorkComputeSegment], narrow: [LAAWorkComputeSegment]
    ) {
        guard let google else {
            return ([segment("Ultra —", .secondaryText)], [segment("Ultra —", .secondaryText)])
        }
        let preferred = effectivePreferred(google)
        let active = normalizeAccount(google.active)
        // During failover this names the seat in use; the sheet and VoiceOver explain the switch.
        if let active {
            return (
                [segment(accountName(active), .text)],
                [segment(shortAccountName(active), .text)]
            )
        }
        if allExhausted(google) {
            return ([segment("Ultra Limited", .text)], [segment("Ultra Limited", .text)])
        }
        if let preferred {
            return (
                [segment(accountName(preferred), .secondaryText)],
                [segment(shortAccountName(preferred), .secondaryText)]
            )
        }
        return ([segment("Ultra —", .secondaryText)], [segment("Ultra —", .secondaryText)])
    }

    private static func segment(_ text: String, _ tone: LAAWorkTone, medium: Bool = true) -> LAAWorkComputeSegment {
        LAAWorkComputeSegment(text: text, tone: tone, medium: medium)
    }

    // MARK: Colab

    private static func colabUnread(_ account: LAAReviewerSnapshot.Compute.Colab.Account,
                                    colabFresh: Bool?) -> Bool {
        if colabFresh == false { return true }
        if account.fresh == false { return true }
        return account.active == nil || account.limit == nil
    }

    private static func colabAtLimit(_ account: LAAReviewerSnapshot.Compute.Colab.Account,
                                     colabFresh: Bool?) -> Bool {
        guard !colabUnread(account, colabFresh: colabFresh),
              let active = account.active, let limit = account.limit, limit > 0 else { return false }
        return active >= limit
    }

    static func colabAccounts(_ colab: LAAReviewerSnapshot.Compute.Colab?) -> [LAAReviewerSnapshot.Compute.Colab.Account] {
        guard let colab else { return [] }
        return sortedAccounts(colab.accounts, id: \.id)
    }

    static func colabSegments(_ colab: LAAReviewerSnapshot.Compute.Colab?, narrow: Bool) -> [LAAWorkComputeSegment] {
        let accounts = colabAccounts(colab)
        guard !accounts.isEmpty else {
            return [LAAWorkComputeSegment(text: "Colab —", tone: .secondaryText, medium: false)]
        }
        var result: [LAAWorkComputeSegment] = [
            LAAWorkComputeSegment(text: "Colab ", tone: .secondaryText, medium: false)
        ]
        for (index, account) in accounts.enumerated() {
            if index > 0 {
                result.append(LAAWorkComputeSegment(text: " · ", tone: .secondaryText, medium: false))
            }
            let short = shortAccountName(account.id)
            let text: String
            if colabUnread(account, colabFresh: colab?.fresh) {
                text = "\(short) —"
            } else if let active = account.active, let limit = account.limit {
                text = narrow ? "\(short) \(active)" : "\(short) \(active)/\(limit)"
            } else {
                text = "\(short) —"
            }
            let limited = colabAtLimit(account, colabFresh: colab?.fresh)
            result.append(LAAWorkComputeSegment(
                text: text,
                tone: limited ? .text : .secondaryText,
                medium: limited
            ))
        }
        return result
    }

    static func colabLLM(_ colab: LAAReviewerSnapshot.Compute.Colab?) -> (text: String, tone: LAAWorkTone) {
        guard colab?.fresh != false, let llm = colab?.llm else { return ("—", .secondaryText) }
        switch llm.state.lowercased() {
        case "active", "running":
            var parts = ["Running"]
            if let gpu = llm.gpu?.trimmingCharacters(in: .whitespacesAndNewlines), !gpu.isEmpty {
                parts.append(gpu)
            }
            if let account = normalizeAccount(llm.account) {
                parts.append(accountName(account))
            }
            return (parts.joined(separator: " · "), .link)
        case "stopped", "idle":
            return ("Stopped", .secondaryText)
        default:
            return ("—", .secondaryText)
        }
    }

    // MARK: Web Gemini

    static func webAccounts(_ web: LAAReviewerSnapshot.Compute.Web?) -> [LAAReviewerSnapshot.Compute.Web.Account] {
        guard let web else { return [] }
        return sortedAccounts(web.accounts, id: \.id)
    }

    static func webActiveAccount(_ web: LAAReviewerSnapshot.Compute.Web?) -> LAAReviewerSnapshot.Compute.Web.Account? {
        guard let web, web.fresh != false, !web.accounts.isEmpty else { return nil }
        if let active = normalizeAccount(web.activeAccount) {
            guard let found = web.accounts.first(where: { normalizeAccount($0.id) == active }) else { return nil }
            return found.fresh == false ? nil : found
        }
        if web.accounts.count == 1, let only = web.accounts.first, only.fresh != false {
            return only
        }
        return nil
    }

    enum WebState: Equatable {
        case unreadable
        case now
        case limited
        case queued
        case age(String)
        case idle
    }

    static func webState(_ account: LAAReviewerSnapshot.Compute.Web.Account?,
                         webFresh: Bool? = true,
                         now: Date) -> WebState {
        guard let account, webFresh != false, account.fresh != false else { return .unreadable }
        if let running = account.running, running > 0 { return .now }
        if account.limited == true { return .limited }
        if let queued = account.queued, queued > 0 { return .queued }
        if let date = LAAWorkFreshness.date(account.lastSubmitAt) {
            let elapsed = now.timeIntervalSince(date)
            if elapsed < 86_400 {
                return .age(shortAge(max(0, elapsed)))
            }
        }
        return .idle
    }

    static func webDetail(_ account: LAAReviewerSnapshot.Compute.Web.Account?,
                          webFresh: Bool? = true) -> String? {
        guard let account, webFresh != false, account.fresh != false else { return nil }
        var parts: [String] = []
        if let running = account.running, running > 0 { parts.append("Running \(running)") }
        if let queued = account.queued, queued > 0 { parts.append("Queued \(queued)") }
        if let submits = account.submits24h { parts.append("24h \(submits)") }
        if let model = webModelName(account.lastModel) { parts.append(model) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func webModelName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        if lowered.contains("carbon") { return "Carbon" }
        if lowered.contains("neon") { return "Neon" }
        if lowered.contains("astra") { return "Astra" }
        if lowered.contains("opus") { return "Opus" }
        return trimmed
    }

    static let webLimitedNote = "自動では切り替わりません。枠が回復するまで待機します。"

    static func webHeader(_ web: LAAReviewerSnapshot.Compute.Web?, now: Date) -> (
        full: String, tone: LAAWorkTone, shape: String, shapeTone: LAAWorkTone, accessible: String
    ) {
        let active = webActiveAccount(web)
        let state = webState(active, webFresh: web?.fresh, now: now)
        switch state {
        case .unreadable:
            return ("Web —", .secondaryText, "○", .secondaryText, "未確認")
        case .now:
            return ("Web Now", .link, "●", .link, "実行中")
        case .limited:
            return ("Web Limited", .text, "○", .secondaryText, "上限に達しています")
        case .queued:
            return ("Web Queued", .secondaryText, "○", .secondaryText, "順番待ちです")
        case let .age(age):
            let japanese = japaneseAge(fromShort: age)
            return ("Web \(age)", .secondaryText, "○", .secondaryText, "最後の使用は\(japanese)前")
        case .idle:
            return ("Web Idle", .secondaryText, "○", .secondaryText, "待機しています")
        }
    }

    // MARK: Google lead

    static func googleLead(_ google: LAAReviewerSnapshot.Compute.Google?,
                           now: Date) -> (sentence: String, second: String?) {
        guard let google else {
            return ("使用状況は確認できていません。", nil)
        }
        let preferred = effectivePreferred(google)
        let active = normalizeAccount(google.active)
        let reason = google.reason?.lowercased()
        if let preferred, let active, active != preferred {
            let preferredName = accountName(preferred)
            let activeName = accountName(active)
            let sentence: String
            if reason == "weekly" {
                sentence = "\(preferredName)の週間枠を使い切ったため、\(activeName)で実行しています。"
            } else if reason == "five_hour" || reason == "five-hour" || reason == "fivehour" {
                sentence = "\(preferredName)の5時間枠を使い切ったため、\(activeName)で実行しています。"
            } else {
                sentence = "\(preferredName)を使えないため、\(activeName)で実行しています。"
            }
            return (sentence, resetSecondLine(google, preferred: preferred, reason: reason, now: now))
        }
        if let active {
            if let preferred, preferred == active {
                return ("優先の\(accountName(active))で実行しています。", nil)
            }
            return ("\(accountName(active))で実行しています。", nil)
        }
        if allExhausted(google) {
            return ("使えるGoogleの枠がありません。",
                    resetSecondLine(google, preferred: preferred, reason: reason, now: now))
        }
        if let preferred {
            return ("優先は\(accountName(preferred))です。使用状況は確認できていません。", nil)
        }
        return ("使用状況は確認できていません。", nil)
    }

    private static func resetSecondLine(
        _ google: LAAReviewerSnapshot.Compute.Google,
        preferred: String?,
        reason: String?,
        now: Date
    ) -> String? {
        guard let preferred,
              let account = google.accounts.first(where: { normalizeAccount($0.id) == preferred }) else { return nil }
        let raw: String?
        if reason == "five_hour" || reason == "five-hour" || reason == "fivehour" {
            raw = account.fiveHour?.resetsAt
        } else if reason == "weekly" {
            raw = account.weekly?.resetsAt
        } else {
            raw = account.weekly?.resetsAt ?? account.fiveHour?.resetsAt
        }
        guard let reset = resetLabel(raw, now: now) else { return nil }
        return "\(accountName(preferred))は\(reset)に回復します。"
    }

    // MARK: Header composition

    static func header(compute: LAAReviewerSnapshot.Compute?, now: Date = Date()) -> LAAWorkComputeHeader {
        let google = googleHeader(compute?.google)
        let web = webHeader(compute?.web, now: now)
        return LAAWorkComputeHeader(
            googleFull: google.full,
            googleNarrow: google.narrow,
            webFull: web.full,
            webTone: web.tone,
            webCompactShape: web.shape,
            webCompactShapeTone: web.shapeTone,
            colabFull: colabSegments(compute?.colab, narrow: false),
            colabNarrow: colabSegments(compute?.colab, narrow: true),
            accessibilityValue: accessibilityValue(compute, now: now)
        )
    }

    static func accessibilityValue(_ compute: LAAReviewerSnapshot.Compute?, now: Date = Date()) -> String {
        var parts: [String] = []
        parts.append(googleAccessibility(compute?.google))
        parts.append(colabAccessibility(compute?.colab))
        parts.append("Web Gemini、" + webHeader(compute?.web, now: now).accessible)
        return parts.joined(separator: "。") + "。"
    }

    private static func googleAccessibility(_ google: LAAReviewerSnapshot.Compute.Google?) -> String {
        guard let google else { return "Googleは未確認" }
        let preferred = effectivePreferred(google)
        let active = normalizeAccount(google.active)
        if let preferred, let active, active != preferred {
            return "優先は\(accountName(preferred))、現在は\(accountName(active))で実行中"
        }
        if let active {
            if let preferred, preferred == active {
                return "優先の\(accountName(active))で実行中"
            }
            return "\(accountName(active))で実行中"
        }
        if allExhausted(google) { return "使えるGoogleの枠がありません" }
        if let preferred { return "優先は\(accountName(preferred))、使用状況は未確認" }
        return "Googleは未確認"
    }

    private static func colabAccessibility(_ colab: LAAReviewerSnapshot.Compute.Colab?) -> String {
        let accounts = colabAccounts(colab)
        guard !accounts.isEmpty else { return "Colab、未確認" }
        var parts: [String] = []
        for account in accounts {
            let name = accountName(account.id)
            if colabUnread(account, colabFresh: colab?.fresh) {
                parts.append("\(name)は未確認")
            } else {
                let active = account.active ?? 0
                let limit = account.limit ?? 0
                var text = "\(name)は\(limit)枠中\(active)枠"
                if let balance = account.balance {
                    text += "、残り\(balance.formatted(.number.precision(.fractionLength(0)))) CU"
                }
                parts.append(text)
            }
        }
        return "Colab、" + parts.joined(separator: "、")
    }

    // MARK: Time formatting

    static func shortAge(_ interval: TimeInterval) -> String {
        let seconds = max(0, interval)
        if seconds < 3600 { return "\(max(1, Int(seconds / 60)))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86_400))d"
    }

    static func japaneseAge(fromShort short: String) -> String {
        guard let last = short.last else { return short }
        let number = short.dropLast()
        switch last {
        case "m": return "\(number)分"
        case "h": return "\(number)時間"
        case "d": return "\(number)日"
        default: return short
        }
    }

    static func japaneseAge(_ interval: TimeInterval) -> String {
        let seconds = max(0, interval)
        if seconds < 3600 { return "\(max(1, Int(seconds / 60)))分" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))時間" }
        return "\(Int(seconds / 86_400))日"
    }

    static func monthDayMinute(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.month, .day], from: date)
        let month = components.month ?? 1
        let day = components.day ?? 1
        return "\(month)/\(day) \(LAADateText.string(date, .time))"
    }

    static func monthDay(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(components.month ?? 1)/\(components.day ?? 1)"
    }

    static func timeLabel(_ raw: String?, now: Date = Date()) -> String? {
        guard let date = LAAWorkFreshness.date(raw) else { return nil }
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return LAADateText.string(date, .time)
        }
        return monthDayMinute(date)
    }

    static func clockLabel(_ raw: String?) -> String? {
        guard let date = LAAWorkFreshness.date(raw) else { return nil }
        return LAADateText.string(date, .time)
    }

    static func resetLabel(_ raw: String?, now: Date = Date()) -> String? {
        guard let date = LAAWorkFreshness.date(raw) else { return nil }
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return LAADateText.string(date, .time)
        }
        return monthDayMinute(date)
    }

    static func endsLabel(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if let date = LAADateText.calendarDate(trimmed) { return monthDay(date) }
        if let date = LAAWorkFreshness.date(trimmed) { return monthDay(date) }
        return trimmed
    }

    /// Running Sessions in the loaded list whose recorded account is this one.
    static func runningSessionCount(_ sessions: [LAAWorkSession], account id: String) -> Int {
        sessions.filter { row in
            !row.isArchived && row.phase == "running" && normalizeAccount(row.account) == id
        }.count
    }

    static func sessionsRow(_ sessions: [LAAWorkSession], account id: String, listLoaded: Bool) -> String? {
        guard listLoaded else { return nil }
        let count = runningSessionCount(sessions, account: id)
        return count > 0 ? "Sessions \(count)" : nil
    }
}

// MARK: - Compute cell

/// Two-line compute cell beside Veritas: Google AI account and Web Gemini on
/// line 1, Colab quota on line 2. Tapping opens the Google sheet.
struct LAAWorkComputeCell: View {
    let compute: LAAReviewerSnapshot.Compute?
    var sessions: [LAAWorkSession] = []
    var listLoaded = true
    var now: Date = Date()
    /// Draws stage 02 of the pipeline instead of the two-line cell.
    var pipelineCard = false
    var pipelineFocal = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingSheet = false

    private var header: LAAWorkComputeHeader {
        LAAWorkComputePresentation.header(compute: compute, now: now)
    }

    var body: some View {
        Button { showingSheet = true } label: {
            Group {
                if pipelineCard {
                    LAAWorkPipelineNode(
                        stage: .router,
                        metric: LAAWorkPipelinePresentation.router(compute: compute, now: now),
                        isFocal: pipelineFocal,
                        isSelected: showingSheet
                    )
                } else {
                    Group {
                        if typeSize.isAccessibilitySize {
                            accessibilityLayout
                        } else {
                            compactLayout
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(LAATactileButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: "Google"))
        .accessibilityValue(Text(verbatim: header.accessibilityValue))
        .accessibilityHint(Text(verbatim: "Googleの使用状況を表示"))
        .accessibilityIdentifier("work.sessions.compute")
        .sheet(isPresented: $showingSheet) {
            LAAWorkGoogleSheet(compute: compute, sessions: sessions, listLoaded: listLoaded)
                .laaSheetSize(.form)
        }
    }

    private var compactLayout: some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                line1(google: header.googleFull, web: header.webFull, webTone: header.webTone, compactShape: false)
                line1(google: header.googleNarrow, web: header.webFull, webTone: header.webTone, compactShape: false)
                line1(google: header.googleNarrow, web: "Web", webTone: .secondaryText, compactShape: true)
                line1Truncating
            }
            ViewThatFits(in: .horizontal) {
                segments(header.colabFull)
                segments(header.colabNarrow)
                segmentsTruncating(header.colabFull)
            }
        }
    }

    /// Final fallback for extreme narrow widths: no `fixedSize`, so the label
    /// truncates instead of overflowing horizontally.
    private var line1Truncating: some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
            Text(verbatim: header.googleFull.map(\.text).joined())
                .laaTextStyle(.note).fontWeight(.medium)
                .foregroundStyle(header.googleFull.first?.tone.color ?? LAAColor.secondaryText)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: LAASpace.s4)
            Text(verbatim: header.webFull)
                .laaTextStyle(.note).fontWeight(.medium)
                .foregroundStyle(header.webTone.color)
                .lineLimit(1).truncationMode(.tail)
                .layoutPriority(1)
        }
    }

    private func segmentsTruncating(_ runs: [LAAWorkComputeSegment]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
                Text(verbatim: run.text)
                    .laaTextStyle(.note)
                    .fontWeight(run.medium ? .medium : .regular)
                    .foregroundStyle(run.tone.color)
                    .lineLimit(1).truncationMode(.tail)
            }
        }
    }

    private var accessibilityLayout: some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            segments(header.googleFull, fixed: false)
            Text(verbatim: header.webFull)
                .laaTextStyle(.note).fontWeight(.medium)
                .foregroundStyle(header.webTone.color)
            segments(header.colabFull, fixed: false)
        }
    }

    private func line1(google: [LAAWorkComputeSegment], web: String, webTone: LAAWorkTone, compactShape: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
            segments(google, style: .secondary)
            Spacer(minLength: LAASpace.s4)
            Text(verbatim: web)
                .laaTextStyle(.note).fontWeight(.medium).monospacedDigit()
                .foregroundStyle(webTone.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if compactShape {
                Text(verbatim: header.webCompactShape)
                    .laaTextStyle(.note)
                    .foregroundStyle(header.webCompactShapeTone.color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func segments(_ runs: [LAAWorkComputeSegment], style: LAAType.TextRole = .note, fixed: Bool = true) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
                Text(verbatim: run.text)
                    .laaTextStyle(style)
                    .monospacedDigit()
                    .fontWeight(run.medium ? .medium : .regular)
                    .foregroundStyle(run.tone.color)
                    .lineLimit(fixed ? 1 : nil)
                    .fixedSize(horizontal: fixed, vertical: !fixed)
            }
        }
    }
}

// MARK: - Google sheet

/// Detail sheet for the compute cell: live Colab and WebGemini first, then the
/// Google lead and the AI Ultra seats.
struct LAAWorkGoogleSheet: View {
    let compute: LAAReviewerSnapshot.Compute?
    var sessions: [LAAWorkSession] = []
    var listLoaded = true
    var now: Date = Date()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private var google: LAAReviewerSnapshot.Compute.Google? { compute?.google }

    private let labelWidth: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            HStack(spacing: LAASpace.s12) {
                Text(verbatim: "Google")
                    .laaTextStyle(.heading).foregroundStyle(LAAColor.text)
                Spacer(minLength: 0)
                LAACloseButton { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s24) {
                    LAAWorkLiveComputeBlock(compute: compute, now: now)
                    leadSection
                    googleSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(LAASpace.s24)
        .background(LAAColor.background)
        .accessibilityIdentifier("work.sessions.compute.detail")
    }

    private var leadSection: some View {
        let lead = LAAWorkComputePresentation.googleLead(google, now: now)
        return VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: lead.sentence)
                .laaTextStyle(.body).foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
            if let second = lead.second {
                Text(verbatim: second)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: AI Ultra

    private var googleSection: some View {
        let active = LAAWorkComputePresentation.normalizeAccount(google?.active)
        let preferred = LAAWorkComputePresentation.effectivePreferred(google)
        let accounts = LAAWorkComputePresentation.googleAccounts(google, active: active)
        return VStack(alignment: .leading, spacing: LAASpace.s12) {
            Text(verbatim: "AI Ultra")
                .laaTextStyle(.section).foregroundStyle(LAAColor.text)
            if accounts.isEmpty {
                Text(verbatim: "使用状況は確認できていません。")
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            } else {
                ForEach(accounts) { account in
                    googleAccountRow(account, active: active, preferred: preferred)
                }
            }
        }
    }

    private func googleAccountRow(
        _ account: LAAReviewerSnapshot.Compute.Google.Account,
        active: String?,
        preferred: String?
    ) -> some View {
        let id = LAAWorkComputePresentation.normalizeAccount(account.id) ?? account.id
        let words = LAAWorkComputePresentation.googleStatusWords(
            accountId: id, active: active, preferred: preferred, account: account)
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: LAAWorkComputePresentation.accountName(account.id))
                    .laaTextStyle(.body).fontWeight(.medium).foregroundStyle(LAAColor.text)
                Spacer(minLength: LAASpace.s8)
                HStack(spacing: LAASpace.s4) {
                    ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                        if index > 0 {
                            Text(verbatim: "·").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        }
                        Text(verbatim: word.text)
                            .laaTextStyle(.note).foregroundStyle(word.tone.color)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            meterRow(label: "5h", window: account.fiveHour)
            meterRow(label: "Week", window: account.weekly)
            if let ends = LAAWorkComputePresentation.endsLabel(account.endsOn) {
                infoRow(label: "Ends", value: ends)
            }
            if let sessionsText = LAAWorkComputePresentation.sessionsRow(sessions, account: id, listLoaded: listLoaded) {
                infoRow(label: "Sessions", value: String(sessionsText.dropFirst("Sessions ".count)))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.sessions.compute.google.\(id)")
    }

    private func meterRow(label: String, window: LAAReviewerSnapshot.Compute.Google.Window?) -> some View {
        let disabled = window?.disabled == true
        let percentValue: Double? = disabled ? nil : window?.remaining
        let remaining = LAAWorkComputePresentation.remainingFraction(percentValue)
        let percent = LAAWorkComputePresentation.remainingPercentText(percentValue)
        let reset: String? = (disabled || percentValue == nil)
            ? nil
            : LAAWorkComputePresentation.resetLabel(window?.resetsAt, now: now)
        let scaledLabel = labelWidth * LAAType.platformScale
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: label).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        Spacer(minLength: LAASpace.s4)
                        Text(verbatim: percent).laaTextStyle(.note).monospacedDigit()
                            .foregroundStyle(LAAColor.text)
                    }
                    LAAMeter(remaining: remaining).frame(maxWidth: .infinity)
                    if let reset {
                        Text(verbatim: reset).laaTextStyle(.note).monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
            } else {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: label)
                        .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        .frame(width: scaledLabel, alignment: .leading)
                    LAAMeter(remaining: remaining)
                        .frame(maxWidth: .infinity)
                    Text(verbatim: percent)
                        .laaTextStyle(.note).monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                        .frame(width: 40 * LAAType.platformScale, alignment: .trailing)
                    Text(verbatim: reset ?? "")
                        .laaTextStyle(.note).monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(width: 88 * LAAType.platformScale, alignment: .leading)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityHidden(reset == nil)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            Text(verbatim: label)
                .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                .frame(width: labelWidth * LAAType.platformScale, alignment: .leading)
            Text(verbatim: value)
                .laaTextStyle(.note).monospacedDigit().foregroundStyle(LAAColor.text)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Live compute

/// What Colab and WebGemini are doing right now. Totals add only accounts that were read,
/// and an unread source is never reported as 0 or resting.
struct LAAWorkLiveCompute: Equatable, Sendable {
    struct Headline: Equatable, Sendable {
        let mark: LAAFlowMark
        let text: String
        let spoken: String

        var color: Color {
            switch mark {
            case .active: LAAColor.link
            case .unread: LAAColor.secondaryText
            case .idle, .attention, .error: LAAColor.text
            }
        }
    }

    struct Colab: Equatable, Sendable {
        struct Account: Equatable, Sendable, Identifiable {
            let id: String
            let name: String
            /// Nil when the account was not read.
            let vms: Int?
            let limit: Int?
            let rate: Double?
            let balance: Double?

            var mark: LAAFlowMark {
                guard let vms else { return .unread }
                return vms > 0 ? .active : .idle
            }

            var usage: String {
                guard let vms else { return "未確認" }
                return "\(vms)/\(limit.map(String.init) ?? LAAWorkPipelineMetric.unread)"
            }
        }

        let accounts: [Account]
        /// Running VMs, or nil when none were seen and an account is unread.
        let vmCount: Int?
        let rate: Double?
        let balance: Double?
        /// Most recent `updatedAt` reported by a stale account.
        let lastCheckedAt: String?
        /// Summed `lastBalance` reported by stale accounts; never treated as live.
        let lastKnownBalance: Double?

        init(_ colab: LAAReviewerSnapshot.Compute.Colab?) {
            let source = LAAWorkComputePresentation.colabAccounts(colab)
            accounts = source.map { account in
                let fresh = account.fresh ?? (colab?.fresh != false)
                return Account(
                    id: LAAWorkComputePresentation.normalizeAccount(account.id) ?? account.id,
                    name: LAAWorkComputePresentation.accountName(account.id),
                    vms: fresh ? account.active : nil,
                    limit: account.limit,
                    rate: fresh ? account.rate : nil,
                    balance: fresh ? account.balance : nil
                )
            }
            let read = accounts.compactMap(\.vms)
            let total = read.reduce(0, +)
            vmCount = total > 0 || (!accounts.isEmpty && read.count == accounts.count) ? total : nil
            rate = Self.sum(accounts.map(\.rate))
            balance = Self.sum(accounts.map(\.balance))
            let stale = source.filter { !($0.fresh ?? (colab?.fresh != false)) }
            lastCheckedAt = Self.latestTimestamp(stale.compactMap(\.updatedAt))
            lastKnownBalance = Self.sum(stale.map(\.lastBalance))
        }

        /// `最終確認 HH:MM · 当時の残高 4,009 CU` while unread; nil when live.
        var unreadDetail: String? {
            guard vmCount == nil else { return nil }
            var parts: [String] = []
            if let clock = LAAWorkComputePresentation.clockLabel(lastCheckedAt) {
                parts.append("最終確認 \(clock)")
            }
            if let lastKnownBalance {
                parts.append("当時の残高 \(LAAWorkLiveCompute.units(lastKnownBalance))")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        var headline: Headline {
            guard let vmCount else { return Headline(mark: .unread, text: "Colab 未確認", spoken: "Colab、未確認") }
            let left = balance.map(LAAWorkLiveCompute.units)
            if vmCount > 0 {
                return Headline(
                    mark: .active,
                    text: "Colab 稼働中 (\(vmCount) VM稼働)",
                    spoken: "Colab、稼働中、\(vmCount) VM" + (left.map { "、残り\($0)" } ?? "")
                )
            }
            return Headline(
                mark: .idle,
                text: "Colab 待機中 (0稼働" + (left.map { " · \($0)残" } ?? "") + ")",
                spoken: "Colab、待機中" + (left.map { "、残り\($0)" } ?? "")
            )
        }

        private static func sum(_ values: [Double?]) -> Double? {
            let known = values.compactMap { $0 }
            return known.isEmpty ? nil : known.reduce(0, +)
        }

        /// Picks the newest ISO timestamp by parsed seconds, avoiding `Date <=`/`>=`.
        private static func latestTimestamp(_ values: [String]) -> String? {
            let parsed = values.compactMap { raw -> (raw: String, seconds: TimeInterval)? in
                guard let date = LAAWorkFreshness.date(raw) else { return nil }
                return (raw, date.timeIntervalSince1970)
            }
            return parsed.max { $0.seconds < $1.seconds }?.raw
        }
    }

    struct Web: Equatable, Sendable {
        /// Nil when the source was not read.
        let runningCount: Int?
        let headline: Headline
        let isLimited: Bool

        init(_ web: LAAReviewerSnapshot.Compute.Web?) {
            // Running and queued come from the job queue, so they hold for the whole source;
            // the 24-hour count needs each account's own usage to be fresh.
            let accounts = web?.fresh == false ? [] : web?.accounts ?? []
            let read = accounts.filter { $0.fresh != false }
            let running = accounts.compactMap(\.running).reduce(0, +)
            let queued = accounts.compactMap(\.queued).reduce(0, +)
            let limited = LAAWorkComputePresentation.webActiveAccount(web)?.limited == true
            isLimited = limited && running == 0
            if running > 0 {
                runningCount = running
                headline = Headline(mark: .active, text: "WebGemini 稼働中 (\(running)件実行)",
                                    spoken: "WebGemini、稼働中、\(running)件実行")
            } else if limited {
                runningCount = 0
                headline = Headline(mark: .attention, text: "WebGemini 上限", spoken: "WebGemini、上限に達しています")
            } else if queued > 0 {
                runningCount = 0
                headline = Headline(mark: .idle, text: "WebGemini 順番待ち (\(queued)件)",
                                    spoken: "WebGemini、順番待ち、\(queued)件")
            } else if !read.isEmpty {
                runningCount = 0
                let submits = read.compactMap(\.submits24h).reduce(0, +)
                headline = Headline(mark: .idle, text: "WebGemini 待機中 (24hで\(submits)件)",
                                    spoken: "WebGemini、待機中、24時間で\(submits)件")
            } else {
                runningCount = nil
                headline = Headline(mark: .unread, text: "WebGemini 未確認", spoken: "WebGemini、未確認")
            }
        }
    }

    let colab: Colab
    let web: Web

    init(compute: LAAReviewerSnapshot.Compute?) {
        colab = Colab(compute?.colab)
        web = Web(compute?.web)
    }

    static func units(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0)))) CU"
    }

    static func hourly(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...2)))) CU/h"
    }
}

/// First block of the Router and Swarms sheets. A running source is filled; a resting or
/// unread one sits on paper under a hairline.
struct LAAWorkLiveComputeBlock: View {
    let compute: LAAReviewerSnapshot.Compute?
    var now: Date = Date()

    private var scale: CGFloat { LAAType.platformScale }

    var body: some View {
        let live = LAAWorkLiveCompute(compute: compute)
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            panel(running: live.colab.headline.mark == .active) { colabPanel(live.colab) }
            panel(running: live.web.headline.mark == .active) { webPanel(live.web) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.sessions.compute.live")
    }

    @ViewBuilder private func panel<Content: View>(
        running: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        let stack = VStack(alignment: .leading, spacing: LAASpace.s8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
        if running {
            stack
                .padding(LAASpace.s16)
                .background(LAAColor.selectionFill, in: RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous))
        } else {
            stack
                .padding(.top, LAASpace.s12)
                .overlay(alignment: .top) {
                    Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                }
        }
    }

    // MARK: Colab

    @ViewBuilder private func colabPanel(_ colab: LAAWorkLiveCompute.Colab) -> some View {
        headline(colab.headline, identifier: "work.sessions.compute.live.colab")
        if let detail = colab.unreadDetail {
            Text(verbatim: detail)
                .laaTextStyle(.note).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        if colab.vmCount != nil {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s24) {
                figure("消費", colab.rate.map(LAAWorkLiveCompute.hourly))
                figure("残", colab.balance.map(LAAWorkLiveCompute.units))
            }
        }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(colab.accounts) { accountRow($0) }
            llmRow
        }
    }

    private func figure(_ label: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            Text(verbatim: label)
                .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: value ?? LAAWorkPipelineMetric.unread)
                .laaTextStyle(.body).fontWeight(.medium).monospacedDigit()
                .foregroundStyle(LAAColor.text)
        }
        .accessibilityElement(children: .combine)
    }

    private func accountRow(_ account: LAAWorkLiveCompute.Colab.Account) -> some View {
        let costs = [account.rate.map(LAAWorkLiveCompute.hourly), account.balance.map(LAAWorkLiveCompute.units)]
            .compactMap { $0 }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                accountUsage(account)
                Spacer(minLength: LAASpace.s8)
                accountCosts(costs)
            }
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                accountUsage(account)
                accountCosts(costs)
            }
            .padding(.vertical, LAASpace.s4)
        }
        .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work.sessions.compute.colab.\(account.id)")
    }

    private func accountUsage(_ account: LAAWorkLiveCompute.Colab.Account) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            Text(verbatim: account.name)
                .laaTextStyle(.secondary).fontWeight(.medium).foregroundStyle(LAAColor.text)
            LAAFlowMarkView(mark: account.mark)
            Text(verbatim: account.usage)
                .laaTextStyle(.secondary).monospacedDigit()
                .foregroundStyle(account.vms == nil ? LAAColor.secondaryText : LAAColor.text)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func accountCosts(_ costs: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
            ForEach(costs, id: \.self) { cost in
                Text(verbatim: cost)
                    .laaTextStyle(.note).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var llmRow: some View {
        let llm = LAAWorkComputePresentation.colabLLM(compute?.colab)
        return HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            Text(verbatim: "Colab LLM")
                .laaTextStyle(.secondary).fontWeight(.medium).foregroundStyle(LAAColor.text)
            Spacer(minLength: LAASpace.s8)
            Text(verbatim: llm.text)
                .laaTextStyle(.note).monospacedDigit().foregroundStyle(llm.tone.color)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: LAASpacing.minimumRowHeight)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work.sessions.compute.colab.llm")
    }

    // MARK: WebGemini

    @ViewBuilder private func webPanel(_ web: LAAWorkLiveCompute.Web) -> some View {
        headline(web.headline, identifier: "work.sessions.compute.live.web")
        if let detail = webDetail {
            Text(verbatim: detail)
                .laaTextStyle(.note).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        if web.isLimited {
            Text(verbatim: LAAWorkComputePresentation.webLimitedNote)
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The account in use, what it did, and when it last sent something.
    private var webDetail: String? {
        guard let account = LAAWorkComputePresentation.webActiveAccount(compute?.web),
              let detail = LAAWorkComputePresentation.webDetail(account, webFresh: compute?.web?.fresh) else { return nil }
        var parts = [LAAWorkComputePresentation.accountName(account.id), detail]
        if let sent = LAAWorkFreshness.date(account.lastSubmitAt) {
            parts.append("\(LAAWorkComputePresentation.shortAge(now.timeIntervalSince(sent))) Ago")
        }
        return parts.joined(separator: " · ")
    }

    private func headline(_ headline: LAAWorkLiveCompute.Headline, identifier: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            LAAFlowMarkView(mark: headline.mark, size: 12)
            Text(verbatim: headline.text)
                .laaTextStyle(.heading).monospacedDigit()
                .foregroundStyle(headline.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: headline.spoken))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Fixture

#if DEBUG
/// Deterministic local fixture hook for UI tests (`-laa-work-reviewer-fixture <name>`).
/// Covers the six acceptance states from the Iris specification and returns both
/// the reviewer snapshot and matching sample Sessions so the surfaces render
/// without a live Bridge.
enum LAAWorkReviewerFixture {
    struct Launch: Equatable {
        let name: String
        let snapshot: LAAReviewerSnapshot
        let sessions: [LAAWorkSession]
    }

    static let launched: Launch? = current()

    static func current(arguments: [String] = ProcessInfo.processInfo.arguments,
                        now: Date = Date()) -> Launch? {
        guard let index = arguments.firstIndex(of: "-laa-work-reviewer-fixture"),
              index + 1 < arguments.count else { return nil }
        return launch(named: arguments[index + 1], now: now)
    }

    static func launch(named name: String, now: Date = Date()) -> Launch? {
        switch name {
        case "failover": return failover(now: now)
        case "priority": return priority(now: now)
        case "attention": return attention(now: now)
        case "s357-surfaces": return s357Surfaces(now: now)
        case "limited": return limited(now: now)
        case "unknown": return unknown(now: now)
        case "after-1228": return after1228(now: now)
        case "multidigit": return multidigit(now: now)
        default: return nil
        }
    }

    // MARK: Timestamps

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func at(_ now: Date, _ secondsAgo: TimeInterval) -> String {
        iso(now.addingTimeInterval(-secondsAgo))
    }

    // MARK: Snapshots

    private static func failover(now: Date) -> Launch {
        let google = LAAReviewerSnapshot.Compute.Google(
            preferred: "ultra1", active: "ultra2", failoverActive: true, reason: "weekly", fresh: true,
            accounts: [
                .init(
                    id: "ultra1", endsOn: "2026-12-27", available: true, fresh: true, activeSessions: 0,
                    fiveHour: .init(remaining: 100, resetsAt: iso(now.addingTimeInterval(3600)), disabled: true),
                    weekly: .init(remaining: 0, resetsAt: iso(now.addingTimeInterval(2 * 86_400 + 7 * 3600 + 180)), disabled: false)
                ),
                .init(
                    id: "ultra2", endsOn: nil, available: true, fresh: true, activeSessions: 15,
                    fiveHour: .init(remaining: 52, resetsAt: iso(now.addingTimeInterval(3600)), disabled: false),
                    weekly: .init(remaining: 44, resetsAt: iso(now.addingTimeInterval(6 * 86_400)), disabled: false)
                ),
            ]
        )
        let colab = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", active: 2, limit: 5, balance: 1799, rate: 2.43, fresh: true),
                .init(id: "ultra2", active: 3, limit: 5, balance: 2253, rate: 1.84, fresh: true),
            ],
            llm: .init(state: "stopped", gpu: nil, account: nil)
        )
        let web = LAAReviewerSnapshot.Compute.Web(
            activeAccount: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", running: 0, queued: 0, submits24h: 4,
                      lastSubmitAt: iso(now.addingTimeInterval(-19 * 3600)), lastModel: "carbon",
                      limited: false, fresh: true),
                .init(id: "ultra2", running: 0, queued: 0, submits24h: 0,
                      lastSubmitAt: nil, lastModel: nil, limited: false, fresh: true),
            ]
        )
        let snapshot = LAAReviewerSnapshot(
            state: "running", open: 2, deferred: 0, batchSize: 2,
            checkedAt: at(now, 20), lastArchivedAt: at(now, 7200),
            events: [
                .init(at: at(now, 120), kind: "started", count: 2),
                .init(at: at(now, 1560), kind: "finished", count: 1),
                .init(at: at(now, 1665), kind: "started", count: 1),
                .init(at: at(now, 7200), kind: "archived", count: 1),
                .init(at: at(now, 7280), kind: "finished", count: 1),
                .init(at: at(now, 7318), kind: "started", count: 1),
            ],
            ultra2: .init(active: 3, limit: 5, balance: 2342.71, rate: 1.84, observedAt: now.timeIntervalSince1970),
            compute: .init(schema: "1", google: google, colab: colab, web: web)
        )
        var rows: [LAAWorkSession] = [
            session(id: "ses_fixture_s12", ref: "S12", name: "Hortensia｜Sessions表示", phase: "running",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-120),
                    reviewer: [
                        "status": "verifying", "verifierBy": "reviewer",
                        "updatedAt": at(now, 120),
                    ]),
            session(id: "ses_fixture_s15", ref: "S15", name: "Bridge｜Compute API", phase: "running",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-300),
                    reviewer: [
                        "status": "verifying", "verifierBy": "reviewer",
                        "updatedAt": at(now, 300),
                    ]),
        ]
        for index in 18...27 {
            rows.append(session(
                id: "ses_fixture_s\(index)", ref: "S\(index)", name: "Work｜実行中の会話 \(index)",
                phase: "running", account: "ultra2",
                updatedAt: now.addingTimeInterval(-Double(index) * 60)
            ))
        }
        return Launch(name: "failover", snapshot: snapshot, sessions: rows)
    }

    private static func priority(now: Date) -> Launch {
        let google = LAAReviewerSnapshot.Compute.Google(
            preferred: "ultra1", active: "ultra1", failoverActive: false, reason: nil, fresh: true,
            accounts: [
                .init(
                    id: "ultra1", endsOn: "2026-12-27", available: true, fresh: true, activeSessions: 2,
                    fiveHour: .init(remaining: 80, resetsAt: iso(now.addingTimeInterval(3600)), disabled: false),
                    weekly: .init(remaining: 60, resetsAt: iso(now.addingTimeInterval(5 * 86_400)), disabled: false)
                ),
                .init(
                    id: "ultra2", endsOn: nil, available: true, fresh: true, activeSessions: 0,
                    fiveHour: .init(remaining: 90, resetsAt: iso(now.addingTimeInterval(3600)), disabled: false),
                    weekly: .init(remaining: 70, resetsAt: iso(now.addingTimeInterval(6 * 86_400)), disabled: false)
                ),
            ]
        )
        let colab = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", active: 2, limit: 5, balance: 1799, rate: 2.43, fresh: true),
                .init(id: "ultra2", active: 3, limit: 5, balance: 2253, rate: 1.84, fresh: true),
            ],
            llm: .init(state: "active", gpu: "A100", account: "ultra1")
        )
        let web = LAAReviewerSnapshot.Compute.Web(
            activeAccount: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", running: 1, queued: 0, submits24h: 3,
                      lastSubmitAt: iso(now.addingTimeInterval(-600)), lastModel: "neon",
                      limited: false, fresh: true),
                .init(id: "ultra2", running: 0, queued: 0, submits24h: 0,
                      lastSubmitAt: nil, lastModel: nil, limited: false, fresh: true),
            ]
        )
        let snapshot = LAAReviewerSnapshot(
            state: "idle", open: 0, deferred: 0, batchSize: nil,
            checkedAt: at(now, 15), lastArchivedAt: at(now, 3600),
            events: [
                .init(at: at(now, 180), kind: "finished", count: 1),
                .init(at: at(now, 240), kind: "started", count: 1),
                .init(at: at(now, 3600), kind: "archived", count: 1),
            ],
            ultra2: .init(active: 3, limit: 5, balance: 2342.71, rate: 1.84, observedAt: now.timeIntervalSince1970),
            compute: .init(schema: "1", google: google, colab: colab, web: web)
        )
        let rows: [LAAWorkSession] = [
            session(id: "ses_fixture_s8", ref: "S8", name: "Hortensia｜検収済み", phase: "awaiting_review",
                    account: "ultra1", updatedAt: now.addingTimeInterval(-240),
                    reviewer: [
                        "status": "verified", "verifierBy": "reviewer", "checkedCount": 4,
                        "checkedItems": ["並び", "計算セル", "シート", "詳細"],
                        "note": "実物と依頼面の一致を確認しました。",
                        "updatedAt": at(now, 240),
                    ]),
            session(id: "ses_fixture_s9", ref: "S9", name: "Work｜検収済み 2", phase: "awaiting_review",
                    account: "ultra1", updatedAt: now.addingTimeInterval(-600),
                    reviewer: [
                        "status": "verified", "verifierBy": "reviewer", "checkedCount": 3,
                        "updatedAt": at(now, 600),
                    ]),
            session(id: "ses_fixture_colab", ref: "S10", name: "Work｜Colab LLM 実行", phase: "running",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-360),
                    requested: ["provider": "pi-colab-llm", "model": "gemini-4-neon", "effort": "high"],
                    observed: ["provider": "pi-colab-llm", "model": "gemini-4-neon", "effort": "high"],
                    colab: ["state": "active", "scope": "session", "account": "ultra1", "gpu": "A100",
                            "freshUntil": iso(now.addingTimeInterval(600))]),
            session(id: "ses_fixture_longmodel", ref: "S11", name: "Work｜長いモデル名", phase: "running",
                    account: "ultra1", updatedAt: now.addingTimeInterval(-420),
                    requested: ["provider": "pi-deepinfra", "model": "deepseek-v4p1-flash-abliterated-fast", "effort": "high"],
                    observed: ["provider": "pi-deepinfra", "model": "deepseek-v4p1-flash-abliterated-fast", "effort": "high"]),
        ]
        return Launch(name: "priority", snapshot: snapshot, sessions: rows)
    }

    private static func attention(now: Date) -> Launch {
        let google = LAAReviewerSnapshot.Compute.Google(
            preferred: "ultra1", active: "ultra1", failoverActive: false, reason: nil, fresh: true,
            accounts: [
                .init(
                    id: "ultra1", endsOn: "2026-12-27", available: true, fresh: true, activeSessions: 1,
                    fiveHour: .init(remaining: 75, resetsAt: iso(now.addingTimeInterval(3600)), disabled: false),
                    weekly: .init(remaining: 50, resetsAt: iso(now.addingTimeInterval(4 * 86_400)), disabled: false)
                ),
                .init(
                    id: "ultra2", endsOn: nil, available: true, fresh: true, activeSessions: 0,
                    fiveHour: .init(remaining: 80, resetsAt: iso(now.addingTimeInterval(3600)), disabled: false),
                    weekly: .init(remaining: 70, resetsAt: iso(now.addingTimeInterval(6 * 86_400)), disabled: false)
                ),
            ]
        )
        let colab = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", active: 2, limit: 5, balance: 1799, rate: 2.43, fresh: true),
                .init(id: "ultra2", active: 3, limit: 5, balance: 2253, rate: 1.84, fresh: true),
            ],
            llm: .init(state: "stopped", gpu: nil, account: nil)
        )
        let web = LAAReviewerSnapshot.Compute.Web(
            activeAccount: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", running: 0, queued: 0, submits24h: 1,
                      lastSubmitAt: iso(now.addingTimeInterval(-2 * 86_400)), lastModel: "carbon",
                      limited: false, fresh: true),
            ]
        )
        let snapshot = LAAReviewerSnapshot(
            state: "idle", open: 0, deferred: 0, batchSize: nil,
            checkedAt: at(now, 10), lastArchivedAt: at(now, 3600),
            events: [
                .init(at: at(now, 3600), kind: "archived", count: 2),
                .init(at: at(now, 3660), kind: "finished", count: 1),
                .init(at: at(now, 3690), kind: "started", count: 1),
            ],
            ultra2: .init(active: 3, limit: 5, balance: 2342.71, rate: 1.84, observedAt: now.timeIntervalSince1970),
            compute: .init(schema: "1", google: google, colab: colab, web: web)
        )
        let longReworkNote = "撮影が古い版のままです。440幅の画面も不足しています。検収シートの列と、詳細カードの開閉、どちらも新しい版で確認できるようにしてください。"
        let longDecisionNote = "判断が必要な項目を分離しました。残りの作業は別の担当で進められますが、今回の版を採用するかどうかは社長の判断です。"
        let rows: [LAAWorkSession] = [
            session(id: "ses_fixture_s18", ref: "S18", name: "Hortensia｜Sessions表示", phase: "awaiting_review",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-600),
                    reviewer: [
                        "status": "rework", "verifierBy": "reviewer", "reworkCount": 2,
                        "note": longReworkNote,
                        "evidence": "スクリーンショット3枚とログを確認しました。撮影日時は前日の版です。",
                        "checkedItems": ["Sessions の並び", "計算セル", "検収シート", "詳細シート"],
                        "surfaceTruth": [
                            "ok": false,
                            "required": ["ios_testflight", "mac_app"],
                            "failedCodes": ["surface_truth_ios_unverified", "surface_truth_missing_proof"],
                        ],
                        "checkedCount": 4, "unmetCount": 2, "residualCount": 1,
                        "updatedAt": at(now, 600),
                    ]),
            session(id: "ses_fixture_s19", ref: "S19", name: "Bridge｜判断待ち A", phase: "awaiting_decision",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-900),
                    reviewer: [
                        "status": "needs_owner", "verifierBy": "reviewer",
                        "note": longDecisionNote,
                        "surfaceTruth": ["ok": true, "required": ["ios_testflight"], "failedCodes": []],
                        "checkedCount": 3, "unmetCount": 0, "residualCount": 0,
                        "updatedAt": at(now, 900),
                    ]),
            session(id: "ses_fixture_s20", ref: "S20", name: "Bridge｜判断待ち B", phase: "awaiting_decision",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-1200),
                    reviewer: [
                        "status": "needs_owner", "verifierBy": "reviewer",
                        "note": "公開の順番だけ確認をお願いします。",
                        "updatedAt": at(now, 1200),
                    ]),
            session(id: "ses_fixture_s22", ref: "S22", name: "Work｜待機中", phase: "running",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-1500),
                    reviewer: ["status": "queued", "updatedAt": at(now, 1500)]),
            session(id: "ses_fixture_s21", ref: "S21", name: "Work｜検収済み", phase: "awaiting_review",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-1800),
                    reviewer: [
                        "status": "verified", "verifierBy": "reviewer", "checkedCount": 4,
                        "updatedAt": at(now, 1800),
                    ]),
        ]
        return Launch(name: "attention", snapshot: snapshot, sessions: rows)
    }

    /// `s357-surfaces`: the `attention` fixture with all four Bridge surface
    /// labels required on S18, so the expanded review sheet shows them.
    private static func s357Surfaces(now: Date) -> Launch {
        let base = attention(now: now)
        let longReworkNote = "撮影が古い版のままです。440幅の画面も不足しています。検収シートの列と、詳細カードの開閉、どちらも新しい版で確認できるようにしてください。"
        let s18 = session(id: "ses_fixture_s18", ref: "S18", name: "Hortensia｜Sessions表示", phase: "awaiting_review",
                          account: "ultra2", updatedAt: now.addingTimeInterval(-600),
                          reviewer: [
                              "status": "rework", "verifierBy": "reviewer", "reworkCount": 2,
                              "note": longReworkNote,
                              "evidence": "スクリーンショット3枚とログを確認しました。撮影日時は前日の版です。",
                              "checkedItems": ["Sessions の並び", "計算セル", "検収シート", "詳細シート"],
                              "surfaceTruth": [
                                  "ok": false,
                                  "required": ["ios_testflight", "mac_app", "web_top_route", "drive_video"],
                                  "failedCodes": ["surface_truth_ios_unverified", "surface_truth_missing_proof"],
                              ],
                              "checkedCount": 4, "unmetCount": 2, "residualCount": 1,
                              "updatedAt": at(now, 600),
                          ])
        let rows = base.sessions.map { $0.id == "ses_fixture_s18" ? s18 : $0 }
        return Launch(name: "s357-surfaces", snapshot: base.snapshot, sessions: rows)
    }

    private static func limited(now: Date) -> Launch {
        let google = LAAReviewerSnapshot.Compute.Google(
            preferred: "ultra1", active: nil, failoverActive: false, reason: "weekly", fresh: true,
            accounts: [
                .init(
                    id: "ultra1", endsOn: "2026-12-27", available: false, fresh: true, activeSessions: 0,
                    fiveHour: .init(remaining: 100, resetsAt: iso(now.addingTimeInterval(3600)), disabled: true),
                    weekly: .init(remaining: 0, resetsAt: iso(now.addingTimeInterval(2 * 86_400)), disabled: false)
                ),
                .init(
                    id: "ultra2", endsOn: nil, available: false, fresh: true, activeSessions: 0,
                    fiveHour: .init(remaining: 100, resetsAt: iso(now.addingTimeInterval(3600)), disabled: true),
                    weekly: .init(remaining: 0, resetsAt: iso(now.addingTimeInterval(6 * 86_400)), disabled: false)
                ),
            ]
        )
        let colab = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", active: 5, limit: 5, balance: 812, rate: 2.43, fresh: true),
                .init(id: "ultra2", active: 5, limit: 5, balance: 1240, rate: 1.84, fresh: true),
            ],
            llm: .init(state: "stopped", gpu: nil, account: nil)
        )
        let web = LAAReviewerSnapshot.Compute.Web(
            activeAccount: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", running: 0, queued: 0, submits24h: 2,
                      lastSubmitAt: iso(now.addingTimeInterval(-2 * 3600)), lastModel: "neon",
                      limited: true, fresh: true),
                .init(id: "ultra2", running: 0, queued: 0, submits24h: 0,
                      lastSubmitAt: nil, lastModel: nil, limited: false, fresh: true),
            ]
        )
        let snapshot = LAAReviewerSnapshot(
            state: "limited", open: 3, deferred: 0, batchSize: nil,
            checkedAt: at(now, 5), lastArchivedAt: at(now, 7200),
            events: [.init(at: at(now, 3600), kind: "started", count: 1)],
            ultra2: .init(active: 5, limit: 5, balance: 1240, rate: 1.84, observedAt: now.timeIntervalSince1970),
            compute: .init(schema: "1", google: google, colab: colab, web: web)
        )
        let rows: [LAAWorkSession] = (30...32).map { index in
            session(id: "ses_fixture_s\(index)", ref: "S\(index)", name: "Work｜検収待ち \(index)",
                    phase: "awaiting_review", account: "ultra2",
                    updatedAt: now.addingTimeInterval(-Double(index) * 30),
                    reviewer: ["status": "queued", "updatedAt": at(now, Double(index) * 30)])
        }
        return Launch(name: "limited", snapshot: snapshot, sessions: rows)
    }

    private static func unknown(now: Date) -> Launch {
        let snapshot = LAAReviewerSnapshot(
            state: "unavailable", open: nil, deferred: nil, batchSize: nil,
            checkedAt: nil, lastArchivedAt: nil, events: [], ultra2: nil, compute: nil
        )
        return Launch(name: "unknown", snapshot: snapshot, sessions: [])
    }

    private static func after1228(now: Date) -> Launch {
        let google = LAAReviewerSnapshot.Compute.Google(
            preferred: "ultra2", active: "ultra2", failoverActive: false, reason: nil, fresh: true,
            accounts: [
                .init(
                    id: "ultra2", endsOn: nil, available: true, fresh: true, activeSessions: 2,
                    fiveHour: .init(remaining: 70, resetsAt: iso(now.addingTimeInterval(7200)), disabled: false),
                    weekly: .init(remaining: 55, resetsAt: iso(now.addingTimeInterval(5 * 86_400)), disabled: false)
                ),
            ]
        )
        let colab = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra2", fresh: true,
            accounts: [
                .init(id: "ultra2", active: 3, limit: 5, balance: 2253, rate: 1.84, fresh: true),
            ],
            llm: .init(state: "stopped", gpu: nil, account: nil)
        )
        let web = LAAReviewerSnapshot.Compute.Web(
            activeAccount: "ultra2", fresh: true,
            accounts: [
                .init(id: "ultra2", running: 0, queued: 0, submits24h: 2,
                      lastSubmitAt: iso(now.addingTimeInterval(-4 * 3600)), lastModel: "neon",
                      limited: false, fresh: true),
            ]
        )
        let snapshot = LAAReviewerSnapshot(
            state: "idle", open: 0, deferred: 0, batchSize: nil,
            checkedAt: at(now, 10), lastArchivedAt: at(now, 3600),
            events: [.init(at: at(now, 3600), kind: "archived", count: 1)],
            ultra2: .init(active: 3, limit: 5, balance: 2253, rate: 1.84, observedAt: now.timeIntervalSince1970),
            compute: .init(schema: "1", google: google, colab: colab, web: web)
        )
        let rows: [LAAWorkSession] = [
            session(id: "ses_fixture_s40", ref: "S40", name: "Hortensia｜Sessions表示", phase: "running",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-120),
                    reviewer: ["status": "verifying", "verifierBy": "reviewer", "updatedAt": at(now, 120)]),
            session(id: "ses_fixture_s41", ref: "S41", name: "Work｜通常の会話", phase: "awaiting_review",
                    account: "ultra2", updatedAt: now.addingTimeInterval(-300),
                    reviewer: ["status": "verified", "verifierBy": "reviewer", "checkedCount": 2,
                               "updatedAt": at(now, 300)]),
        ]
        return Launch(name: "after-1228", snapshot: snapshot, sessions: rows)
    }

    /// Parent sessions with the owner's multi-digit child counts (S19 11,
    /// S82 20, S18 67, S349 103, S51 0) so the phone disclosure gutter can be
    /// captured with real WindowServer screenshots. S51 is 15 days old, so its
    /// row shows a date, the widest time text. S70 (20) and S71 (0) are not
    /// running and fall in the Recent card, whose largest count has fewer
    /// digits than the Active card's. Kept to five Active rows and two Recent
    /// rows so the whole list, including the dated row and the Recent card,
    /// fits a single 1280x820 window without clipping.
    private static func multidigit(now: Date) -> Launch {
        let snapshot = priority(now: now).snapshot
        let distribution: [(ref: String, children: Int, phase: String, age: TimeInterval)] = [
            ("S19", 11, "running", 60), ("S82", 20, "running", 120),
            ("S18", 67, "running", 240), ("S349", 103, "running", 300),
            ("S51", 0, "running", 15 * 86_400),
            ("S70", 20, "awaiting_review", 3_600), ("S71", 0, "awaiting_review", 7_200),
        ]
        var rows: [LAAWorkSession] = []
        for entry in distribution {
            let parentID = "ses_fixture_s\(entry.ref.dropFirst())"
            let updated = now.addingTimeInterval(-entry.age)
            let title = entry.phase == "running" ? "実行中の会話" : "確認待ちの会話"
            rows.append(session(
                id: parentID, ref: entry.ref, name: "Work｜\(title) \(entry.ref)",
                phase: entry.phase, account: "ultra1", updatedAt: updated,
                cwd: "/Users/laa"
            ))
            for child in 0..<entry.children {
                rows.append(session(
                    id: "\(parentID)_child_\(child)", ref: nil,
                    name: "子｜\(entry.ref) の子 \(child + 1)",
                    phase: entry.phase, account: "ultra1",
                    updatedAt: updated.addingTimeInterval(-Double(child + 1)),
                    parentId: parentID, cwd: "/Users/laa"
                ))
            }
        }
        return Launch(name: "multidigit", snapshot: snapshot, sessions: rows)
    }

    // MARK: Session builder

    private static func session(
        id: String,
        ref: String?,
        name: String,
        phase: String,
        account: String?,
        updatedAt: Date,
        requested: [String: String] = ["provider": "antigravity", "model": "gemini-4-neon", "effort": "high"],
        observed: [String: String]? = nil,
        reviewer: [String: Any]? = nil,
        colab: [String: Any]? = nil,
        parentId: String? = nil,
        cwd: String? = nil
    ) -> LAAWorkSession {
        var json: [String: Any] = [
            "id": id,
            "name": name,
            "phase": phase,
            "profile": "neon-high",
            "createdAt": iso(updatedAt),
            "updatedAt": iso(updatedAt),
            "observedAt": iso(updatedAt),
            "requested": requested,
            "observed": observed ?? requested,
        ]
        if let ref { json["ref"] = ref }
        if let account { json["account"] = account }
        if let reviewer { json["reviewer"] = reviewer }
        if let colab { json["colab"] = colab }
        if let parentId { json["parentId"] = parentId }
        if let cwd { json["cwd"] = cwd }
        guard let data = try? JSONSerialization.data(withJSONObject: json),
              let row = try? JSONDecoder().decode(LAAWorkSession.self, from: data) else {
            preconditionFailure("LAAWorkReviewerFixture malformed session \(id)")
        }
        return row
    }
}
#endif
#endif
