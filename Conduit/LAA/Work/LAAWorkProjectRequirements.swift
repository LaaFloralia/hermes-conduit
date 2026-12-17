#if LAA_BUILD
import Foundation

/// A list that keeps the rows it can read. The Bridge adds fields over time;
/// one row the app does not understand must not hide the others.
struct LAAWorkLossyList<Item: Decodable>: Decodable {
    let items: [Item]
    private struct Skip: Decodable {}
    init(from decoder: Decoder) throws {
        var box = try decoder.unkeyedContainer()
        var items: [Item] = []
        while !box.isAtEnd {
            if let item = try? box.decode(Item.self) { items.append(item) } else { _ = try? box.decode(Skip.self) }
        }
        self.items = items
    }
}

/// Where one requirement stands. The Bridge's four values, plus one for a
/// value this app does not know yet, which is shown as unknown rather than
/// passed off as one of the four.
enum LAAWorkRequirementStatus: String, CaseIterable, Hashable {
    case inProgress = "in_progress"
    case awaitingDecision = "awaiting_decision"
    case notStarted = "not_started"
    case completed
    case unknown

    init(raw: String) { self = Self(rawValue: raw) ?? .unknown }

    /// The values the owner can choose (the Bridge accepts these four).
    static let choices: [Self] = [.inProgress, .awaitingDecision, .notStarted, .completed]

    /// The order of the list: what is moving first, then what waits for the
    /// owner, then what has not begun; finished work sinks to the end.
    var rank: Int {
        switch self {
        case .inProgress: 0
        case .awaitingDecision: 1
        case .notStarted: 2
        case .unknown: 3
        case .completed: 4
        }
    }

    var label: String { LAACopy.WorkProject.status(self) }

    /// The same marks as the session rows: a working dot, the plum question,
    /// the hollow ring and the teal check.
    var mark: LAAWorkStatus {
        switch self {
        case .inProgress: .running
        case .awaitingDecision: .decision
        case .notStarted, .unknown: .pending
        case .completed: .done
        }
    }
}

struct LAAWorkRequirement: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let details: String?
    /// `owner` (the owner's own words) or `ai` (an item the AI added).
    let source: String
    let statusValue: String
    let sessionIds: [String]
    let order: Int
    let updatedAt: String?
    var verifiedAt: String? = nil
    var verifiedBy: String? = nil
    var note: String? = nil
    var requestId: String? = nil
    var requiresOwnerApproval: Bool = false
    var ownerApprovalState: String? = nil
    var ownerApprovedAt: String? = nil
    var ownerApprovedBy: String? = nil
    var ownerApprovalNote: String? = nil
    var approvalReason: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, details, source, sessionIds, order, updatedAt, verifiedAt, verifiedBy, note, requestId
        case requiresOwnerApproval, ownerApprovalState, ownerApprovedAt, ownerApprovedBy, ownerApprovalNote, approvalReason
        case statusValue = "status"
    }

    init(id: String, title: String, details: String? = nil, source: String = "owner",
         status: LAAWorkRequirementStatus, sessionIds: [String] = [], order: Int, updatedAt: String? = nil,
         requiresOwnerApproval: Bool = false, ownerApprovalState: String? = nil, ownerApprovedAt: String? = nil,
         ownerApprovedBy: String? = nil, ownerApprovalNote: String? = nil, approvalReason: String? = nil) {
        self.id = id; self.title = title; self.details = details; self.source = source
        statusValue = status.rawValue; self.sessionIds = sessionIds; self.order = order; self.updatedAt = updatedAt
        self.requiresOwnerApproval = requiresOwnerApproval; self.ownerApprovalState = ownerApprovalState
        self.ownerApprovedAt = ownerApprovedAt; self.ownerApprovedBy = ownerApprovedBy
        self.ownerApprovalNote = ownerApprovalNote; self.approvalReason = approvalReason
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        title = try box.decode(String.self, forKey: .title)
        let details = try box.decodeIfPresent(String.self, forKey: .details)
        self.details = details.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        source = (try? box.decodeIfPresent(String.self, forKey: .source)) ?? "owner"
        statusValue = (try? box.decodeIfPresent(String.self, forKey: .statusValue)) ?? "unknown"
        sessionIds = (try? box.decodeIfPresent([String].self, forKey: .sessionIds)) ?? []
        order = (try? box.decodeIfPresent(Int.self, forKey: .order)) ?? Int.max
        updatedAt = try? box.decodeIfPresent(String.self, forKey: .updatedAt)
        verifiedAt = try? box.decodeIfPresent(String.self, forKey: .verifiedAt)
        verifiedBy = try? box.decodeIfPresent(String.self, forKey: .verifiedBy)
        note = try? box.decodeIfPresent(String.self, forKey: .note)
        requestId = try? box.decodeIfPresent(String.self, forKey: .requestId)
        requiresOwnerApproval = (try? box.decodeIfPresent(Bool.self, forKey: .requiresOwnerApproval)) ?? false
        ownerApprovalState = try? box.decodeIfPresent(String.self, forKey: .ownerApprovalState)
        ownerApprovedAt = try? box.decodeIfPresent(String.self, forKey: .ownerApprovedAt)
        ownerApprovedBy = try? box.decodeIfPresent(String.self, forKey: .ownerApprovedBy)
        let approvalNote = try? box.decodeIfPresent(String.self, forKey: .ownerApprovalNote)
        ownerApprovalNote = approvalNote.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let reason = try? box.decodeIfPresent(String.self, forKey: .approvalReason)
        approvalReason = reason.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    var status: LAAWorkRequirementStatus { LAAWorkRequirementStatus(raw: statusValue) }
    var addedByAI: Bool { source == "ai" }
    /// Locked and waiting for explicit owner approval before any Session or flow may start.
    var isApprovalLocked: Bool { requiresOwnerApproval && !(ownerApprovalState == "approved" && ownerApprovedAt != nil) }
    var isOwnerApproved: Bool { requiresOwnerApproval && ownerApprovalState == "approved" && ownerApprovedAt != nil }
}

/// A project's sessions before paging: unarchived and archived. `active` is
/// every unarchived Session, at work or not; the breakdown (BUS-508) is absent
/// from an older Bridge and from a reading kept by an earlier build.
struct LAAWorkSessionCounts: Codable, Hashable {
    let active: Int
    let archived: Int
    var running: Int? = nil
    var awaitingDecision: Int? = nil
    var waiting: Int? = nil
}

struct LAAWorkRequirementSummary: Codable, Hashable {
    let completed: Int
    let total: Int

    init(completed: Int, total: Int) { self.completed = completed; self.total = total }
    init(_ requirements: [LAAWorkRequirement]) {
        completed = requirements.filter { $0.status == .completed }.count
        total = requirements.count
    }

    var rate: Double? { total > 0 ? Double(min(completed, total)) / Double(total) : nil }
    var fraction: Double { rate ?? 0 }
}

struct LAAWorkDenominatorChange: Codable, Hashable {
    let at: String
    let delta: Int
    let reason: String
}

/// Lightweight specification counts shipped in `GET /v1/projects`.
struct LAAWorkProjectSpecificationSummary: Codable, Hashable {
    let hasBody: Bool
    let version: Int
    let updatedAt: String?
    let totalCount: Int
    let openCount: Int
    let completedCount: Int
}

/// Always-current synthesized specification for a project (open + implemented requirements
/// plus optional curated overview body).
struct LAAWorkProjectSpecification: Codable, Hashable {
    struct Counts: Codable, Hashable {
        let total: Int
        let open: Int
        let completed: Int
        let owner: Int
        let ai: Int
        let inProgress: Int
        let awaitingDecision: Int
        let notStarted: Int
    }

    struct Item: Codable, Hashable, Identifiable {
        let requirementId: String
        let area: String?
        let summary: String
        let detailExcerpt: String?
        let statusValue: String
        let implemented: Bool
        let source: String
        let order: Int
        let updatedAt: String?

        var id: String { requirementId }
        var status: LAAWorkRequirementStatus { LAAWorkRequirementStatus(raw: statusValue) }
        var addedByAI: Bool { source == "ai" }

        enum CodingKeys: String, CodingKey {
            case requirementId, area, summary, detailExcerpt, implemented, source, order, updatedAt
            case statusValue = "status"
        }

        init(requirementId: String, area: String? = nil, summary: String, detailExcerpt: String? = nil,
             status: LAAWorkRequirementStatus, source: String = "owner", order: Int = 0, updatedAt: String? = nil) {
            self.requirementId = requirementId
            self.area = area
            self.summary = summary
            self.detailExcerpt = detailExcerpt
            self.statusValue = status.rawValue
            self.implemented = status == .completed
            self.source = source
            self.order = order
            self.updatedAt = updatedAt
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            requirementId = try box.decode(String.self, forKey: .requirementId)
            let rawArea = try? box.decodeIfPresent(String.self, forKey: .area)
            area = rawArea.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            summary = try box.decode(String.self, forKey: .summary)
            let rawExcerpt = try? box.decodeIfPresent(String.self, forKey: .detailExcerpt)
            detailExcerpt = rawExcerpt.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            statusValue = (try? box.decodeIfPresent(String.self, forKey: .statusValue)) ?? "unknown"
            implemented = (try? box.decodeIfPresent(Bool.self, forKey: .implemented)) ?? (statusValue == "completed")
            source = (try? box.decodeIfPresent(String.self, forKey: .source)) ?? "owner"
            order = (try? box.decodeIfPresent(Int.self, forKey: .order)) ?? 0
            updatedAt = try? box.decodeIfPresent(String.self, forKey: .updatedAt)
        }
    }

    struct Section: Codable, Hashable, Identifiable {
        let id: String
        let kind: String
        let title: String
        let count: Int
        let items: [Item]

        var isOpenSection: Bool { kind == "open" }
    }

    let body: String?
    let version: Int
    let hash: String?
    let updatedAt: String?
    let bodyUpdatedAt: String?
    let newRequirementsSinceBody: Int
    let overview: String?
    let counts: Counts
    let sections: [Section]
    let markdown: String?

    init(body: String? = nil, version: Int = 0, hash: String? = nil, updatedAt: String? = nil,
         bodyUpdatedAt: String? = nil, newRequirementsSinceBody: Int = 0, overview: String? = nil,
         counts: Counts, sections: [Section], markdown: String? = nil) {
        self.body = body
        self.version = version
        self.hash = hash
        self.updatedAt = updatedAt
        self.bodyUpdatedAt = bodyUpdatedAt
        self.newRequirementsSinceBody = newRequirementsSinceBody
        self.overview = overview
        self.counts = counts
        self.sections = sections
        self.markdown = markdown
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let rawBody = try? box.decodeIfPresent(String.self, forKey: .body)
        body = rawBody.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        version = (try? box.decodeIfPresent(Int.self, forKey: .version)) ?? 0
        hash = try? box.decodeIfPresent(String.self, forKey: .hash)
        updatedAt = try? box.decodeIfPresent(String.self, forKey: .updatedAt)
        bodyUpdatedAt = try? box.decodeIfPresent(String.self, forKey: .bodyUpdatedAt)
        newRequirementsSinceBody = (try? box.decodeIfPresent(Int.self, forKey: .newRequirementsSinceBody)) ?? 0
        let rawOverview = try? box.decodeIfPresent(String.self, forKey: .overview)
        overview = rawOverview.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        counts = try box.decode(Counts.self, forKey: .counts)
        sections = (try? box.decodeIfPresent(LAAWorkLossyList<Section>.self, forKey: .sections))?.items ?? []
        markdown = try? box.decodeIfPresent(String.self, forKey: .markdown)
    }

    var allItems: [Item] { sections.flatMap(\.items) }
    var openItems: [Item] { sections.first(where: \.isOpenSection)?.items ?? [] }
    var implementedItems: [Item] { sections.first(where: { !$0.isOpenSection })?.items ?? [] }

    /// Client-side fallback synthesis when connected to an older Bridge that predates `specification`.
    static func synthesized(projectName: String, instructions: String?,
                            requirements: [LAAWorkRequirement]) -> LAAWorkProjectSpecification {
        let sorted = requirements.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order > rhs.order }
            return (lhs.updatedAt ?? "") > (rhs.updatedAt ?? "")
        }
        func makeItem(_ req: LAAWorkRequirement) -> Item {
            let trimmed = req.title.trimmingCharacters(in: .whitespacesAndNewlines)
            var area: String? = nil
            var summary = trimmed
            if let sep = trimmed.firstIndex(where: { $0 == "｜" || $0 == "|" }) {
                let prefix = String(trimmed[..<sep]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rest = String(trimmed[trimmed.index(after: sep)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty && prefix.count <= 28 {
                    summary = rest
                    if prefix.caseInsensitiveCompare(projectName) != .orderedSame { area = prefix }
                }
            }
            let excerpt: String? = req.details.flatMap { raw in
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, clean != trimmed else { return nil }
                return clean.count > 160 ? String(clean.prefix(159)) + "…" : clean
            }
            return Item(requirementId: req.id, area: area, summary: summary, detailExcerpt: excerpt,
                        status: req.status, source: req.source, order: req.order, updatedAt: req.updatedAt)
        }
        let openItems = sorted.filter { $0.status != .completed }.map(makeItem)
        let doneItems = sorted.filter { $0.status == .completed }.map(makeItem)
        var sections: [Section] = []
        if !openItems.isEmpty {
            sections.append(Section(id: "open", kind: "open", title: "未消化・反映予定の仕様", count: openItems.count, items: openItems))
        }
        if !doneItems.isEmpty {
            sections.append(Section(id: "implemented", kind: "implemented", title: "反映済みの仕様", count: doneItems.count, items: doneItems))
        }
        let counts = Counts(
            total: sorted.count,
            open: openItems.count,
            completed: doneItems.count,
            owner: sorted.filter { !$0.addedByAI }.count,
            ai: sorted.filter(\.addedByAI).count,
            inProgress: sorted.filter { $0.status == .inProgress }.count,
            awaitingDecision: sorted.filter { $0.status == .awaitingDecision }.count,
            notStarted: sorted.filter { $0.status == .notStarted }.count
        )
        let scope = instructions?
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("社長の今回の依頼を優先し") })
        let overview = scope.map { $0.count > 280 ? String($0.prefix(279)) + "…" : $0 }
            ?? (counts.total > 0 ? "伝達済みの仕様 \(counts.total)件（未消化 \(counts.open)件・反映済 \(counts.completed)件）。" : nil)
        let latest = sorted.compactMap(\.updatedAt).max()
        return LAAWorkProjectSpecification(overview: overview, counts: counts, sections: sections, markdown: nil)
            .withUpdatedAt(latest)
    }

    private func withUpdatedAt(_ updatedAt: String?) -> LAAWorkProjectSpecification {
        LAAWorkProjectSpecification(body: body, version: version, hash: hash, updatedAt: updatedAt,
                                    bodyUpdatedAt: bodyUpdatedAt, newRequirementsSinceBody: newRequirementsSinceBody,
                                    overview: overview, counts: counts, sections: sections, markdown: markdown)
    }

    func renderedMarkdown(projectName: String) -> String {
        if let markdown, !markdown.isEmpty { return markdown }
        var lines = ["# \(projectName) 仕様", ""]
        var meta = ["伝達済み仕様: 全\(counts.total)件（未消化 \(counts.open)件・反映済 \(counts.completed)件）"]
        if let updatedAt { meta.append("最終更新: \(updatedAt)") }
        lines.append("> " + meta.joined(separator: " / "))
        lines.append("")
        if let body {
            lines.append("## 概要・基本仕様")
            lines.append("")
            lines.append(body)
            lines.append("")
        } else if let overview {
            lines.append("## 概要")
            lines.append("")
            lines.append(overview)
            lines.append("")
        }
        for section in sections {
            lines.append("## \(section.title)（\(section.count)件）")
            lines.append("")
            for item in section.items {
                let mark = item.implemented ? "[x]" : "[ ]"
                let statusTag: String = switch item.status {
                case .inProgress: "進行中"
                case .awaitingDecision: "判断待ち"
                case .notStarted: "未着手"
                case .completed: "反映済"
                case .unknown: "不明"
                }
                let areaPrefix = item.area.map { "**\($0)**｜" } ?? ""
                lines.append("- \(mark) [\(statusTag)] \(areaPrefix)\(item.summary)")
                if let excerpt = item.detailExcerpt {
                    lines.append("  - 補足: \(excerpt)")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

/// One of the project's sessions as the project detail lists it.
struct LAAWorkProjectSession: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    /// running, waiting, awaiting_decision or completed.
    let status: String
    let model: String?
    let updatedAt: String?
    let parentId: String?
    let archivedAt: String?

    var isArchived: Bool { archivedAt != nil }

    /// The session list's mark: a session waiting for its next instruction is
    /// 待機, apart from 完了 and 実行中 (BUS-508).
    var mark: LAAWorkStatus {
        switch status {
        case "running": .running
        case "awaiting_decision": .decision
        case "waiting": .waiting
        case "completed": .done
        default: .pending
        }
    }
    var statusLabel: String { LAACopy.WorkProject.sessionStatus(mark) }
}

/// A session a requirement names, from whichever list knows it.
struct LAAWorkLinkedSession: Hashable, Identifiable {
    let id: String
    let name: String
    let ref: String?
    let mark: LAAWorkStatus
    let statusLabel: String

    static func lookup(compact: [LAAWorkProjectSession]?, full: [LAAWorkSession]) -> [String: LAAWorkLinkedSession] {
        var result: [String: LAAWorkLinkedSession] = [:]
        for row in compact ?? [] {
            result[row.id] = .init(id: row.id, name: row.name, ref: nil, mark: row.mark, statusLabel: row.statusLabel)
        }
        for row in full {
            let mark = LAAWorkStatus.session(row.needsDecision ? "awaiting_decision" : row.phase)
            result[row.id] = .init(id: row.id, name: row.name, ref: row.ref, mark: mark,
                                   statusLabel: LAACopy.WorkProject.sessionStatus(mark))
        }
        return result
    }

    /// A linked session the shown pages don't hold (archived, or past the
    /// first 200). It still opens by its ID.
    static func unlisted(_ id: String) -> LAAWorkLinkedSession {
        .init(id: id, name: LAACopy.WorkProject.unlistedSession, ref: nil, mark: .pending,
              statusLabel: LAACopy.WorkProject.unlistedSession)
    }
}

/// The detail, re-read with the tag of the last answer: an unchanged project
/// costs the Bridge a 304 and the phone nothing. The tag covers the shown
/// sessions too; the project's own `etag` stays the one writes send.
enum LAAWorkProjectDetailAPI {
    enum Answer {
        case changed(LAAWorkProject, tag: String?)
        case unchanged
    }

    @MainActor static func read(_ bridge: LAABridgeSession, id: String, tag: String?) async throws -> Answer {
        do {
            let response: LAABridgeResponse<LAAWorkProject> = try await bridge.request(
                method: "GET", path: "/v1/projects/\(id)", ifNoneMatch: tag)
            return .changed(response.data, tag: response.etag)
        } catch let failure as LAABridgeHTTPError where failure.status == 304 && tag != nil {
            return .unchanged
        }
    }
}

/// A project's full session rows (`GET /v1/sessions?projectId=`), read a page
/// at a time: the first screen holds up to 200, and the owner reads on from
/// there. Archived rows are a list of their own, read only when asked for.
enum LAAWorkProjectSessionsAPI {
    static let firstScreen = 200
    static let pageSize = 100

    static func query(_ projectID: String, archived: Bool, cursor: String?) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "projectId", value: projectID), URLQueryItem(name: "limit", value: String(pageSize))]
        if archived { items.append(URLQueryItem(name: "archived", value: "only")) }
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        return items
    }

    /// Reads on from `cursor` until it holds `atLeast` rows or the list ends.
    @MainActor static func read(_ bridge: LAABridgeSession, project: String, archived: Bool, from cursor: String? = nil,
                                atLeast: Int = firstScreen) async throws -> (rows: [LAAWorkSession], cursor: String?) {
        var rows: [LAAWorkSession] = []
        var next = cursor
        var seen = Set<String>()
        repeat {
            let page: LAAWorkPage<LAAWorkSession> = try await bridge.read(
                LAAWorkPresentation.path("/v1/sessions", query: query(project, archived: archived, cursor: next)))
            rows += page.items
            next = page.nextCursor
            if let next, !seen.insert(next).inserted { throw LAABridgeError.invalidResponse }
        } while next != nil && rows.count < atLeast
        return (rows.filter { $0.worktree != true && $0.isArchived == archived }, next)
    }
}

/// The requirements in the order the detail draws them: one group per status,
/// each in the Bridge's own order.
struct LAAWorkRequirementBoard: Equatable {
    struct Group: Equatable, Identifiable {
        let status: LAAWorkRequirementStatus
        let items: [LAAWorkRequirement]
        var id: String { status.rawValue }
    }

    let groups: [Group]
    let summary: LAAWorkRequirementSummary

    init(_ requirements: [LAAWorkRequirement]) {
        summary = LAAWorkRequirementSummary(requirements)
        let byStatus = Dictionary(grouping: requirements, by: \.status)
        groups = LAAWorkRequirementStatus.allCases.sorted { $0.rank < $1.rank }.compactMap { status in
            guard let items = byStatus[status], !items.isEmpty else { return nil }
            return Group(status: status, items: items.sorted { ($0.order, $0.id) < ($1.order, $1.id) })
        }
    }

    func count(_ status: LAAWorkRequirementStatus) -> Int {
        groups.first { $0.status == status }?.items.count ?? 0
    }

    /// The finished group starts folded while anything else is open, so the
    /// open work is what the owner sees; when all is done it opens.
    var foldsCompleted: Bool { groups.contains { $0.status != .completed } }

    /// The groups that start open: what needs the owner and what is moving
    /// (owner, 2026-11-26: the opened project was too dense). Not started,
    /// unknown and done start folded; when none of the open kinds exists,
    /// the first group opens so the page never shows only headings.
    var openByDefault: Set<LAAWorkRequirementStatus> {
        let attention = Set(groups.map(\.status)).intersection([.awaitingDecision, .inProgress])
        if !attention.isEmpty { return attention }
        return groups.first.map { [$0.status] } ?? []
    }
}

/// One line of a requirement's name: the stored title up to its first line
/// break or sentence end, so a long title never wraps the list into
/// paragraphs. The full title is on the requirement's own page.
enum LAAWorkRequirementName {
    static func short(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
        if let end = firstLine.firstIndex(where: { "。！？".contains($0) }), end != firstLine.startIndex {
            let head = String(firstLine[..<end])
            if head.count >= 4 { return head }
        }
        return firstLine
    }
}

/// Whether the project has anything at work now, for the list row's mark.
enum LAAWorkProjectActivity: Equatable {
    case idle
    case running(Int)
    case decision(Int)

    static func of(_ projectID: String, sessions: [LAAWorkSession]) -> Self {
        let mine = sessions.filter { !$0.isArchived && LAAWorkSessionOrder.projectID($0, in: sessions) == projectID }
        let waiting = mine.filter(\.needsDecision).count
        if waiting > 0 { return .decision(waiting) }
        let running = mine.filter { ["running", "created"].contains($0.phase) }.count
        return running > 0 ? .running(running) : .idle
    }

    static func of(_ compact: [LAAWorkProjectSession]) -> Self {
        let open = compact.filter { !$0.isArchived }
        let waiting = open.filter { $0.status == "awaiting_decision" }.count
        if waiting > 0 { return .decision(waiting) }
        let running = open.filter { $0.status == "running" }.count
        return running > 0 ? .running(running) : .idle
    }
}

/// What the detail keeps on the device, so a reopened project shows its last
/// reading while the Mac is out of reach. Never used to authorize a change:
/// every write needs the version a fresh read returned.
struct LAAWorkProjectSnapshot: Codable, Equatable {
    let progressNote: String?
    let requirements: [LAAWorkRequirement]?
    let sessions: [LAAWorkProjectSession]?
    /// Absent from a reading kept by an earlier build; decoded as nil.
    let sessionCounts: LAAWorkSessionCounts?
    let requirementDenominatorLog: [LAAWorkDenominatorChange]?
    let specification: LAAWorkProjectSpecification?
    let savedAt: Date

    init(_ project: LAAWorkProject, at date: Date = Date()) {
        progressNote = project.progressNote; requirements = project.requirements
        sessions = project.sessions; sessionCounts = project.sessionCounts; savedAt = date
        requirementDenominatorLog = project.requirementDenominatorLog
        specification = project.specification
    }
}

/// Saving or reading the project's curated specification body.
enum LAAWorkSpecificationAPI {
    private struct PatchBody: Encodable {
        let specification: String?
        func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            if let specification { try box.encode(specification, forKey: .specification) }
            else { try box.encodeNil(forKey: .specification) }
        }
        enum CodingKeys: String, CodingKey { case specification }
    }

    @MainActor static func saveBody(_ body: String?, in project: LAAWorkProject, key: LAABridgeIdempotencyKey,
                                    bridge: LAABridgeSession) async throws -> LAAWorkProject {
        guard let etag = project.etag else { throw LAABridgeError.invalidResponse }
        let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = try JSONEncoder().encode(PatchBody(specification: trimmed?.isEmpty == true ? nil : trimmed))
        return try await LAAWorkHTTP.write(bridge, path: "/v1/projects/\(project.id)", body: payload,
                                           key: key, method: "PATCH", etag: etag)
    }
}

/// The owner's few requirement operations. Each is a versioned write on the
/// project (If-Match) with its own idempotency key, answered with the detail.
enum LAAWorkRequirementAPI {
    struct Addition: Encodable, Equatable {
        let title: String
        let details: String?
        let source = "owner"
        enum CodingKeys: String, CodingKey { case title, details, source }
    }
    struct StatusChange: Encodable { let status: String }
    struct ApprovalChange: Encodable, Equatable {
        let action: String
        let reason: String?
    }

    static func path(_ projectID: String, _ requirementID: String? = nil) -> String {
        "/v1/projects/\(projectID)/requirements" + (requirementID.map { "/\($0)" } ?? "")
    }

    static func approvalPath(_ projectID: String, _ requirementID: String) -> String {
        "/v1/projects/\(projectID)/requirements/\(requirementID)/approval"
    }

    @MainActor static func add(_ addition: Addition, to project: LAAWorkProject, key: LAABridgeIdempotencyKey,
                               bridge: LAABridgeSession) async throws -> LAAWorkProject {
        guard let etag = project.etag else { throw LAABridgeError.invalidResponse }
        return try await LAAWorkHTTP.write(bridge, path: path(project.id), body: JSONEncoder().encode(addition),
                                           key: key, method: "POST", etag: etag)
    }

    @MainActor static func setStatus(_ status: LAAWorkRequirementStatus, of requirement: LAAWorkRequirement,
                                     in project: LAAWorkProject, bridge: LAABridgeSession) async throws -> LAAWorkProject {
        guard let etag = project.etag, status != .unknown else { throw LAABridgeError.invalidResponse }
        return try await LAAWorkHTTP.write(bridge, path: path(project.id, requirement.id),
                                           body: JSONEncoder().encode(StatusChange(status: status.rawValue)),
                                           key: LAABridgeIdempotencyKey(), method: "PATCH", etag: etag)
    }

    @MainActor static func setApproval(_ action: String, reason: String? = nil, of requirement: LAAWorkRequirement,
                                       in project: LAAWorkProject, bridge: LAABridgeSession) async throws -> LAAWorkProject {
        guard let etag = project.etag else { throw LAABridgeError.invalidResponse }
        return try await LAAWorkHTTP.write(bridge, path: approvalPath(project.id, requirement.id),
                                           body: JSONEncoder().encode(ApprovalChange(action: action, reason: reason)),
                                           key: LAABridgeIdempotencyKey(), method: "POST", etag: etag)
    }

    @MainActor static func withdraw(_ requirement: LAAWorkRequirement, in project: LAAWorkProject,
                                    bridge: LAABridgeSession) async throws -> LAAWorkProject {
        guard let etag = project.etag else { throw LAABridgeError.invalidResponse }
        return try await LAAWorkHTTP.write(bridge, path: path(project.id, requirement.id), body: Data("{}".utf8),
                                           key: LAABridgeIdempotencyKey(), method: "DELETE", etag: etag)
    }

    static func message(_ error: Error) -> String {
        if let failure = error as? LAABridgeHTTPError {
            if LAAWorkHTTP.isVersionConflict(failure) { return LAACopy.WorkProject.conflict }
            switch failure.code {
            case "requirement_limit": return LAACopy.WorkProject.limitReached
            case "project_archived": return LAACopy.WorkProject.archivedProject
            case "owner_approval_required": return LAACopy.WorkProject.ownerApprovalRequired
            case "owner_approval_unlock_forbidden": return LAACopy.WorkProject.ownerApprovalUnlockForbidden
            default: break
            }
            if failure.status == 404 || failure.status == 405 { return LAACopy.WorkProject.bridgeTooOld }
            return LAAWorkHTTP.message(failure)
        }
        if let failure = error as? LAABridgeError { return failure.japaneseText }
        return LAACopy.WorkProject.saveFailed
    }
}
#endif
