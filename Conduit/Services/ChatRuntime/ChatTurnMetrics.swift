#if LAA_BUILD
import CryptoKit
import Foundation
import os

@propertyWrapper struct NullMetric<Value: Codable & Sendable>: Codable, Sendable {
    var wrappedValue: Value? = nil
    init(wrappedValue: Value? = nil) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws { wrappedValue = try decoder.singleValueContainer().decode(Value?.self) }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(wrappedValue)
    }
}

struct TurnMetrics: Codable, Sendable {
    struct Client: Codable, Sendable {
        /// Unix milliseconds derived from one wall/monotonic clock anchor.
        let t_submit: Int64
        @NullMetric var t_accepted_ms: Int64?
        @NullMetric var t_first_event_ms: Int64?
        @NullMetric var t_first_text_ms: Int64?
        @NullMetric var t_first_visible_ms: Int64?
        @NullMetric var t_complete_ms: Int64?
        @NullMetric var t_settled_ms: Int64?
    }

    struct Runtime: Codable, Sendable {
        @NullMetric var steps: Int?
        @NullMetric var tool_calls: Int?
        @NullMetric var temperature: String?
        @NullMetric var asked_again: Int?
        @NullMetric var compactions: Int?
        @NullMetric var prompt_tokens: Int?
        @NullMetric var cached_tokens: Int?
        @NullMetric var output_tokens: Int?
        @NullMetric var thought_tokens: Int?
        @NullMetric var context_tokens: Int?
        @NullMetric var context_window: Int?

        mutating func observe(_ fields: [String: AnyCodable]) {
            // Plain prompt/input/calls/output/reasoning are session-cumulative
            // in Hermes. Never present one of those as a per-turn count.
            let turn = fields["turn"]?.objectValue ?? [:]
            func reading(_ key: String) -> Int? {
                (turn[key]?.intValue ?? fields["turn_" + key]?.intValue).flatMap { $0 >= 0 ? $0 : nil }
            }
            steps = reading("steps") ?? steps
            tool_calls = reading("tool_calls") ?? tool_calls
            if let tag = (turn["temperature"] ?? fields["turn_temperature"])?.stringValue, ["cold", "warm"].contains(tag) {
                temperature = tag
            }
            asked_again = reading("asked_again") ?? asked_again
            compactions = reading("compactions") ?? compactions
            prompt_tokens = reading("prompt_tokens") ?? reading("input_tokens") ?? prompt_tokens
            cached_tokens = reading("cached_tokens") ?? cached_tokens
            output_tokens = reading("output_tokens") ?? output_tokens
            thought_tokens = reading("thought_tokens") ?? thought_tokens
            context_tokens = fields["context_used"]?.intValue ?? context_tokens
            context_window = fields["context_max"]?.intValue ?? context_window
        }
    }

    let turn_id: UUID
    let conversation_id: String
    let profile: String
    @NullMetric var model: String?
    @NullMetric var effort: String?
    /// How the turn ended: `completed`, `failed`, or `recovered` (settled by a
    /// reconnect without its own `message.complete`). A failed turn and a
    /// text-less success otherwise read the same (`t_first_text_ms: null`).
    @NullMetric var outcome: String?
    /// A failed turn's typed code (`ChatRuntimeFailure.Code`), never its text.
    @NullMetric var failure: String?
    var client: Client
    var runtime = Runtime()

    init(turn_id: UUID, conversation_id: String, profile: String, model: String?, effort: String?, client: Client) {
        self.turn_id = turn_id
        self.conversation_id = conversation_id
        self.profile = profile
        self.model = model
        self.effort = effort
        self.client = client
    }

    static func opaque(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func profileLabel(_ value: String) -> String {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "default" { return "default" }
        if let staff = LAAStaff(profile: normalized) { return "laa-\(staff.rawValue)" }
        let legacy: Set<String> = [
            "laa-lavandula", "laa-vanda", "laa-camellia",
            "laa-lunaria", "laa-freesia", "laa-astrantia",
        ]
        if legacy.contains(normalized) { return normalized }
        return opaque(value)
    }
}

/// Disk and uploads are off the event path. Reuse the paired-device diagnostics
/// route with a content-addressed batch of only unsent turns, persisting both
/// cooldown and uploaded `turn_id` cursor across restarts and log rotation.
actor ChatTurnMetricsStore {
    static let shared = ChatTurnMetricsStore()
    static let filename = "chat-turn-metrics.jsonl"
    static let cursorFilename = "chat-turn-metrics-cursor.json"
    static let defaultUploadInterval: TimeInterval = 6 * 3600
    static let defaultRetryInterval: TimeInterval = 60
    static let maxTrackedTurnIDs = 4096

    struct UploadCursor: Codable, Equatable {
        var nextAllowedAt: TimeInterval?
        var lastUploadedAt: TimeInterval?
        var uploadedTurnIDs: [String] = []
    }

    private static let log = Logger(subsystem: "com.laa.hortensia", category: "ChatTurnMetrics")
    private static let maxBytes = 512 * 1024
    private var cursor: UploadCursor?
    private var uploadedIDSet: Set<String> = []
    private var uploadInFlight = false
    private let directory: URL?
    private let upload: Bool
    private let uploadInterval: TimeInterval
    private let retryInterval: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private let sender: @Sendable (String, Data) async -> Bool
    private let allowInTests: Bool

    init(
        directory: URL? = nil,
        upload: Bool = false,
        uploadInterval: TimeInterval = defaultUploadInterval,
        retryInterval: TimeInterval = defaultRetryInterval,
        now: @escaping @Sendable () -> Date = Date.init,
        sender: @escaping @Sendable (String, Data) async -> Bool = LAADeviceReportUpload.send,
        allowInTests: Bool = false
    ) {
        self.directory = directory
        self.upload = upload
        self.uploadInterval = uploadInterval
        self.retryInterval = retryInterval
        self.nowProvider = now
        self.sender = sender
        self.allowInTests = allowInTests
    }

    private init() {
        directory = nil
        upload = true
        uploadInterval = Self.defaultUploadInterval
        retryInterval = Self.defaultRetryInterval
        nowProvider = Date.init
        sender = LAADeviceReportUpload.send
        allowInTests = false
    }

    private var folder: URL? {
        directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            .map { $0.appendingPathComponent("LAA", isDirectory: true) }
    }

    private func loadCursor(in folder: URL) -> UploadCursor {
        if let cursor { return cursor }
        let url = folder.appendingPathComponent(Self.cursorFilename)
        let loaded = (try? Data(contentsOf: url))
            .flatMap { try? JSONDecoder().decode(UploadCursor.self, from: $0) }
            ?? UploadCursor()
        cursor = loaded
        uploadedIDSet = Set(loaded.uploadedTurnIDs)
        return loaded
    }

    private func saveCursor(_ next: UploadCursor, in folder: URL) {
        cursor = next
        let url = folder.appendingPathComponent(Self.cursorFilename)
        guard let data = try? JSONEncoder().encode(next) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func append(_ metrics: TurnMetrics) async {
        guard let folder else { return }
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = folder.appendingPathComponent(Self.filename)
            let size = (try? manager.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var line = try encoder.encode(metrics)
            line.append(0x0A)
            let rotated = size + line.count > Self.maxBytes
            if rotated {
                let previous = folder.appendingPathComponent(Self.filename + ".1")
                if manager.fileExists(atPath: previous.path) { try manager.removeItem(at: previous) }
                try manager.moveItem(at: file, to: previous)
            }
            if !manager.fileExists(atPath: file.path) {
                guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: line)
            await uploadPendingIfDue(in: folder)
        } catch { Self.log.error("Could not append Chat turn metrics") }
    }

    /// Uploads only turns not yet recorded in the persisted cursor when the
    /// cooldown has elapsed. Failed attempts leave the cursor intact for retry.
    func uploadPendingIfDue() async {
        guard let folder else { return }
        await uploadPendingIfDue(in: folder)
    }

    private func uploadPendingIfDue(in folder: URL) async {
        guard upload, !uploadInFlight else { return }
#if DEBUG
        if !allowInTests {
            guard !LAALabNetworkPolicy.current.isActive,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        }
#endif
        let nowEpoch = nowProvider().timeIntervalSince1970
        var state = loadCursor(in: folder)
        if let nextAllowed = state.nextAllowedAt, nextAllowed.isFinite {
            let remaining = nextAllowed - nowEpoch
            if remaining > uploadInterval {
                // Wall clock moved backward; clamp cooldown instead of stalling.
                state.nextAllowedAt = nowEpoch + uploadInterval
                saveCursor(state, in: folder)
                return
            }
            if remaining > 0 { return }
        }
        let file = folder.appendingPathComponent(Self.filename)
        let previous = folder.appendingPathComponent(Self.filename + ".1")
        let lines = [previous, file].compactMap { try? Data(contentsOf: $0) }
            .flatMap { $0.split(separator: 0x0A) }
        var seenInBatch: Set<String> = []
        var pendingRows: [Any] = []
        var pendingIDs: [String] = []
        for rawLine in lines {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(rawLine)) as? [String: Any] else { continue }
            guard let turnID = obj["turn_id"] as? String, !turnID.isEmpty else {
                pendingRows.append(obj)
                continue
            }
            if uploadedIDSet.contains(turnID) || seenInBatch.contains(turnID) { continue }
            seenInBatch.insert(turnID)
            pendingIDs.append(turnID)
            pendingRows.append(obj)
        }
        guard !pendingRows.isEmpty,
              let body = try? JSONSerialization.data(withJSONObject: ["schema": 1, "turns": pendingRows], options: [.sortedKeys]) else {
            return
        }
        uploadInFlight = true
        // Reserve retry cooldown before suspending so a crash mid-upload does
        // not re-send immediately on relaunch.
        state.nextAllowedAt = nowEpoch + retryInterval
        saveCursor(state, in: folder)
        let accepted = await sender("metrics-chat-turn-v1.json", body)
        uploadInFlight = false
        var updated = loadCursor(in: folder)
        let finishedEpoch = nowProvider().timeIntervalSince1970
        if accepted {
            for id in pendingIDs where !uploadedIDSet.contains(id) {
                updated.uploadedTurnIDs.append(id)
                uploadedIDSet.insert(id)
            }
            if updated.uploadedTurnIDs.count > Self.maxTrackedTurnIDs {
                let overflow = updated.uploadedTurnIDs.count - Self.maxTrackedTurnIDs
                updated.uploadedTurnIDs.removeFirst(overflow)
                uploadedIDSet = Set(updated.uploadedTurnIDs)
            }
            updated.lastUploadedAt = finishedEpoch
            updated.nextAllowedAt = finishedEpoch + uploadInterval
        } else {
            updated.nextAllowedAt = finishedEpoch + retryInterval
        }
        saveCursor(updated, in: folder)
    }
}
#endif
