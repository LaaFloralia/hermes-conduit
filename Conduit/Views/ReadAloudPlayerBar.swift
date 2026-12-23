//
//  ReadAloudPlayerBar.swift
//  Conduit
//
//  While a reply is read aloud, a small player sits where the minimised
//  call bar does (#759): pause and resume, the Read Aloud speed (changeable
//  while it plays) and stop.
//

import SwiftUI
#if LAA_BUILD
import LAAKit
#endif

struct ReadAloudPlayerBar: View {
    @ObservedObject var controller: MessageReadAloudController
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 24
#if LAA_BUILD
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var laaForceReduceMotion
#endif

    var body: some View {
        VStack(spacing: 0) {
            if let reading = controller.nowReading {
                row(reading)
                    .transition(barTransition)
            }
        }
        .animation(barMotion, value: controller.nowReading?.messageID)
    }

    /// LAA: the floating bar arrives on the shared bar spring
    /// (LAAInteractionMotion.bar) and, under Reduce Motion, appears at once.
    private var barMotion: Animation? {
#if LAA_BUILD
        LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion || laaForceReduceMotion)
#else
        .spring(response: 0.35, dampingFraction: 0.85)
#endif
    }

    /// Up from the bottom with a fade; a fade alone under Reduce Motion (LAA).
    private var barTransition: AnyTransition {
#if LAA_BUILD
        LAAGlassMotion.transition(.move(edge: .bottom).combined(with: .opacity),
                                  reduceMotion: reduceMotion || laaForceReduceMotion)
#else
        .move(edge: .bottom).combined(with: .opacity)
#endif
    }

    private var status: String {
        if case .preparing = controller.state { return AppLocalization.string("Preparing…") }
        return controller.isPaused ? AppLocalization.string("Paused") : AppLocalization.string("Reading aloud")
    }

    private func row(_ reading: MessageReadAloudController.NowReading) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill")
#if LAA_BUILD
                    .font(.system(size: LAAIconSize.inline * LAAType.platformScale, weight: .regular))
                    .foregroundStyle(LAAColor.link)
#else
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.conduitAccent)
#endif
                    .frame(width: iconWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: reading.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)

            ReadAloudControls(controller: controller)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
#if LAA_BUILD
        .laaInteractiveGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
#else
        .conduitGlassControl(cornerRadius: 20, tint: Color.conduitAccent.opacity(0.10))
#endif
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}

/// Pause or resume, speed and stop.
struct ReadAloudControls: View {
    @ObservedObject var controller: MessageReadAloudController

    private var isPlaying: Bool {
        if case .playing = controller.state { return true }
        return false
    }

    private var isActive: Bool {
        switch controller.state {
        case .preparing, .playing: return true
        case .idle, .failed: return false
        }
    }

    private let buttonSide: CGFloat = 44
    private let symbolFont: Font = .body.weight(.semibold)

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                Picker(selection: Binding(
                    get: { controller.speed },
                    set: { speed in
                        Haptics.light()
                        controller.setSpeed(speed)
                    }
                )) {
                    ForEach(ReadAloudSpeed.allCases) { speed in
                        Text(verbatim: speed.label).tag(speed)
                    }
                } label: {
                    Text(AppLocalization.string("Speed"))
                }
            } label: {
                Text(verbatim: controller.speed.label)
                    .font(.caption.weight(.semibold).monospacedDigit())
#if LAA_BUILD
                    .frame(minWidth: LAAButtonMetrics.chromeSurfaceHit, minHeight: LAAButtonMetrics.chromeSurfaceHit)
#else
                    .frame(minWidth: buttonSide, minHeight: buttonSide)
#endif
                    .contentShape(Rectangle())
            }
#if LAA_BUILD
            .buttonStyle(LAATactilePressButtonStyle())
#endif
            .accessibilityLabel(Text(AppLocalization.string("Speed")))
            .accessibilityValue(Text(verbatim: controller.speed.label))

            Button {
                Haptics.light()
                controller.togglePause()
            } label: {
                #if LAA_BUILD
                Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.regular)
                    .frame(width: LAAButtonMetrics.chromeIcon.glyph, height: LAAButtonMetrics.chromeIcon.glyph)
                    .frame(minWidth: LAAButtonMetrics.chromeSurfaceHit, minHeight: LAAButtonMetrics.chromeSurfaceHit)
                    .contentShape(Rectangle())
                #else
                Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                    .font(symbolFont)
                    .frame(minWidth: buttonSide, minHeight: buttonSide)
                    .contentShape(Rectangle())
                #endif
            }
            #if LAA_BUILD
            .buttonStyle(LAATactilePressButtonStyle())
            #endif
            .disabled(!isPlaying)
            .accessibilityLabel(controller.isPaused
                ? Text(AppLocalization.string("Resume reading response"))
                : Text(AppLocalization.string("Pause reading response")))

            Button {
                Haptics.medium()
                controller.stop()
            } label: {
                #if LAA_BUILD
                Image(systemName: "stop.fill")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.regular)
                    .frame(width: LAAButtonMetrics.chromeIcon.glyph, height: LAAButtonMetrics.chromeIcon.glyph)
                    .frame(minWidth: LAAButtonMetrics.chromeSurfaceHit, minHeight: LAAButtonMetrics.chromeSurfaceHit)
                    .contentShape(Rectangle())
                #else
                Image(systemName: "stop.fill")
                    .font(symbolFont)
                    .frame(minWidth: buttonSide, minHeight: buttonSide)
                    .contentShape(Rectangle())
                #endif
            }
            #if LAA_BUILD
            .buttonStyle(LAATactilePressButtonStyle())
            #endif
            .disabled(!isActive)
            .accessibilityLabel(Text(AppLocalization.string("Stop reading response")))
        }
#if LAA_BUILD
        .foregroundStyle(LAAColor.link)
#else
        .foregroundStyle(Color.conduitAccent)
#endif
    }
}
