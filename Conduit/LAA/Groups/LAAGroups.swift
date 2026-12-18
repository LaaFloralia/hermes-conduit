#if LAA_BUILD
import Foundation

/// LAA Chat groups (owner, 2026-11-29): All Staff, 定期実行 and the owner's
/// own groups. Each is one of Monet's conversations that Hermes keeps in its
/// group registry (`tui_gateway/laa_groups.py`, `laa.groups.*`): Monet chairs,
/// the owner names whom a message is for, and members answer under their own
/// names. All Staff is Monet's main conversation; 定期実行 receives every
/// routine report. Nothing here is a hosted room.
struct LAAGroup: Identifiable, Equatable, Hashable, Codable {
    enum Kind: String, Codable, Hashable { case allStaff = "all_staff", routines, custom }

    let id: String
    let kind: Kind
    var name: String
    /// Member profiles in roster order (`laa-monet`, `laa-cto`…).
    var members: [String]
    /// The main staff: the default addressee and the figure in the header.
    var main: String
    /// What every member reads before answering here.
    var context: String
    /// The group's conversation (Monet's), as Hermes stores it.
    var sessionID: String

    static let allStaffID = "all-staff"
    static let routinesID = "routines"
    static let monet = "laa-monet"
    static let nameLimit = 40
    static let contextLimit = 2000
    /// Who can be in a group: Monet and all active C-Suite staff. The uncensored
    /// Monet never is, and no group's data reaches it.
    static let eligible: [LAAStaff] = [.monet, .cmo, .cfo, .cpo, .cto, .clo, .cso, .design, .researcher, .reviewer, .argus, .cro]
    /// Closed 12-staff allowlist of valid group speaker profiles.
    static let eligibleProfiles: Set<String> = Set(eligible.map(profile))

    static func profile(_ staff: LAAStaff) -> String { "laa-\(staff.rawValue)" }

    /// Returns the normalized profile when `speaker` is in the closed 10-staff
    /// allowlist, else nil.
    static func validatedSpeaker(_ speaker: String?) -> String? {
        guard let speaker else { return nil }
        let normalized = speaker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard eligibleProfiles.contains(normalized) else { return nil }
        return normalized
    }

    /// All Staff and 定期実行 always exist; only the owner's own groups go.
    var deletable: Bool { kind == .custom && id != Self.allStaffID && id != Self.routinesID }
    /// True only for the All Staff group chat (never Routines, custom groups, or 1:1 chats).
    var isAllStaff: Bool { kind == .allStaff || id == Self.allStaffID }
    /// True only for the fixed Routines group (keeps protocol ID `"routines"` stable).
    var isRoutines: Bool { kind == .routines || id == Self.routinesID }
    /// Owner-facing group title: fixed groups use canonical labels (`All Staff`, `Routines`)
    /// while preserving the raw server/protocol `name` on the model.
    var displayName: String {
        if isAllStaff { return LAACopy.Groups.allStaff }
        if isRoutines { return LAACopy.Groups.routines }
        return name
    }
    var mainStaff: LAAStaff { LAAStaff(profile: main) ?? .monet }
    var memberStaff: [LAAStaff] {
        Self.eligible.filter { members.contains(Self.profile($0)) }
    }
    /// Members the owner can call: those with a voice line, never the
    /// uncensored Monet (who is never a member).
    var callable: [LAAStaff] { memberStaff.filter(\.supportsCalls) }

    /// The main staff when it is a member, else Monet, else the first member.
    var defaultAddressee: String {
        if members.contains(main) { return main }
        if members.contains(Self.monet) { return Self.monet }
        return members.first ?? Self.monet
    }
}

/// A group being made or edited, kept valid as the owner changes it: the
/// members stay in roster order, the last member stays, and the main staff
/// is always a member.
struct LAAGroupDraft: Equatable {
    var name: String
    private(set) var members: [String]
    private(set) var main: String
    var context: String

    init(_ group: LAAGroup? = nil) {
        name = group?.name ?? ""
        members = group?.members ?? [LAAGroup.monet]
        main = group?.defaultAddressee ?? LAAGroup.monet
        context = group?.context ?? ""
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func contains(_ staff: LAAStaff) -> Bool { members.contains(LAAGroup.profile(staff)) }

    /// Adds or removes a member; the last member stays, and a removed main
    /// staff hands over to Monet (else the first member).
    mutating func toggle(_ staff: LAAStaff) {
        let profile = LAAGroup.profile(staff)
        guard LAAGroup.eligible.contains(staff) else { return }
        if members.contains(profile) {
            guard members.count > 1 else { return }
            members.removeAll { $0 == profile }
            if main == profile { main = members.contains(LAAGroup.monet) ? LAAGroup.monet : members[0] }
        } else {
            members = LAAGroup.eligible.map(LAAGroup.profile).filter { members.contains($0) || $0 == profile }
        }
    }

    mutating func setMain(_ staff: LAAStaff) {
        let profile = LAAGroup.profile(staff)
        if members.contains(profile) { main = profile }
    }

    var isValid: Bool {
        !trimmedName.isEmpty && trimmedName.count <= LAAGroup.nameLimit && !members.isEmpty
            && members.contains(main) && context.count <= LAAGroup.contextLimit
    }

    func changes(_ group: LAAGroup) -> Bool {
        trimmedName != group.name || members != group.members || main != group.main
            || context.trimmingCharacters(in: .whitespacesAndNewlines) != group.context
    }
}

struct LAAGroupMemberRuntime: Equatable, Codable {
    var provider: String?
    var model: String?
    var effort: String?
}

struct LAAGroupMemberOptionsResult: Equatable {
    var profile: String
    var model: String?
    var provider: String?
    var effort: String?
    var providers: [ProviderInfo]
}

struct LAAGroupsListing: Equatable, Codable {
    var groups: [LAAGroup]
    /// Each profile's 1:1 conversation Hermes keeps apart from its groups
    /// (Monet's `Monet｜個別`).
    var direct: [String: String] = [:]
    /// Per-staff configured runtime `{provider, model, effort}` returned by `laa.groups.list`.
    var runtime: [String: LAAGroupMemberRuntime] = [:]

    enum CodingKeys: String, CodingKey {
        case groups
        case direct
        case runtime
    }

    init(groups: [LAAGroup],
         direct: [String: String] = [:],
         runtime: [String: LAAGroupMemberRuntime] = [:]) {
        self.groups = groups
        self.direct = direct
        self.runtime = runtime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.groups = try container.decode([LAAGroup].self, forKey: .groups)
        self.direct = try container.decodeIfPresent([String: String].self, forKey: .direct) ?? [:]
        self.runtime = try container.decodeIfPresent([String: LAAGroupMemberRuntime].self, forKey: .runtime) ?? [:]
    }

    func group(id: String) -> LAAGroup? { groups.first { $0.id == id } }
    var allStaff: LAAGroup? { group(id: LAAGroup.allStaffID) }
}

enum LAAGroupsDecoder {
    static func listing(_ value: AnyCodable) -> LAAGroupsListing? {
        guard let object = value.objectValue, let rows = object["groups"]?.arrayValue else { return nil }
        let groups = rows.compactMap(group)
        guard !groups.isEmpty else { return nil }
        var direct: [String: String] = [:]
        for (profile, session) in object["direct"]?.objectValue ?? [:] {
            if let session = session.stringValue, !session.isEmpty { direct[profile] = session }
        }
        let rawListing = value.anyValue as? [String: Any] ?? [:]
        let runtime = LAAGroupRuntimeWire.staffRuntimes(listing: rawListing).mapValues {
            LAAGroupMemberRuntime(provider: $0.provider, model: $0.model, effort: $0.effort)
        }
        return LAAGroupsListing(groups: groups, direct: direct, runtime: runtime)
    }

    static func group(_ value: AnyCodable) -> LAAGroup? {
        guard let object = value.objectValue,
              let id = object["id"]?.stringValue, !id.isEmpty,
              let kind = object["kind"]?.stringValue.flatMap(LAAGroup.Kind.init(rawValue:)),
              let name = object["name"]?.stringValue,
              let session = object["session_id"]?.stringValue, !session.isEmpty else { return nil }
        let eligible = Set(LAAGroup.eligible.map(LAAGroup.profile))
        let members = (object["members"]?.arrayValue ?? []).compactMap(\.stringValue).filter(eligible.contains)
        guard !members.isEmpty else { return nil }
        return LAAGroup(id: id, kind: kind, name: name, members: members,
                        main: object["main"]?.stringValue ?? LAAGroup.monet,
                        context: object["context"]?.stringValue ?? "", sessionID: session)
    }
}

/// The groups the open dashboard's Hermes keeps, the owner's addressee pick
/// per group and who is answering in the open one. Kept per dashboard on
/// the device, so a link or push opens a group before the first read lands.
@MainActor
final class LAAGroupsStore: ObservableObject {
    static let shared = LAAGroupsStore()

    enum Phase: Equatable { case idle, loading, ready, unsupported, failed(String) }

    struct LiveTurnAttribution: Equatable {
        var speaker: String? = nil
        var speakerInvalid: Bool = false
        var sourceKind: LAAMessageSourceKind? = nil
        var isOwnerNote: Bool = false

        static let none = LiveTurnAttribution()
    }

    @Published private(set) var listing: LAAGroupsListing?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var dashboardID: UUID?
    /// Whom the next message in a group is for, by group id; absent: its main staff.
    @Published private(set) var picks: [String: String] = [:]
    /// Who is answering in a group conversation right now (laa.group.speaker),
    /// nil while Monet's own turn runs there or when speaker failed validation.
    @Published private(set) var liveSpeaker: String?
    /// Full live turn attribution (`speaker`, `speakerInvalid`, `sourceKind`, `isOwnerNote`).
    @Published private(set) var liveAttribution: LiveTurnAttribution = .none
    /// Timestamp recorded when the active streaming turn started.
    private(set) var liveTurnStartedAt: Date?
    /// Session ID that owns the current live group speaker attribution.
    private(set) var liveSessionID: String?

    var liveSourceKind: LAAMessageSourceKind? { liveAttribution.sourceKind }
    var liveIsOwnerNote: Bool { liveAttribution.isOwnerNote }
    var liveSpeakerInvalid: Bool { liveAttribution.speakerInvalid }

    private var pendingAttribution: LiveTurnAttribution?
    private var pendingSessionID: String?
    private var bySession: [String: String] = [:]
    private let defaults: UserDefaults
    private static let cacheKey = "laa.groups.listing.v1"
    private var inFlightLoad: (dashboardID: UUID, clientID: ObjectIdentifier, task: Task<Void, Never>)?
    private var lastLoadedClient: (dashboardID: UUID, clientID: ObjectIdentifier, at: ContinuousClock.Instant)?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    // MARK: Listing

    func group(id: String) -> LAAGroup? { listing?.group(id: id) }

    /// The group whose conversation is any of `ids` (a conversation's runtime,
    /// stored and lineage ids), else nil. A dictionary read per id.
    func group(forSessionIDs ids: Set<String>) -> LAAGroup? {
        for id in ids { if let groupID = bySession[id], let group = group(id: groupID) { return group } }
        return nil
    }

    func directSession(_ profile: String = LAAGroup.monet) -> String? { listing?.direct[profile] }

    func adopt(_ listing: LAAGroupsListing, dashboardID: UUID) {
        self.dashboardID = dashboardID
        if self.listing != listing { self.listing = listing }
        bySession = Dictionary(listing.groups.map { ($0.sessionID, $0.id) }, uniquingKeysWith: { first, _ in first })
        phase = .ready
        picks = picks.filter { listing.group(id: $0.key)?.members.contains($0.value) == true }
        seedRuntimeCache(from: listing, dashboardID: dashboardID)
        var cache = (defaults.dictionary(forKey: Self.cacheKey) as? [String: Data]) ?? [:]
        cache[dashboardID.uuidString] = try? JSONEncoder().encode(listing)
        defaults.set(cache, forKey: Self.cacheKey)
    }

    /// Updates a member's cached runtime after `laa.groups.set_runtime` or `member_options`.
    func updateMemberRuntime(profile: String,
                             model: String?,
                             provider: String?,
                             effort: String?,
                             dashboardID: UUID? = nil) {
        let targetDashboard = dashboardID ?? self.dashboardID
        let cleanModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEffort = effort?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let targetDashboard {
            LAAChatRuntimeCache.seed(
                model: cleanModel,
                provider: cleanProvider,
                effort: cleanEffort,
                dashboardID: targetDashboard,
                profile: profile,
                defaults: defaults
            )
        }
        guard var currentListing = listing else { return }
        var entry = currentListing.runtime[profile] ?? LAAGroupMemberRuntime()
        if let cleanModel, !cleanModel.isEmpty {
            entry.model = cleanModel
            if let cleanProvider, !cleanProvider.isEmpty { entry.provider = cleanProvider }
        }
        if let cleanEffort, !cleanEffort.isEmpty {
            entry.effort = cleanEffort
        }
        guard currentListing.runtime[profile] != entry else { return }
        currentListing.runtime[profile] = entry
        listing = currentListing
        if let targetDashboard {
            var cache = (defaults.dictionary(forKey: Self.cacheKey) as? [String: Data]) ?? [:]
            cache[targetDashboard.uuidString] = try? JSONEncoder().encode(currentListing)
            defaults.set(cache, forKey: Self.cacheKey)
        }
    }

    private func seedRuntimeCache(from listing: LAAGroupsListing, dashboardID: UUID) {
        for (profile, entry) in listing.runtime {
            LAAChatRuntimeCache.seed(
                model: entry.model,
                provider: entry.provider,
                effort: entry.effort,
                dashboardID: dashboardID,
                profile: profile,
                defaults: defaults
            )
        }
    }

    /// The last listing this device read from `dashboardID`, until a read lands.
    func restore(dashboardID: UUID) {
        guard self.dashboardID != dashboardID || listing == nil else { return }
        self.dashboardID = dashboardID
        let cache = (defaults.dictionary(forKey: Self.cacheKey) as? [String: Data]) ?? [:]
        let kept = cache[dashboardID.uuidString].flatMap { try? JSONDecoder().decode(LAAGroupsListing.self, from: $0) }
        listing = kept
        bySession = Dictionary((kept?.groups ?? []).map { ($0.sessionID, $0.id) }, uniquingKeysWith: { first, _ in first })
        if let kept { seedRuntimeCache(from: kept, dashboardID: dashboardID) }
        phase = .idle
    }

    /// Reads the list (Hermes makes All Staff, 定期実行 and Monet's 1:1 on
    /// first use). Concurrent callers for the same live client and dashboard
    /// coalesce onto one in-flight RPC so reconnect/open paths never stack
    /// duplicate `laa.groups.list` calls. A gateway without groups leaves the
    /// kept list alone.
    func load(_ client: HermesClient, dashboardID: UUID, force: Bool = false) async {
        restore(dashboardID: dashboardID)
        guard client.laaHasGroups else {
            phase = .unsupported
            return
        }
        let clientID = ObjectIdentifier(client)
        if !force,
           let existing = inFlightLoad,
           existing.dashboardID == dashboardID,
           existing.clientID == clientID {
            await existing.task.value
            return
        }
        if !force,
           listing != nil,
           let last = lastLoadedClient,
           last.dashboardID == dashboardID,
           last.clientID == clientID,
           ContinuousClock.now < last.at.advanced(by: .seconds(2)) {
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.phase != .ready { self.phase = .loading }
            do {
                let wire = try await client.laaGroupsRPC("laa.groups.list")
                guard let listing = LAAGroupsDecoder.listing(wire) else { throw LAAGroupsFailure.unreadable }
                guard !Task.isCancelled, self.dashboardID == dashboardID else { return }
                self.adopt(listing, dashboardID: dashboardID)
                self.lastLoadedClient = (dashboardID: dashboardID, clientID: clientID, at: ContinuousClock.now)
            } catch {
                guard !Task.isCancelled, self.dashboardID == dashboardID else { return }
                if self.listing == nil { self.phase = .failed(LAAGroupsFailure.message(error)) }
            }
        }
        inFlightLoad = (dashboardID: dashboardID, clientID: clientID, task: task)
        await task.value
        if inFlightLoad?.task == task {
            inFlightLoad = nil
        }
    }

    /// Re-fetches `laa.groups.list` when a direct open of a cached group session
    /// fails (e.g. after All Staff rotated to a newer conversation) and returns
    /// the refreshed group whose old session was `staleSessionID` (or All Staff
    /// if `staleSessionID` was All Staff).
    func refreshGroupSession(matching staleSessionID: String, using client: HermesClient, dashboardID: UUID) async -> LAAGroup? {
        let priorGroupID = bySession[staleSessionID]
        await load(client, dashboardID: dashboardID, force: true)
        guard self.dashboardID == dashboardID else { return nil }
        if let priorGroupID { return group(id: priorGroupID) }
        return listing?.allStaff
    }

    /// Creates (no id) or edits a group; returns the saved group.
    @discardableResult
    func save(_ client: HermesClient, dashboardID: UUID, id: String?, name: String, members: [String],
              main: String, context: String) async throws -> LAAGroup {
        guard client.laaHasGroups else { throw LAAGroupsFailure.unsupported }
        var params: [String: Any] = ["name": name, "members": members, "main": main, "context": context]
        if let id { params["id"] = id }
        let wire = try await client.laaGroupsRPC("laa.groups.save", params: params)
        if let listing = LAAGroupsDecoder.listing(wire) { adopt(listing, dashboardID: dashboardID) }
        guard let saved = wire.objectValue?["group"].flatMap(LAAGroupsDecoder.group) else {
            throw LAAGroupsFailure.unreadable
        }
        return saved
    }

    @discardableResult
    func save(_ client: HermesClient, dashboardID: UUID, id: String?, draft: LAAGroupDraft) async throws -> LAAGroup {
        try await save(client, dashboardID: dashboardID, id: id, name: draft.trimmedName, members: draft.members,
                       main: draft.main, context: draft.context.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func delete(_ client: HermesClient, dashboardID: UUID, id: String) async throws {
        guard client.laaHasGroups else { throw LAAGroupsFailure.unsupported }
        guard self.dashboardID == dashboardID, group(id: id)?.deletable == true else { throw LAAGroupsFailure.unreadable }
        let wire = try await client.laaGroupsRPC("laa.groups.delete", params: ["id": id])
        guard self.dashboardID == dashboardID, let listing = LAAGroupsDecoder.listing(wire),
              listing.group(id: id) == nil else { throw LAAGroupsFailure.unreadable }
        // An older list request must not put the deleted group back.
        inFlightLoad?.task.cancel()
        inFlightLoad = nil
        adopt(listing, dashboardID: dashboardID)
    }

    // MARK: Addressee

    /// Whom the next message in `group` is for: the owner's pick, else the main staff.
    func addressee(in group: LAAGroup) -> String {
        if let pick = picks[group.id], group.members.contains(pick) { return pick }
        return group.defaultAddressee
    }

    func pick(_ profile: String, in group: LAAGroup) {
        guard group.members.contains(profile) else { return }
        picks[group.id] = profile == group.defaultAddressee ? nil : profile
    }

    /// Back to the main staff: on opening the group and after each send.
    func resetAddressee(_ group: LAAGroup) {
        if picks[group.id] != nil { picks[group.id] = nil }
    }

    // MARK: Who is answering

    func noteSpeaker(
        _ speaker: String?,
        sourceKind: LAAMessageSourceKind? = nil,
        isOwnerNote: Bool = false,
        sessionID: String? = nil
    ) {
        let trimmed = speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validated = LAAGroup.validatedSpeaker(trimmed)
        let invalid = trimmed != nil && !trimmed!.isEmpty && validated == nil
        pendingAttribution = LiveTurnAttribution(
            speaker: validated,
            speakerInvalid: invalid,
            sourceKind: sourceKind,
            isOwnerNote: isOwnerNote
        )
        pendingSessionID = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Active group speaker scoped to the currently open conversation IDs so
    /// an attribution from a disconnected or rotated session never leaks.
    func liveSpeaker(forSessionIDs ids: Set<String>) -> String? {
        guard let speaker = liveSpeaker else { return nil }
        if let owner = liveSessionID, !owner.isEmpty, !ids.isEmpty, !ids.contains(owner) {
            return nil
        }
        return speaker
    }

    /// A turn started in the open conversation: the member/source named just before
    /// it, else nobody (conversation agent's own turn).
    func turnStarted(sessionID: String? = nil, at now: Date = Date()) {
        let attribution = pendingAttribution ?? .none
        let resolvedSession = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? pendingSessionID
        pendingAttribution = nil
        pendingSessionID = nil
        liveTurnStartedAt = now
        liveSessionID = resolvedSession
        if liveAttribution != attribution { liveAttribution = attribution }
        if liveSpeaker != attribution.speaker { liveSpeaker = attribution.speaker }
    }

    /// Promotes a queued speaker attribution if thinking/reasoning arrives
    /// before `message.start` so All Staff shows the active speaker immediately.
    func promotePendingIfNeeded(sessionID: String? = nil, at now: Date = Date()) {
        guard pendingAttribution != nil, liveSpeaker == nil else { return }
        turnStarted(sessionID: sessionID, at: now)
    }

    /// The turn settled: who said it, for its row. Clears live state while
    /// preserving any `pendingAttribution` queued for the next turn.
    @discardableResult
    func turnSettled() -> String? {
        let speaker = liveAttribution.speaker
        liveTurnStartedAt = nil
        liveSessionID = nil
        if liveAttribution != .none { liveAttribution = .none }
        if liveSpeaker != nil { liveSpeaker = nil }
        return speaker
    }

    func turnAbandoned() {
        pendingAttribution = nil
        pendingSessionID = nil
        liveTurnStartedAt = nil
        liveSessionID = nil
        if liveAttribution != .none { liveAttribution = .none }
        if liveSpeaker != nil { liveSpeaker = nil }
    }
}

enum LAAGroupsFailure: Error {
    case unsupported, unreadable

    static func message(_ error: Error) -> String {
        if let failure = error as? LAAGroupsFailure, failure == .unsupported { return LAACopy.chatsGroupUnsupported }
        if let rpc = error as? RpcError, rpc.code == 4002, !rpc.message.isEmpty { return LAACopy.Groups.invalid }
        return LAACopy.Groups.unavailable
    }
}

extension AppState {
    /// All known identifiers for the currently open conversation (runtime,
    /// stored, and lineage IDs).
    var laaActiveSessionIDs: Set<String> {
        var ids = activeChatScrollSessionIdentity.equivalentSessionIDs
        if let activeSessionId { ids.insert(activeSessionId) }
        return ids
    }

    /// The group whose conversation is open, else nil (a 1:1 chat). Looked
    /// up by the open conversation's ids, never by scanning messages.
    var laaActiveGroup: LAAGroup? {
        guard Self.profilesMatch(conversationIdentityProfile, LAAGroup.monet) else { return nil }
        return LAAGroupsStore.shared.group(forSessionIDs: laaActiveSessionIDs)
    }

    /// Opens a group's conversation: Monet's chat at the group's session, on
    /// the employee chat's fast route (its kept copy shows while it opens).
    func laaOpenGroup(_ group: LAAGroup) {
        if !laaActiveSessionIDs.contains(group.sessionID) {
            LAAGroupsStore.shared.turnAbandoned()
        }
        LAAGroupsStore.shared.resetAddressee(group)
        laaOpenMonetConversation(group.sessionID)
    }

    /// Monet's own 1:1 conversation (`Monet｜個別`), else Monet's chat as before.
    func laaOpenMonetDirect() {
        let store = LAAGroupsStore.shared
        if let dashboardID = activeDashboardID { store.restore(dashboardID: dashboardID) }
        if let direct = store.directSession() {
            laaOpenMonetConversation(direct)
            return
        }
        laaOpenMonetConversation(nil)
        guard let client, let dashboardID = activeDashboardID else { return }
        Task { @MainActor [weak self] in
            await store.load(client, dashboardID: dashboardID)
            guard let self, self.activeDashboardID == dashboardID, let direct = store.directSession() else { return }
            self.laaOpenMonetConversation(direct)
        }
    }

    /// A group by id (`laa://chat/<id>`); `laa-monet` and `all-staff` are All Staff.
    func laaOpenGroup(id: String) {
        let key = id == LAAGroup.monet ? LAAGroup.allStaffID : id
        let store = LAAGroupsStore.shared
        if let group = store.group(id: key) {
            laaOpenGroup(group)
            return
        }
        // Not read yet on this device: read the list, then open it; Monet's
        // chat meanwhile (All Staff once the list is known).
        laaOpenMonetConversation(nil)
        guard let client, let dashboardID = activeDashboardID else { return }
        Task { @MainActor [weak self] in
            await store.load(client, dashboardID: dashboardID)
            guard let self, self.activeDashboardID == dashboardID, let group = store.group(id: key) else { return }
            self.laaOpenGroup(group)
        }
    }

    private func laaOpenMonetConversation(_ sessionID: String?) {
        let dashboardID = activeDashboardID
            ?? savedDashboardRegistry.dashboards.first?.id
            ?? LAAEmployeeWidgetLinks.unresolvedDashboard
        let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: LAAGroup.monet)
        let reference = sessionID.map {
            WidgetConversationReference(kind: .dashboard, scopeProfile: LAAGroup.monet, botName: nil, botLabel: nil,
                                        sessionID: $0, isUnverified: false)
        }
        guard let link = WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: reference) else { return }
        _ = routeWidgetLaunchURL(link.url)
    }
}
#endif
