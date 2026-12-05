#if LAA_BUILD
import Foundation

/// Converts Haru's continuous 24 kHz full-duplex PCM16 downlink stream into discrete
/// `GeminiLiveProtocol.ServerEvent` bursts (`.audio` + `.turnComplete`), and handles
/// barge-in / Interrupt suppression without stranding `suppressingModelTurn` (Mythos B12).
struct HaruSpeechBurstGate {
    enum State: Equatable {
        case idle
        case speaking(silentWindows: Int)
        case suppressed(silentWindows: Int)
    }

    static let defaultSampleRate: Double = 24_000
    /// 20 ms at 24 kHz = 480 samples = 960 bytes.
    static let defaultSubWindowSamples = 480
    static let defaultSpeechRMSThreshold: Double = 0.008
    /// 6 * 20 ms = 120 ms pre-roll to preserve attack transients.
    static let defaultPreRollWindows = 6
    /// 23 * 20 ms = 460 ms silence hang before emitting `.turnComplete`.
    static let defaultSilenceHangWindows = 23

    let sampleRate: Double
    let subWindowBytes: Int
    let speechRMSThreshold: Double
    let preRollWindows: Int
    let silenceHangWindows: Int

    private(set) var state: State = .idle
    private var remainder = Data()
    private var preRoll: [Data] = []

    init(
        sampleRate: Double = defaultSampleRate,
        subWindowSamples: Int = defaultSubWindowSamples,
        speechRMSThreshold: Double = defaultSpeechRMSThreshold,
        preRollWindows: Int = defaultPreRollWindows,
        silenceHangWindows: Int = defaultSilenceHangWindows
    ) {
        self.sampleRate = sampleRate
        self.subWindowBytes = max(2, subWindowSamples * 2)
        self.speechRMSThreshold = speechRMSThreshold
        self.preRollWindows = max(0, preRollWindows)
        self.silenceHangWindows = max(1, silenceHangWindows)
    }

    var isSpeaking: Bool {
        if case .speaking = state { return true }
        return false
    }

    var isSuppressed: Bool {
        if case .suppressed = state { return true }
        return false
    }

    /// Feed raw 24 kHz mono PCM16 bytes from the relay and return any synthesized server events.
    mutating func ingest(_ pcm24k: Data) -> [GeminiLiveProtocol.ServerEvent] {
        guard !pcm24k.isEmpty else { return [] }
        remainder.append(pcm24k)
        var events: [GeminiLiveProtocol.ServerEvent] = []
        var audioToEmit = Data()

        func flushAudio() {
            guard !audioToEmit.isEmpty else { return }
            events.append(.audio(audioToEmit, sampleRate: sampleRate))
            audioToEmit = Data()
        }

        var cursor = remainder.startIndex
        while remainder.distance(from: cursor, to: remainder.endIndex) >= subWindowBytes {
            let next = remainder.index(cursor, offsetBy: subWindowBytes)
            let window = Data(remainder[cursor..<next])
            cursor = next
            let voiced = Self.normalizedRMS(pcm16: window) >= speechRMSThreshold

            switch state {
            case .idle:
                if voiced {
                    for prior in preRoll { audioToEmit.append(prior) }
                    preRoll.removeAll(keepingCapacity: true)
                    audioToEmit.append(window)
                    state = .speaking(silentWindows: 0)
                } else if preRollWindows > 0 {
                    preRoll.append(window)
                    if preRoll.count > preRollWindows {
                        preRoll.removeFirst(preRoll.count - preRollWindows)
                    }
                }

            case .speaking(var silentWindows):
                audioToEmit.append(window)
                if voiced {
                    silentWindows = 0
                    state = .speaking(silentWindows: 0)
                } else {
                    silentWindows += 1
                    if silentWindows >= silenceHangWindows {
                        flushAudio()
                        events.append(.turnComplete)
                        state = .idle
                    } else {
                        state = .speaking(silentWindows: silentWindows)
                    }
                }

            case .suppressed(var silentWindows):
                // Drop model audio until the interrupted burst goes quiet for the hang interval.
                if voiced {
                    silentWindows = 0
                    state = .suppressed(silentWindows: 0)
                } else {
                    silentWindows += 1
                    if silentWindows >= silenceHangWindows {
                        events.append(.turnComplete)
                        state = .idle
                    } else {
                        state = .suppressed(silentWindows: silentWindows)
                    }
                }
            }
        }

        flushAudio()
        if cursor > remainder.startIndex {
            remainder = Data(remainder[cursor...])
        }
        return events
    }

    /// Begin suppressing the current model burst after user barge-in / Interrupt.
    /// Returns `true` if a burst was active (so `.turnComplete` will fire once silence elapses),
    /// or `false` if already idle (caller should emit `.turnComplete` asynchronously so
    /// `GeminiLiveConversationController.suppressingModelTurn` clears cleanly).
    mutating func beginSuppression() -> Bool {
        preRoll.removeAll(keepingCapacity: false)
        switch state {
        case .speaking, .suppressed:
            state = .suppressed(silentWindows: 0)
            return true
        case .idle:
            return false
        }
    }

    /// Force-complete an active suppression (used by the safety timeout when downlink pauses).
    mutating func finishSuppressionIfPending() -> Bool {
        guard case .suppressed = state else { return false }
        state = .idle
        return true
    }

    mutating func reset() {
        state = .idle
        if !remainder.isEmpty {
            remainder.resetBytes(in: 0..<remainder.count)
            remainder.removeAll(keepingCapacity: false)
        }
        for index in preRoll.indices {
            if !preRoll[index].isEmpty {
                preRoll[index].resetBytes(in: 0..<preRoll[index].count)
            }
        }
        preRoll.removeAll(keepingCapacity: false)
    }

    static func normalizedRMS(pcm16: Data) -> Double {
        let sampleCount = pcm16.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSquares: Double = 0
        pcm16.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1])
                let sample = Int16(bitPattern: lo | (hi << 8))
                let value = Double(sample)
                sumSquares += value * value
            }
        }
        return sqrt(sumSquares / Double(sampleCount)) / 32_768.0
    }
}
#endif
