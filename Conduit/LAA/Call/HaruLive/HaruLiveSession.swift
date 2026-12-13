#if LAA_BUILD
import Foundation
import OSLog

private let haruSessionLogger = Logger(subsystem: "com.laa.hortensia", category: "HaruLive")

enum HaruFailureKind: String, Equatable {
    case unavailable = "haru_unavailable"
    case busy = "haru_busy"
    case voiceSlotUnavailable = "haru_voice_slot_unavailable"
    case badGrant = "haru_bad_grant"
    case handshakeTimeout = "haru_handshake_timeout"
    case authRejected = "haru_auth_rejected"
    case connectionLost = "haru_connection_lost"
    case sessionExpired = "haru_session_expired"
}

/// Full-duplex Haru voice session over direct WSS binary PCM16 (`laa-haru.v1`),
/// conforming to `GeminiLiveSessionControlling` so `GeminiLiveConversationController`
/// drives AEC audio I/O, mute, and barge-in cleanly.
///
/// Talos guardrails enforced here:
/// - Bearer token lives in memory only for the active socket, never in URLs or logs, and is wiped on purge.
/// - Non-audio client frames (`.textTurn`, `.contextNote`, `.toolResponse`) are dropped and never sent to Colab.
/// - Local audio buffers are zero-wiped on stop/failure, and `POST /v1/calls/haru/disconnect` is triggered best-effort.
@MainActor
final class HaruLiveSession: GeminiLiveSessionControlling {
    var onEvent: (@MainActor (GeminiLiveProtocol.ServerEvent) -> Void)?
    var onStateChange: (@MainActor (GeminiLiveSession.State) -> Void)?
    var onConnectionReplaced: (@MainActor () -> Void)?
    /// Fired synchronously right before transitioning to `.failed` so AppState can trigger one-shot fallback.
    var onFatalFailure: (@MainActor (HaruFailureKind) -> Void)?
    /// Metadata-only call-start trace marks (grant, socket open, setup_ack, first audio); never carries audio or text content.
    var onTrace: (@MainActor (String) -> Void)?

    private(set) var state: GeminiLiveSession.State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    var isReady: Bool { state == .ready }
    private(set) var connectionGeneration = 0
    var stateDescription: String { "\(state)" }

    /// Count of non-audio client payloads blocked by the Talos non-confidential guardrail (observable in tests).
    private(set) var droppedNonAudioCount = 0
    /// Number of client-only disconnect requests triggered during teardown (observable in tests).
    private(set) var disconnectCallsIssued = 0
    /// Active voice slot confirmed by VM `setup_ack` (`"monet"`, `"default"`, …) and mode (`"custom_slot"` / `"synthetic"`).
    private(set) var activeVoiceSlot: String?
    private(set) var activeVoiceMode: String?

    private let grantProvider: HaruGrantProviding
    private let allowedRelayHosts: @MainActor () -> [String]
    private let voiceSlot: String?
    private let requireStaffVoice: Bool
    private let makeSocket: @MainActor (URL, String) -> HaruRelaySocket
    let handshakeTimeout: Duration
    let initialConnectBudget: Duration
    private let recoveryBudget: Duration
    private let uplinkInterval: Duration
    private let suppressionSafetyTimeout: Duration

    private var socket: HaruRelaySocket?
    private var activeToken: String?
    private var issuedGrant = false
    private var hasAttemptedMidCallRecovery = false
    private var hasLoggedFirstAudio = false
    private var burstGate = HaruSpeechBurstGate()
    private var uplinkBuffer = Data()

    private var connectTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var uplinkTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var suppressionTask: Task<Void, Never>?
    private var sessionEpoch: UInt64 = 0
    private var latestConnectEpoch: UInt64 = 0
    private let connectScopeKey: String
    private let connectInstanceID = UUID()
    private var issuedGrantToken: String?
    private static var latestConnectIDByScope: [String: UUID] = [:]

    init(
        grantProvider: HaruGrantProviding,
        allowedRelayHosts: @escaping @MainActor () -> [String] = { [] },
        voiceSlot: String? = nil,
        requireStaffVoice: Bool = true,
        connectScopeKey: String = "default",
        makeSocket: @escaping @MainActor (URL, String) -> HaruRelaySocket = { URLSessionHaruRelaySocket(url: $0, token: $1) },
        handshakeTimeout: Duration = .seconds(15),
        grantAllowance: Duration = .seconds(5),
        recoveryBudget: Duration = .seconds(6),
        uplinkInterval: Duration = .milliseconds(20),
        suppressionSafetyTimeout: Duration = .milliseconds(800)
    ) {
        self.grantProvider = grantProvider
        self.allowedRelayHosts = allowedRelayHosts
        self.voiceSlot = HaruLiveProtocol.normalizedVoiceSlot(voiceSlot)
        self.requireStaffVoice = requireStaffVoice
        self.connectScopeKey = connectScopeKey
        self.makeSocket = makeSocket
        self.handshakeTimeout = handshakeTimeout
        self.initialConnectBudget = handshakeTimeout + grantAllowance
        self.recoveryBudget = recoveryBudget
        self.uplinkInterval = uplinkInterval
        self.suppressionSafetyTimeout = suppressionSafetyTimeout
    }

    private var isStaffSlotRequested: Bool {
        guard let voiceSlot else { return false }
        return voiceSlot != "default"
    }

    func start() {
        guard state == .idle || state == .stopped else { return }
        sessionEpoch &+= 1
        let epoch = sessionEpoch
        latestConnectEpoch = epoch
        Self.latestConnectIDByScope[connectScopeKey] = connectInstanceID
        issuedGrantToken = nil
        hasAttemptedMidCallRecovery = false
        hasLoggedFirstAudio = false
        issuedGrant = false
        burstGate.reset()
        wipeUplinkBuffer()
        state = .connecting
        connectTask = Task { [weak self] in
            await self?.runConnect(epoch: epoch, isRecovery: false)
        }
    }

    func stop() {
        guard state != .stopped else { return }
        sessionEpoch &+= 1
        let shouldDisconnect = issuedGrant
        let disconnectToken = issuedGrantToken
        issuedGrantToken = nil
        purgeLocalState()
        state = .stopped
        if shouldDisconnect, Self.latestConnectIDByScope[connectScopeKey] == connectInstanceID {
            triggerBestEffortDisconnect(expectedToken: disconnectToken)
        }
    }

    func send(_ message: LiveVoiceClientMessage, onSent: (@MainActor () -> Void)?, onFailure: (@MainActor () -> Void)?) {
        switch message {
        case .audio(let pcm):
            guard state == .ready else {
                onFailure?()
                return
            }
            if !pcm.isEmpty {
                uplinkBuffer.append(pcm)
                if uplinkBuffer.count > HaruLiveProtocol.maxUplinkBufferBytes {
                    let drop = uplinkBuffer.count - HaruLiveProtocol.maxUplinkBufferBytes
                    let alignedDrop = drop + (drop & 1)
                    if alignedDrop < uplinkBuffer.count {
                        uplinkBuffer.removeFirst(alignedDrop)
                    } else {
                        uplinkBuffer.removeAll(keepingCapacity: true)
                    }
                }
            }
            onSent?()

        case .audioStreamEnd:
            // Haru is continuous full-duplex; flush any complete chunk and leave the stream open.
            onSent?()

        case .textTurn, .contextNote, .toolResponse:
            // Talos guardrail: never send chat text, context notes, or tool responses to Colab.
            droppedNonAudioCount += 1
            onFailure?()
        }
    }

    func cancelResponse() {
        suppressionTask?.cancel()
        suppressionTask = nil
        let hadBurst = burstGate.beginSuppression()
        let epoch = sessionEpoch
        if !hadBurst {
            // Emit asynchronously so GeminiLiveConversationController.interruptSpeaking()
            // finishes setting `suppressingModelTurn = true` before `.turnComplete` clears it (B12).
            suppressionTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.sessionEpoch == epoch, self.state == .ready else { return }
                self.onEvent?(.turnComplete)
            }
        } else {
            // Safety cap: if downlink stops arriving while suppressed, release suppression cleanly.
            let timeout = suppressionSafetyTimeout
            suppressionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, !Task.isCancelled, self.sessionEpoch == epoch, self.state == .ready else { return }
                if self.burstGate.finishSuppressionIfPending() {
                    self.onEvent?(.turnComplete)
                }
            }
        }
    }

    // MARK: - Connect & Recovery

    private func runConnect(epoch: UInt64, isRecovery: Bool) async {
        let deadline = ContinuousClock.now + (isRecovery ? recoveryBudget : initialConnectBudget)
        // A grant provider may stall before the socket timer even exists. Fail
        // the epoch independently, including any 401 retry, without waiting for
        // the provider to cooperate with cancellation.
        let watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.fail(.handshakeTimeout, epoch: epoch)
        }
        defer { watchdog.cancel() }
        var retriedAuth = false

        while !Task.isCancelled, sessionEpoch == epoch {
            let grant: ValidatedHaruConnectGrant
            let requestStrict = requireStaffVoice && isStaffSlotRequested
            do {
                let raw = try await grantProvider.requestConnectGrant(
                    rotate: true,
                    takeover: isRecovery,
                    ttlMinutes: 5,
                    voiceSlot: voiceSlot,
                    strict: requestStrict
                )
                guard !Task.isCancelled, sessionEpoch == epoch else {
                    if latestConnectEpoch == epoch,
                       Self.latestConnectIDByScope[connectScopeKey] == connectInstanceID {
                        triggerBestEffortDisconnect(expectedToken: raw.token)
                    }
                    return
                }
                issuedGrant = true
                issuedGrantToken = raw.token
                guard ContinuousClock.now < deadline else { fail(.handshakeTimeout, epoch: epoch); return }
                grant = try raw.validated(allowedHosts: allowedRelayHosts())
                onTrace?("Haru grant received")
            } catch let httpError as LAABridgeHTTPError where httpError.code == "haru_voice_slot_unavailable" {
                fail(.voiceSlotUnavailable, epoch: epoch)
                return
            } catch let httpError as LAABridgeHTTPError where httpError.status == 409 || httpError.code == "haru_busy" {
                fail(.busy, epoch: epoch)
                return
            } catch let bridgeError as LAABridgeError {
                switch bridgeError {
                case .conflict:
                    fail(.busy, epoch: epoch)
                case .other(let status, let code):
                    if code == "haru_voice_slot_unavailable" {
                        fail(.voiceSlotUnavailable, epoch: epoch)
                    } else if status == 409 || code == "haru_busy" {
                        fail(.busy, epoch: epoch)
                    } else {
                        fail(.unavailable, epoch: epoch)
                    }
                default:
                    fail(.unavailable, epoch: epoch)
                }
                return
            } catch is HaruGrantValidationError {
                fail(.badGrant, epoch: epoch)
                return
            } catch {
                fail(.unavailable, epoch: epoch)
                return
            }

            let candidate = makeSocket(grant.url, grant.token)
            socket = candidate
            activeToken = grant.token
            var loggedSocketOpen = false
            let noteSocketOpen: @MainActor () -> Void = { [weak self] in
                guard !loggedSocketOpen else { return }
                loggedSocketOpen = true
                self?.onTrace?("Haru socket open")
            }
            candidate.onOpen = noteSocketOpen

            let requestedSlot = voiceSlot ?? grant.voiceSlot
            let enforceStrictStaffSlot = (requestedSlot != nil && requestedSlot != "default") && (requireStaffVoice || grant.strict)
            let setupFrame = HaruLiveProtocol.encodeSetup(
                sampleRate: Int(HaruLiveProtocol.inputSampleRate),
                voiceSlot: requestedSlot,
                strict: enforceStrictStaffSlot
            )
            let handshakeResult = await performHandshake(
                socket: candidate,
                setupFrame: setupFrame,
                requestedSlot: requestedSlot,
                strictStaffSlot: enforceStrictStaffSlot,
                epoch: epoch,
                hardDeadline: deadline,
                onSocketOpen: noteSocketOpen
            )

            guard !Task.isCancelled, sessionEpoch == epoch else {
                candidate.close()
                return
            }

            guard ContinuousClock.now < deadline else { fail(.handshakeTimeout, epoch: epoch); return }
            switch handshakeResult {
            case .ready:
                // Token is no longer needed after upgrade succeeds.
                activeToken = nil
                connectionGeneration &+= 1
                burstGate.reset()
                wipeUplinkBuffer()
                let wasRecovery = isRecovery
                state = .ready
                if wasRecovery {
                    onConnectionReplaced?()
                } else {
                    onEvent?(.setupComplete)
                }
                startIO(socket: candidate, expiresInMs: grant.expiresInMs, epoch: epoch)
                return

            case .http401 where !isRecovery && !retriedAuth && ContinuousClock.now < deadline:
                retriedAuth = true
                candidate.close()
                socket = nil
                activeToken = nil
                haruSessionLogger.notice("Haru relay upgrade returned 401; re-granting once")
                continue

            case .terminal(let kind):
                fail(kind, epoch: epoch)
                return

            case .http401:
                fail(.authRejected, epoch: epoch)
                return
            }
        }
    }

    private enum HandshakeOutcome {
        case ready
        case http401
        case terminal(HaruFailureKind)
    }

    private func performHandshake(
        socket: HaruRelaySocket,
        setupFrame: Data,
        requestedSlot: String?,
        strictStaffSlot: Bool,
        epoch: UInt64,
        hardDeadline: ContinuousClock.Instant,
        onSocketOpen: @MainActor () -> Void
    ) async -> HandshakeOutcome {
        let timeoutTask = Task { [handshakeTimeout] in
            let remaining = ContinuousClock.now.duration(to: hardDeadline)
            let wait = max(.zero, min(remaining, handshakeTimeout))
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                socket.close()
            }
        }
        defer { timeoutTask.cancel() }

        do {
            try await socket.send(setupFrame)
            onSocketOpen()
            while !Task.isCancelled, sessionEpoch == epoch {
                let raw = try await socket.receive()
                switch HaruLiveProtocol.decode(raw) {
                case .setupAck(let ack):
                    if !ack.ok || ack.error != nil {
                        socket.close()
                        return .terminal(.voiceSlotUnavailable)
                    }
                    if strictStaffSlot {
                        let ackedSlot = HaruLiveProtocol.normalizedVoiceSlot(ack.voiceSlot)
                        guard let expected = requestedSlot,
                              ackedSlot == expected,
                              ack.mode == "custom_slot" else {
                            socket.close()
                            return .terminal(.voiceSlotUnavailable)
                        }
                    }
                    activeVoiceSlot = ack.voiceSlot ?? "default"
                    activeVoiceMode = ack.mode
                    onTrace?("Haru setup_ack")
                    return .ready
                case .handshake:
                    if strictStaffSlot {
                        // A strict staff call must wait for setup_ack confirming the exact custom_slot;
                        // never proceed on a raw handshake byte that could speak in default synthetic voice.
                        continue
                    }
                    return .ready
                case .audio, .textIgnored, .unknown:
                    continue
                }
            }
            return .terminal(.handshakeTimeout)
        } catch {
            if let close = await socket.serverClose(within: .milliseconds(300)) {
                return classifyHandshakeClose(close)
            }
            if ContinuousClock.now >= hardDeadline {
                return .terminal(.handshakeTimeout)
            }
            return .terminal(.handshakeTimeout)
        }
    }

    private func classifyHandshakeClose(_ close: GeminiLiveServerClose) -> HandshakeOutcome {
        if close.isHTTPStatus {
            switch close.code {
            case 401: return .http401
            case 409: return .terminal(.busy)
            case 403, 404: return .terminal(.authRejected)
            default: return .terminal(.unavailable)
            }
        }
        switch close.code {
        case 4001, 4002, 4003, 4004, 1008:
            return .terminal(.authRejected)
        default:
            return .terminal(.unavailable)
        }
    }

    // MARK: - Full-duplex I/O

    private func startIO(socket: HaruRelaySocket, expiresInMs: Int, epoch: UInt64) {
        receiveTask?.cancel()
        uplinkTask?.cancel()
        expiryTask?.cancel()

        receiveTask = Task { [weak self] in
            await self?.runReceiveLoop(socket: socket, epoch: epoch)
        }
        uplinkTask = Task { [weak self] in
            await self?.runUplinkPacer(socket: socket, epoch: epoch)
        }
        let expiryDelaySeconds = max(1.0, (Double(expiresInMs) / 1000.0) - 45.0)
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(expiryDelaySeconds))
            guard let self, !Task.isCancelled, self.sessionEpoch == epoch, self.state == .ready else { return }
            self.fail(.sessionExpired, epoch: epoch)
        }
    }

    private func runReceiveLoop(socket: HaruRelaySocket, epoch: UInt64) async {
        do {
            while !Task.isCancelled, sessionEpoch == epoch {
                let raw = try await socket.receive()
                guard !Task.isCancelled, sessionEpoch == epoch else { return }
                switch HaruLiveProtocol.decode(raw) {
                case .audio(let pcm24k):
                    if !hasLoggedFirstAudio {
                        hasLoggedFirstAudio = true
                        onTrace?("Haru first audio")
                    }
                    let events = burstGate.ingest(pcm24k)
                    for event in events {
                        if event == .turnComplete {
                            suppressionTask?.cancel()
                            suppressionTask = nil
                        }
                        onEvent?(event)
                    }
                case .setupAck(let ack):
                    if !ack.ok || ack.error != nil {
                        fail(.voiceSlotUnavailable, epoch: epoch)
                        return
                    }
                    activeVoiceSlot = ack.voiceSlot ?? "default"
                    activeVoiceMode = ack.mode
                case .handshake, .textIgnored, .unknown:
                    continue
                }
            }
        } catch {
            guard !Task.isCancelled, sessionEpoch == epoch, state == .ready else { return }
            let close = await socket.serverClose(within: .milliseconds(300))
            guard !Task.isCancelled, sessionEpoch == epoch, state == .ready else { return }
            handleMidCallDrop(close: close, epoch: epoch)
        }
    }

    private func runUplinkPacer(socket: HaruRelaySocket, epoch: UInt64) async {
        let interval = uplinkInterval
        while !Task.isCancelled, sessionEpoch == epoch, state == .ready {
            if uplinkBuffer.count >= HaruLiveProtocol.uplinkChunkBytes {
                let chunk = Data(uplinkBuffer.prefix(HaruLiveProtocol.uplinkChunkBytes))
                uplinkBuffer.removeFirst(HaruLiveProtocol.uplinkChunkBytes)
                let frame = HaruLiveProtocol.encodePCMIn(chunk)
                do {
                    try await socket.send(frame)
                } catch {
                    // Receive loop owns connection drop / recovery.
                    return
                }
            }
            try? await Task.sleep(for: interval)
        }
    }

    private func handleMidCallDrop(close: GeminiLiveServerClose?, epoch: UInt64) {
        if let close, Self.isTerminalMidCallClose(close) {
            let kind: HaruFailureKind = close.code == 4004 ? .busy : .authRejected
            fail(kind, epoch: epoch)
            return
        }
        guard !hasAttemptedMidCallRecovery else {
            fail(.connectionLost, epoch: epoch)
            return
        }
        hasAttemptedMidCallRecovery = true
        haruSessionLogger.notice("Haru mid-call socket dropped; attempting bounded recovery")
        teardownActiveSocketOnly()
        state = .reconnecting
        connectTask = Task { [weak self] in
            await self?.runConnect(epoch: epoch, isRecovery: true)
        }
    }

    private static func isTerminalMidCallClose(_ close: GeminiLiveServerClose) -> Bool {
        if close.isHTTPStatus {
            return [400, 401, 403, 404, 409].contains(close.code)
        }
        return [1008, 4001, 4002, 4003, 4004].contains(close.code)
    }

    // MARK: - Failure & Purge

    private func fail(_ kind: HaruFailureKind, epoch: UInt64) {
        guard sessionEpoch == epoch else { return }
        sessionEpoch &+= 1
        let shouldDisconnect = issuedGrant
        let disconnectToken = issuedGrantToken
        issuedGrantToken = nil
        purgeLocalState()
        onFatalFailure?(kind)
        state = .failed(kind.rawValue)
        if shouldDisconnect, Self.latestConnectIDByScope[connectScopeKey] == connectInstanceID {
            triggerBestEffortDisconnect(expectedToken: disconnectToken)
        }
    }

    private func teardownActiveSocketOnly() {
        receiveTask?.cancel()
        receiveTask = nil
        uplinkTask?.cancel()
        uplinkTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        suppressionTask?.cancel()
        suppressionTask = nil
        socket?.close()
        socket = nil
        activeToken = nil
        wipeUplinkBuffer()
        burstGate.reset()
    }

    private func purgeLocalState() {
        connectTask?.cancel()
        connectTask = nil
        teardownActiveSocketOnly()
        issuedGrant = false
    }

    private func wipeUplinkBuffer() {
        if !uplinkBuffer.isEmpty {
            // Pacing and overflow use removeFirst; a partial Data tail need not start at zero.
            uplinkBuffer.resetBytes(in: uplinkBuffer.indices)
            uplinkBuffer.removeAll(keepingCapacity: false)
        }
    }

    private func triggerBestEffortDisconnect(expectedToken: String? = nil) {
        disconnectCallsIssued += 1
        let provider = grantProvider
        Task { @MainActor in
            await provider.disconnectClient(expectedToken: expectedToken)
        }
    }
}
#endif
