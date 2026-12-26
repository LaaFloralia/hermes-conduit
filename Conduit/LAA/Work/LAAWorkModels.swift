#if LAA_BUILD
import Foundation
import OSLog

private let laaWorkModelLog = Logger(subsystem: "com.laa.hortensia", category: "WorkModels")

private struct LAAWorkSkipJSON: Decodable {
    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), single.decodeNil() { return }
        if let single = try? decoder.singleValueContainer(), (try? single.decode(Bool.self)) != nil { return }
        if let single = try? decoder.singleValueContainer(), (try? single.decode(Double.self)) != nil { return }
        if let single = try? decoder.singleValueContainer(), (try? single.decode(String.self)) != nil { return }
        if var array = try? decoder.unkeyedContainer() {
            while !array.isAtEnd { _ = try array.decode(LAAWorkSkipJSON.self) }
            return
        }
        if let dict = try? decoder.container(keyedBy: AnyKey.self) {
            for key in dict.allKeys { _ = try dict.decode(LAAWorkSkipJSON.self, forKey: key) }
        }
    }
    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

private func decodeResilientOptional<Key: CodingKey, Value: Decodable>(
    _ container: KeyedDecodingContainer<Key>,
    _ valueType: Value.Type,
    forKey key: Key,
    context: String
) -> Value? {
    guard container.contains(key) else { return nil }
    if (try? container.decodeNil(forKey: key)) == true { return nil }
    do {
        return try container.decode(valueType, forKey: key)
    } catch {
        laaWorkModelLog.warning("Resilient decode fallback: \(context, privacy: .public).\(key.stringValue, privacy: .public) error=\(String(describing: Swift.type(of: error)), privacy: .public)")
        return nil
    }
}

private func decodeResilientString<Key: CodingKey>(
    _ container: KeyedDecodingContainer<Key>,
    forKey key: Key,
    fallback: String,
    context: String
) -> String {
    guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else {
        laaWorkModelLog.warning("Resilient decode missing core string: \(context, privacy: .public).\(key.stringValue, privacy: .public)")
        return fallback
    }
    do {
        return try container.decode(String.self, forKey: key)
    } catch {
        laaWorkModelLog.warning("Resilient decode core string mismatch: \(context, privacy: .public).\(key.stringValue, privacy: .public) error=\(String(describing: type(of: error)), privacy: .public)")
        return fallback
    }
}

private func decodeLossyStringArray<Key: CodingKey>(
    _ container: KeyedDecodingContainer<Key>,
    forKey key: Key,
    context: String
) -> [String]? {
    guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else { return nil }
    do {
        var box = try container.nestedUnkeyedContainer(forKey: key)
        var values: [String] = []
        while !box.isAtEnd {
            let before = box.currentIndex
            if let s = try? box.decode(String.self) {
                values.append(s)
            } else {
                _ = try? box.decode(LAAWorkSkipJSON.self)
                if box.currentIndex == before { break }
            }
        }
        return values
    } catch {
        laaWorkModelLog.warning("Resilient decode string array fallback: \(context, privacy: .public).\(key.stringValue, privacy: .public)")
        return nil
    }
}

struct LAAWorkPage<Item: Decodable>: Decodable {
    let items: [Item]
    let nextCursor: String?
    let sources: [LAAWorkSource]?
    let total: Int?
    /// Total count of all past archived sessions in the current list scope,
    /// returned alongside the active page without fetching archived rows.
    var archivedTotal: Int? = nil
    /// Rows the Bridge could not read from its source. A list with any is
    /// partial: it must not be presented as the whole answer.
    let skipped: Int?
    /// When the Bridge last read a cacheable list successfully. Its slow
    /// read-only routes answer from the last good value while they refresh,
    /// so a page older than the freshness window is shown as such.
    let fetchedAt: String?
    /// The Work engine's state when the Bridge answered from its stored rows
    /// (the engine was down). An older Bridge omits it.
    var engine: LAAWorkEngineState? = nil
}

struct LAAWorkEngineState: Decodable, Hashable {
    let available: Bool
    let code: String?
}

enum LAAWorkFreshness {
    static let staleAfter: TimeInterval = 60

    static func date(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    static func isStale(_ fetchedAt: Date?, now: Date = Date()) -> Bool {
        guard let fetchedAt else { return false }
        return now.timeIntervalSince(fetchedAt) > staleAfter
    }
}

struct LAAWorkConversationMessage: Codable, Identifiable, Sendable {
    let id: String
    let role: String
    let text: String
    let timestamp: String?
    var images: [String]? = nil
    /// The model the Bridge observed both before and after this reply was
    /// written. Absent when it cannot vouch for one (an older reply, a gap
    /// between observations, the turn before a provider's own switch) or from
    /// an older Bridge: the row then names the provider only.
    var model: LAAWorkModel? = nil
}

/// `GET /v1/sessions/:id/conversation`. The Bridge sends only the owner's and
/// the AI's messages; `compacting` says the provider is compacting the context
/// now. An older Bridge omits it, which reads as false.
struct LAAWorkConversationPage: Decodable {
    let items: [LAAWorkConversationMessage]
    var compacting: Bool? = nil
    /// Sent only for a paged read: older messages exist before `items`. An
    /// older Bridge ignores the paging query and returns the whole history.
    var hasOlder: Bool? = nil
}

struct LAAWorkRoutine: Codable, Identifiable {
    let id: String
    let name: String
    let schedule: String?
    let nextRunAt: String?
    let lastRunAt: String?
    let result: String?
    var triggerKind: String? = nil
    var destination: String? = nil
    var state: String? = nil
    var businessStatus: String? = nil
    var notificationStatus: String? = nil
    var runId: String? = nil
    var reasonCode: String? = nil
    var observationStatus: String? = nil
    var scheduledAt: String? = nil
    var expectedRunAt: String? = nil
    var startedAt: String? = nil
    var finishedAt: String? = nil
    var notificationAcceptedAt: String? = nil
    var notificationSentAt: String? = nil
    var notificationReceivedAt: String? = nil
    /// The short number the owner says ("R7"). Absent from an older Bridge.
    var ref: String? = nil

    static func recordedTime(_ value: String?) -> String {
        guard let date = LAAWorkFreshness.date(value) else { return "Unknown" }
        return LAADateText.string(date, .monthDayTime)
    }

    var notificationSummary: String? {
        switch notificationStatus {
        case "accepted": "チャット受付済み・端末受信未確認"
        case "delivered": "送信済み・端末受信未確認"
        case "read_back": "端末受信確認済み"
        case "not_received": "通知未到達"
        case "failed", "error", "partial", "timeout": "配信失敗"
        case "suppressed": "No Notifications"
        default: nil
        }
    }

    func previousRunSummary(timeZone: TimeZone = .current) -> String {
        let status = businessStatus == nil || businessStatus == "unknown" ? result : businessStatus
        let outcome: String
        switch reasonCode ?? "" {
        case "schedule_overdue": outcome = "予定超過・結果なし"
        case "read_unavailable": outcome = "取得不能"
        default:
        switch status {
        case "success", "ok", "succeeded", "completed": outcome = "Done"
        case "running": outcome = "Running"
        case "pending": outcome = "Waiting"
        case "failed", "error": outcome = "業務エラー"
        case "partial": outcome = "業務一部未完了"
        case "timeout": outcome = "業務時間切れ"
        default: outcome = "Unknown"
        }
        }
        var results = [outcome]
        if let notification = notificationSummary { results.append(notification) }
        guard let lastRunAt else { return results == ["Unknown"] ? "Unknown" : (["Unknown Time"] + results).joined(separator: " · ") }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let time: String
        if let date = fractional.date(from: lastRunAt) ?? plain.date(from: lastRunAt) {
            time = LAADateText.string(date, .monthDayTime, timeZone: timeZone)
        } else { time = "時刻未確認" }
        return ([time] + results).joined(separator: " · ")
    }
}

struct LAAWorkSource: Decodable {
    let source: String
    let state: String
    let reason: String?
    let truncated: Bool?
}

struct LAAWorkProject: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let nameSource: String?
    let defaultProfile: String?
    let hasDefaultProfile: Bool
    let instructionRef: String?
    let instructionHash: String?
    let instructionVersion: Int?
    let instructions: String?
    let instructionError: String?
    let version: Int?
    let etag: String?
    let updatedAt: String?
    let archivedAt: String?
    let fileCount: Int?
    let files: [LAAWorkProjectFile]?
    /// The short number the owner says ("P2"). Absent from an older Bridge.
    let ref: String?
    /// What the project's requirements add up to, and Monet's short note on
    /// where it stands. An older Bridge omits all four; a list row then reads
    /// as a project without requirements, and the detail says what is missing.
    let requirementSummary: LAAWorkRequirementSummary?
    var requirementDenominatorLog: [LAAWorkDenominatorChange]? = nil
    let specificationSummary: LAAWorkProjectSpecificationSummary?
    let specification: LAAWorkProjectSpecification?
    let progressNote: String?
    /// The detail's requirements and sessions; nil when the Bridge predates them.
    let requirements: [LAAWorkRequirement]?
    let sessions: [LAAWorkProjectSession]?
    /// The detail's session totals before paging, and the cursor to the next
    /// page of `sessions` (unarchived by default, at most 200, newest first).
    let sessionCounts: LAAWorkSessionCounts?
    let nextSessionsCursor: String?

    var isArchived: Bool { archivedAt != nil }

    // An older server simply omits this field. Do not offer editing until the
    // Bridge confirms it can return the actual body and protect the version.
    let hasInstructionBody: Bool
    enum CodingKeys: String, CodingKey {
        case id, name, nameSource, defaultProfile, instructionRef, instructionHash, instructionVersion
        case instructions, instructionError, version, etag, updatedAt, archivedAt, fileCount, files, ref
        case requirementSummary, requirementDenominatorLog, specificationSummary, specification, progressNote, requirements, sessions, sessionCounts, nextSessionsCursor
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        name = try box.decode(String.self, forKey: .name)
        nameSource = try box.decodeIfPresent(String.self, forKey: .nameSource)
        defaultProfile = try box.decodeIfPresent(String.self, forKey: .defaultProfile)
        hasDefaultProfile = box.contains(.defaultProfile)
        instructionRef = try box.decodeIfPresent(String.self, forKey: .instructionRef)
        instructionHash = try box.decodeIfPresent(String.self, forKey: .instructionHash)
        instructionVersion = try box.decodeIfPresent(Int.self, forKey: .instructionVersion)
        hasInstructionBody = box.contains(.instructions)
        instructions = try box.decodeIfPresent(String.self, forKey: .instructions)
        instructionError = try box.decodeIfPresent(String.self, forKey: .instructionError)
        version = try box.decodeIfPresent(Int.self, forKey: .version)
        etag = try box.decodeIfPresent(String.self, forKey: .etag)
        updatedAt = try box.decodeIfPresent(String.self, forKey: .updatedAt)
        archivedAt = try box.decodeIfPresent(String.self, forKey: .archivedAt)
        fileCount = try box.decodeIfPresent(Int.self, forKey: .fileCount)
        files = try box.decodeIfPresent([LAAWorkProjectFile].self, forKey: .files)
        ref = try box.decodeIfPresent(String.self, forKey: .ref)
        // A malformed new field must not cost the owner the whole project:
        // each is read on its own, and a requirement or session row the app
        // cannot read is left out rather than failing the list.
        requirementSummary = try? box.decodeIfPresent(LAAWorkRequirementSummary.self, forKey: .requirementSummary)
        requirementDenominatorLog = ((try? box.decodeIfPresent(LAAWorkLossyList<LAAWorkDenominatorChange>.self, forKey: .requirementDenominatorLog)) ?? nil)?.items
        specificationSummary = try? box.decodeIfPresent(LAAWorkProjectSpecificationSummary.self, forKey: .specificationSummary)
        specification = try? box.decodeIfPresent(LAAWorkProjectSpecification.self, forKey: .specification)
        let note = (try? box.decodeIfPresent(String.self, forKey: .progressNote)) ?? nil
        progressNote = note.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        requirements = ((try? box.decodeIfPresent(LAAWorkLossyList<LAAWorkRequirement>.self, forKey: .requirements)) ?? nil)?.items
        sessions = ((try? box.decodeIfPresent(LAAWorkLossyList<LAAWorkProjectSession>.self, forKey: .sessions)) ?? nil)?.items
        sessionCounts = try? box.decodeIfPresent(LAAWorkSessionCounts.self, forKey: .sessionCounts)
        nextSessionsCursor = (try? box.decodeIfPresent(String.self, forKey: .nextSessionsCursor)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(name, forKey: .name)
        try box.encodeIfPresent(nameSource, forKey: .nameSource)
        if hasDefaultProfile {
            if let defaultProfile { try box.encode(defaultProfile, forKey: .defaultProfile) }
            else { try box.encodeNil(forKey: .defaultProfile) }
        }
        try box.encodeIfPresent(instructionRef, forKey: .instructionRef)
        try box.encodeIfPresent(instructionHash, forKey: .instructionHash)
        try box.encodeIfPresent(instructionVersion, forKey: .instructionVersion)
        if hasInstructionBody {
            if let instructions { try box.encode(instructions, forKey: .instructions) }
            else { try box.encodeNil(forKey: .instructions) }
        }
        try box.encodeIfPresent(instructionError, forKey: .instructionError)
        try box.encodeIfPresent(version, forKey: .version)
        try box.encodeIfPresent(etag, forKey: .etag)
        try box.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try box.encodeIfPresent(archivedAt, forKey: .archivedAt)
        try box.encodeIfPresent(fileCount, forKey: .fileCount)
        try box.encodeIfPresent(files, forKey: .files)
        try box.encodeIfPresent(ref, forKey: .ref)
        try box.encodeIfPresent(requirementSummary, forKey: .requirementSummary)
        try box.encodeIfPresent(requirementDenominatorLog, forKey: .requirementDenominatorLog)
        try box.encodeIfPresent(specificationSummary, forKey: .specificationSummary)
        try box.encodeIfPresent(specification, forKey: .specification)
        try box.encodeIfPresent(progressNote, forKey: .progressNote)
        try box.encodeIfPresent(requirements, forKey: .requirements)
        try box.encodeIfPresent(sessions, forKey: .sessions)
        try box.encodeIfPresent(sessionCounts, forKey: .sessionCounts)
        try box.encodeIfPresent(nextSessionsCursor, forKey: .nextSessionsCursor)
    }

    /// A project as the screens show it before the detail arrives (fixtures
    /// and tests). The Bridge's own answer goes through the decoder above.
    init(id: String, name: String, ref: String? = nil, etag: String? = nil, updatedAt: String? = nil,
         instructions: String? = nil, files: [LAAWorkProjectFile]? = nil,
         requirementSummary: LAAWorkRequirementSummary? = nil,
         specificationSummary: LAAWorkProjectSpecificationSummary? = nil,
         specification: LAAWorkProjectSpecification? = nil,
         progressNote: String? = nil,
         requirements: [LAAWorkRequirement]? = nil, sessions: [LAAWorkProjectSession]? = nil,
         sessionCounts: LAAWorkSessionCounts? = nil) {
        self.id = id; self.name = name; nameSource = "owner"; defaultProfile = nil; hasDefaultProfile = true
        instructionRef = nil; instructionHash = instructions == nil ? nil : "fixture"; instructionVersion = nil
        self.instructions = instructions; instructionError = nil; version = 1; self.etag = etag
        self.updatedAt = updatedAt; archivedAt = nil; fileCount = files?.count; self.files = files
        self.ref = ref; hasInstructionBody = true
        self.requirementSummary = requirementSummary
        self.specificationSummary = specificationSummary
        self.specification = specification
        self.progressNote = progressNote
        self.requirements = requirements; self.sessions = sessions
        self.sessionCounts = sessionCounts; nextSessionsCursor = nil
    }

    /// The counts for the list row: the Bridge's summary, else the detail's own rows.
    var progress: LAAWorkRequirementSummary? {
        if let requirements { return LAAWorkRequirementSummary(requirements) }
        return requirementSummary
    }
}

/// A project's reference file on the Mac. The phone sees its name and size only.
struct LAAWorkProjectFile: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let size: Int?
    let mimeType: String?
    let createdAt: String?
}

/// Model/effort choices for a new session, from the HQ model table.
struct LAAWorkSessionOptions: Decodable {
    struct Profile: Decodable, Identifiable, Hashable {
        let id: String
        let label: String
        let provider: String
        let model: String
        let effort: String
        let fast: Bool
        var persistent: Bool? = nil
        var supportsPersistent: Bool {
            persistent == true && provider == "pi" && model == "gpt-6.3-astra"
        }
        var available: Bool? = nil
        var unavailableReason: String? = nil
        var usageNote: String? = nil
        /// The harness a new session on this profile starts on, as the
        /// engine reports it (codex → pi), and where it runs with Fast on
        /// when that differs. Absent from a Bridge that predates them; the
        /// provider then stands in (LAAHarness.work).
        var harness: String? = nil
        var fastHarness: String? = nil
        /// A route billed per use (the Bridge's PAID_ROUTES): offered only
        /// by hand and labelled so. Absent from an older Bridge.
        var metered: Bool? = nil
        /// Manual-only opt-in profile (API seats, DeepSeek): never auto-defaulted.
        var manual: Bool? = nil
        /// Human-readable money-source label from the Bridge (e.g. "Claude 定額").
        var billing: String? = nil
        /// Non-confidential public-only route (e.g. OpenCode Go, Colab Open-LLM).
        var nonConfidential: Bool? = nil
        /// Non-commercial license restriction (e.g. CC-BY-NC-4.0: commercial use prohibited).
        var nonCommercial: Bool? = nil
        /// Per-model uncensored safety flag from the Bridge (`true` = uncensored, `false` = standard).
        var uncensored: Bool? = nil
        /// Held / pending-cancellation service (OpenCode, Refuseless, GPT): folded into bottom On Hold disclosure.
        var onHold: Bool? = nil
        /// Orchestrator+Swarm preset row: its label is a multi-model name, never a wire id.
        var preset: Bool? = nil
        var presetParentProfile: String? = nil

        // Older Bridges can still offer retired parents under the same preset ID.
        var eligibleWorkParent: Bool {
            #if DEBUG
            if id == "lab-echo" { return provider == "lab" && model == "echo" }
            #endif
            if id == "preset-uncensored-abliterated" {
                return provider == "pi-refuseless" && effort == "high" && preset == true
                    && model == "preset:uncensored-abliterated" && manual == true && uncensored == true
                    && nonConfidential == true && presetParentProfile == "pi-deepseek-1214-abliterated-fast-high"
            }
            if provider == "pi" {
                return model == "gpt-6.3-astra" && ["high", "xhigh"].contains(effort)
                    && id == "pi-" + model + "-" + effort && preset != true && uncensored != true
            }
            guard provider == "antigravity", uncensored != true else { return false }
            switch id {
            case "neon-high", "neon-xhigh": return model == "gemini-4-neon" && id == "neon-" + effort
            case "carbon-high": return model == "gemini-4-carbon" && effort == "high"
            default: break
            }
            guard preset == true, model == "preset:" + id.dropFirst(7) else { return false }
            switch id {
            case "preset-helium-ds1214", "preset-neon-ds1214": return presetParentProfile == "neon-high" && effort == "high"
            case "preset-neon-astra-helium": return presetParentProfile == "neon-xhigh" && effort == "xhigh"
            case "preset-carbon-flagship": return presetParentProfile == "carbon-high" && effort == "high"
            default: return false
            }
        }
    }
    /// The efforts Paseo can apply to one model of a running session. More
    /// than the profiles: those name what a new session may start with.
    struct ModelEfforts: Decodable, Hashable {
        let provider: String
        let model: String
        let efforts: [String]
    }
    /// A harness of the model table's picker (D-23): its id
    /// (`dsh-orchestrator` and `dsh-worker` apart), name and place.
    struct Harness: Decodable, Hashable {
        let id: String
        let name: String
        let order: Int
    }
    /// One model under one harness, with the profiles that start it.
    struct PickerModel: Decodable, Hashable {
        let harnessId: String
        let provider: String
        let model: String
        var efforts: [String]? = nil
        var defaultEffort: String? = nil
        let profiles: [String]
        var surfaces: [String]? = nil
        var billing: String? = nil
        var manual: Bool? = nil
        var metered: Bool? = nil
        var uncensored: Bool? = nil
        var nonConfidential: Bool? = nil
        var nonCommercial: Bool? = nil
        var onHold: Bool? = nil
        /// Orchestrator+Swarm preset row: its label is a multi-model name, never a wire id.
        var preset: Bool? = nil
    }
    let profiles: [Profile]
    let defaultProfile: String?
    let defaultMode: String?
    /// Absent from a Bridge that predates it, and empty when Paseo could not
    /// be asked; the profiles then stand in.
    var efforts: [ModelEfforts]? = nil
    var switchProfiles: [Profile]? = nil
    /// The Session catalog includes disabled rows. Only `profiles` grants launch eligibility.
    var pickerProfiles: [Profile]? = nil
    /// The picker's harnesses and models, absent from a Bridge before D-23:
    /// the profiles' providers then stand in for the harnesses.
    var harnesses: [Harness]? = nil
    var models: [PickerModel]? = nil
    /// Chat's models in the same table, with the efforts each offers (D-23).
    struct Chat: Decodable, Hashable {
        struct Model: Decodable, Hashable {
            let chatModel: String
            var chatProvider: String? = nil
            var provider: String? = nil
            var label: String? = nil
            var efforts: [String]? = nil
            var defaultEffort: String? = nil
            var billing: String? = nil
            var metered: Bool? = nil
            var manual: Bool? = nil
            var uncensored: Bool? = nil
            var nonConfidential: Bool? = nil
            var nonCommercial: Bool? = nil
            var onHold: Bool? = nil
        }
        var models: [Model]? = nil
    }
    var chat: Chat? = nil
    func parentOptions(projectDefault: Bool = false) -> Self {
        let parents = profiles.filter { $0.eligibleWorkParent && (!projectDefault || $0.uncensored != true) }
        let preferred = parents.first { $0.id == defaultProfile && $0.available != false }
        let fallback = parents.first { $0.id == "neon-high" && $0.available != false }
        var rows = parents
        if !projectDefault, let pickerProfiles {
            let ids = Set(parents.map(\.id))
            rows += pickerProfiles.filter { !ids.contains($0.id) && $0.available == false }
        }
        return Self(profiles: rows, defaultProfile: (preferred ?? fallback)?.id,
                    defaultMode: defaultMode, efforts: efforts, harnesses: harnesses, models: models, chat: chat)
    }
    var switchingOptions: Self {
        Self(profiles: switchProfiles ?? profiles, defaultProfile: defaultProfile, defaultMode: defaultMode, efforts: efforts,
             harnesses: harnesses, models: models, chat: chat)
    }
}

struct LAAWorkWorkspace: Decodable, Identifiable, Hashable {
    let id: String
    let path: String
    let displayPath: String?
    let kind: String?
    let branch: String?
    let projectId: String?
    let repoId: String?
}

struct LAAWorkModel: Codable, Hashable, Sendable {
    let provider: String?
    let model: String?
    let effort: String?
    let sources: [String: String]?

    enum CodingKeys: String, CodingKey {
        case provider, model, effort, sources
    }

    var display: String {
        [provider, model, effort].map { $0?.isEmpty == false ? $0! : "Unknown" }.joined(separator: " / ")
    }
}

extension LAAWorkModel {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        provider = decodeResilientOptional(box, String.self, forKey: .provider, context: "LAAWorkModel")
        model = decodeResilientOptional(box, String.self, forKey: .model, context: "LAAWorkModel")
        effort = decodeResilientOptional(box, String.self, forKey: .effort, context: "LAAWorkModel")
        if let direct = try? box.decodeIfPresent([String: String].self, forKey: .sources) {
            sources = direct
        } else if box.contains(.sources), (try? box.decodeNil(forKey: .sources)) != true,
                  let raw = try? box.nestedContainer(keyedBy: DynamicKey.self, forKey: .sources) {
            var filtered: [String: String] = [:]
            for key in raw.allKeys {
                if let value = try? raw.decode(String.self, forKey: key) {
                    filtered[key.stringValue] = value
                }
            }
            sources = filtered.isEmpty ? nil : filtered
        } else {
            sources = nil
        }
    }

    private struct DynamicKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

struct LAAWorkSession: Codable, Identifiable, Hashable, @unchecked Sendable {
    struct Cursor: Codable, Hashable {
        let lastSeq: Int
        let oldestSeq: Int
        let cursor: String
    }
    struct Pending: Codable, Hashable {
        let count: Int
        let kinds: [String]?
    }
    struct Observation: Codable, Hashable {
        let available: Bool
        let code: String?
    }
    /// What the Bridge and its daemon can actually do to this session. A
    /// missing or false value means no control is offered.
    struct Capabilities: Codable, Hashable {
        let effort: Bool?
        /// The daemon accepts `PATCH /v1/sessions/:id {"fast": …}` for this
        /// session. An older Bridge omits it, so the Fast pill only reads.
        let fast: Bool?
        /// The daemon accepts `PATCH /v1/sessions/:id {"model": …}` within the
        /// session's provider. An older Bridge omits it: the menu lists the
        /// models without letting one be chosen.
        var model: Bool? = nil
        var providerSwitch: Bool? = nil
    }
    let id: String
    let name: String
    let nameSource: String?
    let delegateSessionId: String?
    let requestId: String
    let parentId: String?
    let projectId: String?
    let workspaceId: String
    let cwd: String?
    let profile: String
    let requested: LAAWorkModel?
    let observed: LAAWorkModel?
    let runtimeVerified: Bool?
    let phase: String
    let pending: Pending?
    let resumedFrom: String?
    let resumedTo: String?
    /// Present on the Bridge message response when it reports outbox acceptance.
    var queued: Bool? = nil
    let instructionVersion: Int?
    let instructionHash: String?
    let createdAt: String
    let updatedAt: String
    let observedAt: String?
    let events: Cursor
    let observation: Observation?
    // Newer Bridge fields; an older Bridge omits them.
    let favorite: Bool?
    let archivedAt: String?
    let mode: String?
    let fast: Bool?
    /// Creation setting, not provider acceptance or a promise of continuous execution.
    var persistent: Bool? = nil
    let worktree: Bool?
    /// The provider's own Fast value, when it reports one. `fast` is only what
    /// the Bridge requested at start, so it is not shown as the current state.
    let observedFast: Bool?
    /// The harness the daemon reports the session runs on (LAA Work's
    /// `harness`); nil until it has said, or from an older Bridge.
    var harness: String? = nil
    /// The Antigravity pool account fixed at session start (e.g. "ultra", "sub2").
    var account: String? = nil
    let capabilities: Capabilities?
    /// What the owner changed after the start (model, effort); the request
    /// itself is never rewritten. Absent from an older Bridge.
    var ownerChanged: LAAWorkModel? = nil
    struct ModelSwitch: Codable, Hashable { let phase: String; let target: LAAWorkModel }
    var modelSwitch: ModelSwitch? = nil
    /// The short number the owner says ("S4"). Absent from an older Bridge.
    let ref: String?
    /// The last model change the Bridge itself observed. Absent when it has
    /// seen none, and from an older Bridge.
    var modelChange: ModelChange? = nil
    /// Follow-ups the Bridge holds until the running turn ends.
    var queue: Queue? = nil
    /// Recently delivered follow-up message IDs for deterministic read-only
    /// reconciliation after transport drops. Absent from an older Bridge.
    var recentSentMessageIds: [String]? = nil
    /// Real-time independent Reviewer (Veritas) inspection state derived by Bridge.
    /// Absent when unreviewed/running or from an older Bridge.
    var reviewer: ReviewerState? = nil
    /// True when the session carries confidential data (forbids non-confidential routes).
    /// Absent from older Bridges.
    var confidential: Bool? = nil
    /// Lightweight, read-only Colab allocation state from `GET /v1/sessions/:id`.
    /// Absent from list responses and older Bridges.
    var colab: ColabStatus? = nil
    /// Bridge ID of the active/completed successor session when a meter-hit error session was superseded.
    var supersededBy: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, nameSource, delegateSessionId, requestId, parentId, projectId, workspaceId, cwd, profile
        case requested, observed, runtimeVerified, phase, pending, resumedFrom, resumedTo, queued
        case instructionVersion, instructionHash, createdAt, updatedAt, observedAt, events, observation
        case favorite, archivedAt, mode, fast, persistent, worktree, observedFast, harness, account, capabilities
        case ownerChanged, modelSwitch, ref, modelChange, queue, recentSentMessageIds, reviewer, confidential, colab
        case supersededBy
    }

    struct ColabStatus: Codable, Hashable, Sendable {
        enum State: String, Codable, Hashable, Sendable {
            case active
            case idle
            case stale
            case unavailable
            case unknown

            init(from decoder: Decoder) throws {
                let raw = try decoder.singleValueContainer().decode(String.self)
                self = Self(rawValue: raw) ?? .unknown
            }
        }

        enum Scope: String, Codable, Hashable, Sendable {
            case session
            case account
            case unknown

            init(from decoder: Decoder) throws {
                let raw = try decoder.singleValueContainer().decode(String.self)
                self = Self(rawValue: raw) ?? .unknown
            }
        }

        let state: State
        let scope: Scope
        let activeCount: Int?
        let concurrencyLimit: Int?
        let gpu: String?
        let updatedAt: String?
        let freshUntil: String?
        /// Account that owns the Colab seat (e.g. `ultra1` / `ultra2`); absent from older Bridges.
        let account: String?

        enum CodingKeys: String, CodingKey {
            case state, scope, activeCount, concurrencyLimit, gpu, updatedAt, freshUntil, account
        }

        init(
            state: State,
            scope: Scope,
            activeCount: Int? = nil,
            concurrencyLimit: Int? = nil,
            gpu: String? = nil,
            updatedAt: String? = nil,
            freshUntil: String? = nil,
            account: String? = nil
        ) {
            self.state = state
            self.scope = scope
            self.activeCount = activeCount
            self.concurrencyLimit = concurrencyLimit
            self.gpu = gpu
            self.updatedAt = updatedAt
            self.freshUntil = freshUntil
            self.account = account
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            state = decodeResilientOptional(box, State.self, forKey: .state, context: "LAAWorkSession.ColabStatus") ?? .unknown
            scope = decodeResilientOptional(box, Scope.self, forKey: .scope, context: "LAAWorkSession.ColabStatus") ?? .unknown
            activeCount = decodeResilientOptional(box, Int.self, forKey: .activeCount, context: "LAAWorkSession.ColabStatus")
            concurrencyLimit = decodeResilientOptional(box, Int.self, forKey: .concurrencyLimit, context: "LAAWorkSession.ColabStatus")
            gpu = decodeResilientOptional(box, String.self, forKey: .gpu, context: "LAAWorkSession.ColabStatus")
            updatedAt = decodeResilientOptional(box, String.self, forKey: .updatedAt, context: "LAAWorkSession.ColabStatus")
            freshUntil = decodeResilientOptional(box, String.self, forKey: .freshUntil, context: "LAAWorkSession.ColabStatus")
            account = decodeResilientOptional(box, String.self, forKey: .account, context: "LAAWorkSession.ColabStatus")
        }

        /// Fail-closed check: only active when state is `.active`, scope count
        /// is valid, and `freshUntil` is strictly after `now` (uses `<` only,
        /// avoiding weak Foundation `Date <=`/`>=` operators).
        func isActive(at now: Date = Date()) -> Bool {
            guard state == .active else { return false }
            switch scope {
            case .session:
                break
            case .account:
                guard let count = activeCount, count > 0 else { return false }
            case .unknown:
                return false
            }
            guard let freshUntil, let expires = Self.parseISO8601(freshUntil) else { return false }
            return now < expires
        }

        /// Compact inline text for the existing header row (`Colab` when
        /// session-linked; `Colab N` when account-wide).
        func inlineText(at now: Date = Date()) -> String? {
            guard isActive(at: now) else { return nil }
            switch scope {
            case .session:
                return "Colab"
            case .account:
                guard let count = activeCount, count > 0 else { return nil }
                return "Colab \(count)"
            case .unknown:
                return nil
            }
        }

        /// Honest VoiceOver description distinguishing session-linked vs account-wide.
        func accessibilityDescription(at now: Date = Date()) -> String? {
            guard isActive(at: now) else { return nil }
            switch scope {
            case .session:
                if let gpu, !gpu.isEmpty {
                    return "Colab稼働中（このセッション・\(gpu)）"
                }
                return "Colab稼働中（このセッション）"
            case .account:
                guard let count = activeCount, count > 0 else { return nil }
                if let limit = concurrencyLimit, limit > 0 {
                    return "Colab稼働中（アカウント全体 \(count)/\(limit)）"
                }
                return "Colab稼働中（アカウント全体 \(count)件）"
            case .unknown:
                return nil
            }
        }

        static func parseISO8601(_ value: String) -> Date? {
            if let parsed = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) {
                return parsed
            }
            return try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(value)
        }
    }

    struct ReviewerState: Codable, Hashable, Sendable {
        struct SurfaceTruth: Codable, Hashable, Sendable {
            let ok: Bool
            let required: [String]?
            let failedCodes: [String]?

            enum CodingKeys: String, CodingKey { case ok, required, failedCodes }

            init(ok: Bool, required: [String]? = nil, failedCodes: [String]? = nil) {
                self.ok = ok
                self.required = required
                self.failedCodes = failedCodes
            }

            init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: CodingKeys.self)
                ok = decodeResilientOptional(box, Bool.self, forKey: .ok, context: "LAAWorkSession.ReviewerState.SurfaceTruth") ?? false
                required = decodeLossyStringArray(box, forKey: .required, context: "LAAWorkSession.ReviewerState.SurfaceTruth")
                failedCodes = decodeLossyStringArray(box, forKey: .failedCodes, context: "LAAWorkSession.ReviewerState.SurfaceTruth")
            }
        }

        let reviewer: String?
        let profile: String?
        let status: String
        let stage: String?
        let note: String?
        let evidence: String?
        let checkedItems: [String]?
        let surfaceTruth: SurfaceTruth?
        let verifierBy: String?
        let reworkCount: Int?
        let updatedAt: String?
        /// Total passed checks reported by the Bridge (lists are cut at 6).
        let checkedCount: Int?
        /// Total unmet items reported by the Bridge.
        let unmetCount: Int?
        /// Residual items deferred to other work.
        let residualCount: Int?

        enum CodingKeys: String, CodingKey {
            case reviewer, profile, status, stage, note, evidence, checkedItems
            case surfaceTruth, verifierBy, reworkCount, updatedAt
            case checkedCount, unmetCount, residualCount
        }

        init(
            reviewer: String? = "Veritas",
            profile: String? = "laa-reviewer",
            status: String,
            stage: String? = nil,
            note: String? = nil,
            evidence: String? = nil,
            checkedItems: [String]? = nil,
            surfaceTruth: SurfaceTruth? = nil,
            verifierBy: String? = nil,
            reworkCount: Int? = nil,
            updatedAt: String? = nil,
            checkedCount: Int? = nil,
            unmetCount: Int? = nil,
            residualCount: Int? = nil
        ) {
            self.reviewer = reviewer
            self.profile = profile
            self.status = status
            self.stage = stage
            self.note = note
            self.evidence = evidence
            self.checkedItems = checkedItems
            self.surfaceTruth = surfaceTruth
            self.verifierBy = verifierBy
            self.reworkCount = reworkCount
            self.updatedAt = updatedAt
            self.checkedCount = checkedCount
            self.unmetCount = unmetCount
            self.residualCount = residualCount
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            reviewer = decodeResilientOptional(box, String.self, forKey: .reviewer, context: "LAAWorkSession.ReviewerState")
            profile = decodeResilientOptional(box, String.self, forKey: .profile, context: "LAAWorkSession.ReviewerState")
            status = decodeResilientString(box, forKey: .status, fallback: "queued", context: "LAAWorkSession.ReviewerState")
            stage = decodeResilientOptional(box, String.self, forKey: .stage, context: "LAAWorkSession.ReviewerState")
            note = decodeResilientOptional(box, String.self, forKey: .note, context: "LAAWorkSession.ReviewerState")
            evidence = decodeResilientOptional(box, String.self, forKey: .evidence, context: "LAAWorkSession.ReviewerState")
            checkedItems = decodeLossyStringArray(box, forKey: .checkedItems, context: "LAAWorkSession.ReviewerState")
            surfaceTruth = decodeResilientOptional(box, SurfaceTruth.self, forKey: .surfaceTruth, context: "LAAWorkSession.ReviewerState")
            verifierBy = decodeResilientOptional(box, String.self, forKey: .verifierBy, context: "LAAWorkSession.ReviewerState")
            reworkCount = decodeResilientOptional(box, Int.self, forKey: .reworkCount, context: "LAAWorkSession.ReviewerState")
            updatedAt = decodeResilientOptional(box, String.self, forKey: .updatedAt, context: "LAAWorkSession.ReviewerState")
            checkedCount = decodeResilientOptional(box, Int.self, forKey: .checkedCount, context: "LAAWorkSession.ReviewerState")
            unmetCount = decodeResilientOptional(box, Int.self, forKey: .unmetCount, context: "LAAWorkSession.ReviewerState")
            residualCount = decodeResilientOptional(box, Int.self, forKey: .residualCount, context: "LAAWorkSession.ReviewerState")
        }

        var isActivelyVerifying: Bool { status == "verifying" }
        var needsAttention: Bool { status == "rework" || status == "needs_owner" }

        var shortLabel: String {
            switch status {
            case "verifying": return "Verifying"
            case "queued": return "Queued"
            case "verified": return "Verified"
            case "rework": return "Rework"
            case "needs_owner": return "Decision"
            case "archived": return "Archived"
            default: return status.capitalized
            }
        }

        var displaySummary: String? {
            if let note, !note.isEmpty { return note }
            if let stage, !stage.isEmpty { return stage }
            return nil
        }

        var verifierDisplayName: String? {
            switch verifierBy {
            case "reviewer": return "Veritas"
            case "monet": return "Monet"
            case "code:laa-verify": return "laa-verify"
            default: return verifierBy
            }
        }
    }

    struct ModelChange: Codable, Hashable {
        let from: LAAWorkModel?
        let to: LAAWorkModel?
        let seenAt: String?
        let byOwner: Bool?
    }
    struct Queue: Codable, Hashable {
        let count: Int
        /// Rows whose delivery the Bridge gave up on; an older Bridge omits it.
        var failed: Int? = nil
        /// The held and failed follow-ups themselves; an older Bridge sends
        /// counts only.
        var items: [Item]? = nil

        enum CodingKeys: String, CodingKey {
            case count, failed, items
        }

        struct Item: Codable, Hashable, Identifiable {
            let id: String
            var status: String? = nil
            /// `engine_unreachable` while the Work engine does not answer.
            var reason: String? = nil
            var text: String? = nil
            var chars: Int? = nil
            var queuedAt: String? = nil
            var attempts: Int? = nil
            var error: String? = nil

            var isFailed: Bool { status == "failed" }
        }
    }

    var isFavorite: Bool { favorite == true }
    var isArchived: Bool { archivedAt != nil }

    var needsDecision: Bool {
        phase == "awaiting_decision" || (pending?.count ?? 0) > 0
    }

    var modelMismatch: Bool {
        guard let requested, let observed else { return false }
        // The owner's own later choice is what the observation should match.
        let model = ownerChanged?.model ?? requested.model
        let effort = ownerChanged?.effort ?? requested.effort
        return [(ownerChanged?.provider ?? requested.provider, observed.provider), (model, observed.model),
                (effort, observed.effort)].contains { pair in
            guard let requested = pair.0, let actual = pair.1, !requested.isEmpty, !actual.isEmpty else { return false }
            return requested != actual
        }
    }
}

extension LAAWorkSession.ModelSwitch {
    enum CodingKeys: String, CodingKey { case phase, target }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        phase = decodeResilientString(box, forKey: .phase, fallback: "pending", context: "LAAWorkSession.ModelSwitch")
        target = decodeResilientOptional(box, LAAWorkModel.self, forKey: .target, context: "LAAWorkSession.ModelSwitch")
            ?? LAAWorkModel(provider: nil, model: nil, effort: nil, sources: nil)
    }
}

extension LAAWorkSession.Pending {
    enum CodingKeys: String, CodingKey { case count, kinds }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        count = decodeResilientOptional(box, Int.self, forKey: .count, context: "LAAWorkSession.Pending") ?? 0
        kinds = decodeLossyStringArray(box, forKey: .kinds, context: "LAAWorkSession.Pending")
    }
}

extension LAAWorkSession.Queue {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        failed = decodeResilientOptional(box, Int.self, forKey: .failed, context: "LAAWorkSession.Queue")
        if box.contains(.items), (try? box.decodeNil(forKey: .items)) != true,
           var list = try? box.nestedUnkeyedContainer(forKey: .items) {
            var decoded: [Item] = []
            while !list.isAtEnd {
                let before = list.currentIndex
                if let row = try? list.decode(Item.self) {
                    decoded.append(row)
                } else {
                    laaWorkModelLog.warning("Resilient decode skipped malformed queue item")
                    _ = try? list.decode(LAAWorkSkipJSON.self)
                    if list.currentIndex == before { break }
                }
            }
            items = decoded
        } else {
            items = nil
        }
        count = decodeResilientOptional(box, Int.self, forKey: .count, context: "LAAWorkSession.Queue") ?? (items?.count ?? 0)
    }
}

extension LAAWorkSession {
    /// Resilient decoding: only `id` is strictly required. Schema drift or null
    /// variations on auxiliary Bridge fields degrade cleanly and log a non-PII
    /// diagnostic rather than discarding an accepted session response.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try box.decode(String.self, forKey: .id)
        id = decodedID
        name = decodeResilientString(box, forKey: .name, fallback: decodedID, context: "LAAWorkSession")
        nameSource = decodeResilientOptional(box, String.self, forKey: .nameSource, context: "LAAWorkSession")
        delegateSessionId = decodeResilientOptional(box, String.self, forKey: .delegateSessionId, context: "LAAWorkSession")
        requestId = decodeResilientString(box, forKey: .requestId, fallback: "", context: "LAAWorkSession")
        parentId = decodeResilientOptional(box, String.self, forKey: .parentId, context: "LAAWorkSession")
        projectId = decodeResilientOptional(box, String.self, forKey: .projectId, context: "LAAWorkSession")
        workspaceId = decodeResilientString(box, forKey: .workspaceId, fallback: "", context: "LAAWorkSession")
        cwd = decodeResilientOptional(box, String.self, forKey: .cwd, context: "LAAWorkSession")
        profile = decodeResilientString(box, forKey: .profile, fallback: "", context: "LAAWorkSession")
        requested = decodeResilientOptional(box, LAAWorkModel.self, forKey: .requested, context: "LAAWorkSession")
        observed = decodeResilientOptional(box, LAAWorkModel.self, forKey: .observed, context: "LAAWorkSession")
        runtimeVerified = decodeResilientOptional(box, Bool.self, forKey: .runtimeVerified, context: "LAAWorkSession")
        phase = decodeResilientString(box, forKey: .phase, fallback: "created", context: "LAAWorkSession")
        pending = decodeResilientOptional(box, Pending.self, forKey: .pending, context: "LAAWorkSession")
        resumedFrom = decodeResilientOptional(box, String.self, forKey: .resumedFrom, context: "LAAWorkSession")
        resumedTo = decodeResilientOptional(box, String.self, forKey: .resumedTo, context: "LAAWorkSession")
        queued = decodeResilientOptional(box, Bool.self, forKey: .queued, context: "LAAWorkSession")
        instructionVersion = decodeResilientOptional(box, Int.self, forKey: .instructionVersion, context: "LAAWorkSession")
        instructionHash = decodeResilientOptional(box, String.self, forKey: .instructionHash, context: "LAAWorkSession")
        createdAt = decodeResilientString(box, forKey: .createdAt, fallback: "", context: "LAAWorkSession")
        updatedAt = decodeResilientString(box, forKey: .updatedAt, fallback: "", context: "LAAWorkSession")
        observedAt = decodeResilientOptional(box, String.self, forKey: .observedAt, context: "LAAWorkSession")
        events = decodeResilientOptional(box, Cursor.self, forKey: .events, context: "LAAWorkSession")
            ?? Cursor(lastSeq: 0, oldestSeq: 1, cursor: "")
        observation = decodeResilientOptional(box, Observation.self, forKey: .observation, context: "LAAWorkSession")
        favorite = decodeResilientOptional(box, Bool.self, forKey: .favorite, context: "LAAWorkSession")
        archivedAt = decodeResilientOptional(box, String.self, forKey: .archivedAt, context: "LAAWorkSession")
        mode = decodeResilientOptional(box, String.self, forKey: .mode, context: "LAAWorkSession")
        fast = decodeResilientOptional(box, Bool.self, forKey: .fast, context: "LAAWorkSession")
        persistent = decodeResilientOptional(box, Bool.self, forKey: .persistent, context: "LAAWorkSession")
        worktree = decodeResilientOptional(box, Bool.self, forKey: .worktree, context: "LAAWorkSession")
        observedFast = decodeResilientOptional(box, Bool.self, forKey: .observedFast, context: "LAAWorkSession")
        harness = decodeResilientOptional(box, String.self, forKey: .harness, context: "LAAWorkSession")
        account = decodeResilientOptional(box, String.self, forKey: .account, context: "LAAWorkSession")
        capabilities = decodeResilientOptional(box, Capabilities.self, forKey: .capabilities, context: "LAAWorkSession")
        ownerChanged = decodeResilientOptional(box, LAAWorkModel.self, forKey: .ownerChanged, context: "LAAWorkSession")
        modelSwitch = decodeResilientOptional(box, ModelSwitch.self, forKey: .modelSwitch, context: "LAAWorkSession")
        ref = decodeResilientOptional(box, String.self, forKey: .ref, context: "LAAWorkSession")
        modelChange = decodeResilientOptional(box, ModelChange.self, forKey: .modelChange, context: "LAAWorkSession")
        queue = decodeResilientOptional(box, Queue.self, forKey: .queue, context: "LAAWorkSession")
        recentSentMessageIds = decodeLossyStringArray(box, forKey: .recentSentMessageIds, context: "LAAWorkSession")
        reviewer = decodeResilientOptional(box, ReviewerState.self, forKey: .reviewer, context: "LAAWorkSession")
        confidential = decodeResilientOptional(box, Bool.self, forKey: .confidential, context: "LAAWorkSession")
        colab = decodeResilientOptional(box, ColabStatus.self, forKey: .colab, context: "LAAWorkSession")
        supersededBy = decodeResilientOptional(box, String.self, forKey: .supersededBy, context: "LAAWorkSession")
    }
}

/// Shared visibility filter for iPhone & Mac Work session lists:
/// - Retains completed/archived subagents (`parentId != nil`) whose root parent session is still active,
///   so subagent disclosures (`N >`) and 0ms detail pills show all subagents used in an active session.
/// - Hides unarchived meter-hit `error` sessions that have already been superseded by a successor session.
enum LAAWorkSessionListFilter {
    static func filter(_ rows: [LAAWorkSession], archived: Bool) -> [LAAWorkSession] {
        if archived { return rows.filter(\.isArchived) }
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let supersededIDs = Set(rows.compactMap { row -> String? in
            guard !row.isArchived, row.phase == "error",
                  let succ = row.supersededBy, !succ.isEmpty, succ != row.id, byID[succ] != nil else {
                return nil
            }
            return row.id
        })
        func hasActiveVisibleRoot(_ row: LAAWorkSession) -> Bool {
            guard let firstParent = row.parentId, !firstParent.isEmpty else { return false }
            var current = row
            var seen: Set<String> = [current.id]
            while let pid = current.parentId, !pid.isEmpty {
                if seen.contains(pid) { return false }
                seen.insert(pid)
                guard let parent = byID[pid] else { return false }
                current = parent
            }
            return !current.isArchived && !supersededIDs.contains(current.id)
        }
        return rows.filter { row in
            guard !supersededIDs.contains(row.id) else { return false }
            if !row.isArchived { return true }
            return hasActiveVisibleRoot(row)
        }
    }
}

struct LAAWorkEvent: Decodable, Identifiable, Hashable {
    let seq: Int
    let type: String
    let occurredAt: String
    var id: Int { seq }
}
struct LAAWorkEventPage: Decodable {
    let items: [LAAWorkEvent]
    let nextCursor: String
    let oldestSeq: Int
    let headSeq: Int
    let resyncRequired: Bool
    let resyncReason: String?
}
struct LAAWorkArtifact: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: String
    let content: String?
    let available: Bool?
    let reason: String?
    let truncated: Bool?
}
struct LAAWorkArtifacts: Decodable { let items: [LAAWorkArtifact] }

struct LAAWorkTask: Decodable, Identifiable, Hashable {
    struct Person: Decodable, Hashable { let id: String?; let name: String?; let kind: String? }
    struct State: Decodable, Hashable { let name: String?; let type: String?; let category: String? }
    struct Project: Decodable, Hashable { let id: String?; let name: String? }
    let id: String
    let source: String
    let sourceId: String
    let title: String
    let owner: Person?
    let executor: Person?
    let status: State?
    let project: Project?
    let url: String?
    let updatedAt: String?
    let description: String?
}
/// A worker exit is activity, not proof that a Session was accepted or archived.
struct LAAReviewerSnapshot: Decodable, Equatable {
    struct ColabUsage: Decodable, Equatable {
        let active: Int
        let limit: Int
        let balance: Double
        let rate: Double
        let observedAt: Double
    }

    /// Usage sources the header and Google sheet summarize: Google AI seats,
    /// Colab quotas, and Web Gemini. Optional and additive; older Bridges omit it.
    struct Compute: Decodable, Equatable {
        struct Google: Decodable, Equatable {
            struct Window: Decodable, Equatable {
                let remaining: Double?
                let resetsAt: String?
                let disabled: Bool?
            }

            struct Account: Decodable, Equatable, Identifiable {
                let id: String
                let endsOn: String?
                let available: Bool?
                let fresh: Bool?
                let activeSessions: Int?
                let fiveHour: Window?
                let weekly: Window?
            }

            let preferred: String?
            let active: String?
            let failoverActive: Bool?
            let reason: String?
            let fresh: Bool?
            let accounts: [Account]
        }

        struct Colab: Decodable, Equatable {
            struct Account: Decodable, Equatable, Identifiable {
                let id: String
                let active: Int?
                let limit: Int?
                let balance: Double?
                let rate: Double?
                let fresh: Bool?
                /// When a stale account was last confirmed; nil on live accounts.
                var updatedAt: String? = nil
                /// The balance at that last confirmation; never treated as live.
                var lastBalance: Double? = nil
            }

            struct LLM: Decodable, Equatable {
                let state: String
                let gpu: String?
                let account: String?
            }

            let preferred: String?
            let fresh: Bool?
            let accounts: [Account]
            let llm: LLM?
        }

        struct Web: Decodable, Equatable {
            struct Account: Decodable, Equatable, Identifiable {
                let id: String
                let running: Int?
                let queued: Int?
                let submits24h: Int?
                let lastSubmitAt: String?
                let lastModel: String?
                let limited: Bool?
                let fresh: Bool?
            }

            let activeAccount: String?
            let fresh: Bool?
            let accounts: [Account]
        }

        let schema: String?
        let google: Google?
        let colab: Colab?
        let web: Web?
    }

    var ultra2: ColabUsage? = nil
    var compute: Compute? = nil

    struct Event: Decodable, Equatable, Identifiable {
        let at: String
        let kind: String
        let count: Int
        var id: String { "\(at):\(kind)" }
    }

    let state: String
    let open: Int?
    let deferred: Int?
    /// Optional deferred breakdown: closure waits for requirements/delivery
    /// evidence, retry waits for an error retry. Absent or invalid stays unknown.
    let closurePending: Int?
    let retryPending: Int?
    let batchSize: Int?
    let checkedAt: String?
    let lastArchivedAt: String?
    let events: [Event]

    init(
        state: String,
        open: Int? = nil,
        deferred: Int? = nil,
        batchSize: Int? = nil,
        checkedAt: String? = nil,
        lastArchivedAt: String? = nil,
        events: [Event] = [],
        ultra2: ColabUsage? = nil,
        compute: Compute? = nil,
        closurePending: Int? = nil,
        retryPending: Int? = nil
    ) {
        self.state = state
        self.open = open
        self.deferred = deferred
        self.closurePending = closurePending
        self.retryPending = retryPending
        self.batchSize = batchSize
        self.checkedAt = checkedAt
        self.lastArchivedAt = lastArchivedAt
        self.events = events
        self.ultra2 = ultra2
        self.compute = compute
    }

    enum CodingKeys: String, CodingKey {
        case state, open, deferred, closurePending, retryPending, batchSize, checkedAt, lastArchivedAt, events, ultra2, compute
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        state = decodeResilientString(box, forKey: .state, fallback: "unavailable", context: "LAAReviewerSnapshot")
        open = decodeResilientOptional(box, Int.self, forKey: .open, context: "LAAReviewerSnapshot")
        deferred = decodeResilientOptional(box, Int.self, forKey: .deferred, context: "LAAReviewerSnapshot")
        closurePending = decodeResilientOptional(box, Int.self, forKey: .closurePending, context: "LAAReviewerSnapshot")
        retryPending = decodeResilientOptional(box, Int.self, forKey: .retryPending, context: "LAAReviewerSnapshot")
        batchSize = decodeResilientOptional(box, Int.self, forKey: .batchSize, context: "LAAReviewerSnapshot")
        checkedAt = decodeResilientOptional(box, String.self, forKey: .checkedAt, context: "LAAReviewerSnapshot")
        lastArchivedAt = decodeResilientOptional(box, String.self, forKey: .lastArchivedAt, context: "LAAReviewerSnapshot")
        events = decodeResilientOptional(box, [Event].self, forKey: .events, context: "LAAReviewerSnapshot") ?? []
        ultra2 = decodeResilientOptional(box, ColabUsage.self, forKey: .ultra2, context: "LAAReviewerSnapshot")
        compute = decodeResilientOptional(box, Compute.self, forKey: .compute, context: "LAAReviewerSnapshot")
    }

    var displayedCount: Int? {
        switch state {
        case "running": batchSize
        case "queued", "deferred": open
        default: nil
        }
    }
}

enum LAAWorkPresentation {
    static func japanese(_ text: String) -> String { text }

    static let compacting = "Compacting"

    static func phase(_ raw: String) -> String {
        switch raw {
        case "running": return "Running"
        case "awaiting_decision", "stop_unconfirmed": return "Decision"
        case "created", "awaiting_review", "idle": return "Waiting"
        case "error": return "Failed"
        case "closed", "stopped": return "Done"
        default: return raw
        }
    }

    static func phaseSymbol(_ raw: String) -> String {
        switch raw {
        case "awaiting_decision", "stop_unconfirmed", "error": return "▲"
        case "created", "awaiting_review": return "○"
        case "running", "stopped", "closed": return "●"
        default: return "○"
        }
    }

    static func phaseNeedsAttention(_ raw: String) -> Bool {
        ["awaiting_decision", "stop_unconfirmed", "error"].contains(raw)
    }

    static func event(_ raw: String) -> String {
        switch raw {
        case "session.created": return "開始"
        case "session.phase": return "状態が変わりました"
        case "session.pending": return "判断待ちが変わりました"
        case "session.result": return "回答を更新"
        case "session.message.sent": return "追加指示を送信"
        case "session.stopped": return "停止を確認"
        case "session.stop_unconfirmed": return "停止を確認できません"
        case "session.resumed": return "Follow-up Started"
        default: return raw
        }
    }

    static func date(_ text: String?) -> String {
        guard let text else { return "Unknown" }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        guard let date = fractional.date(from: text) ?? plain.date(from: text) else { return text }
        return LAADateText.string(date, .dayTime)
    }

    static func path(_ path: String, query: [URLQueryItem]) -> String {
        guard !query.isEmpty else { return path }
        var components = URLComponents()
        components.queryItems = query
        return path + "?" + (components.percentEncodedQuery ?? "")
    }
}
#endif
