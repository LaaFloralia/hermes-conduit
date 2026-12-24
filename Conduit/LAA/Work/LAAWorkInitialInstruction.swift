#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// Shared by the iPhone navigation title and Mac pane heading: the session
/// name and the instruction it was created with, each selectable and copyable.
struct LAAWorkInitialInstruction: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    let sessionID: String
    let sessionName: String
    /// The Session and the projects it can move to; nil hides the project row.
    var session: LAAWorkSession? = nil
    var projects: [LAAWorkProject] = []
    var onMoved: (LAAWorkSession) -> Void = { _ in }
    @State private var moved: LAAWorkSession?
    @State private var moveFailure: String?
    @State private var moving = false
    struct Instruction: Decodable {
        let prompt: String
        let createdAt: String
        let source: String

        private enum CodingKeys: String, CodingKey { case text, createdAt, source }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // Resolve once, before rendering. Selection and Copy use the same string.
            prompt = LAAWorkInitialInstruction.cleanText(try values.decode(String.self, forKey: .text))
            createdAt = try values.decode(String.self, forKey: .createdAt)
            source = try values.decode(String.self, forKey: .source)
        }
    }
    struct Response: Decodable { let instruction: Instruction? }
    @State private var response: Response?
    @State private var failed = false
    @State private var copied: Copied? = nil
    private enum Copied { case name, instruction }

    /// Mirror Bridge `ownerText(_:)`: peel only known delivery preambles and
    /// line-bounded wrapper blocks at the edges, unwrap enclosing `<user_request>`
    /// or `<session_interaction>` / `<Session Interaction>` envelopes, and keep
    /// raw text verbatim when unwrapped or when stripping would leave nothing.
    nonisolated static func cleanText(_ raw: String) -> String {
        let normalized = raw.contains("\r\n") ? raw.replacingOccurrences(of: "\r\n", with: "\n") : raw
        var current = normalized[...]
        while true {
            var next = stripDeliveryPreamble(current)
            next = stripLeadingWrapper(next)
            next = stripTrailingWrapper(next)
            next = unwrapEnvelope(next)
            if next == current { break }
            current = next
        }
        guard current != normalized[...], !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return raw
        }
        return String(current)
    }

    private nonisolated static let wrapperTag =
        #/(?i)<(?:(?<openName>orchestrator_preset|project_instructions|project_files|initial_instruction|paseo-system|session[_ ]interaction)(?:\s[^>]*)?|\/(?<closeName>orchestrator_preset|project_instructions|project_files|initial_instruction|paseo-system|session[_ ]interaction))>/#
    private nonisolated static let envelopeTag =
        #/(?i)<(?:(?<openName>user_request|session[_ ]interaction)(?:\s[^<>]*)?|\/(?<closeName>user_request|session[_ ]interaction))>/#
    private nonisolated static let deliveryPreamble =
        #/(?s)^(?:Origin \/ owner: laa-bridge\n.*?\n\n|Working directory: [^\n]* — use this absolute path[^\n]*\n\n)\n*/#

    private nonisolated static func isSessionEnvelope(_ lowerName: String) -> Bool {
        lowerName == "session_interaction" || lowerName == "session interaction"
    }

    private nonisolated static func stripDeliveryPreamble(_ text: Substring) -> Substring {
        guard let match = text.prefixMatch(of: deliveryPreamble) else { return text }
        return text[match.range.upperBound...]
    }

    private nonisolated static func stripLeadingWrapper(_ text: Substring) -> Substring {
        guard let open = text.prefixMatch(of: wrapperTag), let rawName = open.openName else { return text }
        let tagName = rawName.lowercased()
        let sessionEnvelope = isSessionEnvelope(tagName)
        var depth = 1
        var cursor = open.range.upperBound
        while cursor < text.endIndex, let match = text[cursor...].firstMatch(of: wrapperTag) {
            cursor = match.range.upperBound
            let matchName = (match.openName ?? match.closeName)?.lowercased()
            guard matchName == tagName else { continue }
            depth += match.openName != nil ? 1 : -1
            if depth == 0 {
                let tail = text[match.range.upperBound...]
                if sessionEnvelope && tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
                if let boundary = tail.prefixMatch(of: #/^[ \t]*(?:\n+|$)/#) {
                    return tail[boundary.range.upperBound...]
                }
                return text
            }
        }
        return text
    }

    private nonisolated static func stripTrailingWrapper(_ text: Substring) -> Substring {
        let trailingClose = #/(?i)<\/(?<name>orchestrator_preset|project_instructions|project_files|initial_instruction|paseo-system|session[_ ]interaction)>[ \t\n]*$/#
        guard let closeMatch = text.firstMatch(of: trailingClose) else { return text }
        let targetTag = closeMatch.name.lowercased()
        let sessionEnvelope = isSessionEnvelope(targetTag)
        let prefix = text[..<closeMatch.range.lowerBound]
        var stack: [String.Index] = []
        for match in prefix.matches(of: wrapperTag) {
            let matchName = (match.openName ?? match.closeName)?.lowercased()
            guard matchName == targetTag else { continue }
            if match.openName != nil { stack.append(match.range.lowerBound) }
            else if !stack.isEmpty { _ = stack.popLast() }
        }
        guard let openStart = stack.popLast() else { return text }
        let before = text[..<openStart]
        if sessionEnvelope && before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        if before.isEmpty { return text[text.endIndex...] }
        guard let endBoundary = before.firstMatch(of: #/\n+[ \t]*$/#) else { return text }
        return before[..<endBoundary.range.lowerBound]
    }

    private nonisolated static func unwrapEnvelope(_ text: Substring) -> Substring {
        let outer = text.drop(while: \.isWhitespace)
        var trimmed = outer
        while trimmed.last?.isWhitespace == true { trimmed.removeLast() }
        guard let open = trimmed.prefixMatch(of: envelopeTag), let rawOpen = open.openName else { return text }
        let openName = String(rawOpen)
        let tagName = openName.lowercased()
        let isUserRequest = tagName == "user_request"
        let allMatches = trimmed.matches(of: envelopeTag)
        var depth = 0
        var closingRange: Range<String.Index>?
        for match in allMatches {
            guard let rawMatchName = match.openName ?? match.closeName else { continue }
            let same = isUserRequest ? String(rawMatchName) == openName : rawMatchName.lowercased() == tagName
            guard same else { continue }
            depth += match.openName != nil ? 1 : -1
            if depth == 0 {
                if match.range.upperBound != trimmed.endIndex { return text }
                closingRange = match.range
                break
            }
        }
        guard depth == 0, let closeRange = closingRange else { return text }
        var inner = trimmed[open.range.upperBound..<closeRange.lowerBound]
        if inner.first == "\n" { inner = inner.dropFirst() }
        if inner.last == "\n" { inner = inner.dropLast() }
        return inner
    }

    /// The project the Session is in, and 「プロジェクトを変更」.
    @ViewBuilder private func projectRow(_ current: LAAWorkSession) -> some View {
        Text(verbatim: "Project").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
        HStack(spacing: LAASpacing.x2) {
            Text(verbatim: projects.first { $0.id == current.projectId }?.name ?? "Unknown")
                .laaTextStyle(.body)
                .accessibilityIdentifier("work.initialInstruction.project")
            Spacer(minLength: 0)
            if moving { ProgressView() }
            LAAWorkProjectMoveMenu(session: current, projects: projects) { project in
                Task { await move(current, to: project) }
            }
            .disabled(moving)
        }
        if let moveFailure {
            Text(verbatim: moveFailure).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
        }
    }

    @MainActor private func move(_ current: LAAWorkSession, to project: LAAWorkProject) async {
        moving = true; defer { moving = false }
        do {
            let updated = try await LAAWorkSessionProjects.move(current, to: project, bridge: bridge)
            moved = updated; moveFailure = nil
            onMoved(updated)
        } catch {
            moveFailure = LAAWorkSessionProjects.failure(error)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x4) {
                    Text(verbatim: "Name").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                    Text(verbatim: sessionName)
                        .laaTextStyle(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("work.initialInstruction.name")
                    copyButton(.name, value: sessionName, label: "Copy Name")
                        .accessibilityIdentifier("work.initialInstruction.copyName")
                    if let current = moved ?? session {
                        Divider()
                        projectRow(current)
                    }
                    Divider()
                    Text(verbatim: "First Prompt").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                    if let instruction = response?.instruction {
                        Text(verbatim: "作成日時: " + createdAt(instruction.createdAt)).laaTextStyle(.note)
                        Text(verbatim: "作成経路: " + sourceName(instruction.source)).laaTextStyle(.note)
                        Text(verbatim: instruction.prompt)
                            .laaTextStyle(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("work.initialInstruction.text")
                        copyButton(.instruction, value: instruction.prompt, label: "Copy First Prompt")
                            .accessibilityIdentifier("work.initialInstruction.copy")
                    } else if response != nil {
                        Text(verbatim: "No History").laaTextStyle(.body)
                    } else if failed {
                        Text(verbatim: "最初の指示が応答しません。Macとの接続を確認してください。").laaTextStyle(.body)
                        Button("Retry") { Task { await load() } }
                    } else {
                        ProgressView()
                    }
                }
                .padding(LAASpacing.x6)
            }
            .background(LAAColor.background)
            .foregroundStyle(LAAColor.text)
            .navigationTitle(Text(verbatim: "First Prompt"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { LAAChromeToolbarItem(placement: .confirmationAction) {
                LAACloseButton { dismiss() }.accessibilityIdentifier("work.initialInstruction.done")
            } }
        }
        .tint(LAAColor.link)
        .task(id: sessionID) { await load() }
    }

    private func copyButton(_ kind: Copied, value: String, label: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            copied = kind
        } label: {
            Label { Text(verbatim: copied == kind ? String(localized: "Copied") : String(localized: "Copy")) } icon: { LAASymbol("doc.on.doc") }
        }
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .accessibilityLabel(Text(verbatim: copied == kind ? "Copied" : label))
    }

    private func createdAt(_ value: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        return date?.formatted(date: .abbreviated, time: .shortened) ?? value
    }

    private func sourceName(_ value: String) -> String {
        switch value {
        case "Bridge": "LAAアプリ"
        case "Work / recovered history": "Work（履歴から取得）"
        default: value
        }
    }

    @MainActor private func load() async {
        failed = false
        do { response = try await bridge.read("/v1/sessions/\(sessionID)/initial-instruction") }
        catch { failed = true }
    }
}
#endif
