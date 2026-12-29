import UIKit

/// What the app has at the edges of its screen, for a minimized call to keep clear of (CallCenter): the navigation bar, the
/// tab bar, a chat's composer and whatever stands in its place, the browser's pill, the keyboard. Read from the controllers
/// on screen each time: none of them has to know of calls.
@MainActor enum CallSurroundings {
    /// The app's own window, under the call's.
    static func window(in scene: UIWindowScene) -> UIWindow? {
        scene.windows.first { $0.windowLevel == .normal && !$0.isHidden }
    }

    /// The chat on top of the screen, if one is.
    static func chat(in scene: UIWindowScene) -> PairxChatController? {
        guard let window = window(in: scene), let root = window.rootViewController else { return nil }
        var found: PairxChatController?
        visit(top(of: root), in: window) { if let chat = $0 as? PairxChatController, chat.snapshot?.selected != nil { found = chat } }
        return found
    }

    /// What is taken of each edge; nothing while a page is being swiped away and may yet stay.
    /// `keyboard`: the keyboard's top in the window. `right`: for a place at the right edge, where the chat keeps its
    /// button to the newest message.
    static func taken(in window: UIWindow, keyboard: CGFloat?, right: Bool) -> CallPlacement.Edges? {
        let safe = window.safeAreaInsets, bounds = window.bounds
        var edges = CallPlacement.Edges(top: safe.top, left: safe.left, bottom: safe.bottom, right: safe.right)
        guard let root = window.rootViewController else { return edges }
        var swiping = false
        let shown = { (view: UIView) -> CGRect? in
            guard view.window === window, view.bounds.height > 0, !sequence(first: view, next: \.superview).contains(where: { $0.isHidden || $0.alpha < 0.05 }) else { return nil }
            let rect = view.convert(view.bounds, to: window)
            return rect.intersects(bounds) ? rect : nil
        }
        let above = { (view: UIView) in if let rect = shown(view) { edges.top = max(edges.top, rect.maxY) } }
        let below = { (view: UIView) in if let rect = shown(view) { edges.bottom = max(edges.bottom, bounds.maxY - rect.minY) } }
        var tabs = false
        visit(top(of: root), in: window) { controller in
            if let bar = (controller as? UITabBarController)?.tabBar, let rect = shown(bar) {
                // An iPad has it at the top.
                if rect.midY > bounds.midY { below(bar); tabs = true } else { above(bar) }
            }
            if let navigation = controller as? UINavigationController {
                if navigation.transitionCoordinator?.isInteractive == true { swiping = true }
                if !navigation.isNavigationBarHidden { above(navigation.navigationBar) }
                if !navigation.isToolbarHidden { below(navigation.toolbar) }
            }
            // The app's own headers: a chat's with the bars under it, a list's with its search and tabs.
            let header = { (list: UIView, inset: CGFloat) in if let rect = shown(controller.view), shown(list) != nil { edges.top = max(edges.top, rect.minY + inset) } }
            if let calls = controller as? CallsListController { header(calls.table, calls.table.contentInset.top) }
            if let chat = controller as? PairxChatController {
                if chat.snapshot?.selected == nil { header(chat.table, chat.table.contentInset.top) } else { header(chat.collection.view, chat.collection.additionalTopInset) }
                let bars: [UIView] = chat.snapshot?.selected == nil ? [chat.editBar]
                    : [chat.composer, chat.chatSearchPanel, chat.selectionBar, chat.messageRequestBar, chat.keyHoldBar]
                bars.forEach(below)
                if right, chat.snapshot?.selected != nil { [chat.jumpButton, chat.mentionButton].forEach(below) }
            }
        }
        if swiping { return nil }
        if let keyboard { edges.bottom = max(edges.bottom, bounds.maxY - keyboard) }
        // The browser's pill over the tab bar (AppShell keeps 62 pt under it).
        else if tabs, BrowserRuntime.shared.isMinimized { edges.bottom = max(edges.bottom, safe.bottom + 62 + 44) }
        return edges
    }

    /// The controller whose content fills the screen: what is presented last, unless it is only an alert, a popover or a
    /// search over the page.
    private static func top(of root: UIViewController) -> UIViewController {
        var top = root, next = root.presentedViewController
        while let controller = next, !controller.isBeingDismissed {
            let passing = controller is UIAlertController || controller is UISearchController || controller.modalPresentationStyle == .popover
            if !passing { top = controller }
            next = controller.presentedViewController === controller ? nil : controller.presentedViewController
        }
        return top
    }

    private static func visit(_ controller: UIViewController, in window: UIWindow, _ body: (UIViewController) -> Void) {
        guard controller.viewIfLoaded?.window === window else { return }
        body(controller)
        let inner: [UIViewController]
        switch controller {
        case let tabs as UITabBarController: inner = tabs.selectedViewController.map { [$0] } ?? []
        case let navigation as UINavigationController: inner = navigation.topViewController.map { [$0] } ?? []
        default: inner = controller.children
        }
        inner.forEach { visit($0, in: window, body) }
    }
}
