#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// One committed selection change on the iPhone glass tab bar.
struct LAAMotionTabEvent: Equatable {
    let serial: Int
    let tab: LAATab
    let kind: LAAMotionTabKind
}

extension LAAMotionTabKind {
    /// The five real iPhone destinations in `LAATab.destinations` order.
    static func motionKind(for tab: LAATab) -> LAAMotionTabKind? {
        switch tab {
        case .chats: .chat
        case .work: .work
        case .today: .today
        case .focus: .favorite
        case .studio: .console
        default: nil
        }
    }

    static let motionKinds: [LAAMotionTabKind] = [.chat, .work, .today, .favorite, .console]
}

/// Pre-rendered alpha-only template masks for the iPhone tab bar; a selected glyph is two of them, the
/// ink and the part that moves (`LAAMotionTabArtwork.Layer`). Static pairs
/// are prepared first; strips are filled one kind at a time with yields between
/// fills. A cold or failed cache leaves the original kit artwork in place.
@MainActor
final class LAAMotionTabCache: ObservableObject {
    struct Key: Hashable {
        let kind: LAAMotionTabKind
        let scale: CGFloat
    }

    struct Selected { let ink: UIImage; let part: UIImage }

    @Published private(set) var staticImages: [Key: (regular: UIImage, selected: Selected)] = [:]
    @Published private(set) var strips: [Key: [Selected]] = [:]
    @Published private(set) var readyScale: CGFloat?
    @Published private(set) var purgeCount: Int = 0

    private var preparingScale: CGFloat?
    private var memoryObserver: NSObjectProtocol?

    init() {
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.purge() }
        }
    }

    deinit {
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }

    func purge() {
        staticImages.removeAll()
        strips.removeAll()
        readyScale = nil
        preparingScale = nil
        purgeCount &+= 1
    }

    func prepare(scale: CGFloat, kinds: [LAAMotionTabKind], moving: Bool = true) async {
        if preparingScale == scale { return }
        preparingScale = scale
        defer { if preparingScale == scale { preparingScale = nil } }
        if readyScale != scale {
            staticImages.removeAll()
            strips.removeAll()
            readyScale = nil
            var pairs: [Key: (regular: UIImage, selected: Selected)] = [:]
            for kind in kinds {
                if Task.isCancelled { return }
                let key = Key(kind: kind, scale: scale)
                guard let regular = render(kind: kind, selected: false, progress: 0, scale: scale),
                      let selected = renderSelected(kind: kind, progress: 1, scale: scale) else {
                    return
                }
                pairs[key] = (regular, selected)
                await Task.yield()
            }
            staticImages = pairs
            readyScale = scale
        }
        guard moving else { return }

        for kind in kinds {
            if Task.isCancelled { return }
            let key = Key(kind: kind, scale: scale)
            if strips[key] != nil { continue }
            let duration = kind.settleDuration
            let n = max(1, Int(ceil(60 * duration)))
            var frames: [Selected] = []
            frames.reserveCapacity(n + 1)
            var ok = true
            for i in 0...n {
                if Task.isCancelled { return }
                let t = Double(i) / Double(n)
                let p = CGFloat(LAAMotionTabKind.curve.value(at: t))
                guard let image = renderSelected(kind: kind, progress: p, scale: scale) else {
                    ok = false
                    break
                }
                frames.append(image)
                await Task.yield()
            }
            if ok { strips[key] = frames }
        }
    }

    private func renderSelected(kind: LAAMotionTabKind, progress: CGFloat, scale: CGFloat) -> Selected? {
        guard let ink = render(kind: kind, selected: true, progress: progress, scale: scale, layer: .ink),
              let part = render(kind: kind, selected: true, progress: progress, scale: scale, layer: .part) else { return nil }
        return Selected(ink: ink, part: part)
    }

    private func render(kind: LAAMotionTabKind, selected: Bool, progress: CGFloat, scale: CGFloat,
                        layer: LAAMotionTabArtwork.Layer = .whole) -> UIImage? {
        let view = LAAMotionTabArtwork(kind: kind, selected: selected, progress: progress, size: 24, layer: layer)
            .foregroundStyle(Color.primary)
            .frame(width: 24, height: 24)
        let renderer = ImageRenderer(content: view)
        renderer.isOpaque = false
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(width: 24, height: 24)
        return renderer.uiImage
    }
}

/// App-owned adapter around the kit's `laaGlassTabBar`. The kit keeps the
/// layout, hover, slide, badge, card, VoiceOver and Large Content Viewer; this
/// adapter only swaps the selected tab's template image for a pre-rendered
/// one-shot strip frame on a committed selection change.
struct LAAMotionGlassTabBarModifier<Card: View>: ViewModifier {
    let fallbackTabs: [LAAGlassTab<LAATab>]
    @Binding var selection: LAATab
    @Binding var isExpanded: Bool
    let isHidden: Bool
    let app: LAAAppIdentity
    let onReselect: ((LAATab) -> Void)?
    let card: () -> Card

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaVisibleActive) private var visibleActive
    @StateObject private var cache = LAAMotionTabCache()
    @State private var activeEvent: LAAMotionTabEvent?
    @State private var activeFrame: Int = 0
    @State private var lensArrived: Bool = true
    @State private var eventSerial: Int = 0
    @State private var lastFiredSelection: LAATab?

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private var shouldPrepare: Bool {
        scenePhase == .active && visibleActive && !isHidden && !isExpanded
    }

    private var prepareID: String {
        "\(displayScale)-\(shouldPrepare)-\(reduceMotion)-\(cache.purgeCount)"
    }

    private var motionSelection: Binding<LAATab> {
        Binding(
            get: { selection },
            set: { next in
                let previous = selection
                selection = next
                if next != previous { fire(next) }
            }
        )
    }

    private var motionTabs: [LAAGlassTab<LAATab>] {
        let badge = fallbackTabs.first(where: { $0.id == .work })?.badge ?? 0
        let useMotion = cache.readyScale == displayScale
        return LAATab.destinations.map { tab in
            let kind = LAAMotionTabKind.motionKind(for: tab)
            if useMotion, let kind,
               let pair = cache.staticImages[.init(kind: kind, scale: displayScale)] {
                let regular = Image(uiImage: pair.regular).renderingMode(.template)
                if let event = activeEvent, event.tab == tab, event.kind == kind, !lensArrived {
                    return LAAGlassTab(tab, title: tab.title, image: regular, selectedImage: regular,
                                       selectedAccent: nil, badge: tab == .work ? badge : 0)
                }
                let selected: LAAMotionTabCache.Selected
                if let event = activeEvent, event.tab == tab, event.kind == kind,
                   let strip = cache.strips[.init(kind: kind, scale: displayScale)],
                   strip.indices.contains(activeFrame) {
                    selected = strip[activeFrame]
                } else {
                    selected = pair.selected
                }
                return LAAGlassTab(tab, title: tab.title, image: regular, selectedImage: Image(uiImage: selected.ink),
                                   selectedAccent: Image(uiImage: selected.part),
                                   badge: tab == .work ? badge : 0)
            }
            if let original = fallbackTabs.first(where: { $0.id == tab }) {
                return original
            }
            return LAAGlassTab(tab, title: tab.title, icon: tab.icon, badge: tab == .work ? badge : 0)
        }
    }

    func body(content: Content) -> some View {
        content
            .laaGlassTabBar(motionTabs, selection: motionSelection, isExpanded: $isExpanded,
                            isHidden: isHidden, app: app, onReselect: onReselect) {
                card()
            }
            .task(id: prepareID) {
                guard shouldPrepare else { return }
                await cache.prepare(scale: displayScale, kinds: LAAMotionTabKind.motionKinds, moving: !reduceMotion)
            }
            .task(id: activeEvent) {
                await runEvent()
            }
            .onChange(of: selection) { _, next in
                if next != lastFiredSelection { fire(next) }
            }
            .onChange(of: reduceMotion) { _, reduce in if reduce { cancel() } }
            .onChange(of: scenePhase) { _, phase in if phase != .active { cancel() } }
            .onChange(of: visibleActive) { _, active in if !active { cancel() } }
            .onChange(of: isHidden) { _, hidden in if hidden { cancel() } }
            .onChange(of: isExpanded) { _, expanded in if expanded { cancel() } }
            .onDisappear { cancel() }
    }

    private func fire(_ next: LAATab) {
        guard next != lastFiredSelection else { return }
        lastFiredSelection = next
        guard !reduceMotion, scenePhase == .active, visibleActive, !isHidden, !isExpanded else { return }
        guard let kind = LAAMotionTabKind.motionKind(for: next) else { return }
        guard cache.readyScale == displayScale,
              let strip = cache.strips[.init(kind: kind, scale: displayScale)], strip.count > 1 else { return }
        eventSerial &+= 1
        activeFrame = 0
        lensArrived = false
        activeEvent = LAAMotionTabEvent(serial: eventSerial, tab: next, kind: kind)
    }

    private func cancel() {
        activeEvent = nil
        activeFrame = 0
        lensArrived = true
    }

    private func clearEvent(_ event: LAAMotionTabEvent) {
        guard activeEvent == event else { return }
        activeEvent = nil
        activeFrame = 0
        lensArrived = true
    }

    @MainActor
    private func runEvent() async {
        guard let event = activeEvent else { return }
        guard let strip = cache.strips[.init(kind: event.kind, scale: displayScale)], strip.count > 1 else {
            clearEvent(event)
            return
        }
        let clock = ContinuousClock()
        let arrivalLeadIn: Double = 0.12
        do { try await clock.sleep(until: clock.now + .seconds(arrivalLeadIn), tolerance: .milliseconds(2)) } catch { return }
        guard !Task.isCancelled, activeEvent == event, selection == event.tab else { return }
        lensArrived = true
        let n = strip.count - 1
        let duration = event.kind.settleDuration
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
            guard activeEvent == event, selection == event.tab else { return }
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

extension View {
    /// Drop-in replacement for `.laaGlassTabBar(...)` that adds the one-shot
    /// selected-tab micro-motion while keeping the kit bar and its fallback
    /// artwork intact.
    func laaMotionGlassTabBar<Card: View>(
        _ fallbackTabs: [LAAGlassTab<LAATab>],
        selection: Binding<LAATab>,
        isExpanded: Binding<Bool>,
        isHidden: Bool = false,
        app: LAAAppIdentity,
        onReselect: ((LAATab) -> Void)? = nil,
        @ViewBuilder card: @escaping () -> Card
    ) -> some View {
        modifier(LAAMotionGlassTabBarModifier(fallbackTabs: fallbackTabs, selection: selection,
                                              isExpanded: isExpanded, isHidden: isHidden,
                                              app: app, onReselect: onReselect, card: card))
    }
}
#endif
