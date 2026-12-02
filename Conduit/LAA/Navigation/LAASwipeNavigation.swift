#if LAA_BUILD
import SwiftUI
#if !targetEnvironment(macCatalyst) && canImport(UIKit)
import UIKit
#endif

/// Pure testable tab-swipe geometry and adjacency rules for Hortensia iOS.
enum LAATabSwipeLogic {
    /// Returns the adjacent tab in `destinations` for `direction` (`+1` = left swipe to next tab,
    /// `-1` = right swipe to previous tab). Clamps cleanly at ends by returning `nil`.
    static func adjacentTab(
        from current: LAATab,
        direction: Int,
        in destinations: [LAATab] = LAATab.destinations
    ) -> LAATab? {
        guard direction == 1 || direction == -1,
              let index = destinations.firstIndex(of: current) else { return nil }
        let target = index + direction
        guard destinations.indices.contains(target) else { return nil }
        return destinations[target]
    }

    /// Evaluates whether a finished horizontal pan should commit a swipe.
    /// Returns `+1` for leftward swipe (next tab) or `-1` for rightward swipe (previous tab / pop),
    /// or `nil` when vertical movement dominates or the threshold is not met.
    static func shouldCommit(translationX: CGFloat, translationY: CGFloat, velocityX: CGFloat) -> Int? {
        guard abs(translationX) > abs(translationY) * 1.5 else { return nil }
        if abs(translationX) >= 56 {
            return translationX < 0 ? 1 : -1
        }
        if abs(velocityX) >= 380 {
            if translationX != 0, (translationX < 0) != (velocityX < 0) {
                return nil
            }
            return velocityX < 0 ? 1 : -1
        }
        return nil
    }
}

enum LAASwipeNavigation {
    static let exclusionTag: Int = 0x4C414153
}

#if !targetEnvironment(macCatalyst) && canImport(UIKit)
private extension LAASwipeNavigation {
    static func isInteractiveControl(_ view: UIView) -> Bool {
        if view is UISlider || view is UIPickerView || view is UITextField || view is UITextView || view is UISwitch {
            return true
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

/// Attaches a horizontal `UIPanGestureRecognizer` to the root tab container when `enabled` is true,
/// switching between `LAATab.destinations` without breaking child scroll views, carousels, or swipe rows.
struct LAATabSwipeOverlay: UIViewRepresentable {
    @Binding var selectedTab: LAATab
    let enabled: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedTab: $selectedTab, enabled: enabled)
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
        context.coordinator.selectedTab = $selectedTab
        context.coordinator.enabled = enabled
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
        var selectedTab: Binding<LAATab>
        var enabled: Bool
        private weak var attachedView: UIView?
        private var panRecognizer: UIPanGestureRecognizer?

        init(selectedTab: Binding<LAATab>, enabled: Bool) {
            self.selectedTab = selectedTab
            self.enabled = enabled
        }

        func attachIfNeeded(from probe: UIView) {
            let target = resolveHostContainer(from: probe)
            guard let target, target !== attachedView else { return }
            detach()
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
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
        }

        private func resolveHostContainer(from probe: UIView) -> UIView? {
            var responder: UIResponder? = probe
            while let current = responder {
                if let tabController = current as? UITabBarController {
                    return tabController.view
                }
                if let vc = current as? UIViewController, vc.parent == nil || vc.parent is UITabBarController {
                    return vc.view
                }
                responder = current.next
            }
            return probe.superview?.superview ?? probe.superview
        }

        private func hasPresentedModal(from view: UIView) -> Bool {
            var responder: UIResponder? = view
            while let current = responder {
                if let vc = current as? UIViewController {
                    return vc.presentedViewController != nil
                }
                responder = current.next
            }
            return false
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard enabled, recognizer.state == .ended, let view = recognizer.view else { return }
            let translation = recognizer.translation(in: view)
            let velocity = recognizer.velocity(in: view)
            guard let direction = LAATabSwipeLogic.shouldCommit(
                translationX: translation.x,
                translationY: translation.y,
                velocityX: velocity.x
            ) else { return }
            guard let next = LAATabSwipeLogic.adjacentTab(from: selectedTab.wrappedValue, direction: direction) else { return }
            Haptics.selection()
            if UIAccessibility.isReduceMotionEnabled {
                selectedTab.wrappedValue = next
            } else {
                withAnimation(.easeInOut(duration: 0.22)) {
                    selectedTab.wrappedValue = next
                }
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard enabled,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view,
                  !hasPresentedModal(from: view) else { return false }
            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) * 1.5 else { return false }
            let direction = velocity.x < 0 ? 1 : -1
            guard LAATabSwipeLogic.adjacentTab(from: selectedTab.wrappedValue, direction: direction) != nil else {
                return false
            }
            let location = pan.location(in: view)
            if LAASwipeNavigation.containsInteractiveControlOrExclusion(at: location, in: view) {
                return false
            }
            if velocity.x > 0,
               let hit = view.hitTest(location, with: nil),
               let nav = LAASwipeNavigation.enclosingNavigationController(for: hit),
               nav.viewControllers.count > 1 {
                return false
            }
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
            return false
        }
    }
}

/// Ensures `interactivePopGestureRecognizer` remains active on `NavigationStack` roots
/// and adds a non-edge rightward pan gesture to pop pushed pages cleanly.
struct LAAInteractivePopEnabler: UIViewControllerRepresentable {
    final class BackPanGestureRecognizer: UIPanGestureRecognizer {}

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
            if nav.interactivePopGestureRecognizer?.delegate !== edgeDelegate {
                nav.interactivePopGestureRecognizer?.delegate = edgeDelegate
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
                  nav.transitionCoordinator == nil else { return }
            let translation = recognizer.translation(in: view)
            let velocity = recognizer.velocity(in: view)
            guard LAATabSwipeLogic.shouldCommit(
                translationX: translation.x,
                translationY: translation.y,
                velocityX: velocity.x
            ) == -1 else { return }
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
            let location = pan.location(in: view)
            if location.x < 28 { return false }
            let velocity = pan.velocity(in: view)
            guard velocity.x > 0, abs(velocity.x) > abs(velocity.y) * 1.5 else { return false }
            return !LAASwipeNavigation.containsInteractiveControlOrExclusion(at: location, in: view)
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
            return LAASwipeNavigation.isSwipeActionRecognizer(otherGestureRecognizer)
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

    final class EdgeDelegate: NSObject, UIGestureRecognizerDelegate {
        weak var navigationController: UINavigationController?

        init(navigationController: UINavigationController) {
            self.navigationController = navigationController
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navigationController,
                  nav.viewControllers.count > 1,
                  nav.transitionCoordinator == nil,
                  nav.presentedViewController == nil else { return false }
            let location = gestureRecognizer.location(in: nav.view)
            return !LAASwipeNavigation.containsInteractiveControlOrExclusion(at: location, in: nav.view)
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
        #if !targetEnvironment(macCatalyst) && canImport(UIKit)
        background { LAASwipeExclusionMarker() }
        #else
        self
        #endif
    }

    @ViewBuilder
    func laaTabSwipeNavigation(selection: Binding<LAATab>, enabled: Bool) -> some View {
        #if !targetEnvironment(macCatalyst) && canImport(UIKit)
        background { LAATabSwipeOverlay(selectedTab: selection, enabled: enabled) }
        #else
        self
        #endif
    }

    @ViewBuilder
    func laaInteractivePopEnabled() -> some View {
        #if !targetEnvironment(macCatalyst) && canImport(UIKit)
        background { LAAInteractivePopEnabler() }
        #else
        self
        #endif
    }
}
#endif
