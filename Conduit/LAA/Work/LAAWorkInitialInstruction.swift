#if LAA_BUILD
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

    /// Peel complete delivery blocks only at the edges. Pair tags rather than
    /// matching across the body: a quoted block in the prompt is user content.
    nonisolated static func cleanText(_ raw: String) -> String {
        let tag = #/(?i)<(?<close>/?)(?<name>project_instructions|project_files|orchestrator_preset|initial_instruction|paseo-system|session_interaction|user_request)(?:\s[^<>]*)?>/#
        let preamble = #/(?i)(?:origin\h*/\h*owner:\h*laa-bridge(?=\s|$)|client request id:\h*laa-bridge-|working directory:).*/#
        typealias Span = Range<String.Index>
        var openings: [String: [Span]] = [:]
        var prefixes: [String.Index: String.Index] = [:]
        var suffixes: [String.Index: String.Index] = [:]
        var requests: [Span: Span] = [:]
        for match in raw.matches(of: tag) {
            let name = match.name.lowercased()
            if match.close.isEmpty {
                openings[name, default: []].append(match.range)
            } else if let start = openings[name]?.popLast() {
                if name == "user_request" {
                    requests[start.lowerBound..<match.range.upperBound] = start.upperBound..<match.range.lowerBound
                } else {
                    prefixes[start.lowerBound] = match.range.upperBound
                    suffixes[match.range.upperBound] = start.lowerBound
                }
            }
        }

        var text = raw[...]
        var stripped = false
        while true {
            text = text.drop(while: \.isWhitespace)
            while text.last?.isWhitespace == true { text.removeLast() }
            if let request = requests[text.startIndex..<text.endIndex] {
                text = text[request]
            } else if let end = prefixes[text.startIndex], end <= text.endIndex {
                text = text[end...]
            } else if let start = suffixes[text.endIndex], start >= text.startIndex {
                text = text[..<start]
            } else if let line = text.prefixMatch(of: preamble) {
                text = text[line.range.upperBound...]
            } else {
                return stripped && !text.isEmpty ? String(text) : raw
            }
            stripped = true
        }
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
            Label(copied == kind ? String(localized: "Copied") : String(localized: "Copy"), systemImage: "doc.on.doc")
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
