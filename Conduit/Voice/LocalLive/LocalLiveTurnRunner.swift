//
//  LocalLiveTurnRunner.swift
//  Conduit
//
//  A Local Live call's turns, run as Hermes chat turns. The speech server
//  asks for each reply through the plugin (`conduit.turn`); the words go to
//  the call's chat as a spoken turn, and Hermes' reply streams back as it
//  is written, for the server to speak.
//
//  One turn at a time, as the plugin sends them. A turn that arrives while
//  Hermes is still on the last one (the user spoke again) goes into that
//  reply as a correction, which keeps its work so far, rather than starting
//  a second turn the chat couldn't take. Hermes restarts the reply's step
//  for each correction and gives up on the turn past a few, so once a step
//  took `correctionsPerStep` the next words wait as the chat's next turn
//  (Hermes' Queue) instead, and the call follows that turn. Words spoken
//  while the chat runs a turn that isn't the call's wait the same way, and
//  the call says so rather than dropping them. A cancelled turn only stops
//  being spoken: Hermes' reply still lands in the chat.
//
//  A reply that is only a silence marker (NO_REPLY, [SILENT]) is never
//  said: the call stays quiet instead of reading the token out. Nor is a
//  Hermes notice for a turn that ended without an answer ("⚠️ No reply:
//  …", "Operation interrupted…"), which Hermes sends as the reply's text:
//  the call follows the turn Hermes queued for the user's last correction,
//  or says in its own words that the reply stopped and the user can ask it
//  to go on, instead of reading English machinery out in a staff voice.
//
//  What the reply writes to be seen (a table, code, links) isn't spoken:
//  unless Hermes showed it with `conduit_show`, it goes on the call's
//  screen when the reply ends (SpokenVisualSplitter).
//

import Foundation
#if LAA_BUILD
import Combine
#endif

@MainActor
final class LocalLiveTurnRunner {
    /// A chat a turn runs in: its live runtime, and the bot profile a Bot
    /// Chat lives in (nil for the profile in use).
    struct Chat: Equatable {
        var runtimeID: String
        var profile: String? = nil
        /// Busy bit from the same active-list row that resolved the runtime.
        var isRunning: Bool? = nil
    }

    enum Submission: Equatable {
        /// Hermes started the turn on this runtime.
        case started(runtimeID: String)
        /// A turn got to the chat first: Hermes runs the words as the turn
        /// after it, which the call follows.
        case queued(runtimeID: String)
        /// Hermes took the words without starting a turn for them; the call
        /// says `message` instead.
        case notStarted(message: String)
    }

    /// What Hermes did with words sent to wait for the turn running in the
    /// chat (Hermes' Queue).
    enum Queued: Equatable {
        /// They run as the chat's next turn, once the running one ends.
        case queued
        /// Nothing ran there any more: they started a turn of their own.
        case started(runtimeID: String)
        /// Hermes put them into the running turn's reply instead.
        case joined
    }

    struct Backend {
        /// The chat the next turn runs in, live: the call's chat (resumed
        /// when it isn't), or one made for a call that has none.
        var resolveChat: @MainActor () async throws -> Chat
        /// Whether a turn (typed, or from another device) runs there now.
        /// Throws when that can't be read: the words aren't sent then, so a
        /// typed turn is never steered.
        var isBusy: @MainActor (_ chat: Chat) async throws -> Bool
        /// Sends `text` as the chat's next spoken turn. Throws
        /// `VoiceThreadBusyError` when a turn got there first.
        var submit: @MainActor (_ chat: Chat, _ text: String) async throws -> Submission
        /// Puts `text` into the reply running on `runtimeID`.
        var redirect: @MainActor (_ runtimeID: String, _ text: String) async throws -> VoiceRedirectResult
        /// Sends `text` as the chat's next spoken turn, to run after the
        /// turn running there now (Hermes' Queue). Nil where words can't
        /// wait in the chat: the call then says the chat is busy.
        var queue: (@MainActor (_ chat: Chat, _ text: String) async throws -> Queued)? = nil
        /// Answers the one card waiting on the user when `text` is a plain
        /// yes or no to it; true when it did.
        var answerWaiting: @MainActor (_ text: String) async -> Bool = { _ in false }
        /// Answers the approval the followed reply waits on ("once" or
        /// "deny"); true when Hermes took it.
        var respondToApproval: @MainActor (_ approval: ApprovalActivity, _ choice: String, _ profile: String?) async -> Bool
            = { _, _, _ in false }
        /// Answers one question of the clarify the followed reply waits on
        /// (`questionID` nil for a single question; `answer` nil leaves one
        /// of a form blank); the card as it stands after, or nil when
        /// Hermes didn't take it.
        var respondToClarify: @MainActor (_ clarify: ClarifyActivity, _ questionID: String?, _ answer: String?) async -> ClarifyActivity?
            = { _, _, _ in nil }
        /// Immediately interrupts an in-flight Hermes spoken reply on barge-in
        /// so the owner's new instruction starts cleanly without waiting behind stale speech.
        var interrupt: (@MainActor (_ runtimeID: String, _ profile: String?) async -> Bool)? = nil
        /// Handles deterministic local voice commands (e.g. explicit chat transcript export)
        /// directly and returns the spoken confirmation line, or nil to continue to Hermes.
        var handleLocalCommand: (@MainActor (_ text: String) async -> String?)? = nil
    }

    var onDelta: (@MainActor (_ turnID: String, _ text: String) -> Void)?
    var onDone: (@MainActor (_ turnID: String) -> Void)?
    var onReplyDelta: (@MainActor () -> Void)?
    var onProgress: (@MainActor () -> Void)?
    var onAcknowledgement: (@MainActor (_ text: String) -> Void)?
    /// Puts what a reply wrote to be seen on the call's screen; false when
    /// there's no screen to put it on.
    var onVisual: (@MainActor (_ markdown: String) -> Bool)?

    private let backend: Backend

    /// The plugin's open turn, still waiting for its words.
    private var turn: (id: String, spoke: Bool)?
    /// The Hermes reply the call follows, from its send until it ends.
    private struct Reply {
        let token = UUID()
        var runtimeID: String
        /// A correction is on its way to Hermes: its marker or the reply's
        /// end can arrive before Hermes answers the redirect.
        var correcting = false
        /// The completion that arrived while correcting, until Hermes says
        /// what it did with the words.
        var heldCompletion: String??
        /// A correction went into it: the marker for the words it cut off
        /// isn't its end.
        var skipsInterruption = false
        /// Corrections Hermes queued behind it: the current reply's end
        /// isn't the one the call waits for.
        var skipsCompletions = 0
        /// The command approval the reply is paused on, which the user's
        /// next yes or no answers.
        var waitingApproval: ApprovalActivity?
        /// The question the reply is paused on, which the user's next words
        /// answer.
        var waitingQuestion: ClarifyActivity?
        /// The profile of the chat it runs in.
        var profile: String?
        /// Corrections Hermes took into it since its model last finished a
        /// step (a tool call, interim words): Hermes restarts the step for
        /// each and ends the turn past its limit.
        var correctionsThisStep = 0
        /// A tool event isn't evidence the requested action succeeded or failed.
        var sawToolActivity = false
        /// Its words wait to run as the chat's next turn: until that turn
        /// starts, the turn running there isn't this reply, and its end
        /// isn't this reply's.
        var waitsForStart = false
        /// While it waits: whether the running turn is the call's own reply,
        /// which goes on being said. Another turn (typed, or from another
        /// device) is never said.
        var speaksRunning = false
        /// The call already said its words wait, so more words joining them
        /// don't say it again.
        var saidQueued = false
        /// It failed after corrections, and waits for the turn Hermes runs
        /// for the words it couldn't fit: the user's own.
        var awaitsFollowUp = false
    }
    private var reply: Reply? {
        didSet {
            #if LAA_BUILD
            if oldValue?.token != reply?.token { activityChanged.send() }
            #endif
        }
    }
    /// Gives a reply that failed after corrections a moment to come back
    /// as the turn Hermes runs for the words it couldn't fit.
    private var graceTask: Task<Void, Never>?
    private let followUpGrace: Duration
    /// The open turn's reply so far, held while it could still be only a
    /// silence marker ("NO" on the way to "NO_REPLY").
    private var heldSilence = ""
    /// The open turn's reply was said: nothing more is held back.
    private var releasedSilence = false
    /// The open turn's reply turned out to be a Hermes notice: none of it is
    /// said.
    private var suppressingNotice = false
    /// The open turn's words, with what's to be seen kept out.
    private var splitter = SpokenVisualSplitter()
    /// Hermes showed something with `conduit_show` while answering the
    /// open turn: what its reply writes isn't shown again.
    private var showedCard = false
    /// What the open turn said so far ends a line (or nothing was said).
    private var endedLine = true
    private var task: Task<Void, Never>?
    /// In-flight barge-in interrupt sent to Hermes so the next spoken instruction
    /// starts on a clean idle turn instead of racing the stale reply.
    private var bargeInInterruptTask: Task<Void, Never>?
    /// Bumped by every new turn and reset, so older work stops at its next step.
    private var generation = 0
    #if LAA_BUILD
    private var receivedTurnIDs = Set<String>()
    let activityChanged = PassthroughSubject<Void, Never>()
    private var receipt = LocalLiveReceipt() { didSet { activityChanged.send() } }
    var allStaffOutcome: LocalLiveReceipt.Outcome? { receipt.outcome }

    @discardableResult
    private func finishReceipt() -> Bool {
        guard let outcome = receipt.outcome, outcome != .read, let turn else { return false }
        reply = nil
        receipt.seal()
        say(receipt.outcome?.line ?? Self.errorLine, to: turn.id, generation: generation)
        return true
    }
    #endif

    private var progressTask: Task<Void, Never>?
    private var progressSuppressed = false
    private let progressDelay: Duration
    static let progressLine = "確認しています。"
    // A neutral cue, never a claim that a request was accepted. Don't inspect tool payloads.
    private static let workTools: Set<String> = [
        "laa_personal_agent", "laa_all_staff", "laa_ref", "laa_requirement_flow", "laa_monet_handoff", "laa_group_invite"
    ]
    private static let progressTools: Set<String> = [
        "brain_search", "mcp__laa_brain__brain_search", "mcp__laa_brain__brain_read",
        "search_files", "read_file", "web_search", "web_extract",
        "terminal", "conduit_settings", "session_search"
    ]

    init(backend: Backend, followUpGrace: Duration = .seconds(4), progressDelay: Duration = .milliseconds(1800)) {
        self.progressDelay = progressDelay
        self.backend = backend
        self.followUpGrace = followUpGrace
    }

    /// Corrections one step of a reply takes before the user's next words
    /// wait as the chat's next turn instead. Below Hermes' own limit (three
    /// restarts since the model last answered), with room for a restart
    /// Hermes makes itself.
    static let correctionsPerStep = 2

    /// Whether a reply is still being followed (for tests and the trace).
    var isFollowingReply: Bool { reply != nil }
    /// Whether a correction is still on its way to Hermes (for tests).
    var isCorrecting: Bool { reply?.correcting == true }
    /// Whether the followed reply's words wait for the chat's running turn
    /// (for tests).
    var isWaitingForTurn: Bool { reply?.waitsForStart == true }

    func start(turnID: String, text: String) {
        #if LAA_BUILD
        // A reconnect may replay the final transcription with the same ID.
        guard !turnID.isEmpty, receivedTurnIDs.insert(turnID).inserted else {
            // Never finish an active original when its frame repeats. A new
            // socket replaying a closed turn still needs a terminal frame.
            if turn?.id != turnID { onDone?(turnID) }
            return
        }
        receipt = LocalLiveReceipt()
        receipt.expect(text)
        #endif
        // The plugin cancels a turn before sending the next: whatever is
        // still open here has nobody waiting for it.
        cancelProgress()
        progressSuppressed = false
        turn = (turnID, false)
        splitter.reset()
        showedCard = false
        endedLine = true
        resetSilenceHold()
        generation += 1
        let generation = generation
        // After the last turn's work: one send or correction at a time, in
        // the order the user spoke.
        let previous = task
        task = Task { @MainActor [weak self] in
            await previous?.value
            await self?.run(turnID: turnID, text: text, generation: generation)
        }
    }

    /// Whether the turn sending now is still the newest and not cancelled,
    /// for a send that waits (a chat takeover, #1061) before going out
    /// again: a turn the call moved past stops waiting and isn't sent.
    func currentTurnCheck() -> () -> Bool {
        let generation = generation
        let turnID = turn?.id
        return { [weak self] in
            guard let self else { return false }
            return self.generation == generation && self.turn?.id == turnID
        }
    }

    func cancel(turnID: String) {
        guard turn?.id == turnID else { return }
        // True barge-in: if Hermes is still generating the superseded spoken reply,
        // abort it right away so the owner's incoming instruction runs immediately.
        if let active = reply, !active.waitsForStart, !active.correcting,
           !active.sawToolActivity, active.waitingApproval == nil, active.waitingQuestion == nil,
           let interrupt = backend.interrupt {
            reply = nil
            resetSilenceHold()
            graceTask?.cancel()
            graceTask = nil
            bargeInInterruptTask?.cancel()
            let runtimeID = active.runtimeID
            let profile = active.profile
            bargeInInterruptTask = Task { @MainActor in
                _ = await interrupt(runtimeID, profile)
            }
        }
        dropTurn()
    }

    /// The connection the turns came on ended: none can be answered. The
    /// reply Hermes is writing is still followed, for the next turn.
    func dropTurn() {
        cancelProgress()
        #if LAA_BUILD
        if turn != nil, receipt.outcome == .checking { receipt.seal() }
        #endif
        turn = nil
    }

    /// The call ended.
    func reset() {
        #if LAA_BUILD
        receivedTurnIDs.removeAll()
        receipt = LocalLiveReceipt()
        #endif
        generation += 1
        task?.cancel()
        task = nil
        bargeInInterruptTask?.cancel()
        bargeInInterruptTask = nil
        dropTurn()
        reply = nil
        graceTask?.cancel()
        graceTask = nil
        splitter.reset()
        showedCard = false
        endedLine = true
        resetSilenceHold()
    }

    private func run(turnID: String, text: String, generation: Int) async {
        // Wait briefly for an active barge-in session.interrupt to settle so the
        // owner's new instruction launches cleanly instead of colliding with stale generation.
        if let pendingInterrupt = bargeInInterruptTask {
            await pendingInterrupt.value
            if bargeInInterruptTask == pendingInterrupt { bargeInInterruptTask = nil }
        }
        // A newer turn came while this one waited: the plugin let it go.
        guard generation == self.generation else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            finish(turnID)
            return
        }
        if let localReply = await backend.handleLocalCommand?(words) {
            guard generation == self.generation else { return }
            say(localReply, to: turnID, generation: generation)
            return
        }
        guard generation == self.generation else { return }
        // A yes or no to the approval the reply is paused on: Hermes takes
        // it and the reply goes on to answer this turn.
        if let approval = reply?.waitingApproval {
            let choice: String? = VoiceCallDecisionOutcome.isYes(words) ? "once"
                : VoiceThreadRouting.heldRequestAnswer(words) == .no(change: nil) ? "deny" : nil
            if let choice {
                let accepted = await backend.respondToApproval(approval, choice, reply?.profile)
                guard generation == self.generation else { return }
                if accepted {
                    if reply?.waitingApproval == approval { reply?.waitingApproval = nil }
                } else {
                    // Never reinterpret a failed approval as a new command.
                    say(Self.approvalLine(approval), to: turnID, generation: generation)
                }
                return
            }
        }
        // The answer to the question the reply is paused on: a choice the
        // words point at sends what its tap sends. A batch reads out its
        // next question.
        if let clarify = reply?.waitingQuestion, let question = HermesCallWaiting(clarify: clarify)?.openQuestion {
            let value = HermesCallWaiting.answerValue(for: words, question: question)
            if let after = await backend.respondToClarify(clarify, clarify.questions.count == 1 ? nil : question.id, value) {
                guard reply?.waitingQuestion?.requestId == clarify.requestId else { return }
                if let next = HermesCallWaiting(clarify: after)?.openQuestion {
                    reply?.waitingQuestion = after
                    say(HermesCallWaiting.spokenQuestion(next), to: turnID, generation: generation)
                } else {
                    reply?.waitingQuestion = nil
                }
                return
            }
            guard generation == self.generation else { return }
        }
        // A yes or no to what waits on the user, answered as a tap would.
        // When Hermes' reply is paused on it, the words aren't put into the
        // reply: it goes on and answers this turn. Otherwise Hermes hears
        // them as a turn, as in Classic voice.
        if await backend.answerWaiting(words), reply != nil { return }
        guard generation == self.generation else { return }
        var sentToken: UUID?
        do {
            if let running = reply {
                // The words wait as the chat's next turn when the reply's step
                // took all the corrections it can (one more and Hermes ends the
                // turn), or when the reply is itself still waiting for a turn
                // that isn't the call's: a correction would go into that turn.
                if let queue = backend.queue,
                   running.waitsForStart || running.sawToolActivity || running.correctionsThisStep >= Self.correctionsPerStep {
                    try await wait(words, behind: running, queue: queue, turnID: turnID, generation: generation)
                    return
                }
                reply?.correcting = true
                reply?.skipsInterruption = true
                let result: VoiceRedirectResult
                do {
                    result = try await backend.redirect(running.runtimeID, words)
                } catch {
                    _ = settleCorrection(running.token, result: .notRunning)
                    throw error
                }
                let startsTurn = settleCorrection(running.token, result: result)
                guard generation == self.generation, startsTurn else { return }
            }
            let chat = try await backend.resolveChat()
            guard generation == self.generation else { return }
            if try await backend.isBusy(chat) {
                // A turn that isn't the call's runs there, and is never
                // steered: the words wait for it when the chat can hold them.
                guard let queue = backend.queue else {
                    say(Self.busyLine, to: turnID, generation: generation)
                    return
                }
                guard generation == self.generation else { return }
                var following = Reply(runtimeID: chat.runtimeID, profile: chat.profile)
                following.waitsForStart = true
                reply = following
                sentToken = following.token
                let outcome = try await queue(chat, words)
                settleWaiting(outcome, for: following.token, ownAhead: false, turnID: turnID, generation: generation)
                return
            }
            guard generation == self.generation else { return }
            // Its events are this turn's from the send on.
            let following = Reply(runtimeID: chat.runtimeID, profile: chat.profile)
            reply = following
            sentToken = following.token
            // Only speak the progress cue when a real slow tool runs (avoid premature
            // "確認しています。" cut-ins during ordinary conversational turns).
            let submission: Submission
            do {
                submission = try await backend.submit(chat, words)
            } catch is VoiceThreadBusyError {
                // A turn got to the chat between the read and the send (the
                // composer's own check found one running): the words wait
                // for it as the chat's next turn, as when the read saw it,
                // rather than the call telling the user to try again later.
                guard let queue = backend.queue, reply?.token == following.token,
                      generation == self.generation else { throw VoiceThreadBusyError() }
                reply?.waitsForStart = true
                let outcome = try await queue(chat, words)
                settleWaiting(outcome, for: following.token, ownAhead: false, turnID: turnID, generation: generation)
                return
            }
            switch submission {
            case .started(let runtimeID):
                if reply?.token == following.token, !runtimeID.isEmpty { reply?.runtimeID = runtimeID }
            case .queued(let runtimeID):
                // A turn got there first: the words' turn runs after it, and
                // what that turn writes meanwhile isn't this reply.
                guard reply?.token == following.token else { return }
                if !runtimeID.isEmpty { reply?.runtimeID = runtimeID }
                reply?.waitsForStart = true
                settleWaiting(.queued, for: following.token, ownAhead: false, turnID: turnID, generation: generation)
            case .notStarted(let message):
                if reply?.token == following.token { reply = nil }
                say(message, to: turnID, generation: generation)
            }
        } catch {
            if let sentToken, reply?.token == sentToken { reply = nil }
            #if LAA_BUILD
            if generation == self.generation, sentToken != nil, finishReceipt() { return }
            #endif
            say(Self.spokenFailure(for: error), to: turnID, generation: generation)
        }
    }

    /// Sends the words to run as the chat's next turn, after the one the
    /// followed reply waits on or is: the call follows that turn from then.
    private func wait(
        _ words: String,
        behind running: Reply,
        queue: @MainActor (_ chat: Chat, _ text: String) async throws -> Queued,
        turnID: String,
        generation: Int
    ) async throws {
        // The words are what the call waits for now: a failed reply's grace
        // doesn't end it.
        graceTask?.cancel()
        graceTask = nil
        if !running.waitsForStart {
            // The call's own reply runs: it goes on being said, and its end
            // isn't the end of the turn that answers these words.
            reply?.waitsForStart = true
            reply?.speaksRunning = true
        }
        let ownAhead = !running.waitsForStart || running.speaksRunning || running.awaitsFollowUp
        do {
            let outcome = try await queue(Chat(runtimeID: running.runtimeID, profile: running.profile), words)
            settleWaiting(outcome, for: running.token, ownAhead: ownAhead, turnID: turnID, generation: generation)
        } catch {
            if reply?.token == running.token, !running.waitsForStart {
                reply?.waitsForStart = false
                reply?.speaksRunning = false
            }
            throw error
        }
    }

    /// What Hermes did with words sent to wait in the chat, for the reply
    /// `token` names. `ownAhead`: the turn they wait behind is the user's
    /// own (the call's reply, or the words Hermes couldn't fit), which is
    /// said; any other turn never is.
    private func settleWaiting(_ outcome: Queued, for token: UUID, ownAhead: Bool, turnID: String, generation: Int) {
        guard let current = reply, current.token == token else { return }
        switch outcome {
        case .queued:
            if !current.waitsForStart {
                // A turn started while the words were on their way, so
                // Hermes took them after it started: theirs is the turn
                // after it. The user's own is said meanwhile; another isn't.
                if ownAhead {
                    reply?.skipsCompletions += 1
                } else {
                    reply?.waitsForStart = true
                    reply?.speaksRunning = false
                }
            }
            // Said once, and never over the user's own reply.
            guard !current.saidQueued, !ownAhead else { return }
            reply?.saidQueued = true
            acknowledge(Self.queuedLine, to: turnID, generation: generation)
        case .started(let runtimeID):
            // Nothing ran there: their turn is the next to start. Its start
            // is still awaited, so the end of a turn before it can't end it.
            if !runtimeID.isEmpty { reply?.runtimeID = runtimeID }
        case .joined:
            if ownAhead {
                // Into the user's own reply, as a correction would have gone.
                reply?.waitsForStart = false
                reply?.speaksRunning = false
                reply?.awaitsFollowUp = false
            } else {
                reply = nil
                say(Self.joinedLine, to: turnID, generation: generation)
            }
        }
    }

    /// What Hermes did with a correction: true when nothing was running to
    /// take it, so the words start a turn of their own.
    private func settleCorrection(_ token: UUID, result: VoiceRedirectResult) -> Bool {
        // The reply ended meanwhile (an error said so): nothing more here.
        guard var current = reply, current.token == token else { return false }
        let held = current.heldCompletion
        current.correcting = false
        current.heldCompletion = nil
        switch result {
        case .redirected:
            // The running reply carries on with the new words; a completion
            // that came first was the cut-off reply's.
            current.correctionsThisStep += 1
            reply = current
            return false
        case .queued:
            // Hermes runs the words after the reply it was finishing. If that
            // reply already ended, the next completion is theirs.
            current.skipsInterruption = false
            if held == nil { current.skipsCompletions += 1 }
            reply = current
            return false
        case .notRunning:
            reply = nil
            return true
        }
    }

    // MARK: Hermes' events

    /// Server VAD can precede turn.cancel; don't let another tool in that gap
    /// re-arm a cue after the user has already interrupted.
    func suppressProgress() {
        progressSuppressed = true
        cancelProgress()
    }

    private func cancelProgress() {
        progressTask?.cancel()
        progressTask = nil
    }

    private func scheduleProgress(for current: Reply, delay: Duration) {
        guard progressTask == nil, !progressSuppressed, let turn, !turn.spoke,
              !current.correcting, !current.waitsForStart,
              current.waitingApproval == nil, current.waitingQuestion == nil,
              let profile = current.profile?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              profile.hasPrefix("laa-"), profile != "laa-monet-uncensored" else { return }
        let token = current.token, generation = generation
        progressTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.progressTask = nil
            guard self.generation == generation, self.turn?.id == turn.id, self.turn?.spoke == false,
                  !self.progressSuppressed, let reply = self.reply, reply.token == token,
                  !reply.correcting, !reply.waitsForStart, reply.waitingApproval == nil, reply.waitingQuestion == nil else { return }
            self.onProgress?()
            self.acknowledge(Self.progressLine, to: turn.id, generation: generation)
        }
    }

    func observe(_ event: StreamEvent) {
        guard var current = reply else { return }
        switch event {
        case .toolComplete(let id, let tool, _, _):
            // A quick state_busy can be followed by a long model step. Keep its cue armed.
            if id == current.runtimeID && !Self.workTools.contains(tool) { cancelProgress() }
        case .messageComplete(let id, _, _, _, _), .messageInterrupted(let id),
             .messageError(let id, _), .approval(let id, _), .clarify(let id, _), .inputPrompt(let id, _):
            if id == current.runtimeID { cancelProgress() }
        default: break
        }
        if current.waitsForStart {
            if case .messageStart(let id) = event, id == current.runtimeID {
                // A turn starts after the one the words waited on: theirs
                // (Hermes runs queued words together, as one turn).
                graceTask?.cancel()
                graceTask = nil
                settleHeldSilence()
                current.waitsForStart = false
                current.speaksRunning = false
                current.awaitsFollowUp = false
                current.sawToolActivity = false
                current.skipsInterruption = false
                current.skipsCompletions = 0
                reply = current
            } else if !current.speaksRunning {
                // The turn running there isn't the call's: nothing of it is
                // said, and its end isn't this reply's.
                return
            } else {
                switch event {
                case .messageComplete(let id, _, let content, _, _):
                    // The call's own reply ended: said whole when it came
                    // without deltas, and the turn goes on to the reply that
                    // answers the queued words.
                    guard id == current.runtimeID, !current.correcting,
                          !VoiceBackgroundJobSupervisor.isInterruptionNotice(content),
                          Self.hermesNotice(content) == nil,
                          let turn, !turn.spoke, let content else { return }
                    speak(content)
                    return
                case .messageInterrupted, .messageError:
                    return
                default:
                    // The rest of the call's own reply: as always.
                    break
                }
            }
        }
        #if LAA_BUILD
        if !current.correcting, current.skipsCompletions == 0, turn != nil {
            switch event {
            case .toolStart(let id, "laa_all_staff", let input, let token) where id == current.runtimeID:
                receipt.start(id: token, input: input)
            case .toolComplete(let id, "laa_all_staff", let output, let token) where id == current.runtimeID:
                receipt.complete(id: token, output: output, profile: current.profile)
                cancelProgress()
            default: break
            }
        }
        #endif
        if case .toolStart(let id, let name, _, _) = event, id == current.runtimeID {
            if name == PresentedCard.toolName { showedCard = true }
            cancelProgress()
            if Self.workTools.contains(name) || Self.progressTools.contains(name) {
                scheduleProgress(for: current, delay: progressDelay)
            }
        }
        switch event {
        case .messageStart(let id), .reasoningDelta(let id, _), .messageInterim(let id, _, _),
             .toolStart(let id, _, _, _), .toolComplete(let id, _, _, _):
            guard id == current.runtimeID else { return }
            // Hermes is writing again after the correction: a marker after
            // this ends the reply.
            if !current.correcting { reply?.skipsInterruption = false }
            // Writing again: whatever it waited on was answered.
            reply?.waitingApproval = nil
            reply?.waitingQuestion = nil
            if !current.correcting, current.skipsCompletions == 0 {
                switch event {
                case .toolStart, .toolComplete: reply?.sawToolActivity = true
                default: break
                }
            }
            switch event {
            case .messageStart, .messageInterim, .toolStart, .toolComplete:
                // A new turn, or the model finished a step: Hermes counts
                // the corrections it restarts for from here.
                if !current.correcting { reply?.correctionsThisStep = 0 }
            default:
                break
            }
        case .messageDelta(let id, let text):
            guard id == current.runtimeID else { return }
            // Until Hermes takes the correction, the words are the reply
            // the user talked over: the new turn doesn't say them.
            guard !current.correcting else { return }
            reply?.skipsInterruption = false
            #if LAA_BUILD
            if let outcome = receipt.outcome, outcome != .read { return }
            #endif
            speak(text)
        case .messageComplete(let id, _, let content, _, let alreadyShown):
            guard id == current.runtimeID else { return }
            // The notice for a reply a correction cut off is never its answer.
            if VoiceBackgroundJobSupervisor.isInterruptionNotice(content) { return }
            if current.correcting {
                reply?.heldCompletion = .some(content)
                return
            }
            if current.skipsCompletions > 0 {
                reply?.skipsCompletions -= 1
                return
            }
            if let notice = Self.hermesNotice(content) ?? (suppressingNotice ? .stopped : nil) {
                // Hermes' account of a turn that ended without an answer,
                // sent as the reply: never read out.
                if notice == .correctionQueued || current.correctionsThisStep > 0 {
                    // The user's last words run as Hermes' next turn: the
                    // call follows it, as after a failed corrected reply.
                    awaitFollowUp(current.token)
                    return
                }
                reply = nil
                if let turn { say(Self.stoppedLine, to: turn.id, generation: generation) }
                return
            }
            reply = nil
            #if LAA_BUILD
            if finishReceipt() { return }
            if let turn, !turn.spoke, !showedCard, !alreadyShown,
               (content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                say(Self.unconfirmedLine(afterTool: current.sawToolActivity), to: turn.id, generation: generation)
                return
            }
            #endif
            if let turn, !turn.spoke, let content { speak(content) }
            finishTurn()
        case .messageInterrupted(let id):
            guard id == current.runtimeID else { return }
            if current.skipsInterruption {
                reply?.skipsInterruption = false
                return
            }
            reply = nil
            #if LAA_BUILD
            if finishReceipt() { return }
            #endif
            finishTurn()
        case .messageError(let id, _):
            guard id == current.runtimeID else { return }
            if current.skipsCompletions > 0 {
                // The reply the call's queued words wait behind failed: they
                // still run next.
                reply?.skipsCompletions -= 1
                return
            }
            if current.correctionsThisStep > 0 || current.correcting {
                // Corrections went into the step that failed: Hermes runs the
                // words it couldn't fit as a turn of its own. The call waits
                // a moment for it rather than saying the turn failed.
                awaitFollowUp(current.token)
                return
            }
            reply = nil
            #if LAA_BUILD
            if finishReceipt() { return }
            #endif
            if let turn {
                say(Self.unconfirmedLine(afterTool: current.sawToolActivity), to: turn.id, generation: generation)
            }
        case .approval(let id, let activity):
            guard id == current.runtimeID else { return }
            reply?.waitingApproval = activity
            guard let turn else { return }
            say(Self.approvalLine(activity), to: turn.id, generation: generation)
        case .clarify(let id, let activity):
            guard id == current.runtimeID else { return }
            reply?.waitingQuestion = activity
            guard let turn else { return }
            // Hermes asks: the call reads the question out with its
            // choices, and the user's next words answer it.
            if let question = HermesCallWaiting(clarify: activity)?.openQuestion {
                say(HermesCallWaiting.spokenQuestion(question), to: turn.id, generation: generation)
            } else {
                say(Self.needsInputLine, to: turn.id, generation: generation)
            }
        case .inputPrompt(let id, _):
            guard id == current.runtimeID, let turn else { return }
            // Hermes waits on the user: the call says where to answer, and
            // the reply is still followed for the turn after.
            say(Self.needsInputLine, to: turn.id, generation: generation)
        default:
            return
        }
    }

    /// The followed reply failed after corrections: Hermes may run the words
    /// it couldn't fit as a turn of its own (its pending correction). The
    /// call follows that turn when it starts within the grace, and says the
    /// reply failed when none does.
    private func awaitFollowUp(_ token: UUID) {
        reply?.waitsForStart = true
        reply?.speaksRunning = false
        reply?.awaitsFollowUp = true
        // Nothing to tell the user while it waits.
        reply?.saidQueued = true
        reply?.correctionsThisStep = 0
        graceTask?.cancel()
        let grace = followUpGrace
        graceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self, let current = self.reply,
                  current.token == token, current.waitsForStart else { return }
            self.graceTask = nil
            self.reply = nil
            if let turn = self.turn {
                self.say(Self.unconfirmedLine(afterTool: current.sawToolActivity), to: turn.id, generation: self.generation)
            }
        }
    }

    // MARK: Speaking

    /// Hermes' words, as they come. A reply that could still be only a
    /// silence marker is held until it can't, and a marker is never said.
    private func speak(_ text: String) {
        guard turn != nil, !text.isEmpty else { return }
        #if LAA_BUILD
        if turn?.spoke == false, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        #endif
        cancelProgress()
        turn?.spoke = true
        guard !suppressingNotice else { return }
        guard !releasedSilence else {
            feedSpoken(text)
            return
        }
        heldSilence += text
        if Self.hermesNotice(heldSilence) != nil {
            // A notice streamed as the reply: nothing of it is said, and its
            // end says the call's own line instead.
            suppressingNotice = true
            heldSilence = ""
            return
        }
        guard !Self.couldBeSilenceMarker(heldSilence), !Self.couldBeNoticePrefix(heldSilence) else { return }
        releasedSilence = true
        let held = heldSilence
        heldSilence = ""
        feedSpoken(held)
    }

    private func feedSpoken(_ text: String) {
        guard let current = turn else { return }
        let spoken = splitter.feed(text)
        if !spoken.isEmpty {
            endedLine = spoken.hasSuffix("\n")
            if !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onReplyDelta?() }
            onDelta?(current.id, spoken)
        }
    }

    /// The reply held as a possible marker ended: said when it was words
    /// after all ("NO." is an answer), dropped when it was the marker.
    private func settleHeldSilence() {
        let held = heldSilence
        let suppressed = suppressingNotice
        resetSilenceHold()
        guard !suppressed, !held.isEmpty, !Self.isSilenceMarker(held) else { return }
        feedSpoken(held)
    }

    private func resetSilenceHold() {
        heldSilence = ""
        releasedSilence = false
        suppressingNotice = false
    }

    /// A line of the call's own instead of Hermes' reply.
    private func say(_ text: String, to turnID: String, generation: Int) {
        guard generation == self.generation, turn?.id == turnID else { return }
        turn?.spoke = true
        // What the reply still held ends with it: nothing of it follows the
        // call's line.
        splitter.reset()
        resetSilenceHold()
        onDelta?(turnID, text)
        finish(turnID)
    }

    /// A line of the call's own ahead of Hermes' reply, which is said after
    /// it on the same turn when it comes.
    private func acknowledge(_ text: String, to turnID: String, generation: Int) {
        guard generation == self.generation, turn?.id == turnID else { return }
        suppressProgress()
        onAcknowledgement?(text)
        onDelta?(turnID, text + "\n")
        endedLine = true
    }

    private func finishTurn() {
        guard let current = turn else { return }
        finish(current.id)
    }

    private func finish(_ turnID: String) {
        guard turn?.id == turnID else { return }
        cancelProgress()
        settleHeldSilence()
        let rest = splitter.finish()
        if !rest.isEmpty {
            endedLine = rest.hasSuffix("\n")
            if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onReplyDelta?() }
            onDelta?(turnID, rest)
        }
        if splitter.hasVisual, !showedCard, onVisual?(splitter.visualMarkdown) == true {
            onDelta?(turnID, (endedLine ? "" : "\n") + Self.onScreenLine)
        }
        splitter.reset()
        showedCard = false
        endedLine = true
        turn = nil
        onDone?(turnID)
    }

    // MARK: Silence markers

    /// The bare replies Hermes means as "say nothing" (its
    /// LIVE_GATEWAY_SILENT_MARKERS), compared upper-cased with runs of
    /// space as one.
    static let silenceMarkers: Set<String> = ["[SILENT]", "SILENT", "NO_REPLY", "NO REPLY", "[静默]", "静默", "[沉默]", "沉默"]
    /// Longer than any marker could be, even with stray punctuation.
    private static let silenceMarkerLengthCap = 64

    /// Whether `text` is exactly a silence marker, as Hermes reads one:
    /// stray punctuation at its edges (".NO_REPLY", "*NO_REPLY*") aside.
    static func isSilenceMarker(_ text: String) -> Bool {
        silenceCandidates(text).contains { silenceMarkers.contains($0) }
    }

    /// Whether `text`, so far, could still become a silence marker ("NO" on
    /// the way to "NO_REPLY").
    static func couldBeSilenceMarker(_ text: String) -> Bool {
        silenceCandidates(text).contains { candidate in
            !candidate.isEmpty && silenceMarkers.contains { $0.hasPrefix(candidate) }
        }
    }

    private static func silenceCandidates(_ text: String) -> [String] {
        let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty, stripped.count <= silenceMarkerLengthCap else { return [] }
        let depunctuated = strippingEdgePunctuation(stripped)
        let forms = depunctuated == stripped ? [stripped] : [stripped, depunctuated]
        return forms.map { $0.uppercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    }

    /// Brackets stay: "[SILENT" never becomes "SILENT".
    private static func strippingEdgePunctuation(_ text: String) -> String {
        func isEdge(_ character: Character) -> Bool {
            character != "[" && character != "]"
                && character.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
        }
        var rest = Substring(text)
        while let first = rest.first, isEdge(first) { rest = rest.dropFirst() }
        while let last = rest.last, isEdge(last) { rest = rest.dropLast() }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Hermes notices

    /// A Hermes notice sent as a reply's text when its turn ended without
    /// an answer (agent/turn_explainers.py, the gateway's interrupt text).
    enum HermesNotice: Equatable {
        /// Corrections cancelled every attempt; the last one runs as the
        /// chat's next turn (`redirect_restart_limit_exceeded`).
        case correctionQueued
        /// Any other ending without an answer (a tool result left pending,
        /// retries spent, an interrupted request).
        case stopped
    }

    /// How a notice starts, in the locales a LAA profile runs in: Hermes'
    /// `explainer.no_reply_prefix` (with and without its sign) and the
    /// interrupt text of a request cut off mid-call.
    static let hermesNoticePrefixes: [String] = [
        // laa-design:allow emoji upstream-hermes-notice-matcher (matches upstream Hermes warning text; never drawn as app UI)
        "\u{26A0}\u{FE0F} No reply:", "\u{26A0} No reply:", "No reply:",
        // laa-design:allow emoji upstream-hermes-notice-matcher (matches upstream Hermes warning text; never drawn as app UI)
        "\u{26A0}\u{FE0F} 応答なし:", "\u{26A0} 応答なし:", "応答なし:", "\u{26A0}\u{FE0F} 応答なし：", "応答なし：",
        "Operation interrupted",
    ]

    /// Words in a notice that say the user's last correction runs as the
    /// next turn.
    private static let correctionQueuedMarkers = [
        "correction is queued as the next message",
        "修正指示は次のメッセージとしてキューに入っています",
    ]

    /// The notice `text` is, or nil when it's a reply of the model's own.
    static func hermesNotice(_ text: String?) -> HermesNotice? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hermesNoticePrefixes.contains(where: { trimmed.hasPrefix($0) }) else { return nil }
        return correctionQueuedMarkers.contains(where: { trimmed.contains($0) }) ? .correctionQueued : .stopped
    }

    /// Whether `text`, so far, could still become a notice ("⚠️ No" on the
    /// way to "⚠️ No reply:").
    static func couldBeNoticePrefix(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return hermesNoticePrefixes.contains { $0.hasPrefix(trimmed) }
    }

    // MARK: Lines

    // Spoken to the user by their speech server. A Hortensia staff call
    // speaks them in the staff member's voice, in Japanese, without naming
    // the runtime.
    static var busyLine: String {
        #if LAA_BUILD
        return "このチャットではまだ前の作業が続いています。少ししてからもう一度話しかけてください。"
        #else
        return AppLocalization.string("Hermes is still busy in this chat. Try again in a moment.")
        #endif
    }

    /// Said when the user's words wait for a turn that isn't the call's;
    /// the reply comes after it on the same turn.
    static var queuedLine: String {
        #if LAA_BUILD
        return "前の作業が終わり次第、続けてお答えします。"
        #else
        return AppLocalization.string("Hermes is finishing something else in this chat. It will answer right after.")
        #endif
    }

    /// Said when Hermes put words meant to wait into a turn that isn't the
    /// call's.
    static var joinedLine: String {
        #if LAA_BUILD
        return "進行中の作業に今のお話を加えました。結果はチャットに届きます。"
        #else
        return AppLocalization.string("Hermes added this to the reply already running in the chat.")
        #endif
    }

    /// What the call says when a turn couldn't go to Hermes: the reason,
    /// when the send gave one (the chat is open in Hermes Desktop, #1061).
    static func spokenFailure(for error: Error) -> String {
        // A chat that can't hold words for its next turn is busy all the same.
        if error is VoiceThreadBusyError || error is HermesClient.QueueUnsupportedError { return busyLine }
        if case .unavailable(let reason)? = error as? VoiceAudioError, !reason.isEmpty { return reason }
        return failureLine
    }

    static var failureLine: String {
        #if LAA_BUILD
        return "お話が届いたか確認できませんでした。"
        #else
        return AppLocalization.string("Hermes couldn't take that just now.")
        #endif
    }

    /// Said instead of a Hermes notice that the reply stopped without an
    /// answer: the call goes on, and the user can ask for the rest.
    static var stoppedLine: String {
        #if LAA_BUILD
        return "途中で止まってしまいました。「続けて」と言っていただければ、続きから進めます。"
        #else
        return errorLine
        #endif
    }

    /// Never read out a raw gateway error or invite a replay of a possible side effect.
    static func unconfirmedLine(afterTool: Bool) -> String {
        #if LAA_BUILD
        if afterTool { return "作業の途中で返答が途切れました。どこまで進んだかは確認できていません。" }
        #endif
        return errorLine
    }

    static var errorLine: String {
        #if LAA_BUILD
        return "返答を最後まで受け取れませんでした。"
        #else
        return AppLocalization.string("Hermes ran into a problem with that.")
        #endif
    }

    static var onScreenLine: String {
        AppLocalization.string("The rest is on your screen.")
    }

    /// The command Hermes asks to run, which a yes or no answers here.
    static func approvalLine(_ approval: ApprovalActivity) -> String {
        let asked = approval.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let what = asked.isEmpty ? approval.command : asked
        let clipped = what.count > 200 ? String(what.prefix(200)) + "…" : what
        return AppLocalization.string("Hermes needs your OK to go on: \(clipped). Say yes to allow it once, or no.")
    }

    static var needsInputLine: String {
        #if LAA_BUILD
        return "続けるには、チャットで回答してください。"
        #else
        return AppLocalization.string("Hermes needs your answer in the chat before it can go on.")
        #endif
    }
}
