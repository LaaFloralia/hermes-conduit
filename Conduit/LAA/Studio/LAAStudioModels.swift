#if LAA_BUILD
import Foundation

struct LAAStudioSnapshot: Codable, Equatable {
    let online: Bool
    let accepting: Bool
    var lastSeen: String?
    let projects: [LAAStudioProject]
    let principles: [LAAStudioPrinciple]
    let requests: [LAAStudioRecord]
    var contract: Int? = nil
    var atelier: LAAAtelierCapability? = nil
    var stale: Bool? = nil
    var fetchedAt: String? = nil
    var atelierChecksAreCached: Bool { stale == true || !online }
    var supportsV2: Bool { (contract ?? 1) >= 2 }
    var supportsAtelier: Bool { atelier?.version == 1 }

    /// Equal apart from per-read and heartbeat stamps (`fetchedAt`, `lastSeen`,
    /// and Atelier readiness/balance `checkedAt`/`balanceAt`), none of which any
    /// screen displays. Comparing them made each 8 s poll re-render Studio and
    /// rewrite the snapshot cache on disk.
    func sameContent(as other: LAAStudioSnapshot?) -> Bool {
        guard var other else { return false }
        var lhs = self
        lhs.fetchedAt = nil
        lhs.lastSeen = nil
        lhs.atelier = lhs.atelier?.normalizedForContentComparison()
        other.fetchedAt = nil
        other.lastSeen = nil
        other.atelier = other.atelier?.normalizedForContentComparison()
        return other == lhs
    }

    func atelierRequest(id: String, prompt: String, generate: LAAAtelierGenerate) -> LAAStudioRequest? {
        guard let atelier, permitsAtelier(generate), UUID(uuidString: id) != nil,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf16.count <= 6000 else { return nil }
        return .init(id: id, projectId: atelier.projectId,
                     expectedRevision: projects.first { $0.id == atelier.projectId }?.revision ?? 0,
                     prompt: prompt, create: nil, principle: nil, generate: generate)
    }

    func permitsAtelier(_ generate: LAAAtelierGenerate) -> Bool {
        guard let atelier, atelier.permits(generate) else { return false }
        guard generate.kind == "upscale" else { return true }
        return projects.first { $0.id == atelier.projectId }?.assets?.contains {
            $0.id == generate.sourceAssetId && LAAAtelierGenerate.targets(for: $0.kind).contains(generate.target ?? "")
        } == true
    }

    func atelierCreation(id: String, prompt: String, kind: String) -> LAAStudioRequest? {
        guard UUID(uuidString: id) != nil, let mode = atelier?.mediaOptions.first(where: { $0.kind == kind && $0.lane == "studio" }),
              mode.engines.contains(where: \.selectable), let template = mode.template,
              !prompt.isEmpty, prompt.utf16.count <= 6000 else { return nil }
        let title = String((prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? mode.label).prefix(100))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(id: id, projectId: id, expectedRevision: 0, prompt: "\(template)\n\n\(prompt)",
                     create: .init(title: title.isEmpty ? mode.label : title, intent: kind), principle: nil)
    }
}

struct LAAStudioProject: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let revision: Int
    let pages: [LAAStudioPage]
    let assets: [LAAStudioAsset]?
    let syncedAt: String?
    let driveUrl: String?
    let deliveredRevision: Int?
    var kind: String {
        guard let kinds = assets?.map(\.kind), !kinds.isEmpty else { return pages.isEmpty ? "Work" : "Pages" }
        return Set(kinds).count == 1 ? kinds[0].capitalized : "Mixed"
    }
}
enum LAAStudioWorkKind: String, CaseIterable {
    case documents = "Documents", images = "Images", videos = "Video", motion = "Motion"
    case models = "3D", audio = "Audio", mixed = "Mixed", other = "Other"

    init(project: LAAStudioProject) {
        let kinds = Set((project.assets ?? []).map { asset -> Self in
            switch asset.kind.lowercased() {
            case "document", "presentation", "slides", "pdf", "page", "deck", "html": .documents
            case "image", "photo", "illustration", "photoalbum", "svg", "icon": .images
            case "video", "film", "clip": .videos
            case "motion", "animation": .motion
            case "3d", "model", "model3d", "usdz", "glb": .models
            case "audio", "music", "sound", "voice", "sfx": .audio
            default: .other
            }
        })
        if kinds.count > 1 { self = .mixed }
        else { self = kinds.first ?? (project.pages.isEmpty ? .other : .documents) }
    }
}

struct LAAStudioWorkGroup: Identifiable, Equatable {
    let kind: LAAStudioWorkKind
    let projects: [LAAStudioProject]
    var id: LAAStudioWorkKind { kind }

    static func availableKinds(in projects: [LAAStudioProject]) -> [LAAStudioWorkKind] {
        let present = Set(projects.map(LAAStudioWorkKind.init(project:)))
        return LAAStudioWorkKind.allCases.filter { present.contains($0) }
    }

    static func grouped(projects: [LAAStudioProject], kind: LAAStudioWorkKind?) -> [LAAStudioWorkGroup] {
        let filtered = kind.map { selected in projects.filter { LAAStudioWorkKind(project: $0) == selected } } ?? projects
        let byKind = Dictionary(grouping: sortedNewestFirst(filtered), by: LAAStudioWorkKind.init(project:))
        return LAAStudioWorkKind.allCases.compactMap { candidate in
            guard let items = byKind[candidate], !items.isEmpty else { return nil }
            return LAAStudioWorkGroup(kind: candidate, projects: items)
        }
    }

    static func sortedNewestFirst(_ projects: [LAAStudioProject]) -> [LAAStudioProject] {
        let dated: [(project: LAAStudioProject, date: Date)] = projects.map { project in
            (project, project.syncedAt.flatMap { MessageTimestampFormatter.date(from: $0) } ?? .distantPast)
        }
        return dated.sorted { left, right in
            if left.date == right.date { return left.project.id < right.project.id }
            return right.date < left.date
        }.map(\.project)
    }
}

struct LAAStudioWorksPage {
    static let size = 20
    let projects: [LAAStudioProject]
    let index: Int
    let pageCount: Int

    init(projects: [LAAStudioProject], kind: LAAStudioWorkKind?, requestedPage: Int) {
        let filtered = kind.map { kind in projects.filter { LAAStudioWorkKind(project: $0) == kind } } ?? projects
        let sorted = LAAStudioWorkGroup.sortedNewestFirst(filtered)
        pageCount = max(1, (sorted.count + Self.size - 1) / Self.size)
        index = min(max(0, requestedPage), pageCount - 1)
        self.projects = Array(sorted.dropFirst(index * Self.size).prefix(Self.size))
    }
}

struct LAAStudioPage: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let preview: String?
}
struct LAAStudioAsset: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let kind: String
    let url: String?
    let poster: String?
    let unavailable: String?
    let previewOnly: Bool?
    var preparing: Bool? = nil
    var usdz: String? = nil
    var width: Double? = nil
    var height: Double? = nil
    var duration: Double? = nil
    var bytes: Int? = nil
    var originalUrl: String? = nil
    var createdAt: String? = nil
    var requestId: String? = nil
    var creditsUsed: Double? = nil
    var atelier: AtelierMetadata? = nil
    struct AtelierMetadata: Codable, Hashable { var creditsUsed: Double? }

    var exportsPreview: Bool { originalUrl == nil && previewOnly == true }
    var exportPath: String? {
        LAAStudioMedia.bridgePath(originalUrl ?? url, allowed: ["mp4", "mp3", "jpg", "jpeg", "png", "webp"])
    }
    func previewExportDisclosure(dimensions: String?) -> String? {
        guard exportsPreview, let path = exportPath else { return nil }
        let format = URL(fileURLWithPath: path).pathExtension.uppercased()
        // Legacy width/height describe the source, not the viewing copy.
        return "\(format) preview · \(dimensions ?? "Preview dimensions not yet available")"
    }
}
struct LAAStudioPrinciple: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let version: String
    let revision: Int
    let status: String
}
struct LAAStudioRequest: Codable, Equatable {
    struct Creation: Codable, Equatable { let title: String; var intent: String? = nil }
    struct Principle: Codable, Equatable { let id: String; let version: String; let revision: Int }
    let id: String
    let projectId: String
    let expectedRevision: Int
    let prompt: String
    let create: Creation?
    let principle: Principle?
    var generate: LAAAtelierGenerate? = nil
    var fromAtelier: Bool { generate != nil || ["document", "diagram", "web"].contains(create?.intent ?? "") }
}

struct LAAAtelierGenerate: Codable, Equatable {
    static let providers = ["google-ultra", "colab-ultra"]
    static let aspects = ["1:1", "4:5", "16:9", "9:16"]
    static func targets(for kind: String) -> [String] {
        switch kind {
        case "image": ["2k", "4k"]
        case "video": ["4k", "8k"]
        default: []
        }
    }
    let kind: String
    let provider: String
    let aspect: String?
    var stylePack: String? = nil
    var model: String? = nil
    var sourceAssetId: String? = nil
    var target: String? = nil
}

struct LAAAtelierCapability: Codable, Equatable {
    struct Provider: Codable, Equatable, Identifiable {
        let id: String
        let label: String
        let kinds: [String]
        let readiness: String
        let checkedAt: String
        var note: String? = nil
    }
    struct Media: Codable, Equatable, Identifiable {
        let kind: String
        let label: String
        let lane: String
        var needsSource: String? = nil
        let engines: [Engine]
        var id: String { kind }
        var symbol: String {
            switch kind {
            case "image": "photo"
            case "video": "film"
            case "audio": "music.note"
            case "upscale": "arrow.up.left.and.arrow.down.right"
            case "document": "doc.richtext"
            case "diagram": "point.3.connected.trianglepath.dotted"
            default: "globe"
            }
        }
        var template: String? { Self.template(for: kind) }
        static func template(for kind: String) -> String? {
            switch kind {
            case "document": "Author an editable document in Astrantia on the Mac."
            case "diagram": "Author an editable diagram in Astrantia on the Mac."
            case "web": "Author an editable web landing page in Astrantia on the Mac."
            default: nil
            }
        }
    }
    struct Engine: Codable, Equatable, Identifiable {
        struct Model: Codable, Equatable, Identifiable { let id: String; let label: String; let selectable: Bool }
        struct Cost: Codable, Equatable {
            let unit: String
            var note: String? = nil
            var balance: Double? = nil
            var balanceSource: String? = nil
            var balanceAt: String? = nil
        }
        let id: String
        let label: String
        let readiness: String
        let checkedAt: String
        var note: String? = nil
        var models: [Model] = []
        var cost: Cost? = nil
        var selectable: Bool { readiness == "ready" || readiness == "unknown" }
        var mark: String { readiness == "ready" ? "●" : readiness == "unknown" ? "○" : "▲" }
        struct Balance: Equatable { let credits: Double; let isLive: Bool }
        func balance(snapshotCached: Bool) -> Balance? {
            guard cost?.unit == "credits", let amount = cost?.balance, amount.isFinite, amount >= 0 else { return nil }
            return Balance(credits: amount, isLive: !snapshotCached && cost?.balanceSource == "live")
        }
        func selectableModel(_ model: Model, kind: String) -> Bool {
            id == "colab-ultra" && model.selectable && model.id == (kind == "image" ? "chroma1-hd" : kind == "video" ? "wan2.2-ti2v-5b" : "")
        }
    }
    struct StylePack: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        let kinds: [String]
    }
    let version: Int
    let projectId: String
    let providers: [Provider]
    let aspects: [String]
    let stylePacks: [StylePack]
    var media: [Media]? = nil

    /// Copy with per-read probe timestamps cleared so content equality and
    /// Bridge's `studioSnapshotEtag` agree on what changed.
    func normalizedForContentComparison() -> Self {
        let normalizedProviders = providers.map {
            Provider(id: $0.id, label: $0.label, kinds: $0.kinds, readiness: $0.readiness, checkedAt: "", note: $0.note)
        }
        let normalizedMedia = media?.map { item in
            Media(
                kind: item.kind,
                label: item.label,
                lane: item.lane,
                needsSource: item.needsSource,
                engines: item.engines.map { engine in
                    let normalizedCost = engine.cost.map {
                        Engine.Cost(unit: $0.unit, note: $0.note, balance: $0.balance, balanceSource: $0.balanceSource, balanceAt: nil)
                    }
                    return Engine(
                        id: engine.id,
                        label: engine.label,
                        readiness: engine.readiness,
                        checkedAt: "",
                        note: engine.note,
                        models: engine.models,
                        cost: normalizedCost
                    )
                }
            )
        }
        return Self(
            version: version,
            projectId: projectId,
            providers: normalizedProviders,
            aspects: aspects,
            stylePacks: stylePacks,
            media: normalizedMedia
        )
    }

    var mediaOptions: [Media] {
        guard version == 1 else { return [] }
        if let media {
            return media.compactMap { item in
                let allowed = (["image", "video", "audio", "upscale"].contains(item.kind) && item.lane == "direct") ||
                    (item.template != nil && item.lane == "studio")
                guard allowed else { return nil }
                // Magnific retired 2026-12-05 (fup_24642ce99de6): drop even if an older Astrantia snapshot sends it.
                let engines = item.engines.filter { $0.id.lowercased() != "magnific" }
                if item.lane == "direct" && engines.isEmpty { return nil }
                return Media(kind: item.kind, label: item.label, lane: item.lane,
                             needsSource: item.needsSource, engines: engines)
            }
        }
        return ["image", "video"].compactMap { kind in
            let engines = providers.filter { LAAAtelierGenerate.providers.contains($0.id) && $0.kinds.contains(kind) }.map {
                Engine(id: $0.id, label: $0.label, readiness: $0.readiness, checkedAt: $0.checkedAt, note: $0.note)
            }
            return engines.isEmpty ? nil : Media(kind: kind, label: kind.capitalized, lane: "direct", engines: engines)
        }
    }

    func permits(_ generate: LAAAtelierGenerate) -> Bool {
        let kind = generate.kind
        guard let media = mediaOptions.first(where: { $0.kind == kind && $0.lane == "direct" }),
              let engine = media.engines.first(where: { $0.id == generate.provider && $0.selectable }) else { return false }
        let visualOptions = generate.aspect != nil || generate.stylePack != nil || generate.model != nil
        switch kind {
        case "image", "video":
            return LAAAtelierGenerate.providers.contains(engine.id) && generate.sourceAssetId == nil && generate.target == nil &&
                (generate.aspect.map { aspects.contains($0) && LAAAtelierGenerate.aspects.contains($0) } ?? true) &&
                (generate.stylePack.map { id in stylePacks.contains { $0.id == id && $0.kinds.contains(kind) } } ?? true) &&
                (generate.model.map { id in engine.models.contains { $0.id == id && engine.selectableModel($0, kind: kind) } } ?? true)
        case "audio":
            return engine.id == "google-ultra" && !visualOptions && generate.sourceAssetId == nil && generate.target == nil
        case "upscale":
            return ["colab-ultra", "local"].contains(engine.id) && !visualOptions &&
                (generate.sourceAssetId?.wholeMatch(of: #/[a-zA-Z0-9-]{1,100}/#) != nil) &&
                ["2k", "4k", "8k"].contains(generate.target ?? "")
        default: return false
        }
    }
}

struct LAAAtelierWorkItem: Identifiable {
    let projectID: String
    let asset: LAAStudioAsset
    let record: LAAStudioRecord?
    let stamp: String?
    var id: String { "\(projectID):\(asset.id)" }
    var isVideo: Bool { asset.kind == "video" }
    var thumbnail: String? { asset.poster ?? (asset.kind == "image" ? asset.url : nil) }
    var symbol: String { isVideo ? "play.rectangle" : asset.kind == "audio" ? "music.note" : "photo" }
    var creditsUsed: Double? { asset.creditsUsed ?? asset.atelier?.creditsUsed ?? record?.report?.receipt?.creditsUsed }
    var prompt: String { record?.request.prompt ?? asset.name }
    var firstLine: String { prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? asset.name }
    var dimensions: String? {
        guard let width = asset.width, let height = asset.height, width > 0, height > 0 else { return nil }
        return "\(width.formatted(.number.grouping(.never))) × \(height.formatted(.number.grouping(.never)))"
    }
    var duration: String? {
        guard let duration = asset.duration, duration > 0 else { return nil }
        return "\(duration.formatted(.number.precision(.fractionLength(0...1)))) s"
    }

    static func collect(_ snapshot: LAAStudioSnapshot, records: [LAAStudioRecord]) -> [Self] {
        let monthly = #/^atelier-[0-9]{6}$/#
        let legacyName = #/^atl-[0-9a-f]{8}\.(png|jpg|jpeg|webp|mp4|mp3|wav)$/#
        let byID = Dictionary(records.filter { $0.request.generate != nil }.map { ($0.id, $0) },
                              uniquingKeysWith: { $0.updatedAt < $1.updatedAt ? $1 : $0 })
        let byPrefix = Dictionary(grouping: byID.values.filter { $0.request.projectId.wholeMatch(of: monthly) != nil },
                                  by: { $0.id.prefix(8).lowercased() })
        let dated: [(Self, Date)] = snapshot.projects.flatMap { project -> [(Self, Date)] in
            guard project.id.wholeMatch(of: monthly) != nil else { return [] }
            return (project.assets ?? []).compactMap { asset in
                guard ["image", "video", "audio"].contains(asset.kind) else { return nil }
                let record: LAAStudioRecord?
                if let requestID = asset.requestId {
                    record = byID[requestID]
                } else {
                    let name = asset.name.lowercased()
                    guard name.wholeMatch(of: legacyName) != nil else { return nil }
                    let candidates = byPrefix[String(name.dropFirst(4).prefix(8))] ?? []
                    let sameProject = candidates.filter { $0.request.projectId == project.id }
                    let eligible = sameProject.isEmpty ? candidates : sameProject
                    record = eligible.count == 1 ? eligible.first : nil
                }
                let assetDate = asset.createdAt.flatMap { MessageTimestampFormatter.date(from: $0) }
                let stamp = assetDate == nil ? record?.updatedAt : asset.createdAt
                let date = assetDate ?? stamp.flatMap { MessageTimestampFormatter.date(from: $0) } ?? .distantPast
                return (Self(projectID: project.id, asset: asset, record: record, stamp: stamp), date)
            }
        }
        return dated.sorted { left, right in
            left.1 == right.1 ? left.0.id < right.0.id : right.1 < left.1
        }.map(\.0)
    }
}

struct LAAStudioRecord: Codable, Identifiable, Equatable {
    let request: LAAStudioRequest
    let status: String
    let bootId: String?
    let updatedAt: String
    let report: LAAStudioReport?
    var id: String { request.id }
    var awaitingAtelierRecovery: Bool { request.fromAtelier && status == "unreceived" }
    var active: Bool { !awaitingAtelierRecovery && ["bridge_waiting", "queued", "unreceived", "accepted", "running", "importing", "approval"].contains(status) }
    var canStop: Bool { ["bridge_waiting", "queued", "accepted", "running", "approval"].contains(status) }
    var canRequestAgain: Bool { awaitingAtelierRecovery || ["completed", "failed", "expired", "stopped", "interrupted"].contains(status) }

    enum RevisionRoute: Equatable { case classic, atelier, unavailable }
    func revisionRoute(in snapshot: LAAStudioSnapshot?) -> RevisionRoute {
        guard let generate = request.generate else { return .classic }
        return snapshot?.permitsAtelier(generate) == true ? .atelier : .unavailable
    }
    func atelierRevision(id: String, in snapshot: LAAStudioSnapshot) -> LAAStudioRequest? {
        guard revisionRoute(in: snapshot) == .atelier, let generate = request.generate,
              id.lowercased() != request.id.lowercased() else { return nil }
        return snapshot.atelierRequest(id: id, prompt: request.prompt, generate: generate)
    }
}

enum LAAStudioPresentation {
    static func relativeDate(_ stamp: String?, now: Date = Date()) -> String {
        guard let stamp else { return "" }
        guard let date = MessageTimestampFormatter.date(from: stamp) else { return "" }
        return LAADateText.relative(date, now: now)
    }
    static func thumbnail(_ project: LAAStudioProject) -> String? {
        if let preview = project.pages.compactMap(\.preview).first { return preview }
        return project.assets?.compactMap { asset in
            if let poster = asset.poster { return poster }
            if ["image", "photo", "illustration", "photoalbum", "svg", "icon"].contains(asset.kind.lowercased()) {
                return asset.url
            }
            return nil
        }.first
    }
    static func symbol(_ project: LAAStudioProject) -> String {
        switch LAAStudioWorkKind(project: project) {
        case .documents: return "doc.richtext"
        case .images: return "photo"
        case .videos: return "play.rectangle"
        case .motion: return "play.rectangle.on.rectangle"
        case .models: return "cube"
        case .audio: return "waveform"
        case .mixed, .other: return "square.stack.3d.up"
        }
    }
    static func awaitingReview(_ snapshot: LAAStudioSnapshot) -> [LAAStudioProject] {
        let latest = Dictionary(grouping: snapshot.requests, by: { $0.request.projectId })
            .compactMapValues { $0.max { $0.updatedAt < $1.updatedAt } }
        return snapshot.projects.filter { latest[$0.id]?.status == "completed" }
    }

    static func status(_ value: String) -> String {
        switch value {
        case "bridge_waiting": "Queued"
        case "expired": "Expired"
        case "queued": LAACopy.Studio.queued
        case "unreceived": LAACopy.Studio.notReceived
        case "accepted": LAACopy.Studio.accepted
        case "running": LAACopy.Studio.running
        case "importing": "Importing"
        case "approval": LAACopy.Studio.needsApproval
        case "completed": LAACopy.Studio.completed
        case "failed": LAACopy.Studio.failed
        case "stopped": LAACopy.Studio.stopped
        case "interrupted": LAACopy.Studio.interrupted
        default: LAACopy.Studio.unknownStatus
        }
    }
    static func title(for record: LAAStudioRecord, project: LAAStudioProject?) -> String {
        project?.title ?? record.request.create?.title ?? LAACopy.Studio.work
    }
    static func hasDeliverables(_ project: LAAStudioProject) -> Bool {
        LAAStudioMedia.driveURL(project.driveUrl) != nil || project.deliveredRevision != nil ||
            project.pages.contains { LAAStudioMedia.bridgePath($0.preview) != nil } ||
            (project.assets?.contains { LAAStudioMedia.bridgePath($0.url) != nil } ?? false)
    }
}
enum LAAAtelierCraftPhase: Int, Equatable {
    case drafting, composing, refining

    init?(status: String, phase: String?) {
        switch status {
        case "accepted": self = .drafting
        case "running": self = phase == "importing" ? .refining : .composing
        case "importing": self = .refining
        default: return nil
        }
    }
}

struct LAAStudioReport: Codable, Equatable {
    let id: String
    let bootId: String
    let sequence: Int
    let status: String
    let text: String
    let revision: Int?
    let approvals: [LAAStudioApproval]
    let computerCalls: Int?
    var phase: String? = nil
    var receipt: LAAStudioAsset.AtelierMetadata? = nil
}
struct LAAStudioApproval: Codable, Identifiable, Equatable {
    struct Field: Codable, Identifiable, Equatable {
        let name: String
        let title: String
        let type: String
        let required: Bool
        let options: [String]?
        var id: String { name }
    }
    let id: String
    let message: String
    let supported: Bool
    let allowSession: Bool
    let fields: [Field]
}

enum LAAStudioScalar: Codable, Equatable {
    case string(String), number(Double), integer(Int), boolean(Bool)
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let value = try? box.decode(Bool.self) { self = .boolean(value) }
        else if let value = try? box.decode(Int.self) { self = .integer(value) }
        else if let value = try? box.decode(Double.self) { self = .number(value) }
        else { self = .string(try box.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .string(let value): try box.encode(value)
        case .number(let value): try box.encode(value)
        case .integer(let value): try box.encode(value)
        case .boolean(let value): try box.encode(value)
        }
    }
}
struct LAAStudioAction: Codable, Equatable {
    let action: String
    let id: String
    var approvalId: String? = nil
    var accept: Bool? = nil
    var content: [String: LAAStudioScalar]? = nil
    var persist: Bool? = nil
}

enum LAAStudioAnswers {
    static func content(fields: [LAAStudioApproval.Field], raw: [String: String]) -> [String: LAAStudioScalar]? {
        var result: [String: LAAStudioScalar] = [:]
        for field in fields {
            guard let value = raw[field.name], !value.isEmpty else {
                if field.required { return nil }
                continue
            }
            if let options = field.options, !options.contains(value) { return nil }
            switch field.type {
            case "string": guard value.utf16.count <= 4000 else { return nil }; result[field.name] = .string(value)
            case "number": guard let number = Double(value), number.isFinite else { return nil }; result[field.name] = .number(number)
            case "integer": guard let number = Int(value) else { return nil }; result[field.name] = .integer(number)
            case "boolean":
                guard value == "true" || value == "false" else { return nil }
                result[field.name] = .boolean(value == "true")
            default: return nil
            }
        }
        return result
    }
}

enum LAAStudioMedia {
    private static let suffix = #"[A-Za-z0-9-]{1,100}/[a-f0-9]{64}\.(jpg|png|webp|mp4|mp3|glb|pdf|usdz)"#
    static func bridgePath(_ original: String?) -> String? {
        guard let original, matches(original, prefix: "/api/studio/media/") else { return nil }
        return "/v1" + original.dropFirst(4)
    }
    static func bridgePath(_ original: String?, allowed: Set<String>) -> String? {
        guard let path = bridgePath(original), let suffix = path.split(separator: ".").last,
              allowed.contains(String(suffix)) else { return nil }
        return path
    }
    static func bridgePathIsValid(_ path: String) -> Bool { matches(path, prefix: "/v1/studio/media/") }
    private static func matches(_ path: String, prefix: String) -> Bool {
        guard path.hasPrefix(prefix) else { return false }
        return String(path.dropFirst(prefix.count)).range(of: "^" + suffix + "$", options: .regularExpression) != nil
    }
    static func driveURL(_ value: String?) -> URL? {
        guard let value, value.range(of: #"^https://drive\.google\.com/(drive/folders|file/d)/[\w-]{10,200}(/view)?$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: value)
    }
}
#endif
