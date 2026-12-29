import UIKit

/// The screen in front, for what opens over whatever is shown: a sheet, a picker, a question.
///
/// The last screen of the chain of presented ones may be on its way out. Presented from it, a new screen goes away with it
/// or never comes, and SwiftUI ignores a sheet asked for while the last one is still swiped away. So the search stops
/// under a screen that is leaving, and what a person asked for waits until it is gone (WhenFree.swift).
@MainActor enum ScreenFront {
    static var controller: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first { $0.activationState == .foregroundInactive }
        let windows = scene?.windows.filter { $0.windowLevel == .normal && !$0.isHidden } ?? []
        var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isLeaving { top = next }
        return top
    }

    /// Runs `action` with the screen in front: now, or once the one that is leaving is gone. Of several taps in that time
    /// the last one counts.
    static func whenFree(_ action: @escaping @MainActor (UIViewController) -> Void) {
        guard let front = controller else { return }
        front.whenFree { action(front) }
    }

    /// A row's or a button's tap: at once when nothing is leaving.
    static func tap(_ action: @escaping () -> Void) {
        guard let front = controller else { action(); return }
        front.whenFree { action() }
    }

    static func present(_ screen: UIViewController) {
        whenFree { $0.present(screen, animated: true) }
    }
}

@MainActor extension UIViewController {
    /// Presents, waiting for a screen on its way out. Under one that stays UIKit decides, as before: a menu whose row was
    /// just chosen may still count as shown.
    func presentWhenFree(_ screen: UIViewController) {
        if isCovered { present(screen, animated: true) } else { whenFree { [weak self] in self?.present(screen, animated: true) } }
    }
}
