#if LAA_BUILD
import SwiftUI
import UIKit

extension View {
    /// Keeps the system's left-edge swipe back on a pushed screen that hides
    /// the standard Back button for its own (LAABackToolbar). Hiding it also
    /// turns the swipe off; this hands the swipe a delegate that allows it
    /// whenever there is a screen to go back to, and gives the navigation
    /// controller its own delegate back when the screen leaves.
    func laaEdgeSwipeBack(_ enabled: Bool = true, onAttempt: (() -> Void)? = nil) -> some View {
        background {
            if enabled {
                LAAEdgeSwipeBackInstaller(onAttempt: onAttempt)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct LAAEdgeSwipeBackInstaller: UIViewControllerRepresentable {
    let onAttempt: (() -> Void)?
    func makeUIViewController(context: Context) -> LAAEdgeSwipeBackController {
        let controller = LAAEdgeSwipeBackController()
        controller.onAttempt = onAttempt
        return controller
    }
    func updateUIViewController(_ controller: LAAEdgeSwipeBackController, context: Context) { controller.onAttempt = onAttempt }
    static func dismantleUIViewController(_ controller: LAAEdgeSwipeBackController, coordinator: ()) {
        controller.restore()
    }
}

final class LAAEdgeSwipeBackController: UIViewController, UIGestureRecognizerDelegate {
    private weak var navigation: UINavigationController?
    private weak var previousDelegate: UIGestureRecognizerDelegate?
    private var previouslyEnabled = true
    private var installed = false
    var onAttempt: (() -> Void)?
    private var guardedPan: UIScreenEdgePanGestureRecognizer?

    override func loadView() {
        view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        install()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        install()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        restore()
    }

    private func install() {
        guard !installed, let navigation = navigationController, navigation.viewControllers.count > 1 else { return }
        self.navigation = navigation
        if let recognizer = navigation.interactivePopGestureRecognizer {
            previousDelegate = recognizer.delegate
            previouslyEnabled = recognizer.isEnabled
            recognizer.delegate = self
            recognizer.isEnabled = true
        }
        let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(guardedSwipe(_:)))
        pan.edges = .left
        pan.delegate = self
        navigation.view.addGestureRecognizer(pan)
        guardedPan = pan
        installed = true
    }

    func restore() {
        guard installed else { return }
        installed = false
        if let recognizer = navigation?.interactivePopGestureRecognizer, recognizer.delegate === self {
            recognizer.delegate = previousDelegate
            recognizer.isEnabled = previouslyEnabled
        }
        if let guardedPan { navigation?.view.removeGestureRecognizer(guardedPan) }
        guardedPan = nil
        navigation = nil
        previousDelegate = nil
    }

    /// Only with a screen beneath and no transition already running, so the
    /// list itself never swipes and a second swipe can't start mid-pop.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigation, navigation.viewControllers.count > 1,
              navigation.presentedViewController == nil, navigation.transitionCoordinator == nil else { return false }
        if gestureRecognizer === guardedPan { return onAttempt != nil }
        return onAttempt == nil
    }

    @objc private func guardedSwipe(_ pan: UIScreenEdgePanGestureRecognizer) {
        guard pan.state == .ended, let view = pan.view else { return }
        let translation = pan.translation(in: view)
        guard LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .leading, translationX: translation.x,
                                                        translationY: translation.y, velocityX: pan.velocity(in: view).x) else { return }
        onAttempt?()
    }

    /// A drag that starts at the very edge goes back, as on any iOS screen;
    /// the transcript's and the field's scrolling wait only for that edge.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        otherGestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer.view is UIScrollView
    }
}
#endif
