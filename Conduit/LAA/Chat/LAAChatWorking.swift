#if LAA_BUILD
import SwiftUI

/// One projection for both edges. A standalone ChatView (no V2 heading),
/// a custom group's addressee and a call keep the original composer readout.
struct LAAChatTurn: Equatable {
    let speaker: String?
    let motion: LAAStaffMotionState
    let status: LAAWorkingStatus?
    let header: LAAWorkingStatus?

    init(status: LAAWorkingStatus?, speaker: String? = nil, motion: LAAStaffMotionState,
         hasHeader: Bool, onCall: Bool = false, toolName: String? = nil) {
        self.status = status
        self.speaker = speaker
        self.motion = motion
        guard hasHeader, !onCall, var readout = status else { header = nil; return }
        // Use only the category, never an untrusted tool name, command or output.
        if let toolName {
            readout.word = HermesTurnCopy.toolKey(HermesToolCategory(toolName: toolName))
        } else if readout.children.contains(where: { $0.state == .running || $0.state == .waiting }) {
            readout.word = HermesTurnCopy.toolKey(.agents)
        }
        // A turn has exactly one clock. When agents fan out, it belongs
        // beside the count and the action for opening their live output.
        if !readout.children.isEmpty { readout.startedAt = nil }
        header = readout
    }

    var composer: LAAWorkingStatus? {
        guard header != nil else { return status }
        guard var agents = status, !agents.children.isEmpty else { return nil }
        agents.agentsOnly = true
        return agents
    }

    func bottomRoom(typeSize: DynamicTypeSize) -> CGFloat {
        guard let composer else { return 1 }
        return LAAWorkingControlMetrics.coverage(children: composer.children.count, typeSize: typeSize)
    }
}

extension EnvironmentValues {
    @Entry var laaChatTurn: LAAChatTurn? = nil
}

/// Chat's side of the working control: what the pill says while a turn runs,
/// built from what the chat already knows (the turn state, its start, the
/// running tool, the delegate agents Hermes reports for this conversation).
@MainActor
enum LAAChatWorking {
    /// What Chat says while a reply runs and no tool is running, for a
    /// profile with no words of its own (unknown, or none read yet).
    static let thinking = LAAStaffThinking.fallback
    /// While a tool runs, whoever answers (never mixed with an employee's words).
    static let toolRunning = "Working"

    static func classifyTool(_ toolName: String?, input: String? = nil) -> LAAStaffMotionState {
        let trimmedTool = toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let classificationText = trimmedTool.isEmpty
            ? (input?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            : trimmedTool
        guard !classificationText.isEmpty else { return .thinking }
        let lowered = classificationText.lowercased()
        let researchKeywords = [
            "search", "research", "browse", "fetch", "web", "brain", "read", "grep", "glob", "find",
            "lookup", "inspect", "query", "list", "view", "x-fetch", "note", "youtube", "docs", "knowledge",
        ]
        return researchKeywords.contains(where: lowered.contains) ? .researching : .tool
    }

    static func motionState(isBusy: Bool, toolRunning: Bool, failed: Bool = false, runningToolName: String? = nil) -> LAAStaffMotionState {
        if failed { return .error }
        guard isBusy else { return .idle }
        if let runningToolName, !runningToolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return classifyTool(runningToolName)
        }
        return toolRunning ? .tool : .thinking
    }

    /// Resolve the attributed speaker and clock once, above both the inset
    /// and the composer. The All Staff carousel is never a routing input.
    static func turn(in app: AppState, groups: LAAGroupsStore, headerCalls: LAAEmployeeCallCoordinator? = nil) -> LAAChatTurn {
        // Match laaActiveGroup's profile gate, resolving the listing and live
        // speaker against the same store and conversation identity.
        let ids = app.laaActiveSessionIDs
        let group = AppState.profilesMatch(app.conversationIdentityProfile, LAAGroup.monet)
            ? groups.group(forSessionIDs: ids) : nil
        let speaker = group == nil ? nil : groups.liveSpeaker(forSessionIDs: ids)
        let failed = app.laaActiveTurnFailure != nil
        let hasActiveDelegate = app.delegateAgents.contains(where: { $0.status.isActive })
        guard app.isConnected, app.turnState != .reconnecting, !failed, !app.showsOfflineChatCopy, !app.showsPendingNewChat,
              app.activeRoomSurface == nil, app.isBusy || speaker != nil || hasActiveDelegate else {
            return LAAChatTurn(status: nil, motion: failed ? .error : .idle, hasHeader: false)
        }
        // Autonomous replies can arrive long after the last user message.
        // The clock and settled-agent cutoff must advance together, never
        // jump back to that old message when sessionBusy finally arrives.
        let userStart = ChatView.turnStart(in: app.messages)
        let groupStart = speaker == nil ? nil : groups.liveTurnStartedAt
        let start: Date?
        if let userStart, let groupStart {
            start = userStart < groupStart ? groupStart : userStart
        } else {
            start = userStart ?? groupStart
        }
        // A scoped group speaker may start before sessionBusy arrives.
        let tool = ChatView.runningTool(in: app.messages)
        let delegate = app.delegateAgents.first { $0.status.isActive && $0.currentTool != nil }
        let name = tool?.name ?? delegate?.currentTool
        let toolActive = tool != nil || app.delegateAgents.contains(where: { $0.status.isActive })
        let motion = motionState(isBusy: true, toolRunning: toolActive, runningToolName: name)
        let status = Self.status(isBusy: true, startedAt: start, toolRunning: tool != nil, agents: app.delegateAgents,
                                 profile: speaker ?? group?.main ?? app.conversationIdentityProfile)
        let call = headerCalls?.snapshot?.context
        let onCall = call?.profile == app.conversationIdentityProfile && call?.conversationID == app.activeSessionId
        return LAAChatTurn(status: status, speaker: speaker, motion: motion,
                           hasHeader: headerCalls != nil && group?.isAllStaff != false, onCall: onCall, toolName: name)
    }

    /// The pill's state. With no tool running an employee's chat says that
    /// employee's word for this wait (LAAStaffThinking, D-01 2026-11-26),
    /// the same one through the whole wait; a tool running says Working.
    static func status(isBusy: Bool, startedAt: Date?, toolRunning: Bool,
                       agents: [DelegateAgentActivity], profile: String? = nil,
                       words: LAAStaffThinking = .shared) -> LAAWorkingStatus? {
        guard isBusy else { return nil }
        let word: String
        if toolRunning {
            word = Self.toolRunning
        } else if let profile {
            word = LAAStaffThinking.sanitizeWord(words.word(profile: profile))
        } else {
            word = thinking
        }
        return LAAWorkingStatus(word: word, startedAt: startedAt, orb: toolRunning ? .tool : .thinking,
                                children: children(agents, since: startedAt))
    }

    /// The transcript's typing row with no tool running: an employee's chat
    /// says the pill's word for this wait (the same hold); a chat with no
    /// words of its own keeps 考え中.
    static func rowPhrase(profile: String?, words: LAAStaffThinking = .shared) -> String {
        guard let profile, words.words(forProfile: profile) != nil else { return LAACopy.chatThinking }
        return LAAStaffThinking.sanitizeWord(words.word(profile: profile))
    }

    /// The turn's children: every agent still queued or running, and the
    /// ones that settled during this turn.
    static func children(_ agents: [DelegateAgentActivity], since start: Date?) -> [LAAWorkingChild] {
        agents.filter { agent in
            if agent.status.isActive { return true }
            guard let start else { return false }
            return agent.updatedAt.timeIntervalSince(start) > 0
        }
        .map(child)
    }

    static func child(_ agent: DelegateAgentActivity) -> LAAWorkingChild {
        let state: LAAWorkingChild.State
        switch agent.status {
        case .running: state = .running
        case .queued: state = .waiting
        case .failed, .interrupted: state = .failed
        case .completed: state = .done
        }
        let title = agent.goal.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let preview: String? = {
            if let summary = agent.summary, !summary.isEmpty { return summary }
            return agent.stream.last?.text
        }()
        return LAAWorkingChild(
            id: agent.id,
            title: title.isEmpty ? "Agent" : title,
            state: state,
            meta: agent.model.map(LAAWorkSessionStyle.displayModel),
            preview: state == .running ? agent.currentTool : preview,
            startedAt: nil,
            // Its live output is readable only for an agent Hermes named.
            resolvable: agent.hasGatewayID && !agent.sessionId.isEmpty
        )
    }
}

/// The chat's composer with the working pill and the jump button floating
/// above it. It observes the scroll chrome on its own, so leaving the latest
/// message redraws this cluster and not the transcript.
struct LAAChatWorkingBar<Composer: View>: View {
    @ObservedObject var chrome: ChatScrollChrome
    let status: LAAWorkingStatus?
    let jump: () -> Void
    let open: (LAAWorkingChild) -> Void
    @ViewBuilder let composer: Composer
    @State private var showingChildren = false

    var body: some View {
        LAAWorkingCluster(status: status, showsJump: chrome.inputs.showsJumpToLatest, jump: jump,
                          openChildren: openChildren, identifier: "chat.working") { composer }
            .sheet(isPresented: $showingChildren) {
                LAASubagentSheet(children: status?.children ?? [], open: { child in
                    showingChildren = false
                    open(child)
                }, done: { showingChildren = false })
            }
    }

    /// One child opens itself; two or more open the list.
    private func openChildren() {
        guard let children = status?.children, !children.isEmpty else { return }
        if children.count == 1 {
            if children[0].resolvable { open(children[0]) }
        } else {
            showingChildren = true
        }
    }
}
#endif
