import UIKit

/// The conversation is presented over the app, yet arrives and leaves the way a pushed screen does: from the right,
/// with the screen below moving a third of the way aside, and it follows a finger back: from the left edge, or from
/// anywhere on it with a swipe to the right. A page pushed over it (the person's page, a group's, shared
/// media) goes back the same way: the system's edge swipe, or a swipe to the right from anywhere on it.
@MainActor final class ConversationTransition: NSObject, UIViewControllerTransitioningDelegate, UIGestureRecognizerDelegate {
    /// The swipe from the edge took the conversation away; the host has yet to learn it.
    var onSwipedAway: (() -> Void)?
    /// Whether the edge may take the whole presentation away now: a community's first page, not a page SwiftUI pushed over it.
    var swipeAllowed: (() -> Bool)?
    private weak var navigation: UINavigationController?
    private var interaction: UIPercentDrivenInteractiveTransition?
    /// A page pushed over the conversation going back under a finger from anywhere on it (`swipe`).
    private var popInteraction: UIPercentDrivenInteractiveTransition?
    private let edge = UIScreenEdgePanGestureRecognizer()
    /// The same way back from anywhere on the conversation: a pan that begins only moving right and mostly sideways, so
    /// a scroll, a swipe to reply (leftwards) and a strip that scrolls sideways keep their own.
    private let swipe = UIPanGestureRecognizer()
    var interacting: Bool { interaction != nil }

    func install(on navigation: UINavigationController) {
        self.navigation = navigation
        navigation.transitioningDelegate = self
        edge.edges = .left; edge.delegate = self
        edge.addTarget(self, action: #selector(panned(_:)))
        navigation.view.addGestureRecognizer(edge)
        // The chat's gestures let a pan by this name run beside them (ChatCollectionViewController).
        swipe.name = "swipeBack"; swipe.maximumNumberOfTouches = 1; swipe.delegate = self
        swipe.addTarget(self, action: #selector(panned(_:)))
        navigation.view.addGestureRecognizer(swipe)
        // The same edge pops the profile pushed onto the conversation; each of the two takes its own case.
        navigation.interactivePopGestureRecognizer?.delegate = self
    }
    /// The conversation is closing for another reason while a finger holds it: the swipe ends as a completed one.
    func finishInteraction() {
        guard let interaction else { return }
        self.interaction = nil; interaction.finish()
        edge.isEnabled = false; edge.isEnabled = true
        swipe.isEnabled = false; swipe.isEnabled = true
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        Animator(arriving: true)
    }
    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        let swiped = interaction != nil
        return Animator(arriving: false) { [weak self] completed in if swiped, completed { self?.onSwipedAway?() } }
    }
    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? { interaction }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let navigation, navigation.presentedViewController == nil, navigation.transitionCoordinator == nil else { return false }
        let root = navigation.viewControllers.count <= 1
        if gesture === swipe {
            guard interaction == nil, popInteraction == nil, swipeBegins(in: navigation.view) else { return false }
            if root { return swipeAllowed?() != false }
            // From the edge of a pushed page the system's own swipe goes back; this one takes the rest of the page.
            let start = swipe.location(in: navigation.view).x - swipe.translation(in: navigation.view).x
            return start > 24
        }
        return gesture === edge ? root && swipeAllowed?() != false : !root
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // A touch that starts at the edge is the way back before it is a scroll or a swipe on a message.
        gesture === edge && other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer) && other !== swipe
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // It decides by its own direction when it may begin, so it looks on beside the list's scroll and the rest.
        gesture === swipe && other !== edge && other !== navigation?.interactivePopGestureRecognizer
    }

    /// For the navigation's delegate: a pop under the finger of `swipe` slides as the system's does.
    func animator(for operation: UINavigationController.Operation) -> UIViewControllerAnimatedTransitioning? {
        operation == .pop && popInteraction != nil ? PopAnimator() : nil
    }
    func interaction(for animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        animator is PopAnimator ? popInteraction : nil
    }

    /// Whether the pan under way is the way back: rightwards, mostly sideways, and not on something that takes such a
    /// pan itself (a strip scrolled away from its start, a slider).
    private func swipeBegins(in view: UIView) -> Bool {
        let velocity = swipe.velocity(in: view)
        guard velocity.x > 0, velocity.x > abs(velocity.y) * 1.5 else { return false }
        var hit = view.hitTest(swipe.location(in: view), with: nil)
        while let current = hit, current !== view {
            if current is UISlider { return false }
            if let scroll = current as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.width > scroll.bounds.width + 1, scroll.contentOffset.x > -scroll.adjustedContentInset.left + 1 {
                return false
            }
            hit = current.superview
        }
        return true
    }
    /// The scrolls under the finger stop where they are: the conversation moves now, not its list.
    private func stopScrolls(under gesture: UIGestureRecognizer, in view: UIView) {
        var hit = view.hitTest(gesture.location(in: view), with: nil)
        while let current = hit, current !== view {
            if let scroll = current as? UIScrollView { scroll.panGestureRecognizer.isEnabled = false; scroll.panGestureRecognizer.isEnabled = true }
            hit = current.superview
        }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard let navigation, let view = navigation.view else { return }
        let width = max(1, view.bounds.width)
        let progress = min(1, max(0, gesture.translation(in: view).x / width))
        switch gesture.state {
        case .began:
            if gesture === swipe { stopScrolls(under: gesture, in: view) }
            view.endEditing(true)
            let driver = UIPercentDrivenInteractiveTransition()
            driver.completionCurve = .easeOut
            // Over a pushed page the swipe takes that page back; on the conversation itself, the whole presentation.
            if gesture === swipe, navigation.viewControllers.count > 1 {
                popInteraction = driver
                if navigation.popViewController(animated: true) == nil { popInteraction = nil }
            } else {
                interaction = driver
                navigation.dismiss(animated: true)
            }
        case .changed: (popInteraction ?? interaction)?.update(progress)
        case .ended, .cancelled, .failed:
            guard let driver = popInteraction ?? interaction else { return }
            let velocity = gesture.velocity(in: view).x
            let leaves = gesture.state == .ended && (velocity > 500 || (progress > 0.5 && velocity > -500))
            if popInteraction === driver { popInteraction = nil } else { interaction = nil }
            if leaves { driver.finish() } else { driver.cancel() }
        default: break
        }
    }

    /// A pushed page going back under the finger as the system's pop: it slides away to the right with its shadow while
    /// the page below comes back from a third of the way aside, out of a light shade.
    private final class PopAnimator: NSObject, UIViewControllerAnimatedTransitioning {
        func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval { 0.3 }
        func animateTransition(using context: UIViewControllerContextTransitioning) {
            let container = context.containerView, width = container.bounds.width
            guard let fromVC = context.viewController(forKey: .from), let toVC = context.viewController(forKey: .to),
                  let from = context.view(forKey: .from) ?? fromVC.view, let to = context.view(forKey: .to) ?? toVC.view else {
                context.completeTransition(!context.transitionWasCancelled); return
            }
            to.frame = context.finalFrame(for: toVC)
            container.insertSubview(to, belowSubview: from)
            let shade = UIView(frame: container.bounds)
            shade.backgroundColor = .black; shade.isUserInteractionEnabled = false; shade.alpha = 0.1
            container.insertSubview(shade, belowSubview: from)
            from.layer.shadowColor = UIColor.black.cgColor; from.layer.shadowOpacity = 0.12; from.layer.shadowRadius = 10
            from.layer.shadowOffset = CGSize(width: -3, height: 0); from.layer.shadowPath = UIBezierPath(rect: from.bounds).cgPath
            to.transform = CGAffineTransform(translationX: -width * 0.3, y: 0)
            UIView.animate(withDuration: transitionDuration(using: context), delay: 0, options: [.curveLinear]) {
                from.transform = CGAffineTransform(translationX: width, y: 0)
                to.transform = .identity
                shade.alpha = 0
            } completion: { _ in
                let completed = !context.transitionWasCancelled
                from.transform = .identity; to.transform = .identity
                from.layer.shadowOpacity = 0; from.layer.shadowPath = nil
                shade.removeFromSuperview()
                if !completed { to.removeFromSuperview() }
                context.completeTransition(completed)
            }
        }
    }

    private final class Animator: NSObject, UIViewControllerAnimatedTransitioning {
        /// How far the screen below moves aside, as a share of the width, and how much it darkens: a navigation push.
        private static let parallax: CGFloat = 0.3, dim: CGFloat = 0.1
        private let arriving: Bool
        private let finished: ((Bool) -> Void)?
        init(arriving: Bool, finished: ((Bool) -> Void)? = nil) { self.arriving = arriving; self.finished = finished }

        func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval { context?.isInteractive == true ? 0.3 : 0.5 }

        func animateTransition(using context: UIViewControllerContextTransitioning) {
            let container = context.containerView, width = container.bounds.width
            // The screen below is not part of this presentation: only its controller is known, and its view stays where it is.
            guard let conversation = context.view(forKey: arriving ? .to : .from) ?? context.viewController(forKey: arriving ? .to : .from)?.view,
                  let below = context.viewController(forKey: arriving ? .from : .to)?.view else { context.completeTransition(true); return }
            let aside = CGAffineTransform(translationX: -width * Self.parallax, y: 0), away = CGAffineTransform(translationX: width, y: 0)
            let shade = UIView(frame: container.bounds)
            shade.backgroundColor = .black; shade.isUserInteractionEnabled = false
            if arriving {
                conversation.frame = context.finalFrame(for: context.viewController(forKey: .to)!)
                container.addSubview(conversation)
            }
            container.insertSubview(shade, belowSubview: conversation)
            conversation.layer.shadowColor = UIColor.black.cgColor; conversation.layer.shadowOpacity = 0.12; conversation.layer.shadowRadius = 10
            conversation.layer.shadowOffset = CGSize(width: -3, height: 0); conversation.layer.shadowPath = UIBezierPath(rect: conversation.bounds).cgPath
            conversation.transform = arriving ? away : .identity
            below.transform = arriving ? .identity : aside
            shade.alpha = arriving ? 0 : Self.dim
            let animations = {
                conversation.transform = self.arriving ? .identity : away
                below.transform = self.arriving ? aside : .identity
                shade.alpha = self.arriving ? Self.dim : 0
            }
            let completion: (Bool) -> Void = { _ in
                let completed = !context.transitionWasCancelled
                // Under the conversation the screen below rests in its own place, whichever way this ended.
                below.transform = .identity
                shade.removeFromSuperview()
                conversation.layer.shadowOpacity = 0; conversation.layer.shadowPath = nil
                if !completed || self.arriving { conversation.transform = .identity }
                context.completeTransition(completed)
                self.finished?(completed)
            }
            let duration = transitionDuration(using: context)
            // Under a finger the screen keeps to it; by itself it moves like a navigation push.
            if context.isInteractive {
                UIView.animate(withDuration: duration, delay: 0, options: [.curveLinear], animations: animations, completion: completion)
            } else {
                UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.allowUserInteraction], animations: animations, completion: completion)
            }
        }
    }
}
