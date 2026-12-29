import UIKit

/// A chat looked into from the list: held on its row, the chat comes up
/// in a card over the blurred list with its messages, which scroll but take no action, and the row's actions under it.
/// Nothing is marked read and nobody is told the chat is open (ChatStore+Peek.swift). A tap on the card opens the chat;
/// a tap beside it closes the preview. While the finger that opened it is still down, it picks an action as the message
/// menu does (MessageContextMenuController): moved off its first place and let go on a row.
@MainActor final class ChatPeekController: UIViewController, UIGestureRecognizerDelegate {
    struct Content {
        let conversation: PairxConversation
        let dark: Bool
        let selfID: Int?
        var messages: [MessageData]
        var replies: [Int: ChatReplyInfo]
        /// The server's page is being asked for: the device kept nothing of the chat, or not from its first unread message.
        var loading: Bool
    }
    /// An action of the row; one with `submenu` shows those in its place (back first), as a system menu does.
    struct Item {
        var action: ChatContextAction
        var submenu: (() -> [ChatContextAction])? = nil
    }

    var onOpen: (() -> Void)?
    /// Closing: the list may open another preview at once, over this one shrinking back into its row.
    var onDismissed: (() -> Void)?

    private var content: Content
    private let items: [Item]
    /// The rows shown: the row's actions, or a submenu's after a back row.
    private var shown: [ChatContextAction] = []
    private var inSubmenu = false
    private let sourceFrame: CGRect
    /// The row as it stood when held, for the card to turn into on its way back (and out of on its way in).
    private let rowPicture: UIView?
    private let safeArea: UIEdgeInsets

    private let blurView = UIVisualEffectView(effect: nil)
    private let dimming = UIView()
    private let card = UIView()
    private let collection = ChatCollectionViewController()
    private let header = UIVisualEffectView(effect: nil)
    private let avatar = UIAvatarView(size: 36)
    private let nameLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let emptyLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let actionsCard = UIView()
    private var actionsBackdrop: UIView?
    private var actionsBlur: UIBlurEffect?
    private let actionsScroll = UIScrollView()
    private var rows: [MessageContextActionRowView] = []
    private var focused: Int?
    private var gestureStart: CGPoint = .zero
    private var leftDeadZone = false
    private var dismissing = false
    private let feedback = UISelectionFeedbackGenerator()

    private static let margin: CGFloat = 16
    private static let gap: CGFloat = 12
    private static let headerHeight: CGFloat = 60
    private static let cardRadius: CGFloat = 28
    private static let deadZone: CGFloat = 40
    private var actionsRadius: CGFloat { if #available(iOS 26, *) { return 33 }; return 12 }
    private var actionsInset: CGFloat { if #available(iOS 26, *) { return 10 }; return 0 }

    init(content: Content, items: [Item], source: CGRect, rowPicture: UIView?, safeArea: UIEdgeInsets) {
        self.content = content
        self.items = items
        self.sourceFrame = source
        self.rowPicture = rowPicture
        self.safeArea = safeArea
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        overrideUserInterfaceStyle = content.dark ? .dark : .light
        blurView.frame = view.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blurView)
        dimming.frame = view.bounds
        dimming.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimming.backgroundColor = UIColor.black.withAlphaComponent(content.dark ? 0.3 : 0.15)
        dimming.alpha = 0
        view.addSubview(dimming)
        let close = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
        close.delegate = self
        view.addGestureRecognizer(close)
    }

    // MARK: - Presenting

    func present(in window: UIWindow) {
        view.frame = window.bounds
        window.addSubview(view)
        view.layoutIfNeeded()
        shown = items.map(\.action)
        let (cardFrame, actionsFrame) = layoutFrames(actionsHeight: actionsHeight(shown, width: actionsWidth))
        buildCard(cardFrame)
        buildActions(actionsFrame)
        feedback.prepare()
        animateIn()
        view.accessibilityViewIsModal = true
        UIAccessibility.post(notification: .screenChanged, argument: nameLabel)
    }

    /// The server's latest page came: for a chat the device kept nothing of, or newer than what it kept.
    func update(messages: [MessageData], replies: [Int: ChatReplyInfo]) {
        guard !dismissing else { return }
        content.messages = messages
        content.replies = replies
        content.loading = false
        // The messages come through the waiting card, not in one frame.
        UIView.transition(with: card, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.showMessages()
        }
    }

    /// As wide as the longest action needs to stand on one line («Пометить как непрочитанное»), 250 pt at least as the
    /// message menu, the screen's width at most: at a fixed 250 or 310 pt the longer titles wrapped.
    private var actionsWidth: CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .body)
        let longest = (items.map(\.action) + shown).map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        // The row's margins, icon and the gap after it (MessageContextActionRowView).
        let chrome: CGFloat
        if #available(iOS 26, *) { chrome = 2 * 24 + 24 + 12 } else { chrome = 2 * 16 + 20 + 12 }
        return min(view.bounds.width - 2 * Self.margin, max(250, ceil(longest + chrome + 4)))
    }

    private func actionsHeight(_ actions: [ChatContextAction], width: CGFloat) -> CGFloat {
        guard !actions.isEmpty else { return 0 }
        let rows = actions.enumerated().map { index, action in
            MessageContextActionRowView(action: action, hostBlurEffect: nil, showsSeparator: index < actions.count - 1, measuring: true)
        }
        return rows.reduce(2 * actionsInset) { $0 + $1.preferredHeight(for: width) }
    }

    /// The card takes the height the actions leave; the actions take at most two fifths of the screen and scroll beyond.
    private func layoutFrames(actionsHeight: CGFloat) -> (CGRect, CGRect) {
        let top = safeArea.top + 8, bottom = view.bounds.height - safeArea.bottom - 8
        let room = bottom - top
        let actions = min(actionsHeight, room * 0.4)
        let cardHeight = max(240, room - actions - (actions > 0 ? Self.gap : 0))
        let card = CGRect(x: Self.margin, y: top, width: view.bounds.width - 2 * Self.margin, height: cardHeight)
        let menu = CGRect(x: Self.margin, y: card.maxY + Self.gap, width: actionsWidth, height: actions)
        return (card, menu)
    }

    // MARK: - Card

    private func buildCard(_ frame: CGRect) {
        let palette = PairxChatPalette.resolved(dark: content.dark)
        card.frame = frame
        card.backgroundColor = palette.background
        card.layer.cornerRadius = Self.cardRadius
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        view.addSubview(card)

        addChild(collection)
        // Sized by hand, not with the card: the card passes through the row's height on its way in and out, and the
        // list laid out at that height lost its place at the bottom. A controller's view follows its superview's size
        // unless told not to.
        collection.view.autoresizingMask = []
        collection.view.frame = card.bounds
        card.addSubview(collection.view)
        collection.didMove(toParent: self)
        // Read only: no swipe to answer, no menus (their builders stay unset), nothing reported as seen.
        collection.actions.canReply = { _ in false }
        collection.additionalTopInset = Self.headerHeight
        collection.additionalBottomInset = 10
        // With unread messages the chat is shown where opening it would put it: «Непрочитанные сообщения» over the first
        // of them, by the read mark as the open chat places it (ChatHostController); a section opens at its bottom.
        let chat = content.conversation
        collection.resetUnreadDivider(count: chat.isSection ? 0 : chat.unread, after: chat.read_id.flatMap(ChatIDs.int))

        header.effect = UIBlurEffect(style: content.dark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
        header.frame = CGRect(x: 0, y: 0, width: frame.width, height: Self.headerHeight)
        card.addSubview(header)
        let c = content.conversation
        avatar.configure(url: c.avatar_url, name: c.name, colorSeed: Int(c.peer_id) ?? Int(c.id), isGroup: c.isGroup)
        avatar.frame = CGRect(x: 14, y: (Self.headerHeight - 36) / 2, width: 36, height: 36)
        header.contentView.addSubview(avatar)
        nameLabel.text = c.name
        nameLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        nameLabel.textColor = palette.text
        nameLabel.lineBreakMode = .byTruncatingTail
        header.contentView.addSubview(nameLabel)
        subtitleLabel.text = c.isGroup ? (c.member_count).map { Strings.Chat.membersCount($0) } : c.username.map { "@" + $0 }
        subtitleLabel.font = .systemFont(ofSize: 13)
        subtitleLabel.textColor = palette.muted
        header.contentView.addSubview(subtitleLabel)
        let textX = avatar.frame.maxX + 10, textW = frame.width - textX - 14
        if subtitleLabel.text?.isEmpty == false {
            nameLabel.frame = CGRect(x: textX, y: 11, width: textW, height: 21)
            subtitleLabel.frame = CGRect(x: textX, y: 32, width: textW, height: 17)
        } else {
            nameLabel.frame = CGRect(x: textX, y: (Self.headerHeight - 21) / 2, width: textW, height: 21)
        }
        let hairline = UIView(frame: CGRect(x: 0, y: Self.headerHeight - 1 / UIScreen.main.scale, width: frame.width, height: 1 / UIScreen.main.scale))
        hairline.autoresizingMask = [.flexibleWidth]
        hairline.backgroundColor = palette.line
        header.contentView.addSubview(hairline)

        emptyLabel.text = Strings.ChatList.peekEmpty
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = palette.muted
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.frame = CGRect(x: 24, y: Self.headerHeight, width: frame.width - 48, height: frame.height - Self.headerHeight)
        card.addSubview(emptyLabel)
        spinner.center = CGPoint(x: frame.width / 2, y: Self.headerHeight + (frame.height - Self.headerHeight) / 2)
        card.addSubview(spinner)

        // The card opens the chat; its scroll and the bubbles' own taps go on as they are.
        let open = UITapGestureRecognizer(target: self, action: #selector(cardTapped))
        open.cancelsTouchesInView = false
        open.delegate = self
        card.addGestureRecognizer(open)
        card.isAccessibilityElement = false
        nameLabel.accessibilityTraits = .header
        showMessages()
    }

    private func showMessages() {
        let empty = content.messages.isEmpty
        emptyLabel.isHidden = !empty || content.loading
        if content.loading && empty { spinner.startAnimating() } else { spinner.stopAnimating() }
        collection.theme = content.dark ? .dark : .light
        collection.currentUserId = content.selfID
        collection.isGroup = content.conversation.isGroup
        collection.replyLookup = content.replies
        collection.chatItems = buildChatItems(from: content.messages)
        // The messages given reach the first unread one (ChatStore+Peek.swift): the line is placed with the first of them
        // and stays there, not placed over nothing while the server's pages are on their way.
        collection.hasRefreshedFromNetwork = !empty
        collection.bypassRevealAnimation()
        collection.view.layoutIfNeeded()
        collection.applySnapshot(animated: false)
        if !collection.scrollToUnreadDivider(animated: false) { collection.scrollToBottom(animated: false) }
    }

    // MARK: - Actions

    private func buildActions(_ frame: CGRect) {
        actionsCard.frame = frame
        actionsCard.isHidden = shown.isEmpty
        view.addSubview(actionsCard)
        let backdrop = makeBackdrop(CGRect(origin: .zero, size: frame.size))
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        actionsCard.addSubview(backdrop)
        actionsBackdrop = backdrop
        let host = (backdrop as? UIVisualEffectView)?.contentView ?? backdrop
        actionsScroll.frame = backdrop.bounds
        actionsScroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        actionsScroll.delaysContentTouches = false
        host.addSubview(actionsScroll)
        fillRows()
    }

    private func fillRows() {
        rows.forEach { $0.removeFromSuperview() }
        focused = nil
        let width = actionsCard.bounds.width
        rows = shown.enumerated().map { index, action in
            let row = MessageContextActionRowView(action: action, hostBlurEffect: actionsBlur, showsSeparator: index < shown.count - 1)
            row.tag = index
            row.autoresizingMask = [.flexibleWidth]
            row.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:))))
            return row
        }
        var y = actionsInset
        for row in rows {
            let height = row.preferredHeight(for: width)
            row.frame = CGRect(x: 0, y: y, width: width, height: height)
            actionsScroll.addSubview(row)
            y += height
        }
        actionsScroll.contentSize = CGSize(width: width, height: y + actionsInset)
        actionsScroll.contentOffset = .zero
        actionsScroll.isScrollEnabled = actionsScroll.contentSize.height > actionsCard.bounds.height + 1
    }

    private func makeBackdrop(_ frame: CGRect) -> UIView {
        if #available(iOS 26, *) {
            actionsBlur = nil
            let effect = UIGlassEffect(style: .regular)
            effect.isInteractive = true
            let glass = UIVisualEffectView(effect: effect)
            glass.frame = frame
            glass.clipsToBounds = true
            glass.layer.cornerRadius = actionsRadius
            glass.layer.cornerCurve = .continuous
            return glass
        }
        let effect = UIBlurEffect(style: .systemMaterial)
        actionsBlur = effect
        let blur = UIVisualEffectView(effect: effect)
        blur.frame = frame
        blur.clipsToBounds = true
        blur.layer.cornerRadius = actionsRadius
        blur.layer.cornerCurve = .continuous
        return blur
    }

    /// A submenu's actions in place of the row's, after a back row; or the row's again.
    private func show(submenu: [ChatContextAction]?) {
        inSubmenu = submenu != nil
        if let submenu {
            let back = ChatContextAction(title: Strings.Common.back, image: UIImage(systemName: "chevron.backward"), isDestructive: false) {}
            shown = [back] + submenu
        } else {
            shown = items.map(\.action)
        }
        let height = min(actionsHeight(shown, width: actionsWidth), (view.bounds.height - safeArea.top - safeArea.bottom - 16) * 0.4)
        UIView.transition(with: actionsCard, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.fillRows()
        }
        // The card gives the actions what they need, or takes back what they leave.
        let (cardFrame, actionsFrame) = layoutFrames(actionsHeight: height)
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            self.card.frame = cardFrame
            self.collection.view.frame = CGRect(origin: .zero, size: cardFrame.size)
            self.actionsCard.frame = actionsFrame
            self.emptyLabel.frame.size.height = cardFrame.height - Self.headerHeight
            self.spinner.center.y = Self.headerHeight + (cardFrame.height - Self.headerHeight) / 2
        }
    }

    private func activate(_ index: Int) {
        guard !dismissing, shown.indices.contains(index) else { return }
        let action = shown[index]
        guard action.isEnabled else { return }
        if inSubmenu, index == 0 { feedback.selectionChanged(); show(submenu: nil); return }
        if !inSubmenu, let submenu = items[index].submenu { feedback.selectionChanged(); show(submenu: submenu()); return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss { action.handler() }
    }

    @objc private func rowTapped(_ tap: UITapGestureRecognizer) {
        guard let row = tap.view else { return }
        activate(row.tag)
    }

    @objc private func cardTapped() {
        guard !dismissing else { return }
        leave()
        onOpen?()
        // The chat slides in over the list as it does from a tap on the row; the preview fades away above it.
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) {
            self.view.alpha = 0
        } completion: { _ in self.finish() }
    }

    @objc private func backgroundTapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: view)
        guard !card.frame.contains(point), actionsCard.isHidden || !actionsCard.frame.contains(point) else { return }
        dismiss()
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // The background's tap only beside the card and the actions; the card's only on the card.
        if gesture.view === view { return !card.frame.contains(touch.location(in: view)) && (actionsCard.isHidden || !actionsCard.frame.contains(touch.location(in: view))) }
        return true
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gesture.view === card
    }

    override func accessibilityPerformEscape() -> Bool { dismiss(); return true }

    // MARK: - The finger that opened it

    func setGestureStart(_ pointInWindow: CGPoint) {
        gestureStart = view.convert(pointInWindow, from: nil)
        leftDeadZone = false
    }

    func handleGestureChanged(_ pointInWindow: CGPoint) {
        let point = view.convert(pointInWindow, from: nil)
        if !leftDeadZone {
            guard hypot(point.x - gestureStart.x, point.y - gestureStart.y) > Self.deadZone else { return }
            leftDeadZone = true
        }
        focus(row(at: point))
    }

    /// Let go where it pressed, the preview stays open; let go on a row after moving, the row's action runs.
    func handleGestureEnded(_ pointInWindow: CGPoint) {
        guard leftDeadZone else { focus(nil); return }
        let index = row(at: view.convert(pointInWindow, from: nil))
        focus(nil)
        if let index { activate(index) }
    }

    func handleGestureCancelled() { focus(nil) }

    private func row(at point: CGPoint) -> Int? {
        guard !actionsCard.isHidden else { return nil }
        let local = actionsScroll.convert(point, from: view)
        return rows.firstIndex { $0.frame.contains(local) }
    }

    private func focus(_ index: Int?) {
        guard index != focused else { return }
        if let focused, rows.indices.contains(focused) { rows[focused].setHighlightedState(false, animated: true) }
        if let index, rows.indices.contains(index) {
            rows[index].setHighlightedState(true, animated: true)
            feedback.selectionChanged()
            feedback.prepare()
        }
        focused = index
    }

    // MARK: - Motion

    /// The card's own picture and the row's, over the card while it changes between the row's frame and its own: its
    /// content stays the size it has open (cut by the card's edges, top first, so its header meets the row's name)
    /// instead of being squeezed into the row's height, and the row's picture takes over as the card reaches it.
    private func morphLayers() -> (card: UIView, row: UIView?) {
        let format = UIGraphicsImageRendererFormat.preferred()
        let image = UIGraphicsImageRenderer(bounds: card.bounds, format: format).image { _ in
            _ = card.drawHierarchy(in: card.bounds, afterScreenUpdates: true)
        }
        let picture = UIImageView(image: image)
        picture.frame = CGRect(origin: .zero, size: card.bounds.size)
        card.addSubview(picture)
        var row: UIView?
        if let rowPicture {
            rowPicture.frame = CGRect(origin: .zero, size: sourceFrame.size)
            card.addSubview(rowPicture)
            row = rowPicture
        }
        return (picture, row)
    }

    /// Where the card and the row's picture stand at `frame`: both keep their size, centred across, at the top.
    private func place(_ layers: (card: UIView, row: UIView?), in frame: CGRect, open: CGSize) {
        layers.card.frame = CGRect(x: (frame.width - open.width) / 2, y: 0, width: open.width, height: open.height)
        layers.row?.frame = CGRect(x: (frame.width - sourceFrame.width) / 2, y: 0, width: sourceFrame.width, height: sourceFrame.height)
    }

    /// From the row, as the system's previews come: the row grows into the card on a spring, its corners rounding, the
    /// card's content coming through the row's picture; the list blurs; the actions open under the card.
    private func animateIn() {
        let final = card.frame
        let reduce = UIAccessibility.isReduceMotionEnabled
        actionsCard.alpha = 0
        actionsCard.transform = CGAffineTransform(translationX: 0, y: -16).scaledBy(x: 0.8, y: 0.8)
        if reduce {
            card.alpha = 0
            UIView.animate(withDuration: 0.2) { self.card.alpha = 1 }
        } else {
            let layers = morphLayers()
            card.frame = sourceFrame
            card.layer.cornerRadius = 0
            place(layers, in: sourceFrame, open: final.size)
            layers.card.alpha = 0
            UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
                self.card.frame = final
                self.card.layer.cornerRadius = Self.cardRadius
                self.place(layers, in: final, open: final.size)
            } completion: { _ in
                layers.card.removeFromSuperview()
                // Closed before it had opened: the row's picture is on its way back now.
                if !self.dismissing { layers.row?.removeFromSuperview() }
            }
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                layers.card.alpha = 1
                layers.row?.alpha = 0
            }
        }
        UIView.animate(withDuration: 0.42, delay: 0.04, usingSpringWithDamping: 0.86, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            self.actionsCard.transform = .identity
        }
        UIView.animate(withDuration: 0.22, delay: 0.06, options: [.curveEaseOut, .allowUserInteraction]) {
            self.actionsCard.alpha = 1
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.dimming.alpha = 1
            self.blurView.effect = UIBlurEffect(style: .regular)
        }
    }

    /// Back into the row, the opening run backwards: the card shrinks to the row's frame on a spring without a bounce,
    /// its corners straightening, and the row's picture comes through as it lands, so the row under it simply shows
    /// again; the actions fold away first. `then` runs once the list is uncovered (an alert an action asks for).
    func dismiss(then: (() -> Void)? = nil) {
        guard !dismissing else { return }
        leave()
        focus(nil)
        let open = card.frame.size
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseIn]) {
            self.actionsCard.alpha = 0
            self.actionsCard.transform = CGAffineTransform(translationX: 0, y: -16).scaledBy(x: 0.8, y: 0.8)
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut]) {
            self.dimming.alpha = 0
            self.blurView.effect = nil
        }
        guard !UIAccessibility.isReduceMotionEnabled else {
            UIView.animate(withDuration: 0.2) { self.card.alpha = 0 } completion: { _ in self.finish(); then?() }
            return
        }
        let layers = morphLayers()
        layers.row?.alpha = 0
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: []) {
            self.card.frame = self.sourceFrame
            self.card.layer.cornerRadius = 0
            self.place(layers, in: self.sourceFrame, open: open)
        } completion: { _ in
            self.finish()
            then?()
        }
        UIView.animate(withDuration: 0.16, delay: 0.14, options: [.curveEaseInOut]) {
            layers.row?.alpha = 1
            layers.card.alpha = 0
        }
    }

    /// From here on touches are the list's: a tap on a row under the preview going away was swallowed by it.
    private func leave() {
        dismissing = true
        view.isUserInteractionEnabled = false
        onDismissed?(); onDismissed = nil
    }

    private func finish() {
        collection.willMove(toParent: nil)
        collection.view.removeFromSuperview()
        collection.removeFromParent()
        view.removeFromSuperview()
    }
}

// MARK: - The list

/// Begins only over a chat's row that can be looked into: the other rows keep the system's menu.
private final class ChatPeekRules: NSObject, UIGestureRecognizerDelegate {
    weak var list: PairxChatController?
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let list, let table = gesture.view as? UITableView,
              let path = table.indexPathForRow(at: gesture.location(in: table)) else { return false }
        return list.peekable(path) != nil
    }
}

extension PairxChatController {
    func installChatPeek() {
        let rules = ChatPeekRules()
        rules.list = self
        chatPeekRules = rules
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(chatPeekHeld(_:)))
        hold.minimumPressDuration = 0.4
        hold.delegate = rules
        table.addGestureRecognizer(hold)
    }

    /// The chat of a row that a hold looks into: a chat's row in the list itself (not its search, edit mode or a forward).
    func peekable(_ path: IndexPath) -> PairxConversation? {
        guard peekMessages != nil, !table.isEditing, !searching, forwarding == nil, snapshot?.chatList == true else { return nil }
        return listRow(path)?.conversation
    }

    @objc private func chatPeekHeld(_ hold: UILongPressGestureRecognizer) {
        let point = hold.location(in: nil)
        switch hold.state {
        case .began:
            guard peek == nil, let path = table.indexPathForRow(at: hold.location(in: table)), let c = peekable(path),
                  let window = view.window, let cell = table.cellForRow(at: path) else { return }
            if rowSwipe.isOpen { rowSwipe.close(animated: true) }
            presentPeek(c, at: path, from: cell.convert(cell.bounds, to: window), in: window, at: point)
        case .changed: peek?.handleGestureChanged(point)
        case .ended: peek?.handleGestureEnded(point)
        case .cancelled, .failed: peek?.handleGestureCancelled()
        default: break
        }
    }

    private func presentPeek(_ c: PairxConversation, at path: IndexPath, from source: CGRect, in window: UIWindow, at point: CGPoint) {
        guard let snapshot, let peekMessages else { return }
        let cached = peekMessages(c.id)
        let loading = cached.isEmpty && peekPage != nil
        let (messages, replies) = peekPresented(cached, saved: c.is_saved)
        let content = ChatPeekController.Content(conversation: c, dark: snapshot.dark, selfID: Int(snapshot.selfID), messages: messages, replies: replies, loading: loading)
        let items: [ChatPeekController.Item] = listManageable ? chatPeekItems(c, source: table) : []
        let picture = table.cellForRow(at: path)?.snapshotView(afterScreenUpdates: false)
        let controller = ChatPeekController(content: content, items: items, source: source, rowPicture: picture, safeArea: window.safeAreaInsets)
        controller.onOpen = { [weak self] in self?.emit("open", id: c.id) }
        peek = controller
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        controller.present(in: window)
        controller.setGestureStart(point)
        // The device's copy shows at once, and the server's latest page is asked for every time: the copy is only as new
        // as the chat was when last open (messages read since on another device or from a notification are not in it),
        // or ends where the chat was left scrolled up to, and the preview showed older messages than the last. With many
        // unread messages the older pages come too, back to the first of them; they stop when the preview goes.
        let stop = peekPage?(c.id) { [weak self, weak controller] page in
            guard let self, let controller, self.peek === controller else { return }
            // Kept as it is when the server has nothing newer, or gave nothing (offline): no needless redraw.
            if !loading, page.isEmpty || page.last?.id == cached.last?.id { return }
            let (messages, replies) = self.peekPresented(page, saved: c.is_saved)
            controller.update(messages: messages, replies: replies)
        }
        controller.onDismissed = { [weak self, weak controller] in
            stop?()
            if self?.peek === controller { self?.peek = nil }
        }
    }

    /// The bubbles of the messages, as the open chat draws them (albums folded, my ticks hidden in «Заметки»).
    private func peekPresented(_ messages: [PairxMessage], saved: Bool) -> ([MessageData], [Int: ChatReplyInfo]) {
        let data = messages.compactMap { message -> MessageData? in
            guard var data = try? message.presentation() else { return nil }
            data.hidesTicks = saved
            return data
        }
        var replies: [Int: ChatReplyInfo] = [:]
        for message in messages {
            guard let reply = message.reply_preview, let id = Int(message.id) else { continue }
            replies[id] = ChatReplyInfo(sender: reply.sender_name, text: reply.text, entities: (reply.entities ?? []).compactMap(MessageTextEntity.init),
                                        quote: reply.quote == true, quoteOffset: reply.quote_offset, chatID: reply.conversation_id.flatMap { Int($0) },
                                        chat: reply.conversation_name)
        }
        return (AlbumFold.fold(data), replies)
    }
}
