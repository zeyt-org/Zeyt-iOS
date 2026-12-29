import UIKit
import ObjectiveC

/// The clock's colour for a page that is not in the app's theme (a white document in the dark theme).
///
/// iOS asks the window's outermost controller for it, and that one — SwiftUI's host, or a navigation controller whose bar
/// is shown — answers by the theme without asking the page inside. While such a page is on screen the outermost
/// controller points iOS to it (`childForStatusBarStyle`), and the page's own `preferredStatusBarStyle` counts; at all
/// other times it answers as it did.
@MainActor enum StatusBarOwner {
    private final class Owner { weak var page: UIViewController? }
    private static var key: UInt8 = 0
    private static var taught: Set<ObjectIdentifier> = []

    /// From `viewWillAppear`, and again when the page's colour changes.
    static func take(_ page: UIViewController) {
        let root = outermost(page)
        guard root !== page else { page.setNeedsStatusBarAppearanceUpdate(); return }
        teach(root.classForCoder)
        let owner = owner(of: root) ?? {
            let made = Owner(); objc_setAssociatedObject(root, &key, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC); return made
        }()
        owner.page = page
        root.setNeedsStatusBarAppearanceUpdate()
    }

    /// From `viewWillDisappear`, while the page is still in its stack.
    static func give(_ page: UIViewController) {
        let root = outermost(page)
        guard let owner = owner(of: root), owner.page === page else { return }
        owner.page = nil
        root.setNeedsStatusBarAppearanceUpdate()
    }

    private static func outermost(_ page: UIViewController) -> UIViewController {
        var top = page
        while let parent = top.parent { top = parent }
        return top
    }

    private static func owner(of root: UIViewController) -> Owner? { objc_getAssociatedObject(root, &key) as? Owner }

    /// SwiftUI makes its host itself, so there is no subclass of ours to override the property in: the override is added
    /// to the host's class, once. A controller without a page of ours gets the answer it had.
    private static func teach(_ type: AnyClass) {
        guard taught.insert(ObjectIdentifier(type)).inserted else { return }
        let selector = #selector(getter: UIViewController.childForStatusBarStyle)
        guard let method = class_getInstanceMethod(type, selector) else { return }
        typealias Getter = @convention(c) (UIViewController, Selector) -> UIViewController?
        let before = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let answer: @convention(block) (UIViewController) -> UIViewController? = { controller in
            MainActor.assumeIsolated { owner(of: controller)?.page } ?? before(controller, selector)
        }
        class_replaceMethod(type, selector, imp_implementationWithBlock(answer), method_getTypeEncoding(method))
    }
}
