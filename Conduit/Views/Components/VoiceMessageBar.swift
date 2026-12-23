//
//  VoiceMessageBar.swift
//  Conduit
//
//  The composer while a voice message is recorded, then previewed: throw
//  it away, stop, listen back and send. Shown in place of the message
//  field; the typed draft waits underneath.
//

import SwiftUI
#if LAA_BUILD
import LAAKit
#endif

struct VoiceMessageBar: View {
    @ObservedObject var recorder: VoiceMessageRecorder
    /// Sends the recorded message. A closure rather than AppState, so the
    /// bar doesn't redraw with every AppState change.
    let send: () -> Void

    private static let controlSize: CGFloat = 36

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                discardButton
                switch recorder.phase {
                case .recorded:
                    if let recording = recorder.recording {
                        preview(recording)
                        sendButton
                    }
                default:
                    VoiceMessageRecordingRow(meter: recorder.meter, phase: recorder.phase, isHeld: recorder.isHeld)
                    if !recorder.isHeld {
                        stopButton
                    }
                }
            }
            if recorder.phase == .recorded, let words = recorder.recording?.transcript, !words.isEmpty {
                Text(verbatim: words)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(.horizontal, 6)
                    .accessibilityLabel(AppLocalization.string("Transcript: \(words)"))
            }
            if let message = recorder.errorMessage {
                Text(verbatim: message)
                    .font(.footnote)
                    .foregroundStyle(errorColor)
                    .padding(.horizontal, 6)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private var errorColor: Color {
#if LAA_BUILD
        LAAColor.end
#else
        Color.red
#endif
    }

    @ViewBuilder private var discardButton: some View {
        #if LAA_BUILD
        LAAGlassActionButton(
            systemImage: "trash",
            label: AppLocalization.string("Delete voice message"),
            role: .neutral,
            enabled: !recorder.isSending
        ) {
            Haptics.light()
            recorder.cancel()
        }
        #else
        Button {
            Haptics.light()
            recorder.cancel()
        } label: {
            Image(systemName: "trash")
                .font(.body.weight(.semibold))
                .conduitFixedGlyph()
                .foregroundStyle(.secondary)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(recorder.isSending)
        .accessibilityLabel(AppLocalization.string("Delete voice message"))
        #endif
    }

    @ViewBuilder private var stopButton: some View {
        #if LAA_BUILD
        if recorder.phase == .recording {
            LAAGlassActionButton(
                systemImage: "stop.fill",
                label: AppLocalization.string("Stop recording"),
                role: .stop
            ) {
                Haptics.light()
                Task { await recorder.stop() }
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .tint(LAAColor.end)
                .frame(width: ComposerShared.controlVisual, height: ComposerShared.controlVisual)
                .laaInteractiveGlass(in: Circle(), interactive: false)
                .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
                .contentShape(Rectangle())
                .accessibilityLabel(AppLocalization.string("Stop recording"))
        }
        #else
        Button {
            Haptics.light()
            Task { await recorder.stop() }
        } label: {
            Group {
                if recorder.phase == .recording {
                    Image(systemName: "stop.fill")
                        .font(.body.weight(.semibold))
                        .conduitFixedGlyph()
                        .foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: Self.controlSize, height: Self.controlSize)
            .background(Color.red, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppLocalization.string("Stop recording"))
        .disabled(recorder.phase != .recording)
        #endif
    }

    private func preview(_ recording: VoiceMessageRecorder.Recording) -> some View {
        InlineAudioClipView(
            id: "voice-message-preview:\(recording.url.lastPathComponent)",
            name: AppLocalization.string("Voice message, \(VoiceMessage.durationLabel(recording.duration))"),
            filename: recording.url.lastPathComponent,
            style: .card,
            opening: false,
            load: {
                let url = recording.url
                return await Task.detached { try? Data(contentsOf: url) }.value
            },
            openFull: {},
            showsOpenButton: false
        )
    }

    @ViewBuilder private var sendButton: some View {
        #if LAA_BUILD
        if recorder.isSending {
            ProgressView()
                .controlSize(.small)
                .tint(LAAColor.secondaryText)
                .frame(width: ComposerShared.controlVisual, height: ComposerShared.controlVisual)
                .laaInteractiveGlass(in: Circle(), interactive: false, tinted: true)
                .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
                .contentShape(Rectangle())
                .accessibilityLabel(AppLocalization.string("Send voice message"))
        } else {
            LAAGlassActionButton(
                systemImage: "arrow.up",
                label: AppLocalization.string("Send voice message"),
                role: .send,
                enabled: !recorder.isSending
            ) {
                send()
            }
        }
        #else
        Button {
            send()
        } label: {
            Group {
                if recorder.isSending {
                    ProgressView().tint(Color.black.opacity(0.82))
                } else {
                    Image(systemName: "arrow.up")
                        .font(.body.weight(.bold))
                        .conduitFixedGlyph()
                        .foregroundStyle(Color.black.opacity(0.82))
                }
            }
            .frame(width: Self.controlSize, height: Self.controlSize)
            .background(Color.conduitAccent, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(recorder.isSending)
        .accessibilityLabel(AppLocalization.string("Send voice message"))
        #endif
    }
}

/// The recording's red dot, time and moving level bars. Observes only the
/// meter, so its many updates redraw this row and nothing else.
private struct VoiceMessageRecordingRow: View {
    @ObservedObject var meter: VoiceMessageRecorder.Meter
    let phase: VoiceMessageRecorder.Phase
    let isHeld: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .opacity(phase == .recording ? 1 : 0.4)
            Text(verbatim: VoiceMessage.durationLabel(meter.elapsed))
                .font(.subheadline.monospacedDigit().weight(.semibold))
            if isHeld {
                Text(AppLocalization.string("Release to send, slide away to cancel"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else if phase == .starting {
                Text(AppLocalization.string("Starting…"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                levelBars
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppLocalization.string("Recording voice message, \(VoiceMessage.durationLabel(meter.elapsed))"))
    }

    private var dotColor: Color {
#if LAA_BUILD
        LAAColor.end
#else
        Color.red
#endif
    }

    private var levelColor: Color {
#if LAA_BUILD
        LAAColor.text.opacity(0.55)
#else
        Color.primary.opacity(0.55)
#endif
    }

    private var levelBars: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(paddedLevels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(levelColor)
                    .frame(width: 3, height: 4 + 18 * CGFloat(level))
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }

    /// Always the full row of bars, quiet ones first until it fills.
    private var paddedLevels: [Float] {
        let missing = VoiceMessageRecorder.levelCount - meter.levels.count
        return Array(repeating: 0, count: max(0, missing)) + meter.levels
    }
}
