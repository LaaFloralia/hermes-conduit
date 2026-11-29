#if LAA_BUILD
import Foundation

enum LAASearchDomain: String, CaseIterable, Codable, Hashable, Identifiable {
    case staff, chat, session, decision, project, task, doc, driveWorkspace, driveUltra, calendar, studio
    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "drive_workspace": self = .driveWorkspace
        case "drive_ultra": self = .driveUltra
        default:
            guard let domain = LAASearchDomain(rawValue: value) else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown search domain")) }
            self = domain
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }

    var wireValue: String {
        switch self {
        case .driveWorkspace: return "drive_workspace"
        case .driveUltra: return "drive_ultra"
        default: return rawValue
        }
    }

    var displayTitle: String {
        switch self {
        case .staff: return LAASearchCopy.staff
        case .chat: return LAASearchCopy.chat
        case .session: return LAASearchCopy.session
        case .decision: return LAASearchCopy.decision
        case .project: return LAASearchCopy.project
        case .task: return LAASearchCopy.task
        case .doc: return LAASearchCopy.doc
        case .driveWorkspace: return LAASearchCopy.driveWorkspace
        case .driveUltra: return LAASearchCopy.driveUltra
        case .calendar: return LAASearchCopy.calendar
        case .studio: return LAASearchCopy.studio
        }
    }

    var systemImage: String {
        switch self {
        case .staff: return "person.crop.circle"
        case .chat: return "bubble.left.and.bubble.right"
        case .session: return "terminal"
        case .decision: return "checkmark.circle"
        case .project: return "folder"
        case .task: return "checklist"
        case .doc: return "doc.text"
        case .driveWorkspace, .driveUltra: return "externaldrive"
        case .calendar: return "calendar"
        case .studio: return "sparkles.rectangle.stack"
        }
    }
}

struct LAASearchResultItem: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let domain: LAASearchDomain
    let title: String
    let subtitle: String
    let snippet: String
    let ref: String?
    let link: String
    let updatedAt: String?
    let localOnly: Bool
    let restricted: Bool
    let score: Double
}

struct LAASearchResultGroup: Identifiable, Codable, Equatable {
    let domain: LAASearchDomain
    let label: String
    let total: Int
    let items: [LAASearchResultItem]
    var id: LAASearchDomain { domain }
}

enum LAASearchViewState: Equatable {
    case empty, typing, results, noResults, offline, error(String)
}

struct LAASearchPayload: Codable, Equatable {
    let query: String
    let normalizedQuery: String
    let tookMs: Int
    let groups: [LAASearchResultGroup]
    let degradedDomains: [String]
    let alstroemeriaUrl: String?
}

struct LAASearchEnvelope: Codable, Equatable {
    let data: LAASearchPayload
}
#endif
