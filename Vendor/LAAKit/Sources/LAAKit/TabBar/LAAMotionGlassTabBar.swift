import SwiftUI
import Observation
#if canImport(UIKit)
import UIKit
#endif

// The motion tab bar: the kit's glass tab bar with glyph tabs. It keeps the layout, hover, slide, badge,
// card, VoiceOver and Large Content Viewer of `laaGlassTabBar` and only feeds it pre-rendered template
// masks of `LAAMotionGlyphArtwork`: the regular glyph, and for the selected tab the ink and the part.
// On a committed change of tab the lens arrives, the tab lights, and the selected glyph plays its own
// one-shot strip (about half a second), then stays still. Reduce Motion, a hidden or collapsed bar, a
// background scene or a cold cache shows the still glyph — never a partial move.

/// One destination of the motion tab bar: a title, a badge and the glyph it draws.
public struct LAAMotionGlassTab<ID: Hashable>: Identifiable {
    public let id: ID
    public let title: String
    public let glyph: LAAMotionGlyph
    public var badge: Int

    public init(_ id: ID, title: String, glyph: LAAMotionGlyph, badge: Int = 0) {
        self.id = id
        self.title = title
        self.glyph = glyph
        self.badge = badge
    }
}

/// Pre-rendered alpha-only template masks for the motion tab bar: a selected glyph is two of them, the ink
/// and the part that moves (`LAAMotionGlyphArtwork.Layer`). Stills are prepared first, then strips one
/// glyph at a time with yields between renders. A cold cache still draws the still glyph (rendered on
/// demand and memoised) with no motion until the strip for that glyph exists. Memory warnings purge
/// everything; the next appearance prepares again.
@MainActor
@Observable
final class LAAMotionTabCache {
    struct Key: Hashable {
        let glyph: LAAMotionGlyph
        let scale: CGFloat
    }

    struct Selected {
        let ink: CGImage
        let part: CGImage
    }

    struct Still {
        let regular: CGImage
        let selected: Selected
    }

    /// Ready strips by glyph and scale; a new strip re-renders the bar so the next selection can play.
    private(set) var strips: [Key: [Selected]] = [:]
    /// Bumped on purge so the modifier prepares again.
    private(set) var purgeCount: Int = 0

    @ObservationIgnored private var stills: [Key: Still] = [:]
    @ObservationIgnored private var preparedScale: CGFloat?
    @ObservationIgnored private var preparingScale: CGFloat?
    #if canImport(UIKit)
    /// Written once in `init` and read once in `deinit`, so no two threads ever touch it together.
    @ObservationIgnored private nonisolated(unsafe) var memoryObserver: NSObjectProtocol?
    #endif

    init() {
        #if canImport(UIKit)
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.purge() }
        }
        #endif
    }

    deinit {
        #if canImport(UIKit)
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
        #endif
    }

    func purge() {
        stills.removeAll()
        strips.removeAll()
        preparedScale = nil
        preparingScale = nil
        purgeCount &+= 1
    }

    func prepare(scale: CGFloat, glyphs: [LAAMotionGlyph], moving: Bool = true) async {
        if preparingScale == scale { return }
        preparingScale = scale
        defer { if preparingScale == scale { preparingScale = nil } }
        if preparedScale != scale {
            stills.removeAll()
            strips.removeAll()
            preparedScale = nil
            var pairs: [Key: Still] = [:]
            for glyph in glyphs {
                if Task.isCancelled { return }
                let key = Key(glyph: glyph, scale: scale)
                guard let pair = renderStill(glyph: glyph, scale: scale) else { return }
                pairs[key] = pair
                await Task.yield()
            }
            stills = pairs
            preparedScale = scale
        }
        guard moving else { return }

        for glyph in glyphs {
            if Task.isCancelled { return }
            let key = Key(glyph: glyph, scale: scale)
            if strips[key] != nil { continue }
            let duration = glyph.duration
            let n = max(1, Int(ceil(LAAMotionGlyph.frameRate * duration)))
            var frames: [Selected] = []
            frames.reserveCapacity(n + 1)
            var ok = true
            for i in 0...n {
                if Task.isCancelled { return }
                let p = LAAMotionGlyph.curve.value(at: Double(i) / Double(n))
                guard let image = renderSelected(glyph: glyph, progress: p, scale: scale) else {
                    ok = false
                    break
                }
                frames.append(image)
                await Task.yield()
            }
            if ok { strips[key] = frames }
        }
    }

    /// The still pair for one glyph: the prepared one when ready, else rendered now so a cold cache still
    /// draws the glyph (memoised; never publishes, so it is safe to read while the bar draws).
    func still(for glyph: LAAMotionGlyph, scale: CGFloat) -> Still? {
        let key = Key(glyph: glyph, scale: scale)
        if let hit = stills[key] { return hit }
        guard let pair = renderStill(glyph: glyph, scale: scale) else { return nil }
        stills[key] = pair
        return pair
    }

    func strip(for glyph: LAAMotionGlyph, scale: CGFloat) -> [Selected]? {
        strips[Key(glyph: glyph, scale: scale)]
    }

    private func renderStill(glyph: LAAMotionGlyph, scale: CGFloat) -> Still? {
        guard let regular = Self.mask(glyph, selected: false, progress: 0, layer: .whole, scale: scale),
              let selected = renderSelected(glyph: glyph, progress: 1, scale: scale) else { return nil }
        return Still(regular: regular, selected: selected)
    }

    private func renderSelected(glyph: LAAMotionGlyph, progress: Double, scale: CGFloat) -> Selected? {
        guard let ink = Self.mask(glyph, selected: true, progress: progress, layer: .ink, scale: scale),
              let part = Self.mask(glyph, selected: true, progress: progress, layer: .part, scale: scale)
        else { return nil }
        return Selected(ink: ink, part: part)
    }

    /// One alpha-only template mask at `scale`: the glyph's artwork drawn into a bitmap this cache owns.
    /// `ImageRenderer` is asked for the pixels through `render(rasterizationScale:renderer:)` rather than
    /// `cgImage`: the latter shares storage with the renderer and, read in the same run-loop turn as the
    /// renderers that produced it, came back as the previous render's pixels. Drawing into our own context
    /// gives the fresh pixels every time and nothing keeps a renderer alive afterwards.
    static func mask(_ glyph: LAAMotionGlyph, selected: Bool, progress: Double,
                     layer: LAAMotionGlyphArtwork.Layer = .whole, scale: CGFloat) -> CGImage? {
        let side = LAATabBarToken.icon
        let view = LAAMotionGlyphArtwork(glyph, selected: selected, progress: progress, layer: layer)
            .foregroundStyle(Color.primary)
            .frame(width: side, height: side)
        let renderer = ImageRenderer(content: view)
        var mask: CGImage?
        renderer.render(rasterizationScale: scale) { size, draw in
            let width = Int((size.width * scale).rounded())
            let height = Int((size.height * scale).rounded())
            guard width > 0, height > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.scaleBy(x: scale, y: scale)
            draw(context)
            mask = context.makeImage()
        }
        return mask
    }
}

/// A drop-in replacement for `laaGlassTabBar` whose tabs name a `LAAMotionGlyph`. The kit keeps the layout,
/// hover, slide, badge, card, VoiceOver and Large Content Viewer; this modifier only swaps the selected
/// tab's template images for pre-rendered strip frames on a committed change of tab.
public struct LAAMotionGlassTabBarModifier<ID: Hashable, Card: View>: ViewModifier {
    struct Event: Equatable {
        let serial: Int
        let id: ID
        let glyph: LAAMotionGlyph
    }

    let tabs: [LAAMotionGlassTab<ID>]
    @Binding var selection: ID
    @Binding var isExpanded: Bool
    let isHidden: Bool
    let app: LAAAppIdentity
    let onReselect: ((ID) -> Void)?
    let onLensArrival: ((ID) -> Void)?
    let card: () -> Card

    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @LAAReduceMotion private var reduceMotion
    @State private var cache = LAAMotionTabCache()
    @State private var activeEvent: Event?
    @State private var activeFrame = 0
    @State private var eventSerial = 0
    @State private var committed: ID?

    public init(tabs: [LAAMotionGlassTab<ID>], selection: Binding<ID>, isExpanded: Binding<Bool>,
                isHidden: Bool = false, app: LAAAppIdentity, onReselect: ((ID) -> Void)? = nil,
                onLensArrival: ((ID) -> Void)? = nil, @ViewBuilder card: @escaping () -> Card) {
        self.tabs = tabs
        self._selection = selection
        self._isExpanded = isExpanded
        self.isHidden = isHidden
        self.app = app
        self.onReselect = onReselect
        self.onLensArrival = onLensArrival
        self.card = card
    }

    private var shouldPrepare: Bool {
        scenePhase == .active && !isHidden && !isExpanded
    }

    private var prepareID: String {
        "\(displayScale)-\(shouldPrepare)-\(reduceMotion)-\(cache.purgeCount)"
    }

    private var motionTabs: [LAAGlassTab<ID>] {
        tabs.map { tab in
            guard let still = cache.still(for: tab.glyph, scale: displayScale) else {
                // The renderer returned nothing (cold GPU, unsupported context): a kit icon, never a hole.
                return LAAGlassTab(tab.id, title: tab.title, icon: .more, badge: tab.badge)
            }
            let selected: LAAMotionTabCache.Selected
            if let event = activeEvent, event.id == tab.id, event.glyph == tab.glyph,
               let strip = cache.strip(for: tab.glyph, scale: displayScale), strip.indices.contains(activeFrame) {
                selected = strip[activeFrame]
            } else {
                selected = still.selected
            }
            return LAAGlassTab(tab.id, title: tab.title,
                               image: Image(decorative: still.regular, scale: displayScale),
                               selectedImage: Image(decorative: selected.ink, scale: displayScale),
                               selectedAccent: Image(decorative: selected.part, scale: displayScale),
                               badge: tab.badge)
        }
    }

    public func body(content: Content) -> some View {
        content
            .laaGlassTabBar(motionTabs, selection: $selection, isExpanded: $isExpanded,
                            isHidden: isHidden, app: app, onReselect: onReselect,
                            onLensArrival: { arrived in onLensArrival?(arrived); fire(arrived) }) {
                card()
            }
            .task(id: prepareID) {
                guard shouldPrepare else { return }
                await cache.prepare(scale: displayScale, glyphs: tabs.map(\.glyph), moving: !reduceMotion)
            }
            .task(id: activeEvent) {
                await runEvent()
            }
            .onChange(of: selection) { _, next in if activeEvent?.id != next { cancel() } }
            .onChange(of: reduceMotion) { _, reduce in if reduce { cancel() } }
            .onChange(of: scenePhase) { _, phase in if phase != .active { cancel() } }
            .onChange(of: isHidden) { _, hidden in if hidden { cancel() } }
            .onChange(of: isExpanded) { _, expanded in if expanded { cancel() } }
            .onDisappear { cancel() }
    }

    /// The bar calls this when the lens has arrived on the new tab and the tab lights. Only a committed
    /// change of tab (a different tab from the last one seen) plays, and only when the glyph's strip is ready.
    private func fire(_ next: ID) {
        guard committed != next else { return }
        committed = next
        guard next == selection, !reduceMotion, scenePhase == .active, !isHidden, !isExpanded else { return }
        guard let glyph = tabs.first(where: { $0.id == next })?.glyph else { return }
        guard let strip = cache.strip(for: glyph, scale: displayScale), strip.count > 1 else { return }
        eventSerial &+= 1
        activeFrame = 0
        activeEvent = Event(serial: eventSerial, id: next, glyph: glyph)
    }

    private func cancel() {
        activeEvent = nil
        activeFrame = 0
    }

    private func clearEvent(_ event: Event) {
        guard activeEvent == event else { return }
        activeEvent = nil
        activeFrame = 0
    }

    @MainActor
    private func runEvent() async {
        guard let event = activeEvent else { return }
        guard let strip = cache.strip(for: event.glyph, scale: displayScale), strip.count > 1 else {
            clearEvent(event)
            return
        }
        let n = strip.count - 1
        let duration = event.glyph.duration
        let clock = ContinuousClock()
        let start = clock.now
        var index = 0
        while index <= n {
            if Task.isCancelled { return }
            let deadline = start + .seconds(duration * Double(index) / Double(n))
            let now = clock.now
            if now < deadline {
                do { try await clock.sleep(until: deadline, tolerance: .milliseconds(1)) } catch { return }
            }
            if Task.isCancelled { return }
            guard activeEvent == event, selection == event.id else { return }
            let elapsed = clock.now - start
            let elapsedSeconds = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
            let due = min(n, max(index, Int((elapsedSeconds / duration * Double(n)).rounded(.down))))
            activeFrame = due
            index = due + 1
        }
        if activeEvent == event { clearEvent(event) }
    }
}

public extension View {
    /// The kit glass tab bar with `LAAMotionGlyph` tabs. Same parameters as
    /// `laaGlassTabBar(_:selection:isExpanded:isHidden:app:onReselect:onLensArrival:card:)`, except each tab
    /// names a glyph. On a committed change of tab the newly selected glyph plays its one-shot move once
    /// the lens arrives, then stays still; Reduce Motion shows the colour change only.
    func laaMotionGlassTabBar<ID: Hashable, Card: View>(
        _ tabs: [LAAMotionGlassTab<ID>], selection: Binding<ID>, isExpanded: Binding<Bool>, isHidden: Bool = false,
        app: LAAAppIdentity, onReselect: ((ID) -> Void)? = nil, onLensArrival: ((ID) -> Void)? = nil,
        @ViewBuilder card: @escaping () -> Card
    ) -> some View {
        modifier(LAAMotionGlassTabBarModifier(tabs: tabs, selection: selection, isExpanded: isExpanded,
                                              isHidden: isHidden, app: app, onReselect: onReselect,
                                              onLensArrival: onLensArrival, card: card))
    }
}
