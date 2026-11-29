#if LAA_BUILD
import CryptoKit
import LAAKit
import SwiftUI

/// The two threads of one employee's chat (D-47, 2026-11-28): the
/// conversation, and the reports / scheduled routines of that employee.
enum LAAChatThread: String, Hashable, CaseIterable {
    case chat, routines

    var title: String {
        switch self {
        case .chat: String("Chat")
        case .routines: String("Routines")
        }
    }
}

/// Shared state lifted between `V2ConversationScreen` (the inline header pill
/// and Bridge loader) and `ChatView` (transcript reports and Routines overlay),
/// keeping `ChatView()` safe when instantiated standalone without `LAABridgeSession`.
@MainActor
final class LAAChatThreadState: ObservableObject {
    @Published var thread: LAAChatThread = .chat
    @Published var openedItemKey: String? = nil
    @Published var openedReportID: String? = nil
    @Published var bridgeRows: [LAAStaffRoutineRow]? = nil
    @Published var bridgeFailed = false
    @Published var isLoadingBridge = false
    @Published var reloadToken = 0
    @Published var reports: [LAARoutineReport] = []
    @Published var scope: String = ""
    var onRetry: (() -> Void)? = nil

    var unreadCount: Int {
        LAARoutineReportStore.shared.unreadCount(reports, in: scope)
    }
}

/// Friendly Japanese routine names matching Bridge `DISPLAY_NAMES` with clean
/// fallback stripping for unmapped/transcript names.
enum LAARoutineDisplayName {
    private static let redundantPrefixes = [
        "Monet｜", "Merlin｜", "Ada｜", "Morgan｜", "Sherlock｜", "Talos｜", "Argus｜",
        "Monet:", "Merlin:", "Ada:", "Morgan:", "Sherlock:", "Talos:", "Argus:",
        "現職業務｜", "Studio｜", "キャンペーン・助成金｜", "LAA完成 v2｜", "Pokémon GO：", "Pokémon GO:"
    ]

    static func clean(_ raw: String, displayName: String? = nil) -> String {
        if let displayName {
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return normalize(raw)
    }

    static func normalize(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in redundantPrefixes where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        text = text.replacingOccurrences(
            of: "（(?:[A-Za-z0-9._:-]{3,}|毎日[^）]*|全repo[^）]*)）\\s*$",
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: "\\(([A-Za-z0-9._:-]{3,})\\)\\s*$",
            with: "",
            options: .regularExpression
        )
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
    }

    static func matchCandidates(name: String, displayName: String?, matchNames: [String]?) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        let seeds = (matchNames ?? []) + [displayName ?? "", clean(name, displayName: displayName), normalize(name), name]
        for seed in seeds {
            let trimmed = seed.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            for key in [trimmed.lowercased(), normalize(trimmed).lowercased()] where !key.isEmpty && seen.insert(key).inserted {
                out.append(key)
            }
        }
        return out
    }
}

/// One routine report of the open chat, read from its transcript row.
struct LAARoutineReport: Identifiable, Equatable {
    let message: ChatMessage
    let id: String
    let title: String
    let preview: String

    init?(_ message: ChatMessage) {
        guard message.isCronReport, let report = MessageNormalizer.cronReport(message.content) else { return nil }
        self.message = message
        id = Self.key(message)
        title = report.title
        preview = Self.preview(report.body)
    }

    static func key(_ message: ChatMessage) -> String {
        let digest = SHA256.hash(data: Data(PersistedTranscriptWindow.cronReportKey(message).utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func reports(in targets: [ChatMessageScrollTarget]) -> [LAARoutineReport] {
        targets.reversed().compactMap { $0.isCronReport ? LAARoutineReport($0.message) : nil }
    }

    static func preview(_ body: String) -> String {
        for raw in body.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("MEDIA:") || line.hasPrefix("```") || line.hasPrefix("@") { continue }
            let text = line.drop(while: { "#>*-+ ".contains($0) }).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return text }
        }
        return ""
    }
}

/// Which reports this device has opened, per chat, and the report a tapped notification asked to show.
@MainActor
final class LAARoutineReportStore: ObservableObject {
    static let shared = LAARoutineReportStore()
    static let defaultsKey = "laa.chat.routineReports.read"
    static let keptPerChat = 400

    struct Route: Equatable {
        let title: String
        let at: Date
    }

    @Published private(set) var read: [String: [String]]
    @Published private(set) var route: Route?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        read = defaults.dictionary(forKey: Self.defaultsKey) as? [String: [String]] ?? [:]
    }

    static func scope(_ key: ChatScrollSessionKey) -> String { key.profile + "/" + key.sessionID }

    func isRead(_ report: LAARoutineReport, in scope: String) -> Bool {
        read[scope]?.contains(report.id) == true
    }

    func unreadCount(_ reports: [LAARoutineReport], in scope: String) -> Int {
        let seen = Set(read[scope] ?? [])
        return reports.reduce(0) { $0 + (seen.contains($1.id) ? 0 : 1) }
    }

    func markRead(_ report: LAARoutineReport, in scope: String) {
        var ids = read[scope] ?? []
        guard !ids.contains(report.id) else { return }
        ids.append(report.id)
        if ids.count > Self.keptPerChat { ids.removeFirst(ids.count - Self.keptPerChat) }
        read[scope] = ids
        defaults.set(read, forKey: Self.defaultsKey)
    }

    static func routineName(notificationTitle title: String) -> String? {
        let prefix = "Cron job \"", suffix = "\""
        guard title.hasPrefix(prefix), title.hasSuffix(suffix), title.count > prefix.count + suffix.count - 1 else { return nil }
        let name = String(title.dropFirst(prefix.count).dropLast(suffix.count))
        return name.isEmpty || name.contains("\"") ? nil : name
    }

    func noteTappedNotification(title: String, now: Date = Date()) {
        route = Self.routineName(notificationTitle: title).map { Route(title: $0, at: now) }
    }

    func takeRoute(in reports: [LAARoutineReport], now: Date = Date()) -> LAARoutineReport? {
        guard let route else { return nil }
        guard now.timeIntervalSince(route.at) < 120 else {
            self.route = nil
            return nil
        }
        let targetNorm = LAARoutineDisplayName.normalize(route.title).lowercased()
        guard let report = reports.first(where: {
            $0.title == route.title || LAARoutineDisplayName.normalize($0.title).lowercased() == targetNorm
        }) else { return nil }
        self.route = nil
        return report
    }

    #if DEBUG
    func resetForTesting() {
        read = [:]; route = nil
        defaults.removeObject(forKey: Self.defaultsKey)
    }
    #endif
}

/// Pure execution-order presenter joining Bridge `/v1/routines` with transcript reports.
/// Uses strict `<` / `>` / `timeIntervalSince` comparisons for Xcode 27.2 release compatibility.
enum LAARoutinesPresenter {
    enum SectionKind: Equatable {
        case today
        case otherScheduled
        case monitoring
        case paused
        case otherReports

        var title: String {
            switch self {
            case .today: return String("今日の予定")
            case .otherScheduled: return String("その他の予定")
            case .monitoring: return String("定期監視")
            case .paused: return String("停止中")
            case .otherReports: return String("その他の報告")
            }
        }
    }

    enum StatusKind: Equatable {
        case unread, doneToday, running, pendingToday, error, paused

        var symbol: String {
            switch self {
            case .unread, .running: return "●"
            case .doneToday: return "✓"
            case .pendingToday, .paused: return "○"
            case .error: return "▲"
            }
        }

        var label: String {
            switch self {
            case .unread: return String("未読")
            case .doneToday: return String("済")
            case .running: return String("実行中")
            case .pendingToday: return String("未実行")
            case .error: return String("要確認")
            case .paused: return String("停止中")
            }
        }
    }

    struct RoutineItem: Identifiable, Equatable {
        let key: String
        let row: LAAStaffRoutineRow?
        let title: String
        let timeLabel: String
        let status: StatusKind
        let detailLine: String
        let matchedReports: [LAARoutineReport]
        let hasUnread: Bool
        let sortMinutes: Int
        let nextDate: Date?
        let lastDate: Date?

        var id: String { key }
    }

    struct Section: Identifiable, Equatable {
        let kind: SectionKind
        let items: [RoutineItem]
        var id: String {
            switch kind {
            case .today: return "today"
            case .otherScheduled: return "other"
            case .monitoring: return "monitoring"
            case .paused: return "paused"
            case .otherReports: return "reports"
            }
        }
    }

    struct Presentation: Equatable {
        let sections: [Section]
        let allItems: [RoutineItem]
        let showSectionHeaders: Bool
    }

    private static var jstCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .autoupdatingCurrent
        return cal
    }

    static func present(
        profile: String,
        bridgeRows: [LAAStaffRoutineRow]?,
        reports: [LAARoutineReport],
        readIDs: Set<String>,
        now: Date = Date()
    ) -> Presentation {
        let staff = LAAStaff(profile: profile)
        let cal = jstCalendar
        var matchedReportIDs = Set<String>()

        var todayItems: [RoutineItem] = []
        var otherItems: [RoutineItem] = []
        var monitoringItems: [RoutineItem] = []
        var pausedItems: [RoutineItem] = []

        if let staff, let rows = bridgeRows {
            let scoped = rows.filter { row in
                guard LAAStaffAmbientPanelModel.belongs(row, to: staff) else { return false }
                let kind = row.triggerKind ?? "scheduled"
                return kind == "scheduled" && row.delivery != "none"
            }
            for row in scoped {
                let candidates = Set(LAARoutineDisplayName.matchCandidates(
                    name: row.name,
                    displayName: row.displayName,
                    matchNames: row.matchNames
                ))
                let matched = reports.filter { report in
                    let t1 = report.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let t2 = LAARoutineDisplayName.normalize(report.title).lowercased()
                    return candidates.contains(t1) || candidates.contains(t2)
                }
                matched.forEach { matchedReportIDs.insert($0.id) }
                let hasUnread = matched.contains { !readIDs.contains($0.id) }
                let nextDate = LAAWorkRoutineTime.date(row.nextRunAt) ?? LAAWorkRoutineTime.date(row.expectedRunAt) ?? LAAWorkRoutineTime.date(row.scheduledAt)
                let lastDate = LAAWorkRoutineTime.date(row.lastRunAt) ?? LAAWorkRoutineTime.date(row.finishedAt) ?? LAAWorkRoutineTime.date(row.startedAt)
                let schedule = row.schedule ?? ""
                let monitoring = isMonitoringSchedule(schedule)
                let isPaused = row.state == "paused"
                let ranToday = lastDate.map { cal.isDate($0, inSameDayAs: now) } ?? false
                    || matched.first.flatMap { MessageTimestampFormatter.date(from: $0.message.timestamp) }.map { cal.isDate($0, inSameDayAs: now) } ?? false
                let status: StatusKind
                if isPaused { status = .paused }
                else if row.state == "running" { status = .running }
                else if row.state == "error" || row.businessStatus == "failed" { status = .error }
                else if hasUnread { status = .unread }
                else if ranToday { status = .doneToday }
                else { status = .pendingToday }

                let title = LAARoutineDisplayName.clean(row.name, displayName: row.displayName)
                let timeLabel = compactTimeLabel(schedule: schedule, nextDate: nextDate, isMonitoring: monitoring, calendar: cal, now: now)
                let detailLine = rowSummary(row: row, matched: matched, nextDate: nextDate, lastDate: lastDate, now: now)
                let sortMinutes = chronologicalMinutes(schedule: schedule, nextDate: nextDate, lastDate: lastDate, calendar: cal)

                let item = RoutineItem(
                    key: "routine:" + row.id,
                    row: row,
                    title: title,
                    timeLabel: timeLabel,
                    status: status,
                    detailLine: detailLine,
                    matchedReports: matched,
                    hasUnread: hasUnread,
                    sortMinutes: sortMinutes,
                    nextDate: nextDate,
                    lastDate: lastDate
                )

                if isPaused {
                    pausedItems.append(item)
                } else if monitoring {
                    monitoringItems.append(item)
                } else if isScheduledForToday(schedule: schedule, nextDate: nextDate, lastDate: lastDate, ranToday: ranToday, calendar: cal, now: now) {
                    todayItems.append(item)
                } else {
                    otherItems.append(item)
                }
            }
        }

        todayItems.sort {
            if $0.sortMinutes != $1.sortMinutes { return $0.sortMinutes < $1.sortMinutes }
            return $0.title < $1.title
        }
        otherItems.sort {
            switch ($0.nextDate, $1.nextDate) {
            case let (a?, b?): if a != b { return a < b }
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): break
            }
            return $0.title < $1.title
        }
        monitoringItems.sort { $0.sortMinutes < $1.sortMinutes }
        pausedItems.sort { $0.title < $1.title }

        let unmatchedReports = reports.filter { !matchedReportIDs.contains($0.id) }.map { report in
            let unread = !readIDs.contains(report.id)
            let stamp = MessageTimestampFormatter.displayString(for: report.message.timestamp) ?? ""
            return RoutineItem(
                key: "report:" + report.id,
                row: nil,
                title: LAARoutineDisplayName.clean(report.title),
                timeLabel: stamp,
                status: unread ? .unread : .doneToday,
                detailLine: report.preview,
                matchedReports: [report],
                hasUnread: unread,
                sortMinutes: 1440,
                nextDate: nil,
                lastDate: MessageTimestampFormatter.date(from: report.message.timestamp)
            )
        }

        var sections: [Section] = []
        if !todayItems.isEmpty { sections.append(Section(kind: .today, items: todayItems)) }
        if !otherItems.isEmpty { sections.append(Section(kind: .otherScheduled, items: otherItems)) }
        if !monitoringItems.isEmpty { sections.append(Section(kind: .monitoring, items: monitoringItems)) }
        if !pausedItems.isEmpty { sections.append(Section(kind: .paused, items: pausedItems)) }
        if !unmatchedReports.isEmpty { sections.append(Section(kind: .otherReports, items: unmatchedReports)) }

        let nonPausedCount = sections.filter { $0.kind != .paused }.count
        return Presentation(
            sections: sections,
            allItems: sections.flatMap(\.items),
            showSectionHeaders: nonPausedCount > 1
        )
    }

    private static func isMonitoringSchedule(_ schedule: String) -> Bool {
        schedule.contains("分ごと") || schedule.contains("秒ごと") || schedule.contains("毎時") || schedule.contains("時間ごと")
    }

    private static func isScheduledForToday(schedule: String, nextDate: Date?, lastDate: Date?, ranToday: Bool, calendar: Calendar, now: Date) -> Bool {
        if ranToday || schedule.contains("毎日") { return true }
        if let nextDate, calendar.isDate(nextDate, inSameDayAs: now) { return true }
        if let lastDate, calendar.isDate(lastDate, inSameDayAs: now) { return true }
        if nextDate == nil && lastDate == nil && extractClockMinutes(from: schedule) != nil && !schedule.contains("金 ") && !schedule.contains("土 ") && !schedule.contains("週") {
            return true
        }
        return false
    }

    private static func extractClockMinutes(from schedule: String) -> Int? {
        guard let range = schedule.range(of: "(\\d{1,2}):(\\d{2})", options: .regularExpression) else { return nil }
        let token = String(schedule[range])
        let parts = token.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return parts[0] * 60 + parts[1]
    }

    private static func chronologicalMinutes(schedule: String, nextDate: Date?, lastDate: Date?, calendar: Calendar) -> Int {
        if let explicit = extractClockMinutes(from: schedule) { return explicit }
        if let date = nextDate ?? lastDate {
            let hm = calendar.dateComponents([.hour, .minute], from: date)
            return (hm.hour ?? 23) * 60 + (hm.minute ?? 59)
        }
        return 1440
    }

    private static func compactTimeLabel(schedule: String, nextDate: Date?, isMonitoring: Bool, calendar: Calendar, now: Date) -> String {
        if isMonitoring {
            if let range = schedule.range(of: "\\d+\\s*(?:分|時間|秒)ごと|毎時[^（。\\s]*", options: .regularExpression) {
                return String(schedule[range]).replacingOccurrences(of: " ", with: "")
            }
            return "定期監視"
        }
        if let nextDate {
            let hm = calendar.dateComponents([.hour, .minute], from: nextDate)
            let clock = String(format: "%02d:%02d", hm.hour ?? 0, hm.minute ?? 0)
            if calendar.isDate(nextDate, inSameDayAs: now) { return clock }
            return LAADateText.string(nextDate, .weekdayTime, timeZone: calendar.timeZone)
        }
        if let range = schedule.range(of: "\\d{1,2}:\\d{2}", options: .regularExpression) {
            return String(schedule[range])
        }
        return ""
    }

    private static func rowSummary(row: LAAStaffRoutineRow, matched: [LAARoutineReport], nextDate: Date?, lastDate: Date?, now: Date) -> String {
        if let preview = matched.first?.preview, !preview.isEmpty { return preview }
        if let nextDate {
            return "次回 " + LAAWorkRoutineTime.next(row.nextRunAt ?? row.expectedRunAt ?? row.scheduledAt, now: now)
        }
        if let lastDate {
            return "前回 " + LAADateText.string(lastDate, .monthDayTime)
        }
        if let sched = row.schedule?.trimmingCharacters(in: .whitespacesAndNewlines), !sched.isEmpty {
            return sched
        }
        return ""
    }
}

/// The switch in an employee's header: Chat, and Routines with unread count.
struct LAAChatThreadSwitch: View {
    @Binding var thread: LAAChatThread
    let unread: Int
    var compact: Bool = false

    var body: some View {
        LAASegmentedControl(
            values: LAAChatThread.allCases,
            selection: $thread,
            title: \.title,
            identifier: { "chat.thread." + $0.rawValue },
            count: { $0 == .routines && unread > 0 ? unread : nil },
            compact: compact
        )
        .frame(maxWidth: compact ? nil : LAAChatRoutinesMetrics.switchWidth)
        .fixedSize(horizontal: compact, vertical: false)
    }
}

enum LAAChatRoutinesMetrics {
    static let switchWidth: CGFloat = 280 * LAAType.platformScale
    static let unreadDot: CGFloat = 6
}

/// Routines: full scheduled routines in execution order plus unmatched reports,
/// with safe top inset under the employee header and explicit error+retry state.
struct LAAChatRoutinesView: View {
    let profile: String
    let bridgeRows: [LAAStaffRoutineRow]?
    let bridgeFailed: Bool
    let isLoadingBridge: Bool
    let reports: [LAARoutineReport]
    let scope: String
    @Binding var openedItemKey: String?
    @Binding var openedReportID: String?
    let gatewayResolver: GatewayMediaDataURLResolver?
    let onRetry: () -> Void
    @ObservedObject private var store = LAARoutineReportStore.shared
    @State private var showPaused = false

    private var presentation: LAARoutinesPresenter.Presentation {
        LAARoutinesPresenter.present(
            profile: profile,
            bridgeRows: bridgeRows,
            reports: reports,
            readIDs: Set(store.read[scope] ?? [])
        )
    }

    var body: some View {
        Group {
            if let key = openedItemKey, let item = presentation.allItems.first(where: { $0.key == key }) {
                detail(item)
            } else {
                list
            }
        }
        .background { LAAColor.background.ignoresSafeArea() }
        .accessibilityIdentifier("chat.routines")
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if bridgeFailed {
                    LAAInlineFailure(reason: "定期実行の一覧を読めませんでした", retry: onRetry)
                        .padding(.vertical, LAASpace.s12)
                        .accessibilityIdentifier("chat.routines.error")
                    Rectangle().fill(LAAColor.separator).frame(height: 1).accessibilityHidden(true)
                } else if isLoadingBridge && bridgeRows == nil && reports.isEmpty {
                    LAALoadingDots()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, LAASpace.s24)
                }

                if presentation.sections.isEmpty && !bridgeFailed && !(isLoadingBridge && bridgeRows == nil) {
                    LAAEmptyState(message: "定期実行はありません")
                } else {
                    ForEach(presentation.sections) { section in
                        if section.kind == .paused {
                            pausedSection(section)
                        } else {
                            if presentation.showSectionHeaders {
                                Text(verbatim: section.kind.title)
                                    .laaTextStyle(.section)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .padding(.top, LAASpace.s16)
                                    .padding(.bottom, LAASpace.s4)
                            }
                            ForEach(section.items) { item in
                                row(item)
                                Rectangle().fill(LAAColor.separator).frame(height: 1).accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, LAASpace.s8)
            .padding(.bottom, LAASpace.s32)
        }
        .readableChatColumn()
    }

    private func pausedSection(_ section: LAARoutinesPresenter.Section) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { showPaused.toggle() } label: {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: "停止中（\(section.items.count)）")
                        .laaTextStyle(.section)
                        .foregroundStyle(LAAColor.secondaryText)
                    Spacer()
                    Image(systemName: showPaused ? "chevron.up" : "chevron.down")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                .padding(.vertical, LAASpace.s12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.routines.pausedToggle")
            Rectangle().fill(LAAColor.separator).frame(height: 1).accessibilityHidden(true)
            if showPaused {
                ForEach(section.items) { item in
                    row(item)
                    Rectangle().fill(LAAColor.separator).frame(height: 1).accessibilityHidden(true)
                }
            }
        }
    }

    private func row(_ item: LAARoutinesPresenter.RoutineItem) -> some View {
        let isLink = item.status == .unread || item.status == .running
        let markColor = item.status == .error ? LAAColor.attention
            : (isLink ? LAAColor.link : LAAColor.secondaryText)
        return Button { open(item) } label: {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: item.status.symbol)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(markColor)
                    .frame(width: 14, alignment: .center)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: item.title)
                            .laaTextStyle(.body).fontWeight(item.hasUnread ? .semibold : .regular)
                            .foregroundStyle(LAAColor.text)
                            .lineLimit(1)
                        Spacer(minLength: LAASpace.s8)
                        HStack(spacing: LAASpace.s4) {
                            if !item.timeLabel.isEmpty {
                                Text(verbatim: item.timeLabel)
                                    .laaTextStyle(.secondary).monospacedDigit()
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .lineLimit(1)
                            }
                            Text(verbatim: item.status.label)
                                .laaTextStyle(.note)
                                .foregroundStyle(item.status == .error ? LAAColor.attention : LAAColor.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    if !item.detailLine.isEmpty {
                        Text(verbatim: item.detailLine)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, LAASpace.s12)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: item.status.label))
        .accessibilityIdentifier("chat.routines.row." + (item.row?.id ?? item.matchedReports.first?.id ?? item.key))
    }

    private func detail(_ item: LAARoutinesPresenter.RoutineItem) -> some View {
        let activeReport = item.matchedReports.first(where: { $0.id == openedReportID }) ?? item.matchedReports.first
        return ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s12) {
                Button {
                    openedReportID = nil
                    openedItemKey = nil
                } label: {
                    Image(systemName: "chevron.left")
                        .laaTextStyle(.body).fontWeight(.medium)
                        .foregroundStyle(LAAColor.link)
                        .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget,
                               alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Back"))
                .accessibilityIdentifier("chat.routines.back")

                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: item.title)
                        .laaTextStyle(.title)
                        .foregroundStyle(LAAColor.text)
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: "\(item.status.symbol) \(item.status.label)")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(item.status == .error ? LAAColor.attention : LAAColor.secondaryText)
                        if let schedule = item.row?.schedule, !schedule.isEmpty {
                            Text(verbatim: schedule)
                                .laaTextStyle(.secondary)
                                .foregroundStyle(LAAColor.secondaryText)
                        }
                    }
                }
                Rectangle().fill(LAAColor.separator).frame(height: 1).accessibilityHidden(true)

                if let report = activeReport {
                    SystemBubble(message: report.message, gatewayResolver: gatewayResolver)
                        .accessibilityIdentifier("chat.routines.report")
                        .onAppear { store.markRead(report, in: scope) }
                } else {
                    Text(verbatim: "本日はまだ実行されていません。\(item.detailLine)")
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.secondaryText)
                        .padding(.vertical, LAASpace.s8)
                }

                if item.matchedReports.count > 1 {
                    Text(verbatim: "過去の報告")
                        .laaTextStyle(.section)
                        .foregroundStyle(LAAColor.secondaryText)
                        .padding(.top, LAASpace.s8)
                    ForEach(item.matchedReports) { past in
                        Button {
                            openedReportID = past.id
                            store.markRead(past, in: scope)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                                Text(verbatim: MessageTimestampFormatter.displayString(for: past.message.timestamp) ?? "")
                                    .laaTextStyle(.secondary).monospacedDigit()
                                    .foregroundStyle(past.id == activeReport?.id ? LAAColor.link : LAAColor.secondaryText)
                                Text(verbatim: past.preview.isEmpty ? past.title : past.preview)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.text)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.vertical, LAASpace.s8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Rectangle().fill(LAAColor.separator).frame(height: 1).accessibilityHidden(true)
                    }
                }

                if let runs = item.row?.recentRuns, !runs.isEmpty {
                    Text(verbatim: "実行履歴")
                        .laaTextStyle(.section)
                        .foregroundStyle(LAAColor.secondaryText)
                        .padding(.top, LAASpace.s8)
                    ForEach(runs) { run in
                        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                            let label = runResultLabel(run.result)
                            Text(verbatim: label)
                                .laaTextStyle(.note)
                                .foregroundStyle(run.result == "failed" ? LAAColor.attention : LAAColor.secondaryText)
                            Text(verbatim: LAAWorkRoutineTime.next(run.startedAt))
                                .laaTextStyle(.secondary).monospacedDigit()
                                .foregroundStyle(LAAColor.text)
                            Spacer()
                            if let model = run.model {
                                Text(verbatim: LAAWorkSessionStyle.displayModel(model))
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.secondaryText)
                            }
                        }
                        .padding(.vertical, LAASpace.s8)
                        Rectangle().fill(LAAColor.separator).frame(height: 1).accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, LAASpace.s8)
            .padding(.bottom, LAASpace.s32)
        }
        .readableChatColumn()
    }

    private func runResultLabel(_ result: String) -> String {
        switch result {
        case "ok": return "完了"
        case "failed": return "失敗"
        case "running": return "実行中"
        case "silent": return "通知なし"
        default: return "記録あり"
        }
    }

    private func open(_ item: LAARoutinesPresenter.RoutineItem) {
        if let newest = item.matchedReports.first {
            store.markRead(newest, in: scope)
            openedReportID = newest.id
        } else {
            openedReportID = nil
        }
        openedItemKey = item.key
    }
}

/// Observes `LAAChatThreadState` cleanly so `ChatView`'s implicit memberwise
/// initializer stays intact for standalone hosts without `LAABridgeSession`.
struct LAAChatThreadHost<Content: View>: View {
    @ObservedObject var state: LAAChatThreadState
    let profile: String
    let reports: [LAARoutineReport]
    let scope: String
    let gatewayResolver: GatewayMediaDataURLResolver?
    let content: Content

    var body: some View {
        content
            .overlay {
                if state.thread == .routines, LAAStaff(profile: profile) != nil {
                    LAAChatRoutinesView(
                        profile: profile,
                        bridgeRows: state.bridgeRows,
                        bridgeFailed: state.bridgeFailed,
                        isLoadingBridge: state.isLoadingBridge,
                        reports: reports,
                        scope: scope,
                        openedItemKey: $state.openedItemKey,
                        openedReportID: $state.openedReportID,
                        gatewayResolver: gatewayResolver,
                        onRetry: {
                            if let onRetry = state.onRetry { onRetry() }
                            else { state.reloadToken &+= 1 }
                        }
                    )
                    .transition(.opacity)
                }
            }
    }
}
#endif
