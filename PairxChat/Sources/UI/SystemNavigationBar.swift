import UIKit
import ObjectiveC

/// The system's navigation bar on pages pushed over the chat («везде системные кнопки навигации»).
///
/// The chat and the person's page live in navigation controllers whose bar is hidden: the chat draws its own header.
/// A page pushed there shows the system bar while it is on screen — its back button is the system's own, Liquid Glass
/// on iOS 26 — and hides it again when it is popped back to a page that had none. A page that is the first of its
/// controller (opened over the list, not over a chat) has no back button of the system's, so it gets a bar button
/// with the same chevron that leads the same way.
@MainActor enum SystemNavigationBar {
    private final class Memory { var hiddenBefore = false }
    private static var key: UInt8 = 0

    /// From `viewWillAppear`: shows the bar, remembers whether it was hidden, and gives a first page its back button.
    /// `transparent`: no bar background over the top of the page (a profile's colour shows through); the system's own
    /// background once content scrolls under it.
    static func appear(_ page: UIViewController, animated: Bool, transparent: Bool = false, back: (() -> Void)? = nil) {
        // Only a page of the navigation controller itself: one inside SwiftUI's stack (the friends screen) has the bar SwiftUI keeps.
        guard let nav = page.navigationController, nav.viewControllers.contains(page) else { return }
        let memory = (objc_getAssociatedObject(page, &key) as? Memory) ?? {
            let made = Memory(); objc_setAssociatedObject(page, &key, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC); return made
        }()
        if nav.isNavigationBarHidden { memory.hiddenBefore = true }
        nav.setNavigationBarHidden(false, animated: animated)
        nav.navigationBar.tintColor = .pairxText
        let item = page.navigationItem
        if let index = nav.viewControllers.firstIndex(of: page), index > 0 {
            // iOS 26's back button is the chevron alone; before it, the previous page's title would sit beside it.
            nav.viewControllers[index - 1].navigationItem.backButtonDisplayMode = .minimal
        } else if let back, item.leftBarButtonItem == nil {
            let button = UIBarButtonItem(image: UIImage(systemName: "chevron.backward"), primaryAction: UIAction { _ in back() })
            button.accessibilityLabel = Strings.Common.back
            item.leftBarButtonItem = button
        }
        if transparent {
            let edge = UINavigationBarAppearance()
            edge.configureWithTransparentBackground()
            item.scrollEdgeAppearance = edge
            item.compactScrollEdgeAppearance = edge
        }
    }

    /// From `viewWillDisappear`: popped back to a page that drew its own header, the bar goes again.
    static func disappear(_ page: UIViewController, animated: Bool) {
        guard page.isMovingFromParent, let nav = page.navigationController,
              (objc_getAssociatedObject(page, &key) as? Memory)?.hiddenBefore == true else { return }
        nav.setNavigationBarHidden(true, animated: animated)
    }
}
