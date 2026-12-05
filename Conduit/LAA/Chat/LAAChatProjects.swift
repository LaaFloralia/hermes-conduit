#if LAA_BUILD
import CryptoKit
import Foundation
import Observation

struct LAAChatProject: Identifiable, Codable, Equatable, Sendable {
    struct Model: RawRepresentable, Codable, Equatable, Hashable, Sendable {
        let rawValue: String
        static let hydrogen = Self(rawValue: "gemini-4-hydrogen")
        static let deepSeek = Self(rawValue: "deepseek-v4.1-flash")
        static let choices: [Self] = [.hydrogen]
        var name: String {
            switch self {
            case .hydrogen: "Gemini 4 Hydrogen"
            case .deepSeek: "DeepSeek V4.1 Flash"
            default: LAAModelCapsule.readableName(rawValue) ?? rawValue
            }
        }
        var provider: String? {
            switch self {
            case .hydrogen: "laa-agy"
            case .deepSeek: "laa-dsh"
            default: nil
            }
        }
        var effort: String { self == .deepSeek ? "high" : "low" }
    }

    struct Message: Identifiable, Codable, Equatable, Sendable {
        enum Role: String, Codable, Sendable { case user, assistant }
        let id: UUID
        let role: Role
        let text: String
        let model: Model?

        init(id: UUID = UUID(), role: Role, text: String, model: Model? = nil) {
            self.id = id
            self.role = role
            self.text = text
            self.model = model
        }
    }

    enum Kind: String, Codable, Sendable { case general, pokemon }
    static let pokemonID = UUID(uuidString: "0198828b-238f-7294-a0a6-5b65830e1602")!
    private static let pokemonHydrogenConversationID = UUID(uuidString: "0198828b-238f-7294-a0a6-5b65830e1603")!
    let id: UUID
    var name: String
    var context: String
    fileprivate(set) var model: Model
    fileprivate(set) var selectedProvider: String?
    fileprivate(set) var selectedEffort: String?
    fileprivate var originalModel: Model?
    fileprivate var alternateConversationID: UUID?
    let kind: Kind
    var history: [Message]
    /// Reserved before any network submission; a relaunch can distinguish it
    /// from a completed question and must not silently send it again.
    var pending: Message?
    /// Pin each turn before sending so a model/effort change cannot redirect its replay.
    fileprivate var pendingModelOverride: Model?
    fileprivate var pendingProviderOverride: String?
    fileprivate var pendingEffortOverride: String?
    fileprivate var pendingConversationIDOverride: UUID?
    var effectiveProvider: String? { selectedProvider ?? model.provider }
    var effectiveEffort: String { selectedEffort ?? model.effort }
    var pendingModel: Model { pendingModelOverride ?? model }
    var pendingProvider: String? { pendingProviderOverride ?? effectiveProvider }
    var pendingEffort: String { pendingEffortOverride ?? effectiveEffort }
    var pendingConversationID: UUID {
        if let pendingConversationIDOverride { return pendingConversationIDOverride }
        if let route = try? pendingRoute() { return conversationID(for: route) }
        return conversationID(for: pendingModel)
    }

    func activeRoute() throws -> LAAChatProjectRoute {
        guard let provider = effectiveProvider, !provider.isEmpty else {
            throw LAAChatProjectFailure(.modelUnavailable)
        }
        return LAAChatProjectRoute(model: model.rawValue, provider: provider, effort: effectiveEffort)
    }

    func pendingRoute() throws -> LAAChatProjectRoute {
        guard let provider = pendingProvider, !provider.isEmpty else {
            throw LAAChatProjectFailure(.modelUnavailable)
        }
        return LAAChatProjectRoute(model: pendingModel.rawValue, provider: provider, effort: pendingEffort)
    }

    // The gateway pins a hidden conversation UUID to its first route. Keep the
    // local project ID and history, but never attempt to repin the old UUID.
    func conversationID(for model: Model) -> UUID {
        if id == Self.pokemonID { return model == .hydrogen ? Self.pokemonHydrogenConversationID : id }
        if let originalModel, model != originalModel, let alternateConversationID { return alternateConversationID }
        return id
    }

    /// Stable per-route conversation ID: legacy default routes keep their exact
    /// historical UUIDs, while any custom model/provider/effort combination gets
    /// a deterministic RFC 9562 v8 UUID so Hermes never rejects a route switch.
    func conversationID(for route: LAAChatProjectRoute) -> UUID {
        let routeModel = Model(rawValue: route.model)
        if routeModel.provider == route.provider && routeModel.effort == route.effort {
            return conversationID(for: routeModel)
        }
        var bytes = Array(SHA256.hash(data: Data("LAA.ChatProject.Route.\(id.uuidString).\(route.provider).\(route.model).\(route.effort)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    init(id: UUID = UUID(), name: String, context: String, model: Model,
         provider: String? = nil, effort: String? = nil, kind: Kind = .general,
         history: [Message] = [], pending: Message? = nil) {
        self.id = id
        self.name = name
        self.context = context
        self.model = model
        self.selectedProvider = provider
        self.selectedEffort = effort
        self.kind = kind
        self.history = history
        self.pending = pending
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, context, model, selectedProvider, selectedEffort, kind, history, pending
        case pendingModelOverride, pendingProviderOverride, pendingEffortOverride, pendingConversationIDOverride
        case originalModel, alternateConversationID
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  context: try c.decodeIfPresent(String.self, forKey: .context) ?? "",
                  model: try c.decode(Model.self, forKey: .model),
                  provider: try c.decodeIfPresent(String.self, forKey: .selectedProvider),
                  effort: try c.decodeIfPresent(String.self, forKey: .selectedEffort),
                  kind: try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .general,
                  history: try c.decodeIfPresent([Message].self, forKey: .history) ?? [],
                  pending: try c.decodeIfPresent(Message.self, forKey: .pending))
        originalModel = try c.decodeIfPresent(Model.self, forKey: .originalModel)
        alternateConversationID = try c.decodeIfPresent(UUID.self, forKey: .alternateConversationID)
        pendingModelOverride = try c.decodeIfPresent(Model.self, forKey: .pendingModelOverride)
        pendingProviderOverride = try c.decodeIfPresent(String.self, forKey: .pendingProviderOverride)
        pendingEffortOverride = try c.decodeIfPresent(String.self, forKey: .pendingEffortOverride)
        pendingConversationIDOverride = try c.decodeIfPresent(UUID.self, forKey: .pendingConversationIDOverride)
    }
}

@MainActor @Observable
final class LAAChatProjectStore {
    private struct Archive: Codable {
        let schema: Int?
        let projects: [LAAChatProject]
    }
    enum Failure: Error { case unreadable, missingProject, emptyName, unsupportedModel, pendingConflict }
    static let instantID = UUID(uuidString: "0198828b-238f-7294-a0a6-5b65830e1601")!
    static let pokemonID = LAAChatProject.pokemonID
    // Pending-turn decoding and replay are independent of the default.
    private static let pokemonDefaultModel: LAAChatProject.Model = .hydrogen
    static let seeds = [
        LAAChatProject(id: instantID,
                       name: LAACopy.ChatProjects.everyday, context: "", model: .hydrogen),
        LAAChatProject(id: pokemonID, name: LAACopy.ChatProjects.pokemon, context: LAACopy.ChatProjects.pokemonContext,
                       model: pokemonDefaultModel, kind: .pokemon)
    ]
    static let shared = LAAChatProjectStore(fileURL: URL.applicationSupportDirectory
        .appending(path: "LAA/ChatProjects.json"))

    private(set) var projects: [LAAChatProject] = []
    private(set) var unavailable = false
    private(set) var inFlight: Set<UUID> = []
    @ObservationIgnored private let fileURL: URL?

    init(fileURL: URL?) {
        self.fileURL = fileURL
        do {
            if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
                let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: fileURL))
                guard (archive.schema ?? 1) == 1 else { throw Failure.unreadable }
                // A typed archive rewrite on launch would discard fields this app doesn't know.
                projects = archive.projects.map { project in
                    var next = Self.migrateDeepSeekDefault(project)
                    if next.id == Self.instantID, next.name == "日常質問" { next.name = LAACopy.ChatProjects.everyday }
                    if next.id == Self.pokemonID, next.name == "ポケモンサイズ証判定" { next.name = LAACopy.ChatProjects.pokemon }
                    return next
                }
            } else {
                try commit(Self.seeds)
            }
        } catch {
            // Never overwrite malformed or future-version data with seed data.
            unavailable = true
        }
    }

    func project(_ id: UUID) -> LAAChatProject? { projects.first { $0.id == id } }

    @discardableResult func create(name: String, context: String, model: LAAChatProject.Model) throws -> UUID {
        guard model.provider != nil else { throw Failure.unsupportedModel }
        let project = LAAChatProject(name: try Self.validName(name), context: context, model: model)
        try commit(projects + [project])
        return project.id
    }

    func edit(_ id: UUID, name: String, context: String) throws {
        let name = try Self.validName(name)
        try change(id) { $0.name = name; $0.context = context }
    }

    func updateContext(_ context: String, in id: UUID) throws {
        try change(id) { project in
            guard project.context != context else { return }
            project.context = context
        }
    }

    func selectModel(_ model: LAAChatProject.Model, in id: UUID) throws {
        guard model.provider != nil else { throw Failure.unsupportedModel }
        guard !inFlight.contains(id) else { throw Failure.pendingConflict }
        try change(id) { project in
            guard project.pending == nil else { throw Failure.pendingConflict }
            guard project.model != model || project.selectedProvider != nil || project.selectedEffort != nil else { return }
            project.history = project.history.map { message in
                guard message.role == .assistant, message.model == nil else { return message }
                return .init(id: message.id, role: message.role, text: message.text, model: project.model)
            }
            if project.originalModel == nil {
                project.originalModel = project.model
                project.alternateConversationID = UUID()
            }
            project.model = model
            project.selectedProvider = nil
            project.selectedEffort = nil
        }
    }

    func selectRoute(model: String, provider: String, effort: String, in id: UUID) throws {
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEffort = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanModel.isEmpty, !cleanProvider.isEmpty, !cleanEffort.isEmpty else { throw Failure.unsupportedModel }
        guard !inFlight.contains(id) else { throw Failure.pendingConflict }
        try change(id) { project in
            guard project.pending == nil else { throw Failure.pendingConflict }
            let targetModel = LAAChatProject.Model(rawValue: cleanModel)
            guard project.model != targetModel || project.effectiveProvider != cleanProvider || project.effectiveEffort != cleanEffort else { return }
            project.history = project.history.map { message in
                guard message.role == .assistant, message.model == nil else { return message }
                return .init(id: message.id, role: message.role, text: message.text, model: project.model)
            }
            if project.originalModel == nil {
                project.originalModel = project.model
                project.alternateConversationID = UUID()
            }
            project.model = targetModel
            project.selectedProvider = (targetModel.provider == cleanProvider) ? nil : cleanProvider
            project.selectedEffort = (targetModel.effort == cleanEffort && project.selectedProvider == nil) ? nil : cleanEffort
        }
    }

    func selectEffort(_ effort: String, in id: UUID) throws {
        guard let project = project(id), let provider = project.effectiveProvider else { throw Failure.missingProject }
        try selectRoute(model: project.model.rawValue, provider: provider, effort: effort, in: id)
    }

    func delete(_ id: UUID) throws {
        guard !inFlight.contains(id) else { throw Failure.pendingConflict }
        try commit(projects.filter { $0.id != id })
    }

    func reserve(_ question: LAAChatProject.Message, in id: UUID) throws {
        try change(id) {
            guard $0.pending == nil else { throw Failure.pendingConflict }
            $0.pending = question
            if id == Self.pokemonID || $0.selectedProvider != nil || $0.selectedEffort != nil {
                $0.pendingModelOverride = $0.model
                $0.pendingProviderOverride = $0.selectedProvider
                $0.pendingEffortOverride = $0.selectedEffort
                $0.pendingConversationIDOverride = (try? $0.activeRoute()).map($0.conversationID(for:)) ?? $0.conversationID(for: $0.model)
            }
        }
    }

    func release(_ id: UUID) throws { try change(id, Self.clearPending) }
    func startTurn(in id: UUID) { inFlight.insert(id) }
    func endTurn(in id: UUID) { inFlight.remove(id) }

    func complete(_ question: LAAChatProject.Message, answer: String, in id: UUID, localOnly: Bool = false) throws {
        try change(id) {
            guard !$0.history.contains(where: { $0.id == question.id }) else { return }
            guard localOnly ? $0.pending == nil : $0.pending?.id == question.id else { throw Failure.pendingConflict }
            $0.history += [question, .init(role: .assistant, text: answer, model: $0.pendingModel)]
            Self.clearPending(&$0)
        }
    }

    private static func clearPending(_ project: inout LAAChatProject) {
        project.pending = nil
        project.pendingModelOverride = nil
        project.pendingProviderOverride = nil
        project.pendingEffortOverride = nil
        project.pendingConversationIDOverride = nil
    }

    private static func migrateDeepSeekDefault(_ project: LAAChatProject) -> LAAChatProject {
        guard project.model == .deepSeek else { return project }
        var next = project
        next.history = project.history.map { message in
            guard message.role == .assistant, message.model == nil else { return message }
            return .init(id: message.id, role: message.role, text: message.text, model: project.model)
        }
        if project.pending != nil {
            next.pendingModelOverride = project.pendingModel
            next.pendingConversationIDOverride = project.pendingConversationID
        }
        // Pokémon already has stable per-model IDs. For other legacy projects,
        // preserve the gateway's existing pin and assign Hydrogen its own ID.
        if project.id != pokemonID, project.originalModel == nil {
            next.originalModel = project.model
            next.alternateConversationID = hydrogenConversationID(for: project.id)
        }
        next.model = .hydrogen
        return next
    }

    /// The archive is deliberately not rewritten on load. Derive an RFC 9562
    /// v8 ID so the first new Hydrogen turn always uses the same route after relaunch.
    private static func hydrogenConversationID(for id: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("LAA.ChatProject.Hydrogen.\(id.uuidString)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func validName(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.emptyName }
        return name
    }

    private func change(_ id: UUID, _ apply: (inout LAAChatProject) throws -> Void) throws {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { throw Failure.missingProject }
        var next = projects
        try apply(&next[index])
        try commit(next)
    }

    private func commit(_ next: [LAAChatProject]) throws {
        guard !unavailable else { throw Failure.unreadable }
        if let fileURL {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Archive(schema: 1, projects: next))
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        projects = next
    }
}
#endif
