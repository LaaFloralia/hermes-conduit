#if LAA_BUILD
import Foundation
#if canImport(BackgroundAssets)
import BackgroundAssets
#endif
#if canImport(Security)
import Security
#endif
#if canImport(System)
import System
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Profile IDs are stable; display names can be changed on the host.
enum LAAStaff: String, CaseIterable {
    case monet, cmo, cfo, cpo, cto, clo, cso, design, researcher, reviewer, argus, cro, monetUncensored = "monet-uncensored"

    init?(profile: String) {
        let profile = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard profile.hasPrefix("laa-") else { return nil }
        self.init(rawValue: String(profile.dropFirst(4)))
    }

    /// An LAA profile the app seats nowhere (backend-only profiles such as laa-soap):
    /// no Chat list shows it and no link opens it.
    static func isHidden(profile: String) -> Bool {
        let profile = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return profile.hasPrefix("laa-") && LAAStaff(profile: profile) == nil
    }

    /// Where a person sits in Chat: Monet at the top, then seated employees.
    /// `laa-soap` is kept strictly for Astrantia's Muse backend (owner, 2026-12-07).
    enum Placement: String, CaseIterable {
        case monet, employee
    }

    /// Fixed here: Hermes' `/api/profiles` carries no group, and the list
    /// does not pass through the Bridge.
    var placement: Placement {
        switch self {
        case .monet, .monetUncensored: return .monet
        case .cmo, .cfo, .cpo, .cto, .clo, .cso, .design, .researcher, .reviewer, .argus, .cro: return .employee
        }
    }

    /// All seated employees and Monet（無検閲） have adopted motion and 360° turn assets.
    var hasAdoptedMascotAssets: Bool { true }

    /// The people of one group, in the list's order.
    static func members(of placement: Placement) -> [LAAStaff] { allCases.filter { $0.placement == placement } }

    /// In-app calls (Haru Live / Local Live / Gemini Live): supported by all seated staff
    /// (including Veritas / `laa-reviewer` after J8 `dec_49ef3d65e69531db`) and the isolated
    /// Monet（無検閲） channel.
    var supportsCalls: Bool { true }

    var name: String {
        switch self {
        case .monet: return "Monet"
        case .monetUncensored: return "Monet（無検閲）"
        case .cmo: return "Flora"
        case .cfo: return "Morgan"
        case .cpo: return "Kepler"
        case .cto: return "Ada"
        case .clo: return "Solon"
        case .cso: return "Talos"
        case .design: return "Iris"
        case .researcher: return "Fermi"
        case .reviewer: return "Veritas"
        case .argus: return "Argus"
        case .cro: return "Shannon"
        }
    }

    /// Canonical plain-language role label displayed beside the staff name across
    /// Chat, All Staff, headers, and member lists (single source of truth).
    var role: String {
        switch self {
        case .monet: return "秘書・統括"
        case .monetUncensored: return "秘書・統括"
        case .cmo: return "マーケ・広報"
        case .cfo: return "会計・税務"
        case .cpo: return "企画・要件"
        case .cto: return "Dev / Infra"
        case .clo: return "法務・知財"
        case .cso: return "Security"
        case .design: return "Design"
        case .researcher: return "調査・検証"
        case .reviewer: return "独立レビュー"
        case .argus: return "トレード"
        case .cro: return "市場リスク・検証"
        }
    }

    /// Former acronyms/titles preserved for `@mention` resolution and search.
    var legacyRoleAliases: [String] {
        switch self {
        case .monet, .monetUncensored: return ["COO", "Secretary", "社長秘書・総合アドバイザー"]
        case .cmo: return ["CMO", "マーケティング"]
        case .cfo: return ["CFO"]
        case .cpo: return ["CPO", "プロダクト企画"]
        case .cto: return ["CTO", "開発・インフラ"]
        case .clo: return ["CLO", "法務・契約"]
        case .cso: return ["CISO", "CSO", "セキュリティ"]
        case .design: return ["CDO", "Design Lead", "デザイン"]
        case .researcher: return ["CKO", "Researcher", "Research"]
        case .reviewer: return ["CQO", "Reviewer", "Review", "レビュー"]
        case .argus: return ["CIO", "Head Trader", "Trade"]
        case .cro: return ["CRO", "市場・情報"]
        }
    }
}

struct StaffAssets: Equatable {
    var avatar: URL? = nil
    var hero: URL? = nil
    var loop: URL? = nil
    var thinkingLoop: URL? = nil
    var thinkingLargeLoop: URL? = nil
    var researchLoop: URL? = nil
    var callIdleLoop: URL? = nil
    var turn: URL? = nil
    var defaultMark: URL? = nil
}

/// Thread-safe registry of standardized file paths returned from Apple-hosted
/// Background Assets packs so `StaffAssetResolver.isMascot(_:)` stays accurate
/// once staff assets are served outside the app bundle.
final class LAAResolvedStaffAssetPackPaths: @unchecked Sendable {
    static let shared = LAAResolvedStaffAssetPackPaths()
    private let lock = NSLock()
    private var paths: Set<String> = []

    func record(_ url: URL) {
        let path = url.standardizedFileURL.path
        lock.lock()
        paths.insert(path)
        lock.unlock()
    }

    func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        lock.lock()
        let hit = paths.contains(path)
        lock.unlock()
        return hit
    }

    #if DEBUG
    func resetForTesting() {
        lock.lock()
        paths.removeAll()
        lock.unlock()
    }
    #endif
}

struct StaffAssetResolver {
    let root: URL
    var exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    var additionalStaffRoots: [URL] = []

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
            thinkingLargeLoop: present(directory.appendingPathComponent("\(name)-thinking-768.mov")),
            researchLoop: present(directory.appendingPathComponent("\(name)-research-512.mov")),
            callIdleLoop: present(directory.appendingPathComponent("\(name)-idle-768.mov"))
                ?? present(directory.appendingPathComponent("\(name)-idle-1024.mov")),
            turn: present(directory.appendingPathComponent("\(name)-turn.heic"))
        )
    }

    func isMascot(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL.path
        let bundledPrefix = Self.directoryPrefix(root.appendingPathComponent("staff", isDirectory: true))
        if standardized.hasPrefix(bundledPrefix) { return true }
        if additionalStaffRoots.contains(where: { standardized.hasPrefix(Self.directoryPrefix($0)) }) { return true }
        return LAAResolvedStaffAssetPackPaths.shared.contains(url)
    }

    private static func directoryPrefix(_ directory: URL) -> String {
        let path = directory.standardizedFileURL.path
        return path.hasSuffix("/") ? path : path + "/"
    }

    private func present(_ url: URL) -> URL? {
        if exists(url) { return url }
        return assetPackPresent(url)
    }

    /// Heavy staff motion clips can be split into the Apple-hosted Background
    /// Apple-hosted pack `HortensiaStaffMotion` ("staff/..." inside the pack).
    /// Until the bundled copies are removed, bundle files win; once a pack is
    /// downloaded, the same path resolves to the pack's local file URL.
    private func assetPackPresent(_ url: URL) -> URL? {
        #if canImport(BackgroundAssets) && canImport(System)
        guard #available(iOS 26.0, macOS 26.0, *) else { return nil }
        // Unit/UI test hosts are unsigned and have no team ID; AssetPackManager
        // traps in that environment, and test bundles resolve bundled fixtures.
        guard Self.supportsManagedAssetPacks,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil,
              Self.hasTeamIdentifier() else { return nil }
        let roots: [URL] = [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap { $0?.standardizedFileURL }
        guard let ownRoot = roots.first(where: { $0.path == root.standardizedFileURL.path }) else { return nil }
        let prefix = Self.directoryPrefix(ownRoot)
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { return nil }
        let relative = String(path.dropFirst(prefix.count))
        guard !relative.isEmpty,
              let packURL = try? AssetPackManager.shared.url(for: FilePath(relative)),
              exists(packURL) else { return nil }
        if relative.hasPrefix("staff/") {
            LAAResolvedStaffAssetPackPaths.shared.record(packURL)
        }
        return packURL
        #else
        return nil
        #endif
    }

    /// Managed Apple-hosted packs are delivered through TestFlight/App Store;
    /// simulators and Developer ID Mac Catalyst builds have no App Store receipt
    /// and AssetPackManager validation would trap. Keep them on bundled assets.
    private static var supportsManagedAssetPacks: Bool {
        #if targetEnvironment(simulator)
        return false
        #elseif targetEnvironment(macCatalyst)
        guard let receipt = Bundle.main.appStoreReceiptURL else { return false }
        return FileManager.default.fileExists(atPath: receipt.path)
        #else
        return true
        #endif
    }

    private static func hasTeamIdentifier() -> Bool {
        #if canImport(Security) && (os(macOS) || targetEnvironment(macCatalyst))
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else { return false }
        return true
        #else
        // iOS device builds are always signed; unsigned test/CI hosts skip
        // AssetPackManager through the XCTest guards before this check.
        return true
        #endif
    }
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
    case thinkingLarge
    case research
    case callIdle

    var isThinkingClip: Bool {
        self == .thinking || self == .thinkingLarge
    }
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
        case .thinking: return assets.thinkingLoop ?? assets.thinkingLargeLoop ?? assets.callIdleLoop ?? assets.loop
        case .thinkingLarge: return assets.thinkingLargeLoop ?? assets.thinkingLoop ?? assets.callIdleLoop ?? assets.loop
        case .research: return assets.researchLoop ?? assets.thinkingLoop ?? assets.thinkingLargeLoop ?? assets.callIdleLoop ?? assets.loop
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
        let _ = state // All eight states continuously loop the thinking clip at rate 1.0 when allowed.
        let crossfade = clampedCrossfade(requestedCrossfade, reduceMotion: reduceMotion, lowPower: lowPower)
        let baseAllowed = visible && active && !reduceMotion && !lowPower && !scrolling && surface != .compact
        let hasLargeSurface = (surface == .call || size >= 160)

        let preferredClip: LAAStaffClipKind?
        if hasLargeSurface, assets.thinkingLargeLoop != nil {
            preferredClip = .thinkingLarge
        } else if assets.thinkingLoop != nil {
            preferredClip = .thinking
        } else if assets.thinkingLargeLoop != nil {
            preferredClip = .thinkingLarge
        } else if hasLargeSurface, assets.callIdleLoop != nil {
            preferredClip = .callIdle
        } else if assets.loop != nil {
            preferredClip = .idle
        } else if assets.callIdleLoop != nil {
            preferredClip = .callIdle
        } else {
            preferredClip = nil
        }

        guard baseAllowed, let clip = preferredClip else {
            return LAAStaffMotionDecision(
                clip: .still,
                playbackRate: 0,
                crossfadeDuration: crossfade,
                shouldPlayVideo: false,
                freezesFrameOne: true
            )
        }
        return LAAStaffMotionDecision(
            clip: clip,
            playbackRate: 1.0,
            crossfadeDuration: crossfade,
            shouldPlayVideo: true,
            freezesFrameOne: false
        )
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

#if canImport(SwiftUI)
extension EnvironmentValues {
    /// True while this screen's enclosing iPhone tab is the selected tab.
    /// Defaults to `true` on Mac Catalyst (where sidebar tabs unmount inactive
    /// destinations), watchOS, extensions, and in standalone sheets or previews.
    @Entry var laaTabActive = true
    /// True while at least one Mac window can be seen on screen (unfocused counts;
    /// hidden, miniaturized, or fully occluded does not). Always true on iOS,
    /// watchOS, and extensions.
    @Entry var laaWindowOnScreen = true
    /// True while the app is frontmost/active, not hidden, and has at least one
    /// visible (non-occluded, non-miniaturized) window. Used to pause continuous
    /// animations on Mac Catalyst even though `scenePhase` stays `.active`.
    @Entry var laaVisibleActive = true
}
#endif

#if canImport(SwiftUI) && canImport(UIKit)
/// In-memory cache for `LAAStaffThinkingBadge` still images so SwiftUI body
/// redraws do not re-stat the bundle or re-decode PNG files from disk on every render.
final class LAAStaffBadgeImageCache: @unchecked Sendable {
    static let shared = LAAStaffBadgeImageCache()

    private final class Entry: NSObject {
        let image: UIImage?
        init(_ image: UIImage?) { self.image = image }
    }

    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 32
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
    private let loader: (String, LAAStaff?) -> UIImage?

    init(loader: @escaping (String, LAAStaff?) -> UIImage? = LAAStaffBadgeImageCache.loadFromBundle) {
        self.loader = loader
    }

    func image(for profile: String, staff: LAAStaff? = nil) -> UIImage? {
        let normalized = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = normalized as NSString
        if let hit = cache.object(forKey: key) {
            return hit.image
        }
        let resolvedStaff = staff ?? LAAStaff(profile: normalized)
        let loaded = loader(normalized, resolvedStaff)
        let cost = loaded.flatMap { image -> Int? in
            guard let cg = image.cgImage else { return nil }
            return cg.bytesPerRow * cg.height
        } ?? 1
        cache.setObject(Entry(loaded), forKey: key, cost: max(1, cost))
        return loaded
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    static func loadFromBundle(profile: String, staff: LAAStaff?) -> UIImage? {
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

/// Compact still-based badge safe for Watch, Dynamic Island, notification, and
/// compact Work list rows (zero `AVPlayer`, respects Reduce Motion and tab activity).
struct LAAStaffThinkingBadge: View {
    let profile: String
    var state: LAAStaffMotionState = .idle
    var size: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaVisibleActive) private var visibleActive
    @State private var pulse = false

    static func shouldAnimate(
        state: LAAStaffMotionState,
        reduceMotion: Bool,
        sceneActive: Bool = true,
        tabActive: Bool = true,
        visibleActive: Bool = true
    ) -> Bool {
        !reduceMotion
            && sceneActive
            && tabActive
            && visibleActive
            && (state == .thinking || state == .researching || state == .tool || state == .speaking)
    }

    private var staff: LAAStaff? { LAAStaff(profile: profile) }
    private var shouldBreathe: Bool {
        Self.shouldAnimate(
            state: state,
            reduceMotion: reduceMotion,
            sceneActive: scenePhase == .active,
            tabActive: tabActive,
            visibleActive: visibleActive
        )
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
        .onDisappear { stopPulse() }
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

    private func stopPulse() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pulse = false
        }
    }

    private func syncAnimation() {
        guard shouldBreathe else {
            stopPulse()
            return
        }
        withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
            pulse = true
        }
    }

    static func loadBadgeImage(profile: String, staff: LAAStaff?) -> UIImage? {
        LAAStaffBadgeImageCache.shared.image(for: profile, staff: staff)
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
