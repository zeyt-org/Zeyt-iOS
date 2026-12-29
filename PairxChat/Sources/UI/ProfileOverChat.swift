import UIKit

/// The page of a chat (a person's, a group's, «Заметки») over the chat itself, as Messages shows a contact (recorded frame by frame on iOS 26.5): a layer of
/// its own above the conversation. The page grows out of the header's photo and folds back into it with its own bar, so its
/// buttons travel on the page and the chat's stay where they are; the chat goes on beneath, seen blurred through the page.
/// Pages opened from it (shared things) are pushed inside.
final class ProfileOverChat: UINavigationController {
    /// Gone for good, by its button, a swipe or the host.
    var onClosed: (() -> Void)?

    /// iPhone only: on the iPad the page belongs to the conversation's column, not over the whole screen.
    static var available: Bool {
        if #available(iOS 18.0, *) { return UIDevice.current.userInterfaceIdiom == .phone }
        return false
    }

    @available(iOS 18.0, *)
    convenience init(page: UIViewController, dark: Bool, source: @escaping () -> UIView?) {
        self.init(rootViewController: page)
        overrideUserInterfaceStyle = dark ? .dark : .light
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
        let options = UIViewController.Transition.ZoomOptions()
        // Closed under the finger as Messages' contact is (tried on iOS 26.5): a swipe to the right from anywhere or
        // a pull down from the page's top, whichever the system takes. With a page pushed over it, that page goes first.
        options.interactiveDismissShouldBegin = { [weak self] context in
            context.willBegin && self?.viewControllers.count == 1
        }
        preferredTransition = .zoom(options: options) { _ in source() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let ground = ProfileGround(frame: view.bounds)
        ground.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(ground, at: 0)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        onClosed?(); onClosed = nil
    }
}

/// The page's ground over the chat: the chat out of focus under almost all of the page's own colour. Plain with «Reduce
/// Transparency».
final class ProfileGround: UIView {
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    private let shade = UIView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for view in [blur, shade] {
            view.frame = bounds; view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
        shade.backgroundColor = .appBackground
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func update() {
        let plain = UIAccessibility.isReduceTransparencyEnabled
        blur.isHidden = plain
        shade.alpha = plain ? 1 : 0.86
    }
}
