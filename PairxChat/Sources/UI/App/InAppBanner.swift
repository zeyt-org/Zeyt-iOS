import AudioToolbox
import AVFoundation
import UIKit

/// The banner of a new message while the app is open:
/// a glass card that drops from the top over whatever is on screen, with a short sound and a vibration. A tap opens the
/// chat (at the message, when it names me), a swipe up or to a side puts it away, and it leaves by itself after a few seconds. A newer
/// message takes its place. «Профиль → Уведомления → В приложении» turns each part off.
@MainActor final class InAppBanner {
    static let shared = InAppBanner()
    /// How long a banner stays.
    private static let shown: TimeInterval = 5
    /// Under the call's capsule (`.normal + 9`) and screen (`.normal + 10`) and the passcode lock: a call or the lock is above it.
    private static let level = UIWindow.Level.normal + 8

    private var window: BannerWindow?
    private var card: BannerCard? { window?.card }
    /// What a banner shows and opens: a new message, an invitation into a group's video chat, or a friend request.
    struct Content {
        var title: String
        var text: String
        /// The face beside the words: the photo when there is one, otherwise the initials of `name` in the colour of `seed`.
        var avatar: String?
        var name: String
        var seed: Int
        var hint = Strings.InApp.openHint
        var open: () -> Void

        init(title: String, text: String, avatar: String?, name: String, seed: Int, hint: String = Strings.InApp.openHint, open: @escaping () -> Void) {
            self.title = title; self.text = text; self.avatar = avatar; self.name = name; self.seed = seed; self.hint = hint; self.open = open
        }
        /// Titled and drawn by a chat: its photo, or its name's initials.
        @MainActor init(chat: Conversation, title: String, text: String, open: @escaping () -> Void) {
            self.init(title: title, text: text, avatar: InAppBanner.avatarURL(chat), name: chat.name,
                      seed: UIAvatarView.colorSeed(id: chat.isShared || chat.peer_id.isEmpty ? chat.id : chat.peer_id, name: chat.name), open: open)
        }
    }
    private var current: Content?
    private var timer: Timer?
    private var dragging = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        // Put away with the app: a banner left over would greet the return.
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide(animated: false) }
        })
    }

    /// A message `ChatStore.onInAppNotice` told of.
    func show(_ notice: InAppNotice) {
        // A mention or a reply to me opens at that message; anything else where the chat would open anyway, at the first unread.
        let message = notice.addressed ? notice.message.id : nil
        show(Content(chat: notice.conversation, title: notice.title, text: notice.text) {
            // A community's channel opens over its community's page, at the mention, or in the thread it is in.
            if let space = notice.space {
                ChatRuntime.shared.session?.store.openPushedSection(space: space, section: notice.conversation.id, thread: notice.thread, message: notice.message.id)
                return
            }
            AppNotifications.shared.openChat(notice.conversation.id, message: message)
        })
    }

    /// «Аня зовёт вас в видеочат»: titled by the group, as its push is.
    func showInvitation(_ group: Conversation, from name: String, open: @escaping () -> Void) {
        show(Content(chat: group, title: group.name, text: Strings.Calls.invitesYou(name), open: open))
    }

    /// «Аня · хочет добавить вас в друзья»: with the face of the one
    /// asking; a tap opens the friends screen.
    func showFriendRequest(account: String, user: String?, name: String?, open: @escaping () -> Void) {
        let shown = name ?? Strings.Push.friendRequestTitle
        show(Content(title: shown, text: Strings.Push.friendRequest, avatar: ChatRuntime.shared.session?.avatars.url(for: account), name: shown,
                     seed: UIAvatarView.colorSeed(id: user ?? account, name: shown), hint: Strings.InApp.friendsHint, open: open))
    }

    private func show(_ content: Content) {
        guard UIApplication.shared.applicationState == .active, let scene = Self.scene() else { return }
        // A call's screen or the passcode lock is over the app: nothing is shown on top of them, as nothing is under them.
        if scene.windows.contains(where: { $0 !== window && !$0.isHidden && $0.windowLevel > Self.level && !Self.keyboard($0) }) { return }
        if InAppAlerts.isOn(.banners) { present(content, in: scene) }
        alert()
    }

    /// Chats that are no longer this session's (signed out, another account) take their banner with them.
    /// `sideways`: swiped off to the left (-1) or the right (1); 0 goes up.
    func hide(animated: Bool = true, sideways: CGFloat = 0) {
        timer?.invalidate(); timer = nil
        current = nil
        guard let window, let card, !window.isHidden else { return }
        guard animated else { window.isHidden = true; return }
        let away = sideways == 0 ? CGAffineTransform(translationX: 0, y: -(card.frame.maxY + 8))
            : CGAffineTransform(translationX: sideways * (window.bounds.width + 16), y: 0)
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            card.transform = away
        } completion: { _ in
            if self.current == nil { window.isHidden = true; card.transform = .identity }
        }
    }

    private func present(_ notice: Content, in scene: UIWindowScene) {
        let window = self.window ?? BannerWindow(windowScene: scene)
        self.window = window
        if window.windowScene !== scene { window.windowScene = scene }
        window.windowLevel = Self.level
        // The app's theme, which Pairx chooses itself (dark unless chosen otherwise), not the system's.
        if let app = Self.appWindow(scene, besides: window) { window.overrideUserInterfaceStyle = app.traitCollection.userInterfaceStyle }
        let card = window.card
        card.onTap = { [weak self] in self?.open() }
        card.onClose = { [weak self] side in self?.hide(sideways: side) }
        card.onDrag = { [weak self] dragging in self?.dragging = dragging; if !dragging { self?.restartTimer() } }
        let appearing = window.isHidden || current == nil
        current = notice
        if appearing {
            card.configure(notice)
            window.layout(in: scene)
            window.isHidden = false
            card.alpha = 1
            card.transform = CGAffineTransform(translationX: 0, y: -(card.frame.maxY + 8))
            UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4, options: [.allowUserInteraction, .beginFromCurrentState]) {
                card.transform = .identity
            }
        } else {
            // A newer message takes the card's place: the words change in it.
            UIView.transition(with: card, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                card.configure(notice)
                window.layout(in: scene)
            }
        }
        restartTimer()
        UIAccessibility.post(notification: .announcement, argument: card.accessibilityLabel)
    }

    /// The sound and the vibration of a new message. The sound waits out a call and a recording: it would go into them.
    private func alert() {
        if InAppAlerts.isOn(.sound), !AppAudio.inCall, ![.playAndRecord, .record].contains(AVAudioSession.sharedInstance().category) {
            AudioServicesPlaySystemSound(Self.sound)
        }
        if InAppAlerts.isOn(.vibrate) { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    }
    /// The system's short «received message» sound; it keeps to the ring/silent switch.
    private static let sound: SystemSoundID = 1003

    private func open() {
        guard let content = current else { return }
        hide()
        content.open()
    }

    private func restartTimer() {
        timer?.invalidate()
        guard !dragging, current != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.shown, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    fileprivate static func avatarURL(_ chat: Conversation) -> String? {
        guard let session = ChatRuntime.shared.session else { return nil }
        return chat.isShared ? session.groupPhotoURL(chat) : session.avatars.url(for: chat.mobile_account_id)
    }
    /// The app's own window under everything: its theme and its safe area. The key window may be a call's, gone and always dark.
    fileprivate static func appWindow(_ scene: UIWindowScene, besides banner: UIWindow?) -> UIWindow? {
        scene.windows.first { $0 !== banner && $0.windowLevel == .normal && !$0.isHidden }
    }
    /// The system's own windows of the keyboard: they stay in the scene, above every level, once anything was typed, and cover nothing.
    private static func keyboard(_ window: UIWindow) -> Bool {
        let name = NSStringFromClass(type(of: window))
        return name == "UITextEffectsWindow" || name == "UIRemoteKeyboardWindow"
    }
    private static func scene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

/// The banner's window: only as tall as the card, at the top of the screen; touches beside the card go to the app.
private final class BannerWindow: UIWindow {
    let card = BannerCard()
    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        backgroundColor = .clear
        let root = UIViewController()
        root.view.backgroundColor = .clear
        root.view.addSubview(card)
        // The card follows the text size, up to where three lines of it still fit the top of the screen.
        root.view.maximumContentSizeCategory = .accessibilityMedium
        rootViewController = root
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Under the status bar and the Dynamic Island, as wide as a phone's card can be.
    func layout(in scene: UIWindowScene) {
        let bounds = scene.coordinateSpace.bounds
        // Under the status bar of the app's own window: after a call the key window can be the call's, hidden, with no safe area.
        let top = InAppBanner.appWindow(scene, besides: self)?.safeAreaInsets.top ?? scene.statusBarManager?.statusBarFrame.height ?? 47
        let width = min(bounds.width - 16, 500)
        let height = card.height(for: width)
        let y = max(top, 20) + 4
        frame = CGRect(x: 0, y: 0, width: bounds.width, height: y + height + 12)
        card.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        card.center = CGPoint(x: bounds.width / 2, y: y + height / 2)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view?.isDescendant(of: card) == true ? view : nil
    }
}

/// The card itself: the chat's avatar, its name and the message's line, on glass.
private final class BannerCard: UIView {
    var onTap: (() -> Void)?
    /// Put away: up (0), or swiped off to the left (-1) or the right (1).
    var onClose: ((CGFloat) -> Void)?
    var onDrag: ((Bool) -> Void)?

    private let backing: UIVisualEffectView
    private let avatar = UIAvatarView()
    private let title = UILabel()
    private let text = UILabel()
    private static let avatarSide: CGFloat = 40, padding: CGFloat = 12, spacing: CGFloat = 12

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect()
            glass.isInteractive = true
            // Tinted with the app's surface: the words stay clear over a busy chat header, as a system banner's do.
            glass.tintColor = UIColor.pairxSurface.withAlphaComponent(0.7)
            backing = UIVisualEffectView(effect: glass)
        } else {
            backing = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        }
        super.init(frame: frame)
        backing.clipsToBounds = true
        backing.layer.cornerRadius = 24
        backing.layer.cornerCurve = .continuous
        addSubview(backing)
        if #unavailable(iOS 26.0) {
            // The glass of iOS 26 lifts itself; the blur before it needs a shadow to stand over the page.
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.14
            layer.shadowRadius = 16
            layer.shadowOffset = CGSize(width: 0, height: 6)
        }
        avatar.avatarSize = Self.avatarSide
        title.font = UIFont.preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .pairxText
        text.font = UIFont.preferredFont(forTextStyle: .subheadline)
        text.adjustsFontForContentSizeCategory = true
        text.textColor = .pairxText
        text.numberOfLines = 2
        for view in [avatar, title, text] { backing.contentView.addSubview(view) }

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = Strings.InApp.openHint
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: Strings.Common.close) { [weak self] _ in self?.onClose?(0); return true }]
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(panned(_:))))
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ notice: InAppBanner.Content) {
        avatar.configure(url: notice.avatar, name: notice.name, colorSeed: notice.seed)
        title.text = notice.title
        text.text = notice.text
        accessibilityLabel = notice.title + ", " + notice.text
        accessibilityHint = notice.hint
        setNeedsLayout()
    }

    func height(for width: CGFloat) -> CGFloat {
        let words = width - Self.padding * 2 - Self.avatarSide - Self.spacing
        let lines = title.sizeThatFits(CGSize(width: words, height: .greatestFiniteMagnitude)).height
            + 2 + text.sizeThatFits(CGSize(width: words, height: .greatestFiniteMagnitude)).height
        return max(Self.avatarSide, ceil(lines)) + Self.padding * 2
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backing.frame = bounds
        if #unavailable(iOS 26.0) { layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 24).cgPath }
        let x = Self.padding + Self.avatarSide + Self.spacing, width = bounds.width - x - Self.padding
        let titleHeight = ceil(title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let textHeight = ceil(text.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let block = titleHeight + 2 + textHeight
        let top = (bounds.height - block) / 2
        avatar.frame = CGRect(x: Self.padding, y: (bounds.height - Self.avatarSide) / 2, width: Self.avatarSide, height: Self.avatarSide)
        title.frame = CGRect(x: x, y: top, width: width, height: titleHeight)
        text.frame = CGRect(x: x, y: top + titleHeight + 2, width: width, height: textHeight)
    }

    @objc private func tapped() { onTap?() }

    /// The way the finger went first: up and down, or to a side. A banner follows one of them.
    private var sideways: Bool?

    /// Up puts it away, and so does a swipe to either side; down gives a little and comes back, as the system's banners do.
    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let move = pan.translation(in: superview), speed = pan.velocity(in: superview)
        switch pan.state {
        case .began: sideways = nil; onDrag?(true)
        case .changed:
            if sideways == nil, max(abs(move.x), abs(move.y)) > 6 { sideways = abs(move.x) > abs(move.y) }
            guard let sideways else { return }
            if sideways {
                transform = CGAffineTransform(translationX: move.x, y: 0)
                alpha = 1 - min(0.6, abs(move.x) / max(bounds.width, 1))
            } else {
                transform = CGAffineTransform(translationX: 0, y: move.y < 0 ? move.y : move.y * 0.25)
            }
        case .ended, .cancelled, .failed:
            onDrag?(false)
            let side = sideways
            sideways = nil
            if side == true, pan.state == .ended, abs(move.x) > bounds.width * 0.3 || abs(speed.x) > 500 {
                let way: CGFloat = (abs(speed.x) > 500 ? speed.x : move.x) < 0 ? -1 : 1
                onClose?(way)
                UIView.animate(withDuration: 0.25) { self.alpha = 1 }
                return
            }
            if side == false, pan.state == .ended, move.y < -24 || speed.y < -300 { onClose?(0); return }
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = .identity
                self.alpha = 1
            }
        default: break
        }
    }
}
