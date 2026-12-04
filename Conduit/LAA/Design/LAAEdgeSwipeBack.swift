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
    private weak var enclosingStackController: UIViewController?
    private weak var previousDelegate: UIGestureRecognizerDelegate?
    private var previouslyEnabled = true
    private var previouslyContentPopEnabled = true
    private var disabledContentPop = false
    private(set) var installed = false
    var onAttempt: (() -> Void)? {
        didSet { syncGuardedPan() }
    }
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
        // Do not tear down on viewWillDisappear: a cancelled interactive swipe
        // or modal sheet keeps this screen on top of the stack. Re-assert after
        // a cancelled interactive pop; actual stack removal restores in
        // viewDidDisappear / dismantleUIViewController.
        transitionCoordinator?.notifyWhenInteractionChanges { [weak self] context in
            guard let self, context.isCancelled else { return }
            self.install()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard let navigation else { restore(); return }
        if navigation.topViewController !== enclosingStackController {
            restore()
        }
    }

    private func resolveStackController(in navigation: UINavigationController) -> UIViewController? {
        var cursor: UIViewController? = self
        while let current = cursor {
            if current.parent === navigation { return current }
            cursor = current.parent
        }
        return navigation.topViewController
    }

    private func unwrapUnderlyingDelegate(from delegate: UIGestureRecognizerDelegate?) -> UIGestureRecognizerDelegate? {
        var candidate = delegate
        var depth = 0
        while let existing = candidate as? LAAEdgeSwipeBackController, depth < 8 {
            if existing === self { return previousDelegate }
            candidate = existing.previousDelegate
            depth += 1
        }
        return candidate
    }

    private func install() {
        guard let navigation = navigationController, navigation.viewControllers.count > 1 else { return }
        let stackVC = resolveStackController(in: navigation)
        guard stackVC == nil || navigation.topViewController === stackVC else { return }
        self.navigation = navigation
        self.enclosingStackController = stackVC
        if let recognizer = navigation.interactivePopGestureRecognizer {
            if !installed {
                previousDelegate = unwrapUnderlyingDelegate(from: recognizer.delegate)
                previouslyEnabled = recognizer.isEnabled
            }
            if recognizer.delegate !== self {
                recognizer.delegate = self
            }
            recognizer.isEnabled = true
        }
        installed = true
        syncGuardedPan()
    }

    private func syncGuardedPan() {
        guard installed, let navigation else { return }
        if onAttempt != nil {
            if guardedPan == nil {
                let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(guardedSwipe(_:)))
                pan.edges = .left
                pan.delegate = self
                navigation.view.addGestureRecognizer(pan)
                guardedPan = pan
            }
            if #available(iOS 26.0, macCatalyst 26.0, *),
               let contentPop = navigation.interactiveContentPopGestureRecognizer,
               !disabledContentPop {
                previouslyContentPopEnabled = contentPop.isEnabled
                contentPop.isEnabled = false
                disabledContentPop = true
            }
        } else {
            if let guardedPan {
                navigation.view.removeGestureRecognizer(guardedPan)
                self.guardedPan = nil
            }
            if #available(iOS 26.0, macCatalyst 26.0, *), disabledContentPop {
                navigation.interactiveContentPopGestureRecognizer?.isEnabled = previouslyContentPopEnabled
                disabledContentPop = false
            }
        }
    }

    func restore() {
        guard installed else { return }
        installed = false
        if let recognizer = navigation?.interactivePopGestureRecognizer, recognizer.delegate === self {
            recognizer.delegate = previousDelegate
            recognizer.isEnabled = previouslyEnabled
        }
        if #available(iOS 26.0, macCatalyst 26.0, *), disabledContentPop {
            navigation?.interactiveContentPopGestureRecognizer?.isEnabled = previouslyContentPopEnabled
            disabledContentPop = false
        }
        if let guardedPan { navigation?.view.removeGestureRecognizer(guardedPan) }
        guardedPan = nil
        navigation = nil
        enclosingStackController = nil
        previousDelegate = nil
    }

    /// Only with a screen beneath and no transition already running, so the
    /// list itself never swipes and a second swipe can't start mid-pop.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard installed,
              let navigation, navigation.viewControllers.count > 1,
              navigation.presentedViewController == nil, navigation.transitionCoordinator == nil else { return false }
        if let stackVC = enclosingStackController, navigation.topViewController !== stackVC { return false }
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
#endif
