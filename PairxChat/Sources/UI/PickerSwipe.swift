import UIKit

/// The finger in a chat picker («Переслать в…», «Ответить в…», a community's chats), where a tap on a row sends at once. A
/// finger that has moved taps nothing: a list lets a row go only for its own scroll, and a finger drawn sideways across a
/// row chose it. A swipe to the right carried through is the picker's «Отмена» (its own left button turns the system's way
/// back off).
final class PickerSwipe: NSObject, UIGestureRecognizerDelegate {
    private let pan = UIPanGestureRecognizer()
    private let onBack: () -> Void
    /// Only while the picker shows: the chat list's own swipes know nothing of it.
    var isEnabled: Bool {
        get { pan.isEnabled }
        set { pan.isEnabled = newValue }
    }

    init(on view: UIView, onBack: @escaping () -> Void) {
        self.onBack = onBack
        super.init()
        pan.isEnabled = false
        // The touch is taken from the row the moment the pan begins, in whatever direction.
        pan.cancelsTouchesInView = true
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.addTarget(self, action: #selector(panned))
        view.addGestureRecognizer(pan)
    }

    @objc private func panned() {
        guard pan.state == .ended, let view = pan.view else { return }
        let moved = pan.translation(in: view), speed = pan.velocity(in: view)
        guard moved.x > 0, moved.x > abs(moved.y) * 1.5 else { return }
        // As far or as fast as a page goes back (ConversationTransition).
        if speed.x > 500 && moved.x > 30 || moved.x > view.bounds.width / 2 && speed.x > -500 { onBack() }
    }

    /// The list scrolls beside it, a sheet is drawn down; a tap, SwiftUI's included, is over once it begins.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && !goesBack(other)
    }
    /// The ways back that would take the chat with the picker wait for this one, which always begins first.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { goesBack(other) }
    private func goesBack(_ other: UIGestureRecognizer) -> Bool {
        if other is UIScreenEdgePanGestureRecognizer || other.name == "swipeBack" { return true }
        guard #available(iOS 26.0, *), let navigation = other.view?.next as? UINavigationController else { return false }
        return other === navigation.interactiveContentPopGestureRecognizer
    }
}
