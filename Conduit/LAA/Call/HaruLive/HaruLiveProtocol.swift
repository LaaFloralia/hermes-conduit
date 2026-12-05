#if LAA_BUILD
import Foundation

/// Binary framing for the LAA Haru Cloudflare relay (`laa-haru.v1`, direct PCM16 mode).
///
/// Wire contract (`hq/harness/colab_haru_remote.py`):
/// - Client -> VM:
///   - `0x10` + UTF-8 JSON `{"type":"setup","sample_rate":16000,"voice_slot":"...","strict":true}` (optional `voice_slot`, `strict`)
///   - `0x11` + raw 16 kHz mono signed 16-bit little-endian PCM
/// - VM -> Client:
///   - `0x00` (1 byte): handshake ready
///   - `0x10` + UTF-8 JSON `setup_ack` (`ok`, `voice_slot`, `mode`, optional `error`, `requested_slot`)
///   - `0x12` + raw 24 kHz mono signed 16-bit little-endian PCM
///   - `0x02` + UTF-8 text: ignored in v1 (non-recording / non-transcript test lane)
enum HaruLiveProtocol {
    static let protocolVersion = "laa-haru.v1"
    static let pcmFramingCapability = "pcm16-binary-v1"

    static let kindHandshake: UInt8 = 0x00
    static let kindText: UInt8 = 0x02
    static let kindSetup: UInt8 = 0x10
    static let kindPCMIn: UInt8 = 0x11
    static let kindPCMOut: UInt8 = 0x12

    static let inputSampleRate: Double = 16_000
    static let outputSampleRate: Double = 24_000
    /// 20 ms at 16 kHz mono PCM16 (320 samples * 2 bytes).
    static let uplinkChunkBytes = 640
    /// Cap buffered uplink audio at 240 ms (12 * 20 ms) to bound latency on slow links.
    static let maxUplinkBufferBytes = uplinkChunkBytes * 12

    struct SetupAck: Equatable {
        let ok: Bool
        let voiceSlot: String?
        let mode: String
        let error: String?
        let requestedSlot: String?
    }

    enum IncomingFrame: Equatable {
        case handshake
        case setupAck(SetupAck)
        case audio(Data)
        case textIgnored
        case unknown(UInt8)
    }

    /// Normalize a staff profile (`"laa-monet"`) or bare slot (`"monet"`) into an allowlisted slot id.
    static func normalizedVoiceSlot(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else { return nil }
        if value.hasPrefix("laa-") { value = String(value.dropFirst(4)) }
        guard value.count >= 1, value.count <= 24,
              let first = value.unicodeScalars.first,
              ("a"..."z").contains(first) else { return nil }
        for scalar in value.unicodeScalars {
            let ok = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_" || scalar == "-"
            if !ok { return nil }
        }
        return value
    }

    static func encodeSetup(
        sampleRate: Int = Int(inputSampleRate),
        voiceSlot: String? = nil,
        strict: Bool = true
    ) -> Data {
        var payload: [String: Any] = [
            "type": "setup",
            "sample_rate": sampleRate,
        ]
        if let slot = normalizedVoiceSlot(voiceSlot) {
            payload["voice_slot"] = slot
            if strict && slot != "default" {
                payload["strict"] = true
            }
        }
        let json = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{\"sample_rate\":16000,\"type\":\"setup\"}".utf8)
        var frame = Data(capacity: 1 + json.count)
        frame.append(kindSetup)
        frame.append(json)
        return frame
    }

    static func encodePCMIn(_ pcm16: Data) -> Data {
        // Align to 2-byte int16 sample boundary.
        let alignedCount = pcm16.count - (pcm16.count & 1)
        var frame = Data(capacity: 1 + alignedCount)
        frame.append(kindPCMIn)
        if alignedCount > 0 {
            frame.append(pcm16.prefix(alignedCount))
        }
        return frame
    }

    static func decode(_ frame: Data) -> IncomingFrame {
        guard let kind = frame.first else { return .unknown(0xFF) }
        switch kind {
        case kindHandshake:
            return .handshake
        case kindSetup:
            let payload = Data(frame.dropFirst())
            if let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
               obj["type"] as? String == "setup_ack" {
                let error = obj["error"] as? String
                let ok = (obj["ok"] as? Bool) ?? (error == nil)
                let slot = obj["voice_slot"] as? String
                let mode = (obj["mode"] as? String) ?? (ok ? "synthetic" : "error")
                let requested = obj["requested_slot"] as? String
                return .setupAck(SetupAck(
                    ok: ok,
                    voiceSlot: slot,
                    mode: mode,
                    error: error,
                    requestedSlot: requested
                ))
            }
            return .unknown(kind)
        case kindText:
            return .textIgnored
        case kindPCMOut:
            let payload = frame.dropFirst()
            let alignedCount = payload.count - (payload.count & 1)
            guard alignedCount > 0 else { return .audio(Data()) }
            return .audio(Data(payload.prefix(alignedCount)))
        default:
            return .unknown(kind)
        }
    }
}
#endif
