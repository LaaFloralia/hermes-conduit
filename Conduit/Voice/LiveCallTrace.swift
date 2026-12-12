//
//  LiveCallTrace.swift
//  Conduit
//
//  The last Grok Live call's tool steps: the session setup, which functions
//  xAI took, each function call by name and how it was answered, and tool
//  markup cut from a spoken reply. Gateway Diagnostics shows it under the
//  connection timeline and copies it with it.
//
//  Event kinds and function names only: never what the user or the model
//  said, a call's arguments, or a tool's answer.
//

import Foundation
import OSLog

private let liveCallTraceLogger = Logger(subsystem: "com.milim.relay", category: "LiveCallTrace")

@MainActor
final class LiveCallTrace {
    static let shared = LiveCallTrace()
    static let maximumSteps = 80

    private(set) var name: String?
    private var startedAt = Date()
    private(set) var steps: [String] = []
    private var droppedSteps = 0
    private var pendingStartedAt: Date?
    private var pendingSteps: [(label: String, date: Date)] = []

    enum Stage: String {
        case dialStart, prewarmFired, socketOpen, transcriptReceived, promptSubmitted
        case firstReplyDelta, progressCue, firstSubstantiveReplyAudio
    }

    /// One content-free sample per stage per call. Unlike the legacy human-
    /// readable steps these intervals cannot jump when the wall clock changes.
    private struct Timeline {
        var origin: ContinuousClock.Instant
        var previous: ContinuousClock.Instant
        var seen: Set<Stage> = []
        var lines: [String] = []

        init(at instant: ContinuousClock.Instant) { origin = instant; previous = instant }

        mutating func record(_ stage: Stage, at now: ContinuousClock.Instant) {
            guard seen.insert(stage).inserted else { return }
            func ms(_ duration: Duration) -> Int64 {
                let parts = duration.components
                return max(0, parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)
            }
            let line = "\(stage.rawValue) +\(ms(origin.duration(to: now)))ms delta=\(ms(previous.duration(to: now)))ms"
            previous = now
            lines.append(line)
            liveCallTraceLogger.notice("Live call stage: \(line, privacy: .public)")
        }
    }
    private var timeline: Timeline?
    private var pendingTimeline: Timeline?

    func mark(_ stage: Stage, at instant: ContinuousClock.Instant = .now) {
        if stage == .dialStart { pendingTimeline = Timeline(at: instant) }
        if pendingTimeline != nil, stage == .dialStart || stage == .prewarmFired {
            pendingTimeline?.record(stage, at: instant)
        } else {
            timeline?.record(stage, at: instant)
        }
    }

    /// Starts collecting pre-connect marks (such as engine lookup) before a call controller begins.
    /// Does not publish a report until `begin(_:at:)` runs.
    func beginPending(at date: Date = Date()) {
        pendingStartedAt = date
        pendingTimeline = nil
        pendingSteps = []
    }

    /// Records a pre-connect mark that will be attached when the next `begin(_:at:)` runs.
    /// Never contains user speech, replies, or tool arguments.
    func notePending(_ label: String, at date: Date = Date()) {
        if pendingStartedAt == nil { pendingStartedAt = date }
        if pendingSteps.count < Self.maximumSteps {
            pendingSteps.append((label: label, date: date))
        }
        liveCallTraceLogger.notice("Live call trace: \(label, privacy: .public)")
    }

    /// A call starts: a new trace.
    func begin(_ name: String, at date: Date = Date()) {
        self.name = name
        let recentPending = pendingSteps.filter {
            let age = date.timeIntervalSince($0.date)
            return age > -1 && age < 15
        }
        let pendingAnchor = pendingStartedAt.flatMap { anchor -> Date? in
            let age = date.timeIntervalSince(anchor)
            return (age > 0 && age < 15) ? anchor : nil
        }
        timeline = pendingAnchor == nil ? nil : pendingTimeline
        if timeline == nil { timeline = Timeline(at: .now) }
        pendingTimeline = nil
        pendingStartedAt = nil
        pendingSteps = []

        if let anchor = pendingAnchor, !recentPending.isEmpty {
            startedAt = anchor
        } else if let first = recentPending.first, date.timeIntervalSince(first.date) > 0 {
            startedAt = first.date
        } else {
            startedAt = date
        }
        steps = []
        droppedSteps = 0
        for entry in recentPending {
            appendStep(entry.label, at: entry.date, log: false)
        }
        note("Starting call", at: date)
    }

    func note(_ label: String, at date: Date = Date()) {
        guard name != nil else { return }
        appendStep(label, at: date, log: true)
    }

    private func appendStep(_ label: String, at date: Date, log: Bool) {
        guard steps.count < Self.maximumSteps else {
            droppedSteps += 1
            return
        }
        steps.append("+\(String(format: "%.1f", max(0, date.timeIntervalSince(startedAt))))s \(label)")
        if log {
            liveCallTraceLogger.notice("Live call trace: \(label, privacy: .public)")
        }
    }

    /// The copyable report, nil before any call.
    var report: String? {
        guard let name else { return nil }
        var lines = ["Last \(name) call: tool steps"] + steps
        lines += timeline?.lines ?? []
        if droppedSteps > 0 { lines.append("… \(droppedSteps) more steps not kept") }
        return lines.joined(separator: "\n")
    }
}

/// Wraps a `GeminiLiveSocket` to emit a single metadata-only trace mark when the
/// WebSocket accepts its first frame (i.e. upgrade succeeded and socket opened).
@MainActor
final class LAALocalLiveTracingSocket: GeminiLiveSocket {
    private let wrapped: GeminiLiveSocket
    private let onOpen: @MainActor () -> Void
    private var loggedOpen = false

    init(wrapping wrapped: GeminiLiveSocket, onOpen: @escaping @MainActor () -> Void) {
        self.wrapped = wrapped
        self.onOpen = onOpen
    }

    func send(_ text: String) async throws {
        try await wrapped.send(text)
        if !loggedOpen {
            loggedOpen = true
            onOpen()
        }
    }

    func receive() async throws -> Data {
        try await wrapped.receive()
    }

    func close() {
        wrapped.close()
    }

    func serverClose(within timeout: Duration) async -> GeminiLiveServerClose? {
        await wrapped.serverClose(within: timeout)
    }
}

/// Wraps a `GeminiLiveAudioOutput` to emit metadata-only trace marks for first audio
/// (and first reply audio after the first Hermes reply delta) with zero audio/text content.
@MainActor
final class LAALocalLiveTracingOutput: GeminiLiveAudioOutput {
    private let wrapped: GeminiLiveAudioOutput
    private let onFirstAudio: @MainActor () -> Void
    private let onFirstReplyAudio: (@MainActor () -> Void)?
    private var loggedFirstAudio = false
    private var replyAudioArmed = false
    private var loggedFirstReplyAudio = false
    private var awaitingAcknowledgementEnd = false
    private var acknowledgementChars: Int?
    private var seenTranscriptCharsSinceAck = 0

    init(
        wrapping wrapped: GeminiLiveAudioOutput,
        onFirstAudio: @escaping @MainActor () -> Void,
        onFirstReplyAudio: (@MainActor () -> Void)? = nil
    ) {
        self.wrapped = wrapped
        self.onFirstAudio = onFirstAudio
        self.onFirstReplyAudio = onFirstReplyAudio
    }

    var isPlaying: Bool { wrapped.isPlaying }

    func resetForCall() {
        loggedFirstAudio = false
        replyAudioArmed = false
        loggedFirstReplyAudio = false
        awaitingAcknowledgementEnd = false
        acknowledgementChars = nil
        seenTranscriptCharsSinceAck = 0
    }

    func beginAcknowledgement(text: String? = nil) {
        awaitingAcknowledgementEnd = true
        seenTranscriptCharsSinceAck = 0
        if let text {
            let count = text.filter { !$0.isWhitespace }.count
            acknowledgementChars = count > 0 ? count : nil
        } else {
            acknowledgementChars = nil
        }
    }

    func noteTranscriptDelta(_ delta: String) {
        guard awaitingAcknowledgementEnd else { return }
        let added = delta.filter { !$0.isWhitespace }.count
        seenTranscriptCharsSinceAck += added
        if let expected = acknowledgementChars, seenTranscriptCharsSinceAck > expected {
            awaitingAcknowledgementEnd = false
            acknowledgementChars = nil
            seenTranscriptCharsSinceAck = 0
        }
    }

    func noteTranscriptSegmentDone(_ text: String) {
        guard awaitingAcknowledgementEnd else { return }
        let segmentCount = text.filter { !$0.isWhitespace }.count
        if acknowledgementChars == nil || max(seenTranscriptCharsSinceAck, segmentCount) >= (acknowledgementChars ?? 0) {
            awaitingAcknowledgementEnd = false
            acknowledgementChars = nil
            seenTranscriptCharsSinceAck = 0
        }
    }

    func responseEnded() {
        awaitingAcknowledgementEnd = false
        acknowledgementChars = nil
        seenTranscriptCharsSinceAck = 0
    }

    func cancelTurn() {
        replyAudioArmed = false
        awaitingAcknowledgementEnd = false
        acknowledgementChars = nil
        seenTranscriptCharsSinceAck = 0
    }

    func armFirstReplyAudio() {
        if !loggedFirstReplyAudio { replyAudioArmed = true }
    }

    func play(_ pcm: Data, sampleRate: Double) throws {
        try wrapped.play(pcm, sampleRate: sampleRate)
        guard !pcm.isEmpty else { return }
        if !loggedFirstAudio {
            loggedFirstAudio = true
            onFirstAudio()
        }
        if replyAudioArmed && !awaitingAcknowledgementEnd && !loggedFirstReplyAudio {
            replyAudioArmed = false
            loggedFirstReplyAudio = true
            onFirstReplyAudio?()
        }
    }

    func interrupt() { cancelTurn(); wrapped.interrupt() }
    func stop() { wrapped.stop() }
    func setMuted(_ muted: Bool) { wrapped.setMuted(muted) }
}
