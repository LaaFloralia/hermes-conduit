#if LAA_BUILD
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Profile IDs are stable; display names can be changed on the host.
enum LAAStaff: String, CaseIterable {
    case monet, monetUncensored = "monet-uncensored", argus, cfo, cio, cos, cso, cto, researcher, design, soap

    init?(profile: String) {
        let profile = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard profile.hasPrefix("laa-") else { return nil }
        self.init(rawValue: String(profile.dropFirst(4)))
    }

    /// An LAA profile the app seats nowhere (retired contractors such as Dots):
    /// no list shows it and no link opens it.
    static func isHidden(profile: String) -> Bool {
        let profile = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return profile.hasPrefix("laa-") && LAAStaff(profile: profile) == nil
    }

    /// Where a person sits in Chat: Monet at the top, the seated employees,
    /// then dispatch contractors (薬用石鹸, restored 2026-12-07). Dots stays retired.
    enum Placement: String, CaseIterable {
        case monet, employee, contractor
    }

    /// Fixed here: Hermes' `/api/profiles` carries no group, and the list
    /// does not pass through the Bridge.
    var placement: Placement {
        switch self {
        case .monet, .monetUncensored: return .monet
        case .argus, .cfo, .cio, .cos, .cso, .cto, .researcher, .design: return .employee
        case .soap: return .contractor
        }
    }

    /// The people of one group, in the list's order.
    static func members(of placement: Placement) -> [LAAStaff] { allCases.filter { $0.placement == placement } }

    /// In-app calls (Haru Live / Local Live / Gemini Live): supported by all seated staff
    /// and the isolated Monet（無検閲） channel; unavailable for dispatch contractors.
    var supportsCalls: Bool { placement != .contractor }

    var name: String {
        switch self {
        case .monet: return "Monet"
        case .monetUncensored: return "Monet（無検閲）"
        case .argus: return "Argus"
        case .cfo: return "Morgan"
        case .cio: return "Shannon"
        case .cos: return "Merlin"
        case .cso: return "Talos"
        case .cto: return "Ada"
        case .researcher: return "Fermi"
        case .design: return "Iris"
        case .soap: return "薬用石鹸"
        }
    }

    /// Canonical plain-language role label displayed beside the staff name across
    /// Chat, All Staff, headers, and member lists (single source of truth).
    var role: String {
        switch self {
        case .monet: return "秘書・統括"
        case .monetUncensored: return "秘書・統括"
        case .argus: return "トレード"
        case .cfo: return "会計・税務"
        case .cio: return "市場・情報"
        case .cos: return "業務・進行"
        case .cso: return "Security"
        case .cto: return "Dev / Infra"
        case .researcher: return "調査・検証"
        case .design: return "Design"
        case .soap: return "派遣・制作代行"
        }
    }

    /// Former acronyms/titles preserved for `@mention` resolution and search.
    var legacyRoleAliases: [String] {
        switch self {
        case .monet, .monetUncensored: return ["Secretary", "社長秘書・総合アドバイザー"]
        case .argus: return ["Head Trader", "Trade"]
        case .cfo: return ["CFO"]
        case .cio: return ["CIO"]
        case .cos: return ["COS"]
        case .cso: return ["CSO", "セキュリティ"]
        case .cto: return ["CTO", "開発・インフラ"]
        case .researcher: return ["Researcher", "Research"]
        case .design: return ["Design Lead", "デザイン"]
        case .soap: return ["Soap", "Muse", "派遣社員", "制作と作業の代行（Muse）"]
        }
    }
}

struct StaffAssets: Equatable {
    var avatar: URL? = nil
    var hero: URL? = nil
    var loop: URL? = nil
    var thinkingLoop: URL? = nil
    var researchLoop: URL? = nil
    var callIdleLoop: URL? = nil
    var turn: URL? = nil
    var defaultMark: URL? = nil
}

struct StaffAssetResolver {
    let root: URL
    var exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }

    static var bundled: StaffAssetResolver {
        StaffAssetResolver(root: Bundle.main.resourceURL ?? Bundle.main.bundleURL)
    }

    func resolve(profile: String) -> StaffAssets {
        let normalized = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty || normalized == "default" {
            return StaffAssets(defaultMark: present(root.appendingPathComponent("callkit-icon-template-120.png")))
        }
        guard let staff = LAAStaff(profile: normalized) else { return StaffAssets() }
        let name = staff.rawValue
        let directory = root.appendingPathComponent("staff/\(name)", isDirectory: true)
        return StaffAssets(
            avatar: present(directory.appendingPathComponent("\(name)-avatar-512.png")),
            hero: present(directory.appendingPathComponent("\(name)-hero-1024.png")),
            loop: present(directory.appendingPathComponent("\(name)-idle-512.mov")),
            thinkingLoop: present(directory.appendingPathComponent("\(name)-thinking-512.mov")),
            researchLoop: present(directory.appendingPathComponent("\(name)-research-512.mov")),
            callIdleLoop: present(directory.appendingPathComponent("\(name)-idle-768.mov"))
                ?? present(directory.appendingPathComponent("\(name)-idle-1024.mov")),
            turn: present(directory.appendingPathComponent("\(name)-turn.heic"))
        )
    }

    func isMascot(_ url: URL) -> Bool {
        url.path.hasPrefix(root.appendingPathComponent("staff", isDirectory: true).path)
    }

    private func present(_ url: URL) -> URL? { exists(url) ? url : nil }
}

/// Eight-state persona motion vocabulary shared across Chat, Work, Call,
/// Watch, and Live Activities (VQ-01/VQ-04).
enum LAAStaffMotionState: String, Codable, Hashable, CaseIterable, Sendable {
    case idle
    case thinking
    case researching
    case tool
    case speaking
    case listening
    case done
    case error
}

/// Presentation surface used to choose clip resolution and still-only fallback.
enum LAAStaffSurface: String, Codable, Hashable, CaseIterable, Sendable {
    case chat
    case work
    case call
    case compact
}

enum LAAStaffClipKind: String, Codable, Hashable, Sendable {
    case still
    case idle
    case thinking
    case research
    case callIdle
}

/// Resolved playback parameters emitted by `LAAStaffMotionMachine`.
struct LAAStaffMotionDecision: Equatable, Sendable {
    var clip: LAAStaffClipKind
    var playbackRate: Float
    var crossfadeDuration: TimeInterval
    var shouldPlayVideo: Bool
    var freezesFrameOne: Bool

    func url(in assets: StaffAssets) -> URL? {
        switch clip {
        case .still: return nil
        case .idle: return assets.loop ?? assets.callIdleLoop
        case .thinking: return assets.thinkingLoop ?? assets.callIdleLoop ?? assets.loop
        case .research: return assets.researchLoop ?? assets.thinkingLoop ?? assets.callIdleLoop ?? assets.loop
        case .callIdle: return assets.callIdleLoop ?? assets.loop
        }
    }
}

/// Pure, deterministic state machine mapping `LAAStaffMotionState` and
/// surface constraints into clip choice, playback speed, and crossfade timing.
enum LAAStaffMotionMachine {
    static let minCrossfadeDuration: TimeInterval = 0.12
    static let defaultCrossfadeDuration: TimeInterval = 0.16
    static let maxCrossfadeDuration: TimeInterval = 0.20

    static func clampedCrossfade(_ duration: TimeInterval, reduceMotion: Bool = false, lowPower: Bool = false) -> TimeInterval {
        guard !reduceMotion, !lowPower else { return 0 }
        return min(maxCrossfadeDuration, max(minCrossfadeDuration, duration))
    }

    static func resolve(
        state: LAAStaffMotionState,
        surface: LAAStaffSurface = .chat,
        size: CGFloat = 40,
        visible: Bool = true,
        active: Bool = true,
        reduceMotion: Bool = false,
        lowPower: Bool = false,
        scrolling: Bool = false,
        assets: StaffAssets,
        requestedCrossfade: TimeInterval = defaultCrossfadeDuration
    ) -> LAAStaffMotionDecision {
        let crossfade = clampedCrossfade(requestedCrossfade, reduceMotion: reduceMotion, lowPower: lowPower)
        let hasLargeSurface = (surface == .call || size >= 160)
        let idleClip: LAAStaffClipKind? = (hasLargeSurface && assets.callIdleLoop != nil)
            ? .callIdle
            : (assets.loop != nil ? .idle : (assets.callIdleLoop != nil ? .callIdle : nil))
        let thinkingClip: LAAStaffClipKind? = assets.thinkingLoop != nil ? .thinking : idleClip
        let researchClip: LAAStaffClipKind? = assets.researchLoop != nil ? .research : thinkingClip

        let baseAllowed = visible && active && !reduceMotion && !lowPower && !scrolling && surface != .compact

        switch state {
        case .idle:
            guard baseAllowed, let clip = idleClip else {
                return LAAStaffMotionDecision(clip: .still, playbackRate: 0, crossfadeDuration: crossfade, shouldPlayVideo: false, freezesFrameOne: true)
            }
            return LAAStaffMotionDecision(clip: clip, playbackRate: 1.0, crossfadeDuration: crossfade, shouldPlayVideo: true, freezesFrameOne: false)
        case .thinking:
            guard baseAllowed, let clip = thinkingClip else {
                return LAAStaffMotionDecision(clip: .still, playbackRate: 0, crossfadeDuration: crossfade, shouldPlayVideo: false, freezesFrameOne: true)
            }
            return LAAStaffMotionDecision(clip: clip, playbackRate: 1.0, crossfadeDuration: crossfade, shouldPlayVideo: true, freezesFrameOne: false)
        case .researching:
            guard baseAllowed, let clip = researchClip else {
                return LAAStaffMotionDecision(clip: .still, playbackRate: 0, crossfadeDuration: crossfade, shouldPlayVideo: false, freezesFrameOne: true)
            }
            return LAAStaffMotionDecision(clip: clip, playbackRate: 1.0, crossfadeDuration: crossfade, shouldPlayVideo: true, freezesFrameOne: false)
        case .tool:
            guard baseAllowed, let clip = researchClip else {
                return LAAStaffMotionDecision(clip: .still, playbackRate: 0, crossfadeDuration: crossfade, shouldPlayVideo: false, freezesFrameOne: true)
            }
            return LAAStaffMotionDecision(clip: clip, playbackRate: 1.12, crossfadeDuration: crossfade, shouldPlayVideo: true, freezesFrameOne: false)
        case .speaking:
            let speakingClip = (surface == .call) ? (idleClip ?? thinkingClip) : (idleClip ?? thinkingClip)
            guard baseAllowed, let clip = speakingClip else {
                return LAAStaffMotionDecision(clip: .still, playbackRate: 0, crossfadeDuration: crossfade, shouldPlayVideo: false, freezesFrameOne: true)
            }
            return LAAStaffMotionDecision(clip: clip, playbackRate: 1.4, crossfadeDuration: crossfade, shouldPlayVideo: true, freezesFrameOne: false)
        case .listening:
            guard baseAllowed, let clip = idleClip else {
                return LAAStaffMotionDecision(clip: .still, playbackRate: 0, crossfadeDuration: crossfade, shouldPlayVideo: false, freezesFrameOne: true)
            }
            return LAAStaffMotionDecision(clip: clip, playbackRate: 0.85, crossfadeDuration: crossfade, shouldPlayVideo: true, freezesFrameOne: false)
        case .done:
            // Settles cleanly back onto frame 1 still using the bounded crossfade.
            return LAAStaffMotionDecision(clip: .still, playbackRate: 1.0, crossfadeDuration: crossfade, shouldPlayVideo: false, freezesFrameOne: true)
        case .error:
            return LAAStaffMotionDecision(clip: .still, playbackRate: 0.0, crossfadeDuration: crossfade, shouldPlayVideo: false, freezesFrameOne: true)
        }
    }
}

/// How the mascot's loop runs: `lively` while the employee is answering in
/// chat or speaking on a call, `resting` the rest of the time.
enum StaffAvatarActivity: Equatable {
    case resting, lively

    var playbackRate: Float {
        switch self {
        case .resting: return 1
        case .lively: return 1.4
        }
    }

    var motionState: LAAStaffMotionState {
        switch self {
        case .resting: return .idle
        case .lively: return .speaking
        }
    }

    static func from(_ state: LAAStaffMotionState) -> StaffAvatarActivity {
        switch state {
        case .thinking, .researching, .tool, .speaking: return .lively
        case .idle, .listening, .done, .error: return .resting
        }
    }
}

#if canImport(SwiftUI) && canImport(UIKit)
/// Compact still-based badge safe for Watch, Dynamic Island, notification, and
/// compact Work list rows (zero `AVPlayer`, respects Reduce Motion).
struct LAAStaffThinkingBadge: View {
    let profile: String
    var state: LAAStaffMotionState = .idle
    var size: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private var staff: LAAStaff? { LAAStaff(profile: profile) }
    private var shouldBreathe: Bool {
        !reduceMotion && (state == .thinking || state == .researching || state == .tool || state == .speaking)
    }
    private var accentColor: Color {
        switch state {
        case .error: return Color.primary
        case .done: return Color.accentColor
        case .researching: return Color.accentColor.opacity(0.85)
        default: return Color.accentColor
        }
    }
    private var badgeBorderColor: Color {
        Color.primary.opacity(0.22)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            stillImage
                .frame(width: size, height: size)
                .opacity(shouldBreathe && pulse ? 0.82 : 1.0)
            if state == .thinking || state == .researching || state == .tool || state == .speaking || state == .error {
                Circle()
                    .fill(accentColor)
                    .frame(width: max(6, size * 0.28), height: max(6, size * 0.28))
                    .overlay(Circle().strokeBorder(badgeBorderColor, lineWidth: 1))
                    .scaleEffect(shouldBreathe && pulse ? 1.15 : 1.0)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onAppear { syncAnimation() }
        .onChange(of: shouldBreathe) { _, _ in syncAnimation() }
    }

    @ViewBuilder private var stillImage: some View {
        if let uiImage = Self.loadBadgeImage(profile: profile, staff: staff) {
            Image(uiImage: uiImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else {
            Circle()
                .fill(accentColor.opacity(0.16))
                .overlay(
                    Text(verbatim: String((staff?.name ?? "L").prefix(1)))
                        .font(.system(size: max(9, size * 0.44), weight: .semibold))
                        .foregroundStyle(accentColor)
                )
        }
    }

    private func syncAnimation() {
        guard shouldBreathe else {
            pulse = false
            return
        }
        withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
            pulse = true
        }
    }

    private static func loadBadgeImage(profile: String, staff: LAAStaff?) -> UIImage? {
        if let avatarURL = StaffAssetResolver.bundled.resolve(profile: profile).avatar,
           let img = UIImage(contentsOfFile: avatarURL.path) {
            return img
        }
        if let id = staff?.rawValue {
            if let path = Bundle.main.path(forResource: id, ofType: "png", inDirectory: "staff"),
               let img = UIImage(contentsOfFile: path) {
                return img
            }
            if let img = UIImage(named: "LAAStaffAvatar-\(id)") {
                return img
            }
        }
        return nil
    }
}
#endif

struct StaffAvatarPlaybackPolicy: Equatable {
    var visible: Bool
    var active: Bool
    var reduceMotion: Bool
    var lowPower: Bool
    var scrolling: Bool
    var hasLoop: Bool

    var shouldPlay: Bool {
        visible && active && !reduceMotion && !lowPower && !scrolling && hasLoop
    }

    /// The video is transparent around the mascot, so a still left underneath
    /// shows through it as a second, unmoving mascot.
    func showsStill(videoOnScreen: Bool) -> Bool {
        !(shouldPlay && videoOnScreen)
    }
}
#endif
