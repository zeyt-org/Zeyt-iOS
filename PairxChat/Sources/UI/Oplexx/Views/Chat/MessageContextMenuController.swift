// Adapted from Oplexx Views/Chat/MessageContextMenuController.swift; upstream provenance: ../../../Upstream/manifest.json
import UIKit

// MARK: - Chat Context Action

struct ChatContextAction {
    let title: String
    let image: UIImage?
    let isDestructive: Bool
    let handler: () -> Void
    /// People's faces in place of the icon, in their own colours (who put the reactions).
    var faces: [ReactionFace] = []
    /// A second, smaller line under the title (the reactions under «5 просмотров»).
    var subtitle: String?
    /// What the row learns after the menu opens (who has read the message): called once, with the row's update, as the
    /// row is built; until the first update the row stands as given, with no spinner. Its height stays as it was.
    var live: ((@escaping @MainActor (ChatContextLive) -> Void) -> Void)?
    /// Not now: shown dimmed, and its tap does nothing (a quote over the limit).
    var isEnabled = true
    /// Left out where words are selected in the bubble itself (the old «Цитировать», which opened a sheet for it).
    var replacedBySelection = false
}

/// The bubble's text for selecting words right in the message menu: laid out as in the bubble, at
/// `frame` (window coordinates), and what the menu offers for a selection (UTF-16 range of the text).
struct MessageContextTextSelection {
    let text: NSAttributedString
    let frame: CGRect
    let actions: (NSRange) -> [ChatContextAction]
}

/// A live row's new title and faces.
struct ChatContextLive {
    var title: String
    var faces: [ReactionFace] = []
}

// MARK: - Signal-style Message Context Menu

final class MessageContextMenuController: UIViewController {

    // MARK: - Configuration

    private var messageSnapshot: UIView
    /// The message is cut to leave its actions room (`visibleHeight`): its picture and text stand in a frame that clips.
    private var isCut: Bool { presentedFrame.height < originalFrame.height - 0.5 }
    private let originalFrame: CGRect
    /// The rows shown: the message's (`baseActions`), or those for the words selected in the bubble.
    private var contextActions: [ChatContextAction]
    private let baseActions: [ChatContextAction]
    private let textSelection: MessageContextTextSelection?
    /// The bubble's text over its picture, transparent: only the system's selection and its handles show.
    private var textOverlay: UITextView?
    private var showsSelectionActions = false
    private var contentRect: CGRect = .zero
    private let isOutgoing: Bool
    private let currentReaction: String?
    private let onQuickReaction: (String) -> Void
    /// «+» and the whole emoji set; nil where the server takes only the basic reactions.
    private let onEmojiPicker: (() -> Void)?
    /// False where I may only read: no bar of reactions over the message.
    private let reactable: Bool
    private weak var sourceCell: UICollectionViewCell?
    private let windowSafeArea: UIEdgeInsets
    var onDismissed: (() -> Void)?
    /// The menu starts closing; true when nothing was picked but a reaction, so the chat is as it was (the keyboard comes back).
    var onWillDismiss: ((_ returning: Bool) -> Void)?

    /// iOS 26: the menu's glass (MessageMenuGlass). Below it the old panels over a blurred chat stay.
    private var glassStorage: AnyObject?
    @available(iOS 26.0, *)
    private var glass: MessageMenuGlass? { glassStorage as? MessageMenuGlass }
    private var usesGlass: Bool { if #available(iOS 26.0, *) { return true } else { return false } }
    /// How much the bubble grows as it is lifted, as Messages' does (measured: 12%, a wide one less).
    private var lift: CGFloat = 1

    // MARK: - Constants

    /// Pairx: my recent reactions, filled up with the usual ones, and «+» for the rest; without «+», only what an older
    /// server takes. Read once, as the menu opens, so the bar does not reorder under the finger.
    private lazy var quickEmojis: [String] = onEmojiPicker == nil
        ? EmojiRecents.bar(fallback: EmojiCatalog.basic, allowed: Set(EmojiCatalog.basic))
        : EmojiRecents.bar(fallback: EmojiCatalog.quick)
    private let deadZoneRadius: CGFloat = 40
    private let previewGap: CGFloat = 8
    private let accessoryOffset: CGFloat = 12
    private let selectionFeedback = UISelectionFeedbackGenerator()

    private var reactionBarHeight: CGFloat { 56 }
    private var reactionItemSize: CGFloat { 44 }
    /// Narrower slots on a narrow screen, so that all the reactions fit in one row.
    private var reactionItemWidth: CGFloat = 44
    private var reactionBarPadding: CGFloat { 6 }
    private var reactionBarCornerRadius: CGFloat { reactionBarHeight / 2 }
    private var actionsCornerRadius: CGFloat {
        if #available(iOS 26, *) { return 33 }
        return 12
    }
    private var actionsVerticalInset: CGFloat {
        if #available(iOS 26, *) { return 10 }
        return 0
    }
    private var actionsMaxWidth: CGFloat {
        // At the accessibility sizes it widens with the text, as the system's menus: a column of 250 pt broke every word in two.
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        return min(large ? UIFontMetrics(forTextStyle: .body).scaledValue(for: 250, compatibleWith: traitCollection) : 250, view.bounds.width - 32)
    }

    private var reactionChoices: [String] {
        var choices = quickEmojis
        if let currentReaction {
            if let existingIndex = choices.firstIndex(of: currentReaction) {
                choices[existingIndex] = currentReaction
            } else {
                choices.append(currentReaction)
            }
        }
        return choices
    }

    // MARK: - Views

    private let blurView = UIVisualEffectView(effect: nil)
    private let dimmingView = UIView()
    private var reactionBar: UIView?
    private var reactionBarBackdrop: UIView?
    private var actionsCard: UIView?
    private var actionsBackdrop: UIView?
    private var actionsScrollView: UIScrollView?
    private var actionRows: [MessageContextActionRowView] = []
    private var reactionButtons: [MessageContextReactionButton] = []
    private var moreReactionButton: MessageContextReactionButton?
    private var actionsBlurEffect: UIBlurEffect?

    // MARK: - Layout

    private var hasPreparedMenu = false
    private var isDismissing = false
    private var hasCleanedUp = false
    /// Where the message stands in the menu, lifted.
    private var presentedFrame: CGRect = .zero
    private var reactionBarFrame: CGRect = .zero
    private var actionsCardFrame: CGRect = .zero
    private var actionsContentHeight: CGFloat = 0

    // MARK: - Gesture Tracking

    private enum FocusTarget: Equatable {
        case none
        case reaction(Int)
        case more
        case action(Int)
    }

    private var focusedTarget: FocusTarget = .none
    private var hasExitedDeadZone = false
    private var gestureStart: CGPoint = .zero

    // MARK: - Init

    init(
        snapshot: UIView,
        frame: CGRect,
        actions: [ChatContextAction],
        isOutgoing: Bool,
        currentReaction: String?,
        cell: UICollectionViewCell,
        safeArea: UIEdgeInsets,
        textSelection: MessageContextTextSelection? = nil,
        reactable: Bool = true,
        onQuickReaction: @escaping (String) -> Void,
        onEmojiPicker: (() -> Void)?
    ) {
        self.messageSnapshot = snapshot
        self.originalFrame = frame
        let shown = textSelection == nil ? actions : actions.filter { !$0.replacedBySelection }
        self.contextActions = shown
        self.baseActions = shown
        self.textSelection = textSelection
        self.isOutgoing = isOutgoing
        self.currentReaction = currentReaction
        self.sourceCell = cell
        self.windowSafeArea = safeArea
        self.onQuickReaction = onQuickReaction
        self.onEmojiPicker = onEmojiPicker
        self.reactable = reactable
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle

    private let touches = MessageMenuTouches()
    override func loadView() { view = touches }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildBackground()
    }

    func present(in bounds: CGRect) {
        guard !isDismissing else { return }

        view.frame = bounds
        view.layoutIfNeeded()

        if !hasPreparedMenu {
            computeLayout()
            buildSnapshot()
            if reactable { buildReactionBar() }
            buildActionsCard()
            buildGlass()
            buildTextOverlay()
            buildDismissTap()
            setInitialState()
            hasPreparedMenu = true
        }

        selectionFeedback.prepare()
        animateIn()
        // VoiceOver stays inside the menu, which lies over the chat in the window, and starts on its first action.
        view.accessibilityViewIsModal = true
        UIAccessibility.post(notification: .screenChanged, argument: (actionRows.first as UIView?) ?? reactionBar)
    }

    /// The two-finger scrub closes the menu, as the system's menus close.
    override func accessibilityPerformEscape() -> Bool {
        dismissMenu(returning: true)
        return true
    }

    // MARK: - Build: Background

    private func buildBackground() {
        blurView.frame = view.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blurView)

        dimmingView.frame = view.bounds
        dimmingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        dimmingView.alpha = 0
        view.addSubview(dimmingView)
    }

    // MARK: - Compute Layout

    /// How much of a message shows over its menu. All of it while the actions fit under it; a message too tall for that
    /// (a long text unfolded) gives way, so that the actions keep at least 45% of `room` — or all they need, when that is
    /// less — and scroll. Before, nothing was left for them: no «Ответить», no «Удалить».
    private static func visibleHeight(of message: CGFloat, actions: CGFloat, room: CGFloat) -> CGFloat {
        min(message, max(0, room - min(actions, (room * 0.45).rounded())))
    }

    private func computeLayout() {
        let screenW = view.bounds.width
        let screenH = view.bounds.height
        let safeTop = windowSafeArea.top + 8
        let safeBottom = screenH - windowSafeArea.bottom - 8
        // The chat's own 16 pt side margin: at 8 pt the reaction bar of an incoming message ran almost to the edge.
        let contentRect = CGRect(x: 16, y: safeTop, width: screenW - 32, height: safeBottom - safeTop)
        self.contentRect = contentRect

        let actionHeights = contextActions.enumerated().map { index, action in
            let row = MessageContextActionRowView(
                action: action,
                hostBlurEffect: nil,
                showsSeparator: !usesGlass && index < contextActions.count - 1,
                measuring: true
            )
            return row.preferredHeight(for: actionsMaxWidth)
        }
        actionsContentHeight = actionHeights.reduce(actionsVerticalInset * 2, +)
        let fullActionsHeight = min(actionsContentHeight, contentRect.height)
        let topAccessoryHeight = reactable ? reactionBarHeight + accessoryOffset : 0
        let fullContentHeight = topAccessoryHeight + originalFrame.height + previewGap + fullActionsHeight

        // Lifted, the bubble grows from its own side, as long as the whole of it and its menu still fit.
        if usesGlass, !UIAccessibility.isReduceMotionEnabled {
            let room = contentRect.height - (topAccessoryHeight + previewGap + fullActionsHeight)
            let widest = isOutgoing ? originalFrame.maxX - 8 : screenW - 8 - originalFrame.minX
            lift = max(1, min(1.12, 1 + 26 / max(originalFrame.width, 1), widest / max(originalFrame.width, 1), room / max(originalFrame.height, 1)))
        }
        let lifted = CGSize(width: originalFrame.width * lift, height: originalFrame.height * lift)
        var previewFrame = CGRect(x: isOutgoing ? originalFrame.maxX - lifted.width : originalFrame.minX,
                                  y: originalFrame.midY - lifted.height / 2, width: lifted.width, height: lifted.height)

        if fullContentHeight <= contentRect.height {
            var desiredMinY = min(previewFrame.minY, reactionFrame(for: previewFrame, within: contentRect).minY)
            var desiredMaxY = max(previewFrame.maxY, actionsFrame(for: previewFrame, height: fullActionsHeight, within: contentRect).maxY)

            if desiredMaxY > contentRect.maxY {
                let adjust = desiredMaxY - contentRect.maxY
                previewFrame.origin.y -= adjust
                desiredMinY -= adjust
                desiredMaxY -= adjust
            }

            if desiredMinY < contentRect.minY {
                let adjust = contentRect.minY - desiredMinY
                previewFrame.origin.y += adjust
            }
        } else {
            // Match Signal's behavior more closely: when the full accessory stack
            // cannot fit, move the preview as high as allowed so the lower menu
            // gets the maximum amount of space.
            previewFrame.origin.y = contentRect.minY + topAccessoryHeight
            previewFrame.size.height = Self.visibleHeight(of: originalFrame.height, actions: actionsContentHeight,
                                                          room: contentRect.height - topAccessoryHeight - previewGap)
        }

        let availableActionsHeight = max(0, contentRect.maxY - (previewFrame.maxY + previewGap))
        let actionsHeight = min(actionsContentHeight, availableActionsHeight)

        presentedFrame = CGRect(
            x: previewFrame.minX,
            y: previewFrame.minY,
            width: previewFrame.width,
            height: previewFrame.height
        )

        reactionBarFrame = reactionFrame(for: presentedFrame, within: contentRect)
        actionsCardFrame = actionsFrame(for: presentedFrame, height: actionsHeight, within: contentRect)
    }

    private func reactionFrame(for previewFrame: CGRect, within contentRect: CGRect) -> CGRect {
        guard reactable else { return CGRect(origin: previewFrame.origin, size: .zero) }
        let slots = reactionChoices.count + (onEmojiPicker == nil ? 0 : 1)
        reactionItemWidth = min(reactionItemSize, floor((contentRect.width - reactionBarPadding * 2) / CGFloat(max(slots, 1))))
        let reactionWidth = reactionBarPadding * 2 + CGFloat(slots) * reactionItemWidth
        let x = isOutgoing
            ? min(max(contentRect.minX, previewFrame.maxX - reactionWidth), contentRect.maxX - reactionWidth)
            : min(max(contentRect.minX, previewFrame.minX), contentRect.maxX - reactionWidth)
        return CGRect(
            x: x,
            y: previewFrame.minY - accessoryOffset - reactionBarHeight,
            width: reactionWidth,
            height: reactionBarHeight
        )
    }

    private func actionsFrame(for previewFrame: CGRect, height: CGFloat, within contentRect: CGRect) -> CGRect {
        let width = actionsMaxWidth
        let x = isOutgoing
            ? max(contentRect.minX, min(previewFrame.maxX - width, contentRect.maxX - width))
            : max(contentRect.minX, min(previewFrame.minX, contentRect.maxX - width))
        return CGRect(
            x: x,
            y: previewFrame.maxY + previewGap,
            width: width,
            height: height
        )
    }

    // MARK: - Build: Snapshot

    private func buildSnapshot() {
        messageSnapshot.frame = originalFrame
        messageSnapshot.isUserInteractionEnabled = false
        if isCut {
            // Its top shows; the rest is cut at the frame's lower edge, which opens again on the way back to the chat.
            let window = UIView(frame: originalFrame)
            window.clipsToBounds = true
            window.layer.cornerRadius = 18
            window.layer.cornerCurve = .continuous
            messageSnapshot.frame = window.bounds
            messageSnapshot.autoresizingMask = []
            window.addSubview(messageSnapshot)
            messageSnapshot = window
            // It goes on past the edge: the last line fades out instead of being cut through its letters.
            let fade = CAGradientLayer()
            fade.frame = CGRect(origin: .zero, size: presentedFrame.size)
            fade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
            fade.locations = [0, NSNumber(value: 1 - Double(min(44 / max(presentedFrame.height, 1), 1))), 1]
            window.layer.mask = fade
        }
        messageSnapshot.layer.shadowColor = UIColor.black.cgColor
        messageSnapshot.layer.shadowOffset = CGSize(width: 0, height: 4)
        messageSnapshot.layer.shadowRadius = 12
        messageSnapshot.layer.shadowOpacity = 0
        view.addSubview(messageSnapshot)
        // The picture's place within its row, and whose row it is: `restingFrame` finds the row again on the way back.
        if let cell = sourceCell {
            let origin = cell.convert(CGPoint.zero, to: view)
            sourceOffset = CGPoint(x: originalFrame.minX - origin.x, y: originalFrame.minY - origin.y)
            sourceMessageId = (cell as? ChatMessageCell)?.messageId
            if let avatar = cell.contentView.subviews.first(where: { $0 is UIAvatarView && !$0.isHidden }) {
                avatarPicture = avatar.snapshotView(afterScreenUpdates: false)
                avatarPicture?.frame = avatar.convert(avatar.bounds, to: cell)
            }
        }
        sourceCell?.isHidden = true
    }
    /// The sender's photo is hidden with its row: a picture of it stands in the chat while the menu closes, as it blinked
    /// back only once the message had landed.
    private var avatarPicture: UIView?
    private func showAvatarPicture() {
        guard let picture = avatarPicture, let cell = sourceCell, let list = cell.superview, cell.isHidden, picture.superview == nil,
              (cell as? ChatMessageCell)?.messageId == sourceMessageId else { return }
        picture.frame = cell.convert(picture.frame, to: list)
        list.addSubview(picture)
    }
    private var sourceOffset: CGPoint = .zero
    private var sourceMessageId: Int?

    // MARK: - Build: Reaction Bar

    private func buildReactionBar() {
        let bar = UIView(frame: reactionBarFrame)
        bar.clipsToBounds = false

        let backdrop: UIView? = usesGlass ? nil : makeReactionBackdrop(frame: bar.bounds)
        if let backdrop {
            bar.addSubview(backdrop)
            castShadow(of: bar, corner: reactionBarCornerRadius, radius: 12, drop: 4, opacity: 0.3)
        }

        reactionButtons = reactionChoices.map { emoji in
            let button = MessageContextReactionButton(
                kind: .emoji(emoji),
                isSelected: emoji == currentReaction
            )
            button.addTarget(self, action: #selector(reactionButtonTapped(_:)), for: .touchUpInside)
            return button
        }

        var x = reactionBarPadding
        let y = (reactionBarHeight - reactionItemSize) / 2
        for button in reactionButtons {
            button.frame = CGRect(x: x, y: y, width: reactionItemWidth, height: reactionItemSize)
            bar.addSubview(button)
            x += reactionItemWidth
        }
        if onEmojiPicker != nil {
            let moreButton = MessageContextReactionButton(kind: .more, isSelected: false)
            moreButton.addTarget(self, action: #selector(moreReactionButtonTapped(_:)), for: .touchUpInside)
            moreButton.frame = CGRect(x: x, y: y, width: reactionItemWidth, height: reactionItemSize)
            bar.addSubview(moreButton)
            moreReactionButton = moreButton
        }

        view.addSubview(bar)
        reactionBar = bar
        reactionBarBackdrop = backdrop
    }

    /// The shape is known: without it the shadow was traced from the panel's pixels on every frame of the menu's spring.
    private func castShadow(of panel: UIView, corner: CGFloat, radius: CGFloat, drop: CGFloat, opacity: Float) {
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowRadius = radius
        panel.layer.shadowOffset = CGSize(width: 0, height: drop)
        panel.layer.shadowOpacity = opacity
        panel.layer.shadowPath = UIBezierPath(roundedRect: panel.bounds, cornerRadius: corner).cgPath
    }

    private func makeReactionBackdrop(frame: CGRect) -> UIView {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        blur.frame = frame
        // Cut by its own corners: without it the blur stood square under the rounded rows. The shadow is the panel's (castShadow).
        blur.clipsToBounds = true
        blur.layer.cornerRadius = reactionBarCornerRadius
        blur.layer.cornerCurve = .continuous
        return blur
    }

    // MARK: - Build: Actions Card

    private func buildActionsCard() {
        let card = UIView(frame: actionsCardFrame)
        card.clipsToBounds = false

        let backdrop = usesGlass ? nil : makeActionsBackdrop(frame: card.bounds)
        if let backdrop {
            card.addSubview(backdrop)
            castShadow(of: card, corner: actionsCornerRadius, radius: 64, drop: 32, opacity: 0.2)
        }
        let hostView: UIView = backdrop?.contentView ?? card

        let scrollView = UIScrollView(frame: card.bounds)
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.alwaysBounceVertical = false
        scrollView.showsVerticalScrollIndicator = actionsContentHeight > actionsCardFrame.height + 1
        scrollView.scrollIndicatorInsets = UIEdgeInsets(
            top: actionsCornerRadius,
            left: 0,
            bottom: actionsCornerRadius,
            right: 0
        )
        scrollView.delaysContentTouches = false
        hostView.addSubview(scrollView)
        actionsScrollView = scrollView

        actionRows = contextActions.enumerated().map { index, action in
            let row = MessageContextActionRowView(
                action: action,
                hostBlurEffect: actionsBlurEffect,
                showsSeparator: !usesGlass && index < contextActions.count - 1
            )
            row.tag = index
            row.frame = .zero
            row.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(actionRowTapped(_:))))
            return row
        }

        var y = actionsVerticalInset
        for row in actionRows {
            let height = row.preferredHeight(for: actionsCardFrame.width)
            row.frame = CGRect(x: 0, y: y, width: actionsCardFrame.width, height: height)
            scrollView.addSubview(row)
            y += height
        }
        scrollView.contentSize = CGSize(width: actionsCardFrame.width, height: y + actionsVerticalInset)
        scrollView.isScrollEnabled = scrollView.contentSize.height > actionsCardFrame.height + 1

        if usesGlass {
            // The rows stand inside the glass (buildGlass, replaceActions); only a list that scrolls is cut by its corners.
            scrollView.clipsToBounds = scrollView.isScrollEnabled
            scrollView.layer.cornerRadius = scrollView.isScrollEnabled ? actionsCornerRadius : 0
        } else {
            view.addSubview(card)
        }
        actionsCard = card
        actionsBackdrop = backdrop
    }

    private func makeActionsBackdrop(frame: CGRect) -> UIVisualEffectView {
        let blurEffect = UIBlurEffect(style: .systemMaterial)
        actionsBlurEffect = blurEffect
        let blur = UIVisualEffectView(effect: blurEffect)
        blur.frame = frame
        // Cut by its own corners: without it the blur stood square under the rounded rows. The shadow is the panel's (castShadow).
        blur.clipsToBounds = true
        blur.layer.cornerRadius = actionsCornerRadius
        blur.layer.cornerCurve = .continuous
        return blur
    }

    /// iOS 26: the glass of both panels, under the message and the emoji, so that it comes from behind the bubble.
    private func buildGlass() {
        guard usesGlass, #available(iOS 26.0, *), let card = actionsCard else { return }
        let glass = MessageMenuGlass(rows: card, panel: actionsCardFrame, bar: reactionBarFrame, bubble: presentedFrame,
                                     outgoing: isOutgoing, in: view.bounds)
        view.insertSubview(glass.view, belowSubview: messageSnapshot)
        glassStorage = glass
    }

    // MARK: - Dismiss Tap

    private func buildDismissTap() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped))
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    // MARK: - Build: Text Selection

    /// Quoting: a hold on a word in the bubble selects it, the handles widen it, and the menu turns to what
    /// the selection can do. The text is laid out as the bubble lays it out (TextKit 1, the same insets), in clear ink
    /// over the bubble's picture.
    private func buildTextOverlay() {
        guard let textSelection else { return }
        let overlay = UITextView(usingTextLayoutManager: false)
        overlay.isEditable = false
        overlay.isSelectable = true
        overlay.isScrollEnabled = false
        overlay.backgroundColor = .clear
        overlay.textContainerInset = .zero
        overlay.textContainer.lineFragmentPadding = 0
        overlay.textContainer.lineBreakMode = .byWordWrapping
        let clear = NSMutableAttributedString(attributedString: textSelection.text)
        let whole = NSRange(location: 0, length: clear.length)
        clear.removeAttribute(.link, range: whole)
        clear.addAttribute(.foregroundColor, value: UIColor.clear, range: whole)
        overlay.attributedText = clear
        overlay.tintColor = .pairxAccent
        overlay.delegate = self
        overlay.accessibilityElementsHidden = true
        if isCut {
            // With the message's picture, so that the selection is cut where the message is.
            overlay.frame = textSelection.frame.offsetBy(dx: -originalFrame.minX, dy: -originalFrame.minY)
            messageSnapshot.addSubview(overlay)
        } else {
            // Grown with the bubble, word on word.
            overlay.frame = CGRect(origin: .zero, size: textSelection.frame.size)
            overlay.transform = CGAffineTransform(scaleX: lift, y: lift)
            overlay.center = CGPoint(x: presentedFrame.minX + (textSelection.frame.midX - originalFrame.minX) * lift,
                                     y: presentedFrame.minY + (textSelection.frame.midY - originalFrame.minY) * lift)
            view.addSubview(overlay)
        }
        textOverlay = overlay
    }

    /// The rows for the words selected now, or the message's again once nothing is.
    private func showActions(for range: NSRange?) {
        guard let textSelection, !isDismissing else { return }
        let selecting = range.map { $0.length > 0 && $0.location != NSNotFound } ?? false
        guard selecting || showsSelectionActions else { return }
        let animated = selecting != showsSelectionActions
        showsSelectionActions = selecting
        replaceActions(selecting ? textSelection.actions(range!) : baseActions, animated: animated)
    }

    private func replaceActions(_ actions: [ChatContextAction], animated: Bool) {
        clearFocus()
        let old = actionsCard
        contextActions = actions
        actionsContentHeight = actions.enumerated().map { index, action in
            MessageContextActionRowView(action: action, hostBlurEffect: nil, showsSeparator: !usesGlass && index < actions.count - 1, measuring: true)
                .preferredHeight(for: actionsMaxWidth)
        }.reduce(actionsVerticalInset * 2, +)
        let available = max(0, contentRect.maxY - (presentedFrame.maxY + previewGap))
        actionsCardFrame = actionsFrame(for: presentedFrame, height: min(actionsContentHeight, available), within: contentRect)
        buildActionsCard()
        if #available(iOS 26.0, *), let glass, let card = actionsCard {
            glass.replace(rows: card, panel: actionsCardFrame, animated: animated)
            return
        }
        guard animated, let card = actionsCard, let old else { old?.removeFromSuperview(); return }
        card.alpha = 0
        UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            card.alpha = 1
            old.alpha = 0
        } completion: { _ in old.removeFromSuperview() }
    }

    // MARK: - Initial Animation State

    private func setInitialState() {
        blurView.effect = nil
        dimmingView.alpha = 0

        // Size and place first, then shrink: a frame set under the transform stretched the picture by a twentieth, and
        // the bubble stood some 7 pt off its place in the menu (and off the words selected over it).
        messageSnapshot.transform = .identity
        messageSnapshot.frame = originalFrame
        if usesGlass {
            reactionButtons.forEach { $0.prepareForPresentation() }
            moreReactionButton?.prepareForPresentation()
            return
        }
        messageSnapshot.transform = CGAffineTransform(scaleX: 0.95, y: 0.95)

        reactionBar?.alpha = 0
        reactionBar?.transform = CGAffineTransform(translationX: 0, y: 8)
        reactionBarBackdrop?.alpha = 0
        // The bar grows out of a circle at the bubble's side.
        if let bar = reactionBar, let backdrop = reactionBarBackdrop, !UIAccessibility.isReduceMotionEnabled {
            let side = bar.bounds.height
            backdrop.frame = CGRect(x: isOutgoing ? bar.bounds.width - side : 0, y: 0, width: side, height: side)
        }
        reactionButtons.forEach { $0.prepareForPresentation() }
        moreReactionButton?.prepareForPresentation()

        let anchorX: CGFloat = isOutgoing ? 1 : 0
        actionsCard?.layer.anchorPoint = CGPoint(x: anchorX, y: 0)
        if let actionsCard {
            actionsCard.frame = actionsCardFrame
            actionsCard.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
            actionsCard.alpha = 0
        }
    }

    // MARK: - Animate In

    /// iOS 26, as Messages: the chat darkens a little and stays sharp, the bubble rises and grows, the glass of the
    /// actions comes out of it, the reactions follow, their emoji popping in as the capsule passes them.
    @available(iOS 26.0, *)
    private func animateGlassIn(_ glass: MessageMenuGlass) {
        UIView.animate(withDuration: 0.25) { self.dimmingView.alpha = 1 }
        let shadow = CABasicAnimation(keyPath: "shadowOpacity")
        shadow.fromValue = 0
        shadow.duration = 0.25
        messageSnapshot.layer.shadowOpacity = 0.18
        messageSnapshot.layer.add(shadow, forKey: "lift")
        UIView.animate(springDuration: 0.32, bounce: 0.12, options: [.allowUserInteraction]) {
            self.messageSnapshot.bounds.size = CGSize(width: self.presentedFrame.width / self.lift, height: self.presentedFrame.height / self.lift)
            self.messageSnapshot.center = CGPoint(x: self.presentedFrame.midX, y: self.presentedFrame.midY)
            self.messageSnapshot.transform = CGAffineTransform(scaleX: self.lift, y: self.lift)
        }
        // The layer's first, folded state is drawn once before it opens.
        glass.view.layoutIfNeeded()
        DispatchQueue.main.async { glass.open() }
        let buttons: [MessageContextReactionButton] = reactionButtons + (moreReactionButton.map { [$0] } ?? [])
        for (index, button) in (isOutgoing ? buttons : buttons.reversed()).enumerated() {
            button.playPresentationAnimation(delay: UIAccessibility.isReduceMotionEnabled ? 0 : MessageMenuGlass.barDelay + 0.16 + Double(index) * 0.022, fromRight: !isOutgoing)
        }
    }

    private func animateIn() {
        if #available(iOS 26.0, *), let glass { animateGlassIn(glass); return }

        UIView.animate(withDuration: 0.2) {
            self.blurView.effect = UIBlurEffect(style: .regular)
            self.dimmingView.alpha = 1
        }

        UIView.animate(withDuration: 0.3) {
            self.messageSnapshot.layer.shadowOpacity = 0.3
        }

        UIView.animate(
            withDuration: 0.4,
            delay: 0,
            usingSpringWithDamping: 0.8,
            initialSpringVelocity: 1,
            options: [.curveEaseInOut, .beginFromCurrentState]
        ) {
            self.messageSnapshot.bounds.size = self.presentedFrame.size
            self.messageSnapshot.center = CGPoint(x: self.presentedFrame.midX, y: self.presentedFrame.midY)
            self.messageSnapshot.transform = .identity
        }

        UIView.animate(withDuration: 0.18, delay: 0.03, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.reactionBar?.alpha = 1
            self.reactionBarBackdrop?.alpha = 1
        }
        UIView.animate(withDuration: 0.4, delay: 0.02, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.5,
                       options: [.beginFromCurrentState]) {
            self.reactionBar?.transform = .identity
            if let bar = self.reactionBar { self.reactionBarBackdrop?.frame = bar.bounds }
        }

        // The emoji pop in one after another from the bubble's side, as the bar opens under them.
        let buttons: [MessageContextReactionButton] = reactionButtons + (moreReactionButton.map { [$0] } ?? [])
        let ordered = isOutgoing ? buttons.reversed() : buttons
        for (index, button) in ordered.enumerated() {
            button.playPresentationAnimation(delay: 0.05 + Double(index) * 0.022, fromRight: isOutgoing)
        }

        UIView.animate(
            withDuration: 0.4,
            delay: 0.08,
            usingSpringWithDamping: 0.8,
            initialSpringVelocity: 1,
            options: [.curveEaseInOut, .beginFromCurrentState]
        ) {
            self.actionsCard?.transform = .identity
            self.actionsCard?.alpha = 1
        }
    }

    // MARK: - Dismiss

    func dismissMenu(animated: Bool = true, returning: Bool = false, completion: (() -> Void)? = nil) {
        guard !hasCleanedUp, !isDismissing else { return }
        isDismissing = true
        // Before the way back is reckoned: the keyboard coming back moves the row the bubble returns to.
        onWillDismiss?(returning)
        // The chat takes touches again at once: a hold on the next message needs no waiting for this menu.
        touches.closing = true
        textOverlay?.removeFromSuperview()
        textOverlay = nil
        // Whole again on its way back (`isCut`).
        messageSnapshot.layer.mask = nil
        showAvatarPicture()

        guard animated else {
            cleanUp()
            completion?()
            return
        }
        // Out of sight but there for a touch while the picture flies back: a hold on the same message, begun on a hidden row,
        // was lost, and the one after it counted as a tap and opened the photo.
        if let cell = sourceCell, (cell as? ChatMessageCell)?.messageId == sourceMessageId {
            cell.contentView.alpha = 0
            cell.isHidden = false
            rowCleared = true
        }

        if #available(iOS 26.0, *), let glass {
            glass.close()
            let buttons = reactionButtons + (moreReactionButton.map { [$0] } ?? [])
            UIView.animate(withDuration: 0.14) { for button in buttons { button.alpha = 0 } }
            UIView.animate(withDuration: 0.24) {
                self.dimmingView.alpha = 0
                self.messageSnapshot.layer.shadowOpacity = 0
            }
            returnToRow()
            finishDismissal(after: MessageMenuGlass.closing, completion: completion)
            return
        }

        UIView.animate(withDuration: 0.2) {
            self.blurView.effect = nil
            self.dimmingView.alpha = 0
            self.reactionBar?.alpha = 0
            self.actionsCard?.alpha = 0
        }

        UIView.animate(withDuration: 0.2) {
            self.messageSnapshot.layer.shadowOpacity = 0
        }
        returnToRow()

        UIView.animate(
            withDuration: 0.35,
            delay: 0,
            usingSpringWithDamping: 0.85,
            initialSpringVelocity: 0.3,
            options: [.curveEaseInOut, .beginFromCurrentState]
        ) {
            self.reactionBar?.transform = CGAffineTransform(translationX: 0, y: -8)
            self.actionsCard?.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
        }

        finishDismissal(after: 0.35, completion: completion)
    }

    /// The row takes the picture's place once the picture has come to rest on it, also when the list moved on the
    /// way (`sourceMoved`).
    private func finishDismissal(after delay: TimeInterval, completion: (() -> Void)?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let wait = self.settlesAt - CACurrentMediaTime()
            if wait > 0.01 { self.finishDismissal(after: wait, completion: completion); return }
            self.cleanUp()
            completion?()
        }
    }
    private var settlesAt: CFTimeInterval = 0

    /// The list has just moved its rows while the menu is closing (the reaction chosen here gave the bubble a chip,
    /// a message came): the picture goes with its row, over the same time and on the same curve as the rows glide
    /// (ChatListMotion), added to the way back it is already on.
    func sourceMoved() {
        guard isDismissing, !hasCleanedUp else { return }
        let target = restingFrame()
        let now = messageSnapshot.frame
        guard abs(target.minX - now.minX) > 0.5 || abs(target.minY - now.minY) > 0.5 else { return }
        returnTarget = target
        guard !UIAccessibility.isReduceMotionEnabled else { messageSnapshot.frame = target; return }
        settlesAt = CACurrentMediaTime() + ChatListMotion.duration
        let animator = UIViewPropertyAnimator(duration: ChatListMotion.duration, timingParameters: ChatListMotion.curve)
        animator.addAnimations { self.messageSnapshot.frame = target }
        animator.startAnimation()
    }

    /// On its way back the picture heads for where its row is now. With the keyboard coming back the list may settle
    /// a pass or two later (a reply's panel over the field), so the row is watched until the picture lands.
    private var rowLink: CADisplayLink?
    private var rowCleared = false
    private var returnTarget: CGRect = .null
    private func returnToRow() {
        let target = restingFrame()
        guard returnTarget.isNull || abs(target.minX - returnTarget.minX) > 0.5 || abs(target.minY - returnTarget.minY) > 0.5 else { return }
        if returnTarget.isNull {
            let link = CADisplayLink(target: self, selector: #selector(followRow))
            link.add(to: .main, forMode: .common)
            rowLink = link
        } else {
            settlesAt = CACurrentMediaTime() + 0.28
        }
        returnTarget = target
        let move = {
            self.messageSnapshot.transform = .identity
            self.messageSnapshot.frame = target
        }
        if #available(iOS 17.0, *) { UIView.animate(springDuration: 0.28, bounce: 0, options: [.beginFromCurrentState], animations: move) }
        else { UIView.animate(withDuration: 0.28, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: move) }
    }
    @objc private func followRow() {
        // A list that glides its rows carries the picture itself (sourceMoved).
        guard !hasCleanedUp else { rowLink?.invalidate(); rowLink = nil; return }
        returnToRow()
    }

    /// Where the message stands now. The list may have moved under the menu (a reaction chosen here gives the
    /// bubble a chip and shifts the rows, the keyboard went away): the picture goes back to where its row is, not
    /// to where it was taken from, so the row does not jump when it takes the picture's place.
    private func restingFrame() -> CGRect {
        guard let cell = sourceCell, cell.window != nil, view.window != nil else { return originalFrame }
        if let message = cell as? ChatMessageCell, let id = sourceMessageId, message.messageId != id { return originalFrame }
        let origin = cell.convert(CGPoint.zero, to: view)
        return CGRect(x: origin.x + sourceOffset.x, y: origin.y + sourceOffset.y, width: originalFrame.width, height: originalFrame.height)
    }

    /// Ends the way back at once if the menu is on it. What was picked still runs when it was to (finishDismissal).
    func finishIfClosing() -> Bool {
        guard isDismissing else { return false }
        cleanUp()
        return true
    }

    private func cleanUp() {
        guard !hasCleanedUp else { return }
        hasCleanedUp = true
        rowLink?.invalidate()
        rowLink = nil
        sourceCell?.isHidden = false
        if rowCleared { sourceCell?.contentView.alpha = 1 }
        avatarPicture?.removeFromSuperview()
        view.removeFromSuperview()
        onDismissed?()
    }

    // MARK: - Gesture Tracking

    func setGestureStart(_ pointInWindow: CGPoint) {
        gestureStart = view.convert(pointInWindow, from: nil)
        hasExitedDeadZone = false
    }

    func handleGestureChanged(locationInWindow location: CGPoint) {
        let local = view.convert(location, from: nil)
        if !hasExitedDeadZone {
            let distance = hypot(local.x - gestureStart.x, local.y - gestureStart.y)
            guard distance > deadZoneRadius else { return }
            hasExitedDeadZone = true
        }

        updateFocusedTarget(target(at: local), animated: true)
    }

    func handleGestureEnded(locationInWindow location: CGPoint) {
        // A finger lifted where it pressed only leaves the menu open. It used to focus the row under it first and
        // drop the focus at once: a row of the menu that opened under the finger ticked a second time on the lift.
        guard hasExitedDeadZone else {
            clearFocus()
            return
        }
        let local = view.convert(location, from: nil)
        let target = target(at: local)
        updateFocusedTarget(target, animated: true)
        activate(target)
    }

    func handleGestureCancelled() {
        clearFocus()
    }

    private func target(at point: CGPoint) -> FocusTarget {
        if let reactionBar {
            for (index, button) in reactionButtons.enumerated() {
                if button.focusFrame(in: reactionBar).contains(point) {
                    return .reaction(index)
                }
            }
            if let moreReactionButton, moreReactionButton.focusFrame(in: reactionBar).contains(point) {
                return .more
            }
        }

        if let actionsScrollView {
            let localPoint = actionsScrollView.convert(point, from: view)
            for (index, row) in actionRows.enumerated() where row.frame.contains(localPoint) {
                return .action(index)
            }
        } else if let actionsCard {
            let localPoint = actionsCard.convert(point, from: view)
            for (index, row) in actionRows.enumerated() where row.frame.contains(localPoint) {
                return .action(index)
            }
        }

        return .none
    }

    private func updateFocusedTarget(_ newTarget: FocusTarget, animated: Bool) {
        guard newTarget != focusedTarget else { return }

        switch focusedTarget {
        case .reaction(let index):
            reactionButtons[index].setFocused(false, animated: animated)
        case .more:
            moreReactionButton?.setFocused(false, animated: animated)
        case .action(let index):
            actionRows[index].setHighlightedState(false, animated: animated)
        case .none:
            break
        }

        if newTarget != .none {
            selectionFeedback.selectionChanged()
            selectionFeedback.prepare()
        }

        focusedTarget = newTarget

        switch newTarget {
        case .reaction(let index):
            reactionButtons[index].setFocused(true, animated: animated)
        case .more:
            moreReactionButton?.setFocused(true, animated: animated)
        case .action(let index):
            actionRows[index].setHighlightedState(true, animated: animated)
        case .none:
            break
        }
    }

    private func clearFocus() {
        updateFocusedTarget(.none, animated: true)
    }

    private func activate(_ target: FocusTarget) {
        switch target {
        case .reaction(let index):
            let emoji = reactionChoices[index]
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dismissMenu(animated: true, returning: true) { [self] in
                onQuickReaction(emoji)
            }
        case .more:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dismissMenu(animated: true) { [self] in
                onEmojiPicker?()
            }
        case .action(let index):
            let action = contextActions[index]
            guard action.isEnabled else { clearFocus(); return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dismissMenu(animated: true) {
                action.handler()
            }
        case .none:
            clearFocus()
        }
    }

    // MARK: - Tap Actions

    @objc private func reactionButtonTapped(_ sender: MessageContextReactionButton) {
        guard case .emoji(let emoji) = sender.kind, !isDismissing else { return }
        touches.picked(at: sender.convert(CGPoint(x: sender.bounds.midX, y: sender.bounds.midY), to: view))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // The tapped emoji stays over the chat and flies into its chip under the message (ChatReactionBurst); the one
        // already chosen is taken back, nothing flies.
        if emoji != currentReaction {
            ChatReactionBurst.launch(emoji, from: sender.emojiView, towards: expectedChipCentre, message: (sourceCell as? ChatMessageCell)?.messageId ?? (sourceCell as? ChatStickerCell)?.messageId)
            sender.alpha = 0
        }
        dismissMenu(animated: true, returning: true)
        // The flight and the menu's way back start now: the chat is redrawn for the reaction before this turn of the run
        // loop ends, and their first frame waited for it.
        CATransaction.flush()
        // Sent at once, not after the menu has gone: the chip is ready under the menu by the time the emoji gets there.
        onQuickReaction(emoji)
    }

    /// Where a new reaction's chip will stand, in the window: under the bubble's bottom edge, at its side, as the cell
    /// lays out the first chip (ChatMessageCell's measure). The flying emoji aims there until the chip is drawn.
    private var expectedChipCentre: CGPoint {
        if let cell = sourceCell as? ChatMessageCell, let place = cell.nextReactionCentre(outgoing: isOutgoing) { return place }
        if let cell = sourceCell as? ChatStickerCell, let place = cell.nextReactionCentre(outgoing: isOutgoing) { return place }
        let bubble = view.convert(originalFrame, to: nil)
        return CGPoint(x: isOutgoing ? bubble.maxX - 26 : bubble.minX + 26, y: bubble.maxY - 7 + ChatReactionChip.height / 2)
    }

    @objc private func moreReactionButtonTapped(_ sender: MessageContextReactionButton) {
        touches.picked(at: sender.convert(CGPoint(x: sender.bounds.midX, y: sender.bounds.midY), to: view))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismissMenu(animated: true) { [self] in
            onEmojiPicker?()
        }
    }

    @objc private func actionRowTapped(_ gesture: UITapGestureRecognizer) {
        // The row's own action: words selected meanwhile change `contextActions` under a row still fading out.
        guard let row = gesture.view as? MessageContextActionRowView, row.action.isEnabled, !isDismissing else { return }
        touches.picked(at: gesture.location(in: view))
        row.setHighlightedState(true, animated: false)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let action = row.action
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            self.dismissMenu(animated: true) {
                action.handler()
            }
        }
    }

    @objc private func backgroundTapped() {
        dismissMenu(animated: true, returning: true)
    }
}

// MARK: - UIGestureRecognizerDelegate

extension MessageContextMenuController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: view)
        if reactionBar != nil, reactionBarFrame.contains(point) { return false }
        if actionsCard != nil, actionsCardFrame.contains(point) { return false }
        if presentedFrame.contains(point) { return false }
        return true
    }
}

// MARK: - Touches

/// The menu's view. Closing, it leaves the touches to the chat, all but the second tap of a quick pair on what was just
/// picked: that one fell through to the message under the menu and opened its photo or link.
private final class MessageMenuTouches: UIView {
    var closing = false
    private var pick: (point: CGPoint, at: CFTimeInterval)?

    func picked(at point: CGPoint) { pick = (point, CACurrentMediaTime()) }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard closing else { return super.hitTest(point, with: event) }
        guard let pick, CACurrentMediaTime() - pick.at < 0.35, hypot(point.x - pick.point.x, point.y - pick.point.y) < 44 else { return nil }
        return self
    }
}

// MARK: - Reaction Button

private final class MessageContextReactionButton: UIControl {
    enum Kind: Equatable {
        case emoji(String)
        case more
    }

    let kind: Kind

    private let selectedBackgroundView = UIView()
    private let emojiLabel = UILabel()
    private let moreBackgroundView = UIView()
    private let moreIconView = UIImageView()

    init(kind: Kind, isSelected: Bool) {
        self.kind = kind
        super.init(frame: .zero)

        clipsToBounds = false
        isExclusiveTouch = true
        isAccessibilityElement = true
        accessibilityTraits = isSelected ? [.button, .selected] : .button

        selectedBackgroundView.isHidden = !isSelected
        selectedBackgroundView.backgroundColor = UIColor.secondarySystemFill
        selectedBackgroundView.layer.cornerRadius = 26
        addSubview(selectedBackgroundView)

        emojiLabel.textAlignment = .center
        emojiLabel.font = .systemFont(ofSize: 32)
        emojiLabel.textColor = .label
        addSubview(emojiLabel)

        moreBackgroundView.backgroundColor = UIColor.secondarySystemFill
        moreBackgroundView.layer.cornerRadius = 16
        moreBackgroundView.clipsToBounds = true
        addSubview(moreBackgroundView)
        // Plain views would take the touch and the control would never fire «+» (or the chosen reaction).
        selectedBackgroundView.isUserInteractionEnabled = false
        moreBackgroundView.isUserInteractionEnabled = false

        moreIconView.image = UIImage(
            systemName: "plus",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        moreIconView.tintColor = .secondaryLabel
        moreIconView.contentMode = .center
        moreBackgroundView.addSubview(moreIconView)

        switch kind {
        case .emoji(let emoji):
            accessibilityLabel = emoji
            emojiLabel.text = emoji
            emojiLabel.isHidden = false
            moreBackgroundView.isHidden = true
        case .more:
            accessibilityLabel = Strings.Menu.moreReactions
            emojiLabel.isHidden = true
            moreBackgroundView.isHidden = false
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Centred, as a slot may be narrower than 44 points on a narrow screen.
        selectedBackgroundView.frame = CGRect(x: bounds.midX - 26, y: bounds.midY - 26, width: 52, height: 52)
        emojiLabel.frame = bounds
        moreBackgroundView.frame = CGRect(x: bounds.midX - 16, y: bounds.midY - 16, width: 32, height: 32)
        moreIconView.frame = moreBackgroundView.bounds
    }

    /// The emoji, for a copy of it that flies on (ChatReactionBurst.hold).
    var emojiView: UIView { emojiLabel }

    func prepareForPresentation() {
        alpha = 0
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        transform = CGAffineTransform(translationX: 0, y: 10).scaledBy(x: 0.25, y: 0.25)
    }

    /// Springs in, with a little turn towards the side it comes from; the chosen one's ring follows it.
    func playPresentationAnimation(delay: TimeInterval, fromRight: Bool) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            UIView.animate(withDuration: 0.2, delay: delay) { self.alpha = 1 }
            return
        }
        transform = transform.rotated(by: fromRight ? 0.5 : -0.5)
        UIView.animate(withDuration: 0.14, delay: delay, options: [.curveEaseOut]) { self.alpha = 1 }
        UIView.animate(withDuration: 0.42, delay: delay, usingSpringWithDamping: 0.58, initialSpringVelocity: 0.8,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.transform = .identity
        }
        guard !selectedBackgroundView.isHidden else { return }
        selectedBackgroundView.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        selectedBackgroundView.alpha = 0
        UIView.animate(withDuration: 0.45, delay: delay + 0.12, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.5) {
            self.selectedBackgroundView.transform = .identity
            self.selectedBackgroundView.alpha = 1
        }
    }

    func setFocused(_ focused: Bool, animated: Bool) {
        let changes = {
            if focused {
                self.transform = CGAffineTransform(scaleX: 1.5, y: 1.5).translatedBy(x: 0, y: -24)
            } else {
                self.transform = .identity
            }
        }

        if animated {
            UIView.animate(
                withDuration: 0.15,
                delay: 0,
                options: [.curveEaseInOut, .beginFromCurrentState],
                animations: changes
            )
        } else {
            changes()
        }
    }

    func focusFrame(in container: UIView) -> CGRect {
        let unfocusedFrame: CGRect = {
            if transform == .identity {
                return convert(bounds, to: container)
            }
            let original = transform
            transform = .identity
            let frame = convert(bounds, to: container)
            transform = original
            return frame
        }()

        return CGRect(
            x: unfocusedFrame.minX - 3,
            y: unfocusedFrame.minY - 20,
            width: unfocusedFrame.width + 6,
            height: 136
        )
    }
}

// MARK: - Action Row

final class MessageContextActionRowView: UIView {
    let action: ChatContextAction

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let iconView = UIImageView()
    private let separatorView = UIView()
    private let highlightView = UIView()
    private let vibrancyView: UIVisualEffectView?

    private var rowMargin: CGFloat {
        if #available(iOS 26, *) { return 24 }
        return 16
    }

    private var iconSize: CGFloat {
        if #available(iOS 26, *) { return 24 }
        return 20
    }

    private let iconSpacing: CGFloat = 12
    private let verticalPadding: CGFloat = 23
    private var faceViews: [UIAvatarView] = []
    private var faces: [ReactionFace] = []
    private static let face: CGFloat = 24
    private static let faceStep: CGFloat = 16
    /// The icon's room, or the faces' in its place. A live row keeps room for three faces from the start, so that its
    /// title neither moves nor wraps when they come.
    private var iconWidth: CGFloat {
        if action.live != nil { return Self.face + 2 * Self.faceStep }
        return faceViews.isEmpty ? iconSize : Self.face + CGFloat(faceViews.count - 1) * Self.faceStep
    }

    /// A row only measured (`measuring`) does not start its live part.
    init(action: ChatContextAction, hostBlurEffect: UIBlurEffect?, showsSeparator: Bool, measuring: Bool = false) {
        self.action = action

        if let hostBlurEffect, !action.isDestructive {
            self.vibrancyView = UIVisualEffectView(effect: UIVibrancyEffect(blurEffect: hostBlurEffect, style: .label))
        } else {
            self.vibrancyView = nil
        }

        super.init(frame: .zero)

        isAccessibilityElement = true
        accessibilityLabel = action.title
        accessibilityTraits = .button

        highlightView.backgroundColor = UIColor.secondarySystemFill
        highlightView.alpha = 0
        addSubview(highlightView)

        if let vibrancyView {
            vibrancyView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(vibrancyView)
        }

        titleLabel.text = action.title
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 2
        titleLabel.textColor = action.isDestructive ? .systemRed : .label
        if !action.isEnabled {
            alpha = 0.45
            accessibilityTraits.insert(.notEnabled)
        }
        if action.subtitle != nil || action.live != nil {
            // One line, as its height was measured before the live title came.
            titleLabel.numberOfLines = 1
            titleLabel.adjustsFontSizeToFitWidth = true
            titleLabel.minimumScaleFactor = 0.8
        }
        subtitleLabel.text = action.subtitle
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.isHidden = action.subtitle == nil
        accessibilityLabel = [action.title, action.subtitle].compactMap { $0 }.joined(separator: ", ")

        iconView.image = action.image
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = action.isDestructive ? .systemRed : .label

        let contentHost = vibrancyView?.contentView ?? self
        contentHost.addSubview(titleLabel)
        contentHost.addSubview(subtitleLabel)
        contentHost.addSubview(iconView)

        separatorView.backgroundColor = UIColor.separator.withAlphaComponent(0.18)
        separatorView.isHidden = !showsSeparator
        contentHost.addSubview(separatorView)

        setFaces(action.faces)
        if let live = action.live, !measuring {
            live { [weak self] update in self?.apply(update) }
        }
    }

    /// Faces over the vibrancy, so that they keep their colours; the newest on top, at the leading side.
    private func setFaces(_ faces: [ReactionFace]) {
        self.faces = faces
        faceViews.forEach { $0.removeFromSuperview() }
        faceViews = []
        iconView.isHidden = !faces.isEmpty
        for face in faces.prefix(3).reversed() {
            let view = UIAvatarView(size: Self.face)
            view.configure(url: face.avatar, name: face.name, colorSeed: UIAvatarView.colorSeed(id: face.id, name: face.name))
            view.isUserInteractionEnabled = false
            view.layer.borderColor = UIColor.systemBackground.cgColor
            view.layer.borderWidth = 1.5
            view.layer.cornerRadius = Self.face / 2
            view.clipsToBounds = true
            addSubview(view)
            faceViews.insert(view, at: 0)
        }
    }

    private func apply(_ update: ChatContextLive) {
        // As the row says already: nothing to draw again.
        guard update.title != titleLabel.text || update.faces != faces else { return }
        titleLabel.text = update.title
        setFaces(update.faces)
        accessibilityLabel = [update.title, action.subtitle].compactMap { $0 }.joined(separator: ", ")
        setNeedsLayout()
        UIView.transition(with: self, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: { self.layoutIfNeeded() })
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()

        vibrancyView?.frame = bounds

        if #available(iOS 26, *) {
            highlightView.frame = bounds.insetBy(dx: 10, dy: 1)
            highlightView.layer.cornerRadius = highlightView.bounds.height / 2
        } else {
            highlightView.frame = bounds
            highlightView.layer.cornerRadius = 0
        }

        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let iconIsToTheRightOfText: Bool = {
            if #available(iOS 26, *) {
                return isRTL
            }
            return !isRTL
        }()

        let textWidth = max(80, bounds.width - (2 * rowMargin) - iconSpacing - iconWidth)
        let titleHeight = preferredLabelHeight(for: textWidth)
        let subtitleHeight = subtitleBlockHeight(for: textWidth)
        let labelHeight = titleHeight
        let titleY = ceil((bounds.height - titleHeight - subtitleHeight) / 2)
        let iconY = max(0, (bounds.height - iconSize) / 2)

        let titleFrame = CGRect(x: rowMargin, y: titleY, width: textWidth, height: labelHeight)
        let iconFrame = CGRect(x: rowMargin, y: iconY, width: iconWidth, height: iconSize)

        if iconIsToTheRightOfText {
            titleLabel.frame = titleFrame
            iconView.frame = CGRect(
                x: titleLabel.frame.maxX + iconSpacing,
                y: iconFrame.origin.y,
                width: iconFrame.width,
                height: iconFrame.height
            )
        } else {
            iconView.frame = iconFrame
            titleLabel.frame = CGRect(
                x: iconView.frame.maxX + iconSpacing,
                y: titleFrame.origin.y,
                width: titleFrame.width,
                height: titleFrame.height
            )
        }

        if subtitleHeight > 0 {
            subtitleLabel.frame = CGRect(x: titleLabel.frame.minX, y: titleLabel.frame.maxY + Self.subtitleGap,
                                         width: titleLabel.frame.width, height: subtitleHeight - Self.subtitleGap)
        }
        // The faces keep to the icon's side, starting at its outer edge.
        let faceY = iconView.frame.midY - Self.face / 2
        let facesWidth = Self.face + CGFloat(max(faceViews.count, 1) - 1) * Self.faceStep
        let facesX = iconIsToTheRightOfText ? iconView.frame.maxX - facesWidth : iconView.frame.minX
        for (index, view) in faceViews.enumerated() {
            view.frame = CGRect(x: facesX + CGFloat(index) * Self.faceStep, y: faceY, width: Self.face, height: Self.face)
        }
        // The icon of a live row stands where the others' do, not in the middle of the faces' room.
        if action.live != nil {
            let full = iconView.frame
            iconView.frame = CGRect(x: iconIsToTheRightOfText ? full.maxX - iconSize : full.minX, y: full.minY, width: iconSize, height: iconSize)
        }

        separatorView.frame = CGRect(
            x: 0,
            y: bounds.height - (1 / UIScreen.main.scale),
            width: bounds.width,
            height: 1 / UIScreen.main.scale
        )
    }

    func preferredHeight(for width: CGFloat) -> CGFloat {
        let textWidth = max(80, width - (2 * rowMargin) - iconSpacing - iconWidth)
        return ceil(preferredLabelHeight(for: textWidth) + subtitleBlockHeight(for: textWidth)) + verticalPadding
    }

    private static let subtitleGap: CGFloat = 1
    private func subtitleBlockHeight(for width: CGFloat) -> CGFloat {
        guard action.subtitle != nil else { return 0 }
        return ceil(subtitleLabel.font.lineHeight) + Self.subtitleGap
    }

    func setHighlightedState(_ highlighted: Bool, animated: Bool) {
        let changes = {
            self.highlightView.alpha = highlighted ? 1 : 0
        }

        if animated {
            UIView.animate(
                withDuration: 0.12,
                delay: 0,
                options: [.curveEaseInOut, .beginFromCurrentState],
                animations: changes
            )
        } else {
            changes()
        }
    }

    private func preferredLabelHeight(for width: CGFloat) -> CGFloat {
        let bounds = CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
        return titleLabel.textRect(forBounds: bounds, limitedToNumberOfLines: 2).height
    }
}

// MARK: - UITextViewDelegate (words selected in the bubble)

extension MessageContextMenuController: UITextViewDelegate {
    func textViewDidChangeSelection(_ textView: UITextView) {
        showActions(for: textView.selectedRange)
    }

    /// The menu below is the selection's: no second menu over the words.
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        UIMenu(children: [])
    }
}
