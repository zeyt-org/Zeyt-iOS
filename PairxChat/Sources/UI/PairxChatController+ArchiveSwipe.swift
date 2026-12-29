import UIKit

/// The archive's way back under a finger, as a chat's (ConversationTransition): from the left edge the archive follows
/// the finger off to the right while the list comes back from a third aside, darkened; let go past the middle or with a
/// flick it goes, otherwise it slides back.
final class ArchiveSwipe {
    let picture: UIView
    let shade: UIView
    let wasRequests: Bool
    init(picture: UIView, shade: UIView, wasRequests: Bool = false) { self.picture = picture; self.shade = shade; self.wasRequests = wasRequests }
}

/// A touch that starts at the left edge over the archive is the way back before it is the list's scroll or a row's swipe,
/// as a chat's edge is (ConversationTransition).
final class ArchiveEdgeRules: NSObject, UIGestureRecognizerDelegate {
    static let shared = ArchiveEdgeRules()
    /// How far from the left edge the finger may start: the system's back swipe takes about as much.
    static let edge: CGFloat = 30
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, let view = pan.view else { return false }
        let velocity = pan.velocity(in: view)
        let start = pan.location(in: view).x - pan.translation(in: view).x
        return start <= Self.edge && velocity.x > 0 && velocity.x > abs(velocity.y) * 1.5
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer
    }
}

extension PairxChatController {
    func setUpArchiveSwipe() {
        archiveEdge.maximumNumberOfTouches = 1
        archiveEdge.delegate = ArchiveEdgeRules.shared
        archiveEdge.addTarget(self, action: #selector(archiveEdgePanned(_:)))
        view.addGestureRecognizer(archiveEdge)
        archiveEdge.isEnabled = false
    }

    /// Only over the archive or message requests sub-list: not a chat, a search or the list's edit mode.
    func updateArchiveSwipe() {
        guard archiveSwipe == nil else { return }
        archiveEdge.isEnabled = (listUI.archive || listUI.requests) && snapshot?.selected == nil && forwarding == nil && !listUI.searchActive && !table.isEditing
    }

    @objc private func archiveEdgePanned(_ gesture: UIPanGestureRecognizer) {
        let width = max(view.bounds.width, 1)
        switch gesture.state {
        case .began:
            guard archiveSwipe == nil, listUI.archive || listUI.requests, let container = view.superview,
                  let picture = view.snapshotView(afterScreenUpdates: false) else { return }
            let wasRequests = listUI.requests
            picture.frame = view.frame
            container.insertSubview(picture, aboveSubview: view)
            picture.layer.shadowColor = UIColor.black.cgColor; picture.layer.shadowOpacity = 0.12; picture.layer.shadowRadius = 10
            picture.layer.shadowOffset = CGSize(width: -3, height: 0); picture.layer.shadowPath = UIBezierPath(rect: picture.bounds).cgPath
            let shade = UIView(frame: view.bounds)
            shade.backgroundColor = .black; shade.isUserInteractionEnabled = false; shade.alpha = 0.1
            archiveSwipe = ArchiveSwipe(picture: picture, shade: shade, wasRequests: wasRequests)
            listUI.archive = false
            listUI.requests = false
            renderCurrent()
            view.addSubview(shade)
            view.transform = CGAffineTransform(translationX: -width * 0.3, y: 0)
        case .changed:
            guard let swipe = archiveSwipe else { return }
            let progress = min(1, max(0, gesture.translation(in: view.superview).x / width))
            swipe.picture.transform = CGAffineTransform(translationX: width * progress, y: 0)
            view.transform = CGAffineTransform(translationX: -width * 0.3 * (1 - progress), y: 0)
            swipe.shade.alpha = 0.1 * (1 - progress)
        case .ended, .cancelled, .failed:
            guard let swipe = archiveSwipe else { return }
            let progress = gesture.translation(in: view.superview).x / width, velocity = gesture.velocity(in: view.superview).x
            let leaves = gesture.state == .ended && (velocity > 500 || (progress > 0.5 && velocity > -300))
            // Going back to the list, its rows answer at once; coming back over it, the archive's are not there yet.
            view.isUserInteractionEnabled = leaves
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: leaves ? [.allowUserInteraction] : [], animations: {
                swipe.picture.transform = leaves ? CGAffineTransform(translationX: width, y: 0) : .identity
                self.view.transform = leaves ? .identity : CGAffineTransform(translationX: -width * 0.3, y: 0)
                swipe.shade.alpha = leaves ? 0 : 0.1
            }, completion: { _ in
                self.view.transform = .identity
                swipe.shade.removeFromSuperview()
                if !leaves {
                    if swipe.wasRequests { self.listUI.requests = true } else { self.listUI.archive = true }
                    self.renderCurrent()
                }
                swipe.picture.removeFromSuperview()
                self.archiveSwipe = nil
                self.view.isUserInteractionEnabled = true
                self.updateArchiveSwipe()
            })
        default: break
        }
    }
}
