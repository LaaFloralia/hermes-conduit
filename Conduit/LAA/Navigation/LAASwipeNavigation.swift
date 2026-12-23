#if LAA_BUILD
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Pure testable screen-edge swipe geometry and within-tab / stack navigation rules
/// for Hortensia (iOS and Mac Catalyst). Screen-edge swipes never switch the bottom
/// tab bar; they pop pushed `NavigationStack` pages or step between sub-tabs inside
/// the active tab.
enum LAAEdgeSwipeNavigationLogic {
    /// Generous screen-edge hit zone tuned for one-handed iPhone reach (including cases).
    static let defaultEdgeWidth: CGFloat = 44

    enum Edge: Equatable {
        case leading
        case trailing
    }

    enum Action<Item: Equatable>: Equatable {
        case pop
        case select(Item)
    }

    /// Returns `.leading` or `.trailing` when a drag starts within `edgeWidth`
    /// of the container's left or right edge; `nil` for mid-screen drags.
    static func edge(
        forStartX x: CGFloat,
        containerWidth: CGFloat,
        edgeWidth: CGFloat = defaultEdgeWidth
    ) -> Edge? {
        guard containerWidth > 0, edgeWidth > 0 else { return nil }
        let clampedEdge = min(edgeWidth, containerWidth / 3)
        if x <= clampedEdge { return .leading }
        if x >= containerWidth - clampedEdge { return .trailing }
        return nil
    }

    /// Returns the adjacent item in `items` for `direction` (`+1` = next / trailing-edge
    /// inward swipe, `-1` = previous / leading-edge inward swipe). Clamps cleanly at ends.
    static func adjacentItem<Item: Equatable>(
        from current: Item,
        direction: Int,
        in items: [Item]
    ) -> Item? {
        guard direction == 1 || direction == -1,
              let index = items.firstIndex(of: current) else { return nil }
        let target = index + direction
        guard items.indices.contains(target) else { return nil }
        return items[target]
    }

    /// Evaluates whether a finished horizontal edge pan should commit.
    /// Leading-edge swipes must move rightward (`translationX > 0`);
    /// trailing-edge swipes must move leftward (`translationX < 0`).
    static func shouldCommit(
        edge: Edge,
        translationX: CGFloat,
        translationY: CGFloat,
        velocityX: CGFloat
    ) -> Bool {
        let expectedSign: CGFloat = edge == .leading ? 1 : -1
        let signedX = translationX * expectedSign
        let signedV = velocityX * expectedSign
        guard signedX > 0 else { return false }
        guard abs(translationX) > abs(translationY) * 1.5 else { return false }
        if signedX >= 44 { return true }
        if signedV >= 300 { return true }
        return false
    }

    /// Resolves a completed edge swipe into either a NavigationStack `.pop` (when
    /// `stackDepth > 1` on a leading-edge swipe), a within-tab sub-tab `.select(next)`
    /// (when at the root of the stack), or `nil`. Never switches sub-tabs while a
    /// pushed detail screen is on top of the stack.
    static func resolve<Item: Equatable>(
        edge: Edge,
        translationX: CGFloat,
        translationY: CGFloat,
        velocityX: CGFloat,
        stackDepth: Int,
        current: Item,
        items: [Item]
    ) -> Action<Item>? {
        guard shouldCommit(
            edge: edge,
            translationX: translationX,
            translationY: translationY,
            velocityX: velocityX
        ) else { return nil }

        if stackDepth > 1 {
            return edge == .leading ? .pop : nil
        }

        let direction = edge == .trailing ? 1 : -1
        guard let next = adjacentItem(from: current, direction: direction, in: items) else {
            return nil
        }
        return .select(next)
    }
}

enum LAASwipeNavigation {
    static let exclusionTag: Int = 0x4C414153
}

#if canImport(UIKit)
/// A `UIPanGestureRecognizer` that records the true touch-down location in
/// `touchesBegan` before UIKit's ~10pt pan hysteresis shifts `location(in:)`.
/// Without this, `location - translation` at `gestureRecognizerShouldBegin` is
/// shifted ~10pt inward (translation is still ~0), rejecting valid edge drags.
class LAATrackStartPanGestureRecognizer: UIPanGestureRecognizer {
    private(set) var initialTouchLocationInView: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if initialTouchLocationInView == nil {
            initialTouchLocationInView = touches.first?.location(in: view)
        }
        super.touchesBegan(touches, with: event)
    }

    override func reset() {
        super.reset()
        initialTouchLocationInView = nil
    }

    func resolvedStartLocation(in targetView: UIView) -> CGPoint {
        if let initial = initialTouchLocationInView {
            if let ownView = view, ownView !== targetView {
                return ownView.convert(initial, to: targetView)
            }
            return initial
        }
        let current = location(in: targetView)
        let delta = translation(in: targetView)
        return CGPoint(x: current.x - delta.x, y: current.y - delta.y)
    }

    func setInitialTouchLocationForTesting(_ point: CGPoint?) {
        initialTouchLocationInView = point
    }
}

extension LAASwipeNavigation {
    static func isInteractiveControl(_ view: UIView) -> Bool {
        if view is UISlider || view is UIPickerView || view is UITextField || view is UISwitch {
            return true
        }
        if let textView = view as? UITextView {
            // Read-only transcript text views (MarkdownText / SelectableTextView)
            // span the left edge of Session messages and must never veto edge-back
            // unless actively dragging a text selection or horizontally scrollable.
            if textView.isEditable || textView.selectedRange.length > 0 {
                return true
            }
            if textView.isScrollEnabled, textView.contentSize.width > textView.bounds.width + 2 {
                return true
            }
            return false
        }
        if let scroll = view as? UIScrollView,
           scroll.isScrollEnabled,
           scroll.contentSize.width > scroll.bounds.width + 2 {
            return true
        }
        return false
    }

    static func containsInteractiveControlOrExclusion(at pointInHost: CGPoint, in host: UIView) -> Bool {
        if isPoint(pointInHost, inHost: host, hittingExcludedIn: host) {
            return true
        }
        var cursor = host.hitTest(pointInHost, with: nil)
        while let current = cursor {
            if current.tag == exclusionTag || isInteractiveControl(current) {
                return true
            }
            if current === host { break }
            cursor = current.superview
        }
        return false
    }

    static func isPoint(_ pointInHost: CGPoint, inHost host: UIView, hittingExcludedIn view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0.01 else { return false }
        let local = host.convert(pointInHost, to: view)
        if view.clipsToBounds && !view.bounds.contains(local) { return false }
        if view.tag == exclusionTag && view.bounds.contains(local) { return true }
        for subview in view.subviews {
            if isPoint(pointInHost, inHost: host, hittingExcludedIn: subview) { return true }
        }
        return false
    }

    static func enclosingNavigationController(for view: UIView?) -> UINavigationController? {
        var responder: UIResponder? = view
        while let current = responder {
            if let nav = current as? UINavigationController { return nav }
            if let vc = current as? UIViewController, let nav = vc.navigationController { return nav }
            responder = current.next
        }
        return nil
    }

    static func isSwipeActionRecognizer(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer is UISwipeGestureRecognizer || recognizer is UIScreenEdgePanGestureRecognizer {
            return true
        }
        let name = NSStringFromClass(type(of: recognizer)).lowercased()
        return name.contains("swipe")
    }
}

/// Attaches a screen-edge `UIPanGestureRecognizer` to a tab's local container view,
/// stepping between within-tab sub-tabs when at the root of the tab's NavigationStack.
/// Never switches bottom tabs, never fires on mid-screen drags, and never hijacks
/// pushed NavigationStack pop gestures, horizontal scroll views, or swipe actions.
struct LAASubTabEdgeSwipeOverlay<Item: Equatable>: UIViewRepresentable {
    @Binding var selection: Item
    let items: [Item]
    let enabled: Bool
    let edgeWidth: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection, items: items, enabled: enabled, edgeWidth: edgeWidth)
    }

    func makeUIView(context: Context) -> HostProbeView {
        let view = HostProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.attachIfNeeded(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: HostProbeView, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.items = items
        context.coordinator.enabled = enabled
        context.coordinator.edgeWidth = edgeWidth
        context.coordinator.attachIfNeeded(from: uiView)
    }

    static func dismantleUIView(_ uiView: HostProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class HostProbeView: UIView {
        var onMoveToWindow: (() -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onMoveToWindow?()
        }
        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onMoveToWindow?()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var selection: Binding<Item>
        var items: [Item]
        var enabled: Bool
        var edgeWidth: CGFloat
        private weak var attachedView: UIView?
        private var panRecognizer: LAATrackStartPanGestureRecognizer?
        private var activeEdge: LAAEdgeSwipeNavigationLogic.Edge?

        init(selection: Binding<Item>, items: [Item], enabled: Bool, edgeWidth: CGFloat) {
            self.selection = selection
            self.items = items
            self.enabled = enabled
            self.edgeWidth = edgeWidth
        }

        func attachIfNeeded(from probe: UIView) {
            let target = resolveLocalContainer(from: probe)
            guard let target, target !== attachedView else { return }
            detach()
            let pan = LAATrackStartPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = false
            pan.maximumNumberOfTouches = 1
            target.addGestureRecognizer(pan)
            attachedView = target
            panRecognizer = pan
        }

        func detach() {
            if let panRecognizer, let attachedView {
                attachedView.removeGestureRecognizer(panRecognizer)
            }
            panRecognizer = nil
            attachedView = nil
            activeEdge = nil
        }

        private func resolveLocalContainer(from probe: UIView) -> UIView? {
            var responder: UIResponder? = probe
            while let current = responder {
                if let vc = current as? UIViewController, !(vc is UITabBarController) {
                    return vc.view
                }
                responder = current.next
            }
            return probe.superview
        }

        private func hasPresentedModal(from view: UIView) -> Bool {
            var responder: UIResponder? = view
            while let current = responder {
                if let vc = current as? UIViewController, vc.presentedViewController != nil {
                    return true
                }
                responder = current.next
            }
            return false
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard enabled, let view = recognizer.view else {
                activeEdge = nil
                return
            }
            if recognizer.state == .cancelled || recognizer.state == .failed {
                activeEdge = nil
                return
            }
            guard recognizer.state == .ended else { return }
            defer { activeEdge = nil }
            guard let edge = activeEdge else { return }
            let nav = LAASwipeNavigation.enclosingNavigationController(for: view)
            let stackDepth = nav?.viewControllers.count ?? 1
            let translation = recognizer.translation(in: view)
            let velocity = recognizer.velocity(in: view)
            guard case let .select(next) = LAAEdgeSwipeNavigationLogic.resolve(
                edge: edge,
                translationX: translation.x,
                translationY: translation.y,
                velocityX: velocity.x,
                stackDepth: stackDepth,
                current: selection.wrappedValue,
                items: items
            ) else { return }
            Haptics.selection()
            if UIAccessibility.isReduceMotionEnabled {
                selection.wrappedValue = next
            } else {
                withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: UIAccessibility.isReduceMotionEnabled)) {
                    selection.wrappedValue = next
                }
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard enabled,
                  items.count > 1,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view,
                  view.bounds.width > 0,
                  !hasPresentedModal(from: view) else { return false }

            // Never switch sub-tabs while a detail page is pushed onto the stack.
            if let nav = LAASwipeNavigation.enclosingNavigationController(for: view),
               nav.viewControllers.count > 1 {
                return false
            }

            let location = (pan as? LAATrackStartPanGestureRecognizer)?.resolvedStartLocation(in: view)
                ?? pan.location(in: view)
            guard let edge = LAAEdgeSwipeNavigationLogic.edge(
                forStartX: location.x,
                containerWidth: view.bounds.width,
                edgeWidth: edgeWidth
            ) else { return false }

            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) * 1.5 else { return false }
            let inwardMatch = (edge == .leading && velocity.x > 0) || (edge == .trailing && velocity.x < 0)
            guard inwardMatch else { return false }

            let direction = edge == .trailing ? 1 : -1
            guard LAAEdgeSwipeNavigationLogic.adjacentItem(
                from: selection.wrappedValue,
                direction: direction,
                in: items
            ) != nil else {
                return false
            }

            if LAASwipeNavigation.containsInteractiveControlOrExclusion(at: location, in: view) {
                return false
            }

            activeEdge = edge
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if LAASwipeNavigation.isSwipeActionRecognizer(otherGestureRecognizer) {
                return true
            }
            if otherGestureRecognizer is LAAInteractivePopEnabler.BackPanGestureRecognizer {
                return true
            }
            if let view = attachedView,
               let nav = LAASwipeNavigation.enclosingNavigationController(for: view) {
                if let edgePop = nav.interactivePopGestureRecognizer, otherGestureRecognizer === edgePop {
                    return true
                }
                if #available(iOS 26.0, macCatalyst 26.0, *),
                   let contentPop = nav.interactiveContentPopGestureRecognizer,
                   otherGestureRecognizer === contentPop {
                    return true
                }
            }
            return false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let scroll = otherGestureRecognizer.view as? UIScrollView,
                  otherGestureRecognizer === scroll.panGestureRecognizer else { return false }
            return scroll.contentSize.width <= scroll.bounds.width + 2
        }
    }
}

/// Ensures `interactivePopGestureRecognizer` remains active on `NavigationStack` roots
/// and adds a leading-edge rightward pan gesture fallback so pushed screens (Session chat,
/// Project detail, Chat thread, Doc detail) pop cleanly on both iOS and Mac Catalyst.
struct LAAInteractivePopEnabler: UIViewControllerRepresentable {
    final class BackPanGestureRecognizer: LAATrackStartPanGestureRecognizer {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> ProbeController {
        let controller = ProbeController()
        controller.onAttach = { [weak coordinator = context.coordinator] nav in
            coordinator?.attach(to: nav)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: ProbeController, context: Context) {
        context.coordinator.attach(to: uiViewController.navigationController)
    }

    static func dismantleUIViewController(_ uiViewController: ProbeController, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ProbeController: UIViewController {
        var onAttach: ((UINavigationController?) -> Void)?
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            onAttach?(navigationController)
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onAttach?(navigationController)
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            onAttach?(navigationController)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var navigationController: UINavigationController?
        private var edgeDelegate: EdgeDelegate?
        private var backPan: BackPanGestureRecognizer?

        func attach(to nav: UINavigationController?) {
            guard let nav else { return }
            nav.interactivePopGestureRecognizer?.isEnabled = true
            if edgeDelegate == nil {
                edgeDelegate = EdgeDelegate(navigationController: nav)
            } else {
                edgeDelegate?.navigationController = nav
            }
            if let recognizer = nav.interactivePopGestureRecognizer {
                let hasActiveEdgeGuard = (recognizer.delegate as? LAAEdgeSwipeBackController)?.installed == true
                if !hasActiveEdgeGuard && recognizer.delegate !== edgeDelegate {
                    recognizer.delegate = edgeDelegate
                }
            }
            guard navigationController !== nav else { return }
            detach()
            let pan = BackPanGestureRecognizer(target: self, action: #selector(handleBackPan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = false
            pan.maximumNumberOfTouches = 1
            nav.view.addGestureRecognizer(pan)
            navigationController = nav
            backPan = pan
        }

        func detach() {
            if let backPan, let nav = navigationController {
                nav.view.removeGestureRecognizer(backPan)
            }
            backPan = nil
            navigationController = nil
        }

        @objc private func handleBackPan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .ended,
                  let nav = navigationController,
                  let view = recognizer.view,
                  nav.viewControllers.count > 1,
                  nav.transitionCoordinator == nil, nav.presentedViewController == nil else { return }
            if let guardController = nav.interactivePopGestureRecognizer?.delegate as? LAAEdgeSwipeBackController,
               guardController.installed,
               guardController.onAttempt != nil { return }
            let translation = recognizer.translation(in: view)
            let velocity = recognizer.velocity(in: view)
            guard LAAEdgeSwipeNavigationLogic.shouldCommit(
                edge: .leading,
                translationX: translation.x,
                translationY: translation.y,
                velocityX: velocity.x
            ) else { return }
            Haptics.selection()
            nav.popViewController(animated: !UIAccessibility.isReduceMotionEnabled)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navigationController,
                  nav.viewControllers.count > 1,
                  nav.transitionCoordinator == nil,
                  nav.presentedViewController == nil,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return false }
            let location = (pan as? LAATrackStartPanGestureRecognizer)?.resolvedStartLocation(in: view) ?? {
                let current = pan.location(in: view), delta = pan.translation(in: view)
                return CGPoint(x: current.x - delta.x, y: current.y - delta.y)
            }()
            // Leading-edge only so mid-screen drags, text selection, and carousels stay untouched.
            guard LAAEdgeSwipeNavigationLogic.edge(
                forStartX: location.x,
                containerWidth: view.bounds.width
            ) == .leading else { return false }
            // The native edge recognizer gets priority via the failure
            // dependency below. If it fails, the edge fallback still works.
            if let guardController = nav.interactivePopGestureRecognizer?.delegate as? LAAEdgeSwipeBackController,
               guardController.installed,
               guardController.onAttempt != nil { return false }
            let velocity = pan.velocity(in: view)
            guard velocity.x > 0, abs(velocity.x) > abs(velocity.y) * 1.5 else { return false }
            if location.x < 24 { return true }
            let hitHost = nav.topViewController?.view ?? view
            let hitPoint = hitHost === view ? location : view.convert(location, to: hitHost)
            return !LAASwipeNavigation.containsInteractiveControlOrExclusion(at: hitPoint, in: hitHost)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if let edge = navigationController?.interactivePopGestureRecognizer, otherGestureRecognizer === edge {
                return true
            }
            if #available(iOS 26.0, macCatalyst 26.0, *),
               let contentPop = navigationController?.interactiveContentPopGestureRecognizer,
               otherGestureRecognizer === contentPop {
                return true
            }
            return LAASwipeNavigation.isSwipeActionRecognizer(otherGestureRecognizer)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if let scroll = otherGestureRecognizer.view as? UIScrollView,
               otherGestureRecognizer === scroll.panGestureRecognizer {
                return true
            }
            if let textView = otherGestureRecognizer.view as? UITextView,
               !textView.isEditable,
               textView.selectedRange.length == 0,
               otherGestureRecognizer is UIPanGestureRecognizer {
                return true
            }
            return false
        }
    }

    final class EdgeDelegate: NSObject, UIGestureRecognizerDelegate {
        weak var navigationController: UINavigationController?

        init(navigationController: UINavigationController) {
            self.navigationController = navigationController
        }

        /// The system's own edge-back starts only within a few points of the
        /// screen edge, as on any iOS screen. Content under that edge (a
        /// transcript's text, a composer, a wide row) never vetoes it: hit-testing
        /// the content here blocked Session's swipe back (2026-12-03).
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navigationController,
                  nav.viewControllers.count > 1,
                  nav.transitionCoordinator == nil,
                  nav.presentedViewController == nil else { return false }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if let scroll = otherGestureRecognizer.view as? UIScrollView,
               otherGestureRecognizer === scroll.panGestureRecognizer {
                return true
            }
            if let textView = otherGestureRecognizer.view as? UITextView,
               !textView.isEditable,
               textView.selectedRange.length == 0,
               otherGestureRecognizer is UIPanGestureRecognizer {
                return true
            }
            return false
        }
    }
}

private struct LAASwipeExclusionMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.tag = LAASwipeNavigation.exclusionTag
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        uiView.tag = LAASwipeNavigation.exclusionTag
    }
}
#endif

extension View {
    @ViewBuilder
    func laaSwipeNavigationExcluded() -> some View {
        #if canImport(UIKit)
        background { LAASwipeExclusionMarker() }
        #else
        self
        #endif
    }

    @ViewBuilder
    func laaSubTabEdgeSwipe<Item: Equatable>(
        selection: Binding<Item>,
        items: [Item],
        enabled: Bool = true,
        edgeWidth: CGFloat = LAAEdgeSwipeNavigationLogic.defaultEdgeWidth
    ) -> some View {
        #if canImport(UIKit)
        background {
            LAASubTabEdgeSwipeOverlay(
                selection: selection,
                items: items,
                enabled: enabled,
                edgeWidth: edgeWidth
            )
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func laaInteractivePopEnabled() -> some View {
        #if canImport(UIKit)
        background { LAAInteractivePopEnabler() }
        #else
        self
        #endif
    }
}

// MARK: - UI-test hit probe

#if DEBUG && canImport(UIKit)
/// UI-test probe (`-LAA_FIXTURE_ALL_STAFF_CHROME`, DEBUG only): reports which
/// UIKit views a touch at the view's trailing part reaches, from the window.
private final class LAAFixtureHitProbeView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        isAccessibilityElement = true
        accessibilityIdentifier = "fixture.header.hit"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.probe() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        probe()
    }

    private func probe() {
        guard let window else { return }
        let frame = convert(bounds, to: nil)
        let point = CGPoint(x: frame.maxX - frame.width * 0.12, y: frame.midY)
        var names: [String] = []
        var cursor = window.hitTest(point, with: nil)
        while let view = cursor, names.count < 6 {
            names.append(String(describing: type(of: view)).prefix(80).description)
            cursor = view.superview
        }
        accessibilityLabel = "\(Int(point.x)),\(Int(point.y)): " + (names.isEmpty ? "nil" : names.joined(separator: " < "))
    }
}

private struct LAAFixtureHitProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = LAAFixtureHitProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif

extension View {
    /// DEBUG UI-test fixture only: see `LAAFixtureHitProbeView`.
    @ViewBuilder
    func laaFixtureHitProbe() -> some View {
        #if DEBUG && canImport(UIKit)
        if ProcessInfo.processInfo.arguments.contains("-LAA_FIXTURE_ALL_STAFF_CHROME") {
            background { LAAFixtureHitProbe() }
        } else {
            self
        }
        #else
        self
        #endif
    }
}
#endif
