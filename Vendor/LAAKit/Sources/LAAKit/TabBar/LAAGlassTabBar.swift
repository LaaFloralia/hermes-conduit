import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// The LAA bottom bar (DESIGN.md「ナビ・タブ」, tokens `tabBar.iphone`): two Liquid Glass capsules in one
// `GlassEffectContainer` — icon-only tabs on the left, LAA's profile picture on the right. Tapping it morphs
// the bar: the tab capsule shrinks to the current tab's icon and the icon's circle grows into the settings card
// (header, the settings the owner changes most as direct controls, one entry to the full settings). Tapping
// outside, the shrunk tab or VoiceOver's escape collapses it. No business logic: state and actions come in.

/// One destination of the bar. `title` is never drawn on the iPhone; it is the VoiceOver name and the Large
/// Content Viewer label.
public struct LAAGlassTab<ID: Hashable>: Identifiable {
    public let id: ID
    public let title: String
    public let icon: LAAIcon?
    public let image: Image?
    public let selectedImage: Image?
    /// One part of the selected artwork, drawn over it in `second`.
    public let selectedAccent: Image?
    /// A Floralia glyph by name, for a destination with no concept of its own in `LAAIcon`.
    public let flora: String?
    public var badge: Int

    /// A kit icon: its Floralia glyph, which moves once when the lens lands on it.
    public init(_ id: ID, title: String, icon: LAAIcon, flora: String? = nil, badge: Int = 0) {
        self.id = id; self.title = title; self.icon = icon; self.image = nil; self.selectedImage = nil
        self.flora = flora
        self.selectedAccent = nil; self.badge = badge
    }

    /// The app's own artwork (regular and fill), template-rendered in `textMuted` / `accent`.
    public init(_ id: ID, title: String, image: Image, selectedImage: Image, selectedAccent: Image? = nil,
                badge: Int = 0) {
        self.id = id; self.title = title; self.icon = nil; self.image = image; self.selectedImage = selectedImage
        self.flora = nil
        self.selectedAccent = selectedAccent; self.badge = badge
    }

    func artwork(selected: Bool) -> Image? { selected ? selectedImage : image }
}

/// What the right capsule, the card header and the sidebar entry show: the owner's own name and picture
/// (D-30, 2026-11-28: "右下のタブバーのアイコンと名称はアプリのやつでなくて自分のユーザー名とアイコン"). Both come live
/// from `LAAOwnerProfileStore` (shared by every LAA app) unless the host passes them. `name` is the app's name,
/// kept for the host's own use; the bar never draws it, nor the app's icon (D-21).
public struct LAAAppIdentity {
    /// The app's name. Not drawn by the bar.
    public let name: String
    /// Shown quietly under the owner's name when non-empty.
    public let version: String
    /// The owner's picture; nil reads `LAAOwnerProfileStore` (then the initial).
    public let profile: Image?
    /// The owner's name; nil reads `LAAOwnerProfileStore` ("LAA" by default).
    public let ownerName: String?
    /// The store to read; nil is `LAAOwnerProfileStore.shared`.
    public let ownerStore: LAAOwnerProfileStore?

    public init(name: String, version: String, profile: Image?, ownerName: String? = nil,
                ownerStore: LAAOwnerProfileStore? = nil) {
        self.name = name; self.version = version; self.profile = profile
        self.ownerName = ownerName; self.ownerStore = ownerStore
    }

    @available(*, deprecated, renamed: "init(name:version:profile:)",
               message: "The bar shows the owner's picture, not the app icon (D-21); the icon is ignored.")
    public init(name: String, version: String, icon: Image) {
        self.init(name: name, version: version, profile: nil)
    }

    /// Name and version from the main bundle; the owner's name and picture from the shared store.
    public static func main(name: String? = nil, profile: Image? = nil) -> LAAAppIdentity {
        LAAAppIdentity(name: name ?? bundleName, version: bundleVersion, profile: profile)
    }

    @available(*, deprecated, renamed: "main(name:profile:)",
               message: "The bar shows the owner's picture, not the app icon (D-21); the icon is ignored.")
    public static func main(name: String? = nil, icon: Image?) -> LAAAppIdentity {
        main(name: name, profile: nil)
    }

    /// The owner's identity, live from `store` (nil: `LAAOwnerProfileStore.shared`), with the bundle's version
    /// unless one is given.
    public static func owner(store: LAAOwnerProfileStore? = nil, version: String? = nil) -> LAAAppIdentity {
        LAAAppIdentity(name: bundleName, version: version ?? bundleVersion, profile: nil, ownerStore: store)
    }

    private static var bundleName: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? ""
    }

    private static var bundleVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? ""
        let build = info["CFBundleVersion"] as? String ?? ""
        return build.isEmpty || build == short ? short : "\(short) (\(build))"
    }

    /// The bundle's primary app icon, for hosts that still need it elsewhere (not used by the bar).
    public static func bundleIcon() -> Image? {
        #if canImport(UIKit)
        let info = Bundle.main.infoDictionary ?? [:]
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        var names = (primary?["CFBundleIconFiles"] as? [String]) ?? []
        if let name = primary?["CFBundleIconName"] as? String { names.append(name) }
        for name in names.reversed() {
            if let image = UIImage(named: name) { return Image(uiImage: image) }
        }
        return nil
        #elseif canImport(AppKit)
        return NSApplication.shared.applicationIconImage.map { Image(nsImage: $0) }
        #else
        return nil
        #endif
    }

    /// The default owner name and initial (before the owner sets their own).
    public static let ownerName = LAAOwnerProfileStore.defaultDisplayName
    static let ownerInitial = "L"

    // MARK: What is drawn (never `name`)

    @MainActor private func resolvedStore(_ store: LAAOwnerProfileStore?) -> LAAOwnerProfileStore {
        store ?? ownerStore ?? .shared
    }

    /// The name the bar draws: the explicit `ownerName`, else the store's (never the app's name).
    @MainActor public func displayedOwnerName(store: LAAOwnerProfileStore? = nil) -> String {
        if let ownerName, !ownerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return LAAOwnerProfileStore.resolvedName(ownerName)
        }
        return resolvedStore(store).displayName
    }

    /// The picture the bar draws: the explicit `profile`, else the store's; nil draws `displayedInitial`.
    @MainActor public func displayedProfile(store: LAAOwnerProfileStore? = nil) -> Image? {
        profile ?? resolvedStore(store).avatarImage
    }

    @MainActor public func displayedInitial(store: LAAOwnerProfileStore? = nil) -> String {
        LAAOwnerProfileStore.initial(of: displayedOwnerName(store: store))
    }

    /// VoiceOver name of the right capsule and the sidebar entry.
    @MainActor public func settingsAccessibilityLabel(store: LAAOwnerProfileStore? = nil) -> String {
        "\(displayedOwnerName(store: store)), Settings"
    }
}

public extension EnvironmentValues {
    /// Whether the host draws a glass tab bar over this navigation content.
    @Entry var laaTabBarVisible = false
}

/// Bar geometry from the tokens, for hosts that inset their content (`laaTabBarClearance`).
public enum LAAGlassTabBarLayout {
    /// The bar's height above the bottom safe area, plus one 8 pt step, on a screen with a home indicator.
    /// Prefer `contentClearance(safeBottom:)` or `laaTabBarClearance(_:)`: without one the bar sits higher.
    public static var contentClearance: Double { contentClearance(safeBottom: 34) }

    /// The clearance scroll content needs above the bottom safe area: on a screen without a home indicator
    /// (iPhone SE) the bar keeps `bottomMin` from the edge, 24 pt higher than its home-indicator offset.
    public static func contentClearance(safeBottom: Double) -> Double {
        LAATabBarToken.height + bottomPadding(safeBottom: safeBottom) - safeBottom + LAASpace.s8
    }

    static func bottomPadding(safeBottom: Double) -> Double {
        max(safeBottom + LAATabBarToken.bottomFromSafeArea, LAATabBarToken.bottomMin)
    }

    static func margin(forWidth width: Double) -> Double {
        width < LAATabBarToken.compactBelowWidth ? LAATabBarToken.marginCompact : LAATabBarToken.margin
    }

    /// Bar width and tab width for `count` tabs in `available` points (margins already removed).
    static func widths(count: Int, available: Double) -> (bar: Double, item: Double) {
        let n = Double(max(count, 1))
        let fixed = LAATabBarToken.gap + LAATabBarToken.appCapsule + 2 * LAATabBarToken.inset
        let natural = fixed + n * LAATabBarToken.itemMax
        let bar = min(available, natural)
        // Below the token minimum the tabs still share the width rather than overflow (iPad split view).
        let item = min(LAATabBarToken.itemMax, max((bar - fixed) / n, 40))
        return (bar, item)
    }

    // MARK: Finger slide (the track is the tab capsule; x is measured from its outer leading edge)

    /// The tab under `x`: slots of `itemWidth` start after `inset`; beyond either end, the end tab.
    public static func tabIndex(atX x: Double, count: Int, itemWidth: Double,
                                inset: Double = LAATabBarToken.inset) -> Int {
        guard count > 0, itemWidth > 0, x.isFinite else { return 0 }
        let slot = Int(((x - inset) / itemWidth).rounded(.down))
        return min(max(slot, 0), count - 1)
    }

    /// The centre of tab `index`'s slot.
    public static func centerX(ofIndex index: Int, itemWidth: Double, inset: Double = LAATabBarToken.inset) -> Double {
        inset + (Double(index) + 0.5) * itemWidth
    }

    /// Where the lens' centre follows a finger at `x`: exactly under it between the first and last slot's
    /// centres, then rubber-banded (it gives at most a quarter slot past the end, ever more stiffly).
    public static func clampedCenterX(_ x: Double, count: Int, itemWidth: Double,
                                      inset: Double = LAATabBarToken.inset) -> Double {
        let low = centerX(ofIndex: 0, itemWidth: itemWidth, inset: inset)
        let high = centerX(ofIndex: max(count, 1) - 1, itemWidth: itemWidth, inset: inset)
        guard x.isFinite else { return low }
        let limit = itemWidth * edgeGiveFraction
        func band(_ over: Double) -> Double { limit * (1 - 1 / (over / limit * 0.55 + 1)) }
        if x < low { return low - band(low - x) }
        if x > high { return high + band(x - high) }
        return x
    }

    /// The matched-geometry identity of `tab`'s icon while `selection` is selected (the Close circle uses the
    /// selected tab's). It must not depend on the selection: an identity that switched on with the selection
    /// re-created both icons and flew a ghost of each between the two slots on every tab change. `nil` = the
    /// icon is not paired.
    static func iconMorphID<ID: Hashable>(tab: ID, selection: ID) -> AnyHashable? {
        AnyHashable(MorphIcon(id: tab))
    }

    /// Align the badge's leading (not trailing) edge to the corner.
    public static let badgeLeadingInset: Double = 2
    /// Overlap the badge's bottom onto the icon's top-right corner so the 21pt circular
    /// badge stays cleanly inside the 60pt glass tab capsule without top-edge clipping.
    public static let badgeTopOverlap: Double = 7
    /// How far past the end slot the lens may stretch, as a fraction of a slot.
    static let edgeGiveFraction = 0.25
    /// Whether the glass tab bar overlay should hide given host hiding, software keyboard visibility,
    /// active keyboard-keep opt-in (e.g. top-of-screen Drive search), and settings-card expansion.
    public static func isBarHidden(
        isHidden: Bool,
        keyboardVisible: Bool,
        keepsVisibleDuringKeyboard: Bool = false,
        isExpanded: Bool = false,
        keyboardOwnedByCard: Bool = false
    ) -> Bool {
        isHidden || (keyboardVisible && !keepsVisibleDuringKeyboard && !isExpanded && !keyboardOwnedByCard)
    }

    /// Whether scroll content reserves the tab bar's height at the bottom edge.
    public static func reservesClearance(
        visible: Bool,
        keyboardVisible: Bool,
        keepsVisibleDuringKeyboard: Bool = false
    ) -> Bool {
        visible && (!keyboardVisible || keepsVisibleDuringKeyboard)
    }

    /// The coordinate space of the slide gesture: the tab capsule.
    static let trackSpace = "laa.tabbar.track"

    // MARK: Lens arrival timing (tab icons light when the sliding lens nears the target)

    /// How long the destination tab waits before its active tint and `selectedAccent` light: none under
    /// Reduce Motion or when the selection did not change, `0.18` s for an adjacent hop, `0.22` s for two or more.
    public static func lensArrivalDelay(from: Int, to: Int, reduceMotion: Bool) -> Double {
        if reduceMotion || from == to { return 0 }
        let hops = abs(to - from)
        return hops <= 1 ? 0.18 : 0.22
    }

    /// The part of `lensArrivalDelay` still left after `elapsed` seconds of the finger's scrub (horizontal
    /// slide) already moved the lens toward the target. Clamped at zero; negative or non-finite elapsed is safe.
    public static func remainingLensArrivalDelay(from: Int, to: Int, elapsed: Double = 0,
                                                 reduceMotion: Bool) -> Double {
        let base = lensArrivalDelay(from: from, to: to, reduceMotion: reduceMotion)
        if base <= 0 || !elapsed.isFinite { return base }
        return max(0, base - max(0, elapsed))
    }

    /// Fraction of one slot width within which the animated lens `center` counts as having arrived at `target`.
    public static let lensArrivalToleranceFraction: Double = 0.12

    /// Safety ceiling (seconds) for arrival completion if SwiftUI suppresses intermediate `Animatable` frames.
    /// Long enough that a main-thread tab mount stall (~0.3–0.5 s) plus the spring travel (~0.35 s) never beats
    /// the live geometric arrival, while still lighting a tab if the bar is off-screen and never animates.
    public static let lensArrivalFallbackDelay: Double = 1.20

    /// True once the animated lens' live `center` is within `lensArrivalToleranceFraction * itemWidth` of `target`.
    public static func lensHasReached(center: Double, target: Double, itemWidth: Double) -> Bool {
        guard center.isFinite, target.isFinite, itemWidth > 0 else { return true }
        return abs(center - target) <= itemWidth * lensArrivalToleranceFraction
    }
}

/// Two-phase geometric arrival guard for the sliding lens. A selection change can evaluate the lens body once
/// with the final target `center` before `Animatable` interpolation starts from the previous tab, so a bare
/// proximity check would report arrival on frame 0. The tracker arms on a new serial, requires the lens to be
/// observed away from the target at least once, and only then accepts a reached frame.
public struct LAAGlassTabBarArrivalTracker: Equatable, Sendable {
    /// The serial currently armed; `0` means no pending arrival.
    public private(set) var armedSerial: Int = 0
    /// True once the lens has been observed away from the armed serial's target.
    public private(set) var sawAwayFromTarget: Bool = false

    public init() {}

    /// Records one lens observation for `serial` and returns true only when the lens was seen away from the
    /// target for this serial and is now within tolerance. A serial <= 0 never arrives.
    public mutating func observe(serial: Int, reached: Bool) -> Bool {
        guard serial > 0 else { return false }
        if serial != armedSerial {
            armedSerial = serial
            sawAwayFromTarget = false
        }
        if !reached {
            sawAwayFromTarget = true
            return false
        }
        return sawAwayFromTarget
    }

    /// Convenience: evaluates `LAAGlassTabBarLayout.lensHasReached` for the live center and target.
    public mutating func observe(serial: Int, center: Double, target: Double, itemWidth: Double) -> Bool {
        observe(serial: serial,
                reached: LAAGlassTabBarLayout.lensHasReached(center: center, target: target, itemWidth: itemWidth))
    }
}

public extension View {
    /// Places the bar over the bottom of `self` with an invisible layer that collapses the card on an outside
    /// tap. Hide it with `isHidden` on screens where the system bar was hidden (a conversation's composer,
    /// detail pages); while the software keyboard is shown the bar fades out by itself (tokens
    /// `tabBar.iphone.hidden`), so hosts need no keyboard observer. Content insets are the host's: apply
    /// `laaTabBarClearance(_:)` to each tab's root.
    func laaGlassTabBar<ID: Hashable, Card: View>(
        _ tabs: [LAAGlassTab<ID>], selection: Binding<ID>, isExpanded: Binding<Bool>, isHidden: Bool = false,
        app: LAAAppIdentity, cardMaxHeight: Double = LAATabBarToken.Card.maxHeight,
        onReselect: ((ID) -> Void)? = nil, onLensArrival: ((ID) -> Void)? = nil,
        @ViewBuilder card: @escaping () -> Card
    ) -> some View {
        overlay {
            LAAGlassTabBarOverlay(tabs: tabs, selection: selection, isExpanded: isExpanded, isHidden: isHidden,
                                  app: app, cardMaxHeight: cardMaxHeight, onReselect: onReselect, onLensArrival: onLensArrival, card: card)
                .laaPaletteMatchesAppearance()
        }
    }

    /// Reserves the bar's height at the bottom of scrolling content so the last row clears the glass while the
    /// content still flows under it. The reserve is given back while the software keyboard is shown (the bar is
    /// hidden then), unless an active screen opted into `laaTabBarKeepsVisibleDuringKeyboard`.
    func laaTabBarClearance(_ visible: Bool = true) -> some View {
        modifier(LAATabBarClearance(visible: visible))
    }

    /// Keeps the bottom glass tab bar visible while the software keyboard is active (for top-of-screen
    /// search inputs such as Drive Search where focusing search must never cause the bottom tab bar to vanish).
    func laaTabBarKeepsVisibleDuringKeyboard(_ active: Bool = true) -> some View {
        modifier(LAATabBarKeyboardKeepModifier(active: active))
    }
}

private struct LAATabBarKeyboardKeepModifier: ViewModifier {
    let active: Bool
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { LAAKeyboardState.shared.setKeepTabBarVisible(active, token: token) }
            .onChange(of: active) { _, next in LAAKeyboardState.shared.setKeepTabBarVisible(next, token: token) }
            .onDisappear { LAAKeyboardState.shared.setKeepTabBarVisible(false, token: token) }
    }
}

private struct LAATabBarClearance: ViewModifier {
    let visible: Bool
    @State private var safeBottom: Double = 34

    func body(content: Content) -> some View {
        let keyboard = LAAKeyboardState.shared.isVisible
        let keepsVisible = LAAKeyboardState.shared.keepsTabBarVisible
        let reserves = LAAGlassTabBarLayout.reservesClearance(
            visible: visible,
            keyboardVisible: keyboard,
            keepsVisibleDuringKeyboard: keepsVisible
        )
        return content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: reserves
                        ? LAAGlassTabBarLayout.contentClearance(safeBottom: safeBottom) : 0)
                    // Only the keyboard's coming and going eases the reserve; a host's own `visible` stays instant.
                    .animation(.easeInOut(duration: LAAMotionToken.base), value: reserves)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            // Read outside the inset, so the inset never feeds back into the value it is sized from.
            .onGeometryChange(for: Double.self) { $0.safeAreaInsets.bottom } action: { safeBottom = $0 }
    }
}

struct LAAGlassTabBarOverlay<ID: Hashable, Card: View>: View {
    let tabs: [LAAGlassTab<ID>]
    @Binding var selection: ID
    @Binding var isExpanded: Bool
    let isHidden: Bool
    let app: LAAAppIdentity
    /// The card's height limit as a share of the screen; a host whose card can hold something tall raises it.
    var cardMaxHeight: Double = LAATabBarToken.Card.maxHeight
    let onReselect: ((ID) -> Void)?
    var onLensArrival: ((ID) -> Void)? = nil
    let card: () -> Card
    /// The keyboard came up for a field inside the open card: it must not hide the bar it belongs to.
    @State private var keyboardOwnedByCard = false
    @LAAReduceMotion private var reduceMotion
    // The overlay survives pushes and keyboard changes. Land the glass once, not on every return.
    @State private var arrived = false

    var body: some View {
        let keyboard = LAAKeyboardState.shared.isVisible
        let keepsVisible = LAAKeyboardState.shared.keepsTabBarVisible
        let hidden = LAAGlassTabBarLayout.isBarHidden(
            isHidden: isHidden,
            keyboardVisible: keyboard,
            keepsVisibleDuringKeyboard: keepsVisible,
            isExpanded: isExpanded,
            keyboardOwnedByCard: keyboardOwnedByCard
        )
        return GeometryReader { proxy in
            let width = proxy.size.width
            let margin = LAAGlassTabBarLayout.margin(forWidth: width)
            let available = width - 2 * margin - proxy.safeAreaInsets.leading - proxy.safeAreaInsets.trailing
            ZStack(alignment: .bottom) {
                if isExpanded && !hidden {
                    // The outside tap: invisible, not an accessibility element (escape collapses instead).
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { isExpanded = false }
                        .accessibilityHidden(true)
                        .ignoresSafeArea()
                }
                if !hidden {
                    LAAGlassTabBar(tabs: tabs, selection: $selection, isExpanded: $isExpanded, app: app,
                                   available: available, maxCardHeight: proxy.size.height * cardMaxHeight,
                                   onReselect: onReselect, onLensArrival: onLensArrival, card: card)
                        .scaleEffect(x: arrived || reduceMotion ? 1 : 0.94,
                                     y: arrived || reduceMotion ? 1 : 0.82, anchor: .bottom)
                        .offset(y: arrived || reduceMotion ? 0 : LAASpace.s16)
                        // Lands on the shared bar spring (LAAInteractionMotion); Reduce Motion: already in place.
                        .animation(LAAInteractionMotion.animation(.bar, reduceMotion: reduceMotion), value: arrived)
                        .padding(.bottom, LAAGlassTabBarLayout.bottomPadding(safeBottom: proxy.safeAreaInsets.bottom))
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(.container, edges: .bottom)
            // The bar leaves and returns with a fade (a push, a pop, the keyboard) instead of popping.
            .animation(.easeInOut(duration: LAAMotionToken.base), value: hidden)
        }
        .ignoresSafeArea(.keyboard)
        .onAppear { arrived = true }
        .onChange(of: hidden) { _, hidden in if hidden { isExpanded = false } }
        .onChange(of: keyboard) { _, shown in keyboardOwnedByCard = shown && isExpanded }
    }
}

/// Lock to the first deliberate axis. A cancelled pull must never select the tab it started over,
/// and drifting up at the end of a horizontal scrub must never open a card.
struct LAATabBarPull: Equatable {
    enum Axis { case pending, horizontal, vertical }
    private(set) var axis = Axis.pending
    private(set) var distance = 0.0

    mutating func update(_ translation: CGSize, opening: Bool) {
        if axis == .pending, max(abs(translation.width), abs(translation.height)) >= LAASpace.s8 {
            axis = abs(translation.height) > abs(translation.width) ? .vertical : .horizontal
        }
        if axis == .vertical { distance = max(0, opening ? -translation.height : translation.height) }
    }

    /// A flick needs real travel as well as velocity. Reversing before release cancels it.
    func commits(projectedDistance: Double) -> Bool {
        let threshold = LAAControl.IPhone.hitArea
        return axis == .vertical && distance >= threshold / 2 && projectedDistance >= threshold
    }

    /// Stretch only during a scrub. Two slots per tracking response is the optical limit.
    func stretch(velocity: Double, item: Double, reduceMotion: Bool) -> Double {
        guard axis == .horizontal, !reduceMotion, item > 0, velocity.isFinite else { return 0 }
        return 0.10 * min(1, abs(velocity) * LAAMotionToken.quick / (2 * item))
    }

    /// Bounded travel: lift the profile faster than the rail, never drag either across the screen.
    func progress(reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return 0 }
        return distance / (distance + LAATabBarToken.height)
    }
}

/// The bar itself (collapsed: tabs + LAA's profile picture; expanded: current tab + settings card). Usually placed through
/// `laaGlassTabBar(...)`; use directly only in previews and snapshots.
public struct LAAGlassTabBar<ID: Hashable, Card: View>: View {
    let tabs: [LAAGlassTab<ID>]
    @Binding var selection: ID
    @Binding var isExpanded: Bool
    let app: LAAAppIdentity
    let available: Double
    let maxCardHeight: Double
    let onReselect: ((ID) -> Void)?
    let onLensArrival: ((ID) -> Void)?
    let card: () -> Card

    @Namespace private var space
    @LAAReduceMotion private var reduceMotion
    @LAAReduceTransparency private var reduceTransparency
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
    @AccessibilityFocusState private var headerFocused: Bool
    /// Height of the rows pinned below the scroll (the Settings entry), measured.
    @State private var pinnedHeight: Double = 0
    /// The finger on the tab capsule (track x), the tab it went down on, the tab under it now, and whether it
    /// has left the first one. Nil x: no finger.
    @State private var dragX: Double?
    // A quick tap can begin and end in one frame. Keep a short local lift,
    // never delaying the selection write or scheduling a second activation.
    @State private var tapLift: Date?
    @State private var dragStretch = 0.0
    @State private var dragStartID: ID?
    @State private var dragHoverID: ID?
    @State private var dragLeftStart = false
    /// True while a touch is on the tab capsule. The system resets it when it takes the touch away (a
    /// home-indicator swipe, Control Centre, a call), which never reaches `onEnded`.
    @GestureState private var fingerDown = false
    @State private var pull = LAATabBarPull()
    @GestureState private var cardPull = LAATabBarPull()
    /// The tab whose icon is currently lit (active tint + `selectedAccent`). During a lens slide it stays on the
    /// old tab only while the finger is down, then is nil until the lens reaches the destination.
    @State private var litSelection: ID?
    /// A destination waiting for the lens to near it before it lights; serial discards stale sleeps.
    @State private var pendingArrival: ArrivalRequest?
    @State private var arrivalSerial: Int = 0
    /// Set when the finger already dragged the lens onto the target: that selection lights at once.
    @State private var skipNextArrivalDelayForID: ID?

    private struct ArrivalRequest: Equatable {
        let serial: Int
        let id: ID
    }

    public init(tabs: [LAAGlassTab<ID>], selection: Binding<ID>, isExpanded: Binding<Bool>, app: LAAAppIdentity,
                available: Double, maxCardHeight: Double = 520, onReselect: ((ID) -> Void)? = nil,
                onLensArrival: ((ID) -> Void)? = nil, @ViewBuilder card: @escaping () -> Card) {
        self.tabs = Array(tabs.prefix(LAATabBarToken.maxTabs))
        _selection = selection
        _isExpanded = isExpanded
        self.app = app
        self.available = available
        self.maxCardHeight = maxCardHeight
        self.onReselect = onReselect
        self.onLensArrival = onLensArrival
        self.card = card
        _litSelection = State(initialValue: selection.wrappedValue)
    }

    private var widths: (bar: Double, item: Double) {
        LAAGlassTabBarLayout.widths(count: tabs.count, available: available)
    }

    private var current: LAAGlassTab<ID>? { tabs.first { $0.id == selection } ?? tabs.first }

    // Even a cross-fade animation on this stack interpolates its height, moving both controls.
    // For Reduce Motion switch layouts immediately; the actions and drag thresholds stay identical.
    private var morph: Animation? {
        LAAInteractionMotion.animation(.bar, reduceMotion: reduceMotion)
    }

    private var swap: AnyTransition { reduceMotion ? .identity : AnyTransition(.blurReplace) }

    /// The lens landing on a tab, on the shared bar spring. Reduce Motion: the pill jumps.
    private var press: Animation? {
        LAAInteractionMotion.animation(.bar, reduceMotion: reduceMotion)
    }

    /// The mark under a finger: a tight spring that keeps up with it and never jumps (the landing is `press`).
    /// Reduce Motion: the mark is simply where the finger is.
    private var follow: Animation? {
        reduceMotion
            ? nil
            : .interactiveSpring(response: LAAMotionToken.quick, dampingFraction: LAAMotionToken.snappy.damping)
    }

    public var body: some View {
        let lift = max(pull.progress(reduceMotion: reduceMotion), cardPull.progress(reduceMotion: reduceMotion))
        let travel = lift * LAATabBarToken.height
        return LAAGlassCluster(spacing: LAATabBarToken.mergeSpacing) {
            HStack(alignment: .bottom, spacing: LAATabBarToken.gap) {
                if isExpanded {
                    currentTab
                    settingsCard
                        .scaleEffect(1 - 0.08 * lift, anchor: .bottomTrailing)
                        .offset(y: travel / 2)
                        .transition(swap)
                } else {
                    tabCapsule
                        .offset(y: -travel / 3)
                        .coordinateSpace(.named(LAAGlassTabBarLayout.trackSpace))
                        .transition(swap)
                    appButton
                        .scaleEffect(1 + 0.18 * lift)
                        .offset(y: -travel)
                }
            }
            .frame(width: widths.bar)
            // The open card and the Close circle beside it are one modal scope: VoiceOver and hit-testing
            // stay inside both (the card alone as modal left Close outside it, unreachable — Console 2026-11-26).
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isExpanded ? .isModal : [])
        }
        // Track directly, spring back on cancellation. Never animate the host TabView.
        .animation(morph, value: isExpanded)
        .animation(lift > 0 ? nil : press, value: lift)
        .sensoryFeedback(.selection, trigger: selection)
        .onAppear { if pendingArrival == nil { litSelection = selection } }
        .onChange(of: selection) { old, new in
            let skip = (skipNextArrivalDelayForID == new)
            skipNextArrivalDelayForID = nil
            if reduceMotion || skip || old == new {
                arrivalSerial &+= 1
                pendingArrival = nil
                litSelection = new
                onLensArrival?(new)
            } else {
                litSelection = nil
                arrivalSerial &+= 1
                pendingArrival = ArrivalRequest(serial: arrivalSerial, id: new)
            }
        }
        .task(id: pendingArrival) {
            guard let request = pendingArrival else { return }
            do {
                try await ContinuousClock().sleep(for: .seconds(LAAGlassTabBarLayout.lensArrivalFallbackDelay),
                                                 tolerance: .milliseconds(10))
            } catch { return }
            completeArrival(serial: request.serial)
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                pendingArrival = nil
                litSelection = selection
            }
        }
        .task(id: tapLift) {
            guard tapLift != nil else { return }
            do { try await Task.sleep(for: .seconds(LAAMotionToken.quick)) } catch { return }
            tapLift = nil
        }
        .onChange(of: isExpanded) { _, expanded in
            guard expanded else { return }
            tapLift = nil
            endSlide()
            pendingArrival = nil
            litSelection = selection
            headerFocused = true
        }
        .onChange(of: fingerDown) { _, down in
            guard !down else { return }
            // One hop later, so a normal release has run `onEnded` first. What is still set then belongs to
            // a touch the system cancelled: let go of the lens and light the selected tab again.
            Task { @MainActor in
                if !fingerDown && (dragX != nil || pull.axis != .pending) {
                    tapLift = nil
                    endSlide()
                }
            }
        }
    }

    // MARK: Collapsed

    private var isDragging: Bool { dragX != nil }

    /// The tabs in one capsule of OS-standard Liquid Glass. A finger anywhere on it drives the selection:
    /// pressed, the mark lifts into a lens of clear glass that follows the finger across the tabs (each tab it
    /// crosses lights up with a selection tick) and lifting the finger switches to the tab under it (D-30:
    /// "スライドでタブ切り替え"). A tap is the same gesture without moving. Screen content never pages sideways
    /// (Triteleia's charts, Astrantia's canvas).
    private var tabCapsule: some View {
        let item = widths.item
        let index = tabs.firstIndex { $0.id == selection } ?? 0
        let center = dragX.map { LAAGlassTabBarLayout.clampedCenterX($0, count: tabs.count, itemWidth: item) }
            ?? LAAGlassTabBarLayout.centerX(ofIndex: index, itemWidth: item)
        let lifted = pull.axis != .vertical && (isDragging || tapLift != nil) && !reduceMotion && !reduceTransparency
        let targetCenter = pendingArrival != nil ? LAAGlassTabBarLayout.centerX(ofIndex: index, itemWidth: item) : nil
        let state = IndicatorState(index: index, dragX: dragX, lifted: lifted, stretch: dragStretch)
        return HStack(spacing: 0) {
            ForEach(tabs) { tab in
                tabItem(tab)
            }
        }
        .padding(LAATabBarToken.inset)
        .frame(height: LAATabBarToken.height)
        .modifier(LAATabLens(item: item, center: center, lift: lifted ? 1 : 0, stretch: dragStretch,
                             targetCenter: targetCenter, arrivalSerial: pendingArrival?.serial ?? 0,
                             onArrive: { serial in completeArrival(serial: serial) }))
        .animation(reduceMotion ? nil : (isDragging ? follow : press), value: state)
        // laa-design:allow pill The hit shape of the OS glass tab capsule (not a fill).
        .contentShape(Capsule())
        .gesture(slide(item: item))
        .modifier(MorphGlass(id: "tabs", space: space, shape: Capsule(), interactive: true,
                             reduceMotion: reduceMotion, reduceTransparency: reduceTransparency))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .sensoryFeedback(.selection, trigger: dragHoverID) { old, new in old != nil && new != nil && old != new }
    }

    private func tabID(atX x: Double, item: Double) -> ID? {
        guard !tabs.isEmpty else { return nil }
        return tabs[LAAGlassTabBarLayout.tabIndex(atX: x, count: tabs.count, itemWidth: item)].id
    }

    /// Nothing here runs inside `withAnimation`: `selection` is the host's binding, and animating its write
    /// animated every host view that depends on the selected tab. The bar animates its lens locally.
    private func slide(item: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(LAAGlassTabBarLayout.trackSpace))
            .updating($fingerDown) { _, down, _ in down = true }
            .onChanged { value in
                pull.update(value.translation, opening: true)
                if pull.axis == .vertical {
                    dragX = nil
                    dragHoverID = nil
                    return
                }
                guard let hover = tabID(atX: value.location.x, item: item) else { return }
                if dragX == nil {
                    if !reduceMotion && !reduceTransparency { tapLift = value.time }
                    dragStartID = tabID(atX: value.startLocation.x, item: item)
                    dragLeftStart = false
                }
                dragX = value.location.x
                dragStretch = pull.stretch(velocity: value.velocity.width, item: item, reduceMotion: reduceMotion)
                if hover != dragHoverID { dragHoverID = hover }
                if hover != dragStartID { dragLeftStart = true }
            }
            .onEnded { value in
                defer { endSlide() }
                pull.update(value.translation, opening: true)
                if pull.axis == .vertical {
                    if pull.commits(projectedDistance: -value.predictedEndTranslation.height) { isExpanded = true }
                    return
                }
                let target = tabID(atX: value.location.x, item: item) ?? selection
                let reselect = target == selection && dragStartID == selection && !dragLeftStart
                if target != selection {
                    skipNextArrivalDelayForID = (pull.axis == .horizontal && dragHoverID == target) ? target : nil
                    selection = target
                }
                if reselect { onReselect?(target) }
            }
    }

    private func endSlide() {
        pull = LAATabBarPull()
        dragStretch = 0
        dragX = nil
        dragHoverID = nil
        dragStartID = nil
        dragLeftStart = false
    }

    /// Finish a pending arrival if the serial and selection still match (called by the lens' geometric
    /// arrival or the fallback timeout; idempotent so a late caller is ignored).
    private func completeArrival(serial: Int) {
        guard let pending = pendingArrival, pending.serial == serial, selection == pending.id else { return }
        pendingArrival = nil
        litSelection = pending.id
        onLensArrival?(pending.id)
    }

    /// VoiceOver, Switch Control and Full Keyboard Access activate a tab directly.
    private func activate(_ id: ID) {
        if id == selection {
            onReselect?(id)
        } else {
            selection = id
        }
    }

    private func tabItem(_ tab: LAAGlassTab<ID>) -> some View {
        let selected = tab.id == selection
        // While a horizontal finger drags across the bar, the tab under it is lit; otherwise only the tab the
        // lens has reached (`litSelection`) is lit, never the destination before the lens arrives.
        let lit: Bool
        if pull.axis == .horizontal, let hover = dragHoverID {
            lit = hover == tab.id
        } else {
            lit = litSelection == tab.id
        }
        // Every icon keeps one identity whatever is selected (it pairs only with the Close circle's icon when
        // the bar opens). Switching the pairing on with the selection re-created both icons and flew a ghost
        // of each between the two slots on every tab change.
        return tabIcon(tab, selected: lit)
            .animation(reduceMotion ? nil : .easeOut(duration: LAAMotionToken.quick), value: lit)
            .modifier(Matched(id: LAAGlassTabBarLayout.iconMorphID(tab: tab.id, selection: selection), space: space,
                               enabled: !reduceMotion))
            .overlay(alignment: .topTrailing) { LAATabCount(count: tab.badge) }
            .frame(width: widths.item, height: LAATabBarToken.height - 2 * LAATabBarToken.inset)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(tab.title))
            .accessibilityValue(tab.badge > 0 ? Text("\(tab.badge)") : Text(""))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { activate(tab.id) }
            .accessibilityShowsLargeContentViewer {
                tabIcon(tab, selected: selected)
                Text(tab.title)
            }
    }

    @ViewBuilder
    private func tabIcon(_ tab: LAAGlassTab<ID>, selected: Bool, size: Double = LAATabBarToken.icon) -> some View {
        Group {
            if let flora = tab.flora, LAAFloraIcon.has(flora) {
                LAAFloraIcon(flora, size: size, selected: selected)
            } else if let icon = tab.icon {
                LAAIconImage(icon, size: size, selected: selected)
            } else if let image = tab.artwork(selected: selected) {
                // Drawn as a mask: an Image here (SF Symbol or UIImage) keeps its own spoken
                // description ("Plain Text Document") beside the tab's name even when hidden.
                ZStack {
                    tabMask(image, size: size)
                    if let accent = tab.selectedAccent {
                        tabMask(accent, size: size).foregroundStyle(palette.second).opacity(selected ? 1 : 0)
                    }
                }
                // The drawing changes at once, also when the lens settles in the same update as the host's
                // next frame: a cross-fade between two frames of a turning glyph shows both.
                .transaction(value: selected) { $0.animation = nil }
                .transaction(value: [image, tab.selectedAccent]) { $0.animation = nil }
                .accessibilityHidden(true)
            }
        }
        .foregroundStyle(selected ? palette.accent : palette.textMuted)
    }

    private func tabMask(_ image: Image, size: Double) -> some View {
        Rectangle().fill(.foreground)
            .frame(width: size, height: size)
            .mask { image.renderingMode(.template).resizable().scaledToFit() }
    }

    /// Only the profile and the non-scrolling card header participate. Leave the rows, system home
    /// edge, and every scroll view outside the bar alone. Measure in a space that does not follow the glass.
    private func cardGesture(opening: Bool) -> some Gesture {
        DragGesture(minimumDistance: LAASpace.s8, coordinateSpace: .global)
            .updating($cardPull) { value, state, _ in state.update(value.translation, opening: opening) }
            .onEnded { value in
                var end = cardPull
                end.update(value.translation, opening: opening)
                let projected = value.predictedEndTranslation.height
                if end.commits(projectedDistance: opening ? -projected : projected) { isExpanded = opening }
            }
    }

    private var appButton: some View {
        roundButton(id: "app", visual: LAATabBarToken.appCapsule, action: { isExpanded = true }) {
            ownerAvatar(size: LAATabBarToken.appImage)
        }
        .highPriorityGesture(cardGesture(opening: true))
        .accessibilityLabel(Text(app.settingsAccessibilityLabel()))
        .accessibilityIdentifier("laa.tabbar.app")
    }

    private func ownerAvatar(size: Double) -> some View {
        LAAProfileImage(profile: app.displayedProfile(), initial: app.displayedInitial(), size: size)
            .accessibilityHidden(true)
    }

    /// The glyph, glass, and transparent hit frame share one center. The circle is the bar's own size
    /// (`tabBar.iphone.appIcon.capsule`, the bar's height), not the generic icon button's; only the glass
    /// morphs, not the profile artwork.
    private func roundButton<Label: View>(id: String, visual: Double, action: @escaping () -> Void,
                                          @ViewBuilder label: () -> Label) -> some View {
        let hit = max(LAAPlatform.current.controlHitArea, visual)
        return Button(action: action) {
            Color.clear.frame(width: visual, height: visual)
                .overlay(alignment: .center, content: label)
                .modifier(MorphGlass(id: id, space: space, shape: Circle(), interactive: true,
                                     reduceMotion: reduceMotion, reduceTransparency: reduceTransparency))
                .frame(width: hit, height: hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: visual, height: LAATabBarToken.height, alignment: .center)
    }

    // MARK: Expanded

    private var currentTab: some View {
        roundButton(id: "tabs", visual: LAATabBarToken.height, action: { isExpanded = false }) {
            if let current {
                tabIcon(current, selected: true)
                    .modifier(Matched(id: LAAGlassTabBarLayout.iconMorphID(tab: current.id, selection: current.id),
                                       space: space, enabled: !reduceMotion))
            }
        }
        .accessibilityLabel(Text("Close"))
        .accessibilityIdentifier("laa.tabbar.close")
    }

    private var settingsCard: some View {
        let shape = RoundedRectangle(cornerRadius: LAATabBarToken.Card.radius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            header
            cardRows
        }
        .environment(\.laaCloseSettingsCard, { isExpanded = false })
        .padding(LAATabBarToken.Card.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(MorphGlass(id: "app", space: space, shape: shape, interactive: false,
                             reduceMotion: reduceMotion, reduceTransparency: reduceTransparency))
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { isExpanded = false }
        .accessibilityIdentifier("laa.tabbar.card")
    }

    private var rowsHeight: Double {
        maxCardHeight - LAATabBarToken.Card.headerIcon - 3 * LAATabBarToken.Card.padding
    }

    /// The rows scroll when they do not fit; the Settings entry (`LAASettingsCardEntry`) stays below the
    /// scroll, so it is always on screen at large text sizes (it was pushed under the fold at AX3, 2026-11-27).
    @ViewBuilder private var cardRows: some View {
        if #available(iOS 18, macOS 15, watchOS 11, *) {
            Group(subviews: card()) { subviews in
                let rows = subviews.filter { !$0.containerValues.laaCardPinned }
                let pinned = subviews.filter { $0.containerValues.laaCardPinned }
                LAACardScroll(maxHeight: rowsHeight - pinnedHeight) {
                    VStack(alignment: .leading, spacing: 0) { ForEach(rows) { $0 } }
                }
                VStack(alignment: .leading, spacing: 0) { ForEach(pinned) { $0 } }
                    .onGeometryChange(for: Double.self) { $0.size.height.rounded() } action: { pinnedHeight = $0 }
            }
        } else {
            LAACardScroll(maxHeight: rowsHeight) {
                VStack(alignment: .leading, spacing: 0) { card() }
            }
        }
    }

    private var header: some View {
        HStack(spacing: LAASpace.s12) {
            ownerAvatar(size: LAATabBarToken.Card.headerIcon)
            LAASettingsCardOwnerHeading(app: app)
            Spacer(minLength: 0)
        }
        .padding(.bottom, LAASpace.s8)
        .contentShape(Rectangle())
        .gesture(cardGesture(opening: false))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityFocused($headerFocused)
        .accessibilityIdentifier("laa.tabbar.card.header")
    }
}

/// The card's rows scroll only when they do not fit (large Dynamic Type, landscape).
/// The rows' natural height is measured once per change and decides plain vs scrolling. No `ViewThatFits`:
/// inside the morphing glass (GlassEffectLayout sizing every frame of the transition) it measured both
/// candidates, the ScrollView included, on every pass and kept the main thread busy for seconds (2026-11-26,
/// iOS 27 simulator sample: GlassEntryLayout.sizeThatFits → SizeFittingLayoutComputer).
struct LAACardScroll<Content: View>: View {
    let maxHeight: Double
    @ViewBuilder let content: Content
    @State private var contentHeight: Double = 0

    var body: some View {
        let cap = max(maxHeight, LAAPlatform.current.canvas.rowMinHeight * 2)
        Group {
            if contentHeight > cap {
                ScrollView(.vertical) { measured }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: cap)
            } else {
                measured
            }
        }
    }

    private var measured: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: Double.self) { proxy in
                (proxy.size.height).rounded()
            } action: { height in
                if abs(height - contentHeight) >= 1 { contentHeight = height }
            }
    }
}

/// Glass with a morph identity. Reduce Motion drops the identity (the system materialises instead of moving
/// the shape); Reduce Transparency and pre-26 systems draw the opaque `surface` + `rule` fallback.
struct MorphGlass<S: InsettableShape>: ViewModifier {
    let id: String
    let space: Namespace.ID
    let shape: S
    let interactive: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }

    func body(content: Content) -> some View {
        if !reduceTransparency, #available(iOS 26, macOS 26, watchOS 26, *) {
            content
                .glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
                .glassEffectID(reduceMotion ? nil : id, in: space)
                .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
        } else {
            content
                .background(shape.fill(palette.surface))
                .overlay(shape.strokeBorder(palette.rule, lineWidth: LAAStroke.rule))
                .transition(.opacity)
        }
    }
}

/// The identity one tab's icon keeps between the tab capsule and the Close circle (apart from the glass ids).
private struct MorphIcon<ID: Hashable>: Hashable {
    let id: ID
}

/// What moves the selection mark: the selected slot, the finger, and whether the mark is lifted.
private struct IndicatorState: Equatable {
    let index: Int
    let dragX: Double?
    let lifted: Bool
    let stretch: Double
}

/// `enabled` must be constant for a view's lifetime (Reduce Motion only): the two branches are two identities.
struct Matched<ID: Hashable>: ViewModifier {
    let id: ID
    let space: Namespace.ID
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.matchedGeometryEffect(id: id, in: space) } else { content }
    }
}

/// A tab's count, for a `.topTrailing` overlay of its icon: it starts at the icon's top-right corner and grows
/// away from it. The guides stay outside any `if`: an overlay ignores them on a conditional view and drops the
/// badge onto the icon. The badge itself draws nothing for a count of 0.
struct LAATabCount: View {
    let count: Int

    var body: some View {
        LAANotificationBadge(count: count, style: .prominent, size: .compact)
            .alignmentGuide(.trailing) { $0[.leading] + LAAGlassTabBarLayout.badgeLeadingInset }
            .alignmentGuide(.top) { $0[.bottom] - LAAGlassTabBarLayout.badgeTopOverlap }
            .accessibilityHidden(true)
    }
}

/// The owner's picture cut to a circle, or the owner's initial on the `wash` circle when there is none.
struct LAAProfileImage: View {
    let profile: Image?
    var initial: String = LAAAppIdentity.ownerInitial
    let size: Double
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }

    var body: some View {
        (profile == nil ? palette.wash : Color.clear)
            .frame(width: size, height: size)
            .overlay(alignment: .center) {
                if let profile {
                    profile.resizable().scaledToFill()
                } else {
                    Text(verbatim: initial)
                        .laaFont(LAAPlatform.current.canvas.heading, weight: .semibold)
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            }
            .clipShape(Circle())
    }
}
