import Lottie
import UIKit

struct ChatSwipeAction {
    let title: String
    let icon: String        // SF Symbol name
    let color: UIColor
    let handler: () -> Void
}

/// Sideways swipes on table rows that uncover round action buttons beside the row.
@MainActor
final class ChatRowSwipe: NSObject {
    let recognizer = UIPanGestureRecognizer()
    var provider: ((IndexPath) -> (leading: [ChatSwipeAction], trailing: [ChatSwipeAction]))?

    /// Whether a row is moved aside, by a finger or at rest. A row that is sliding shut does not count.
    var isOpen: Bool { current.map { $0.offset != 0 } ?? false }

    private weak var table: UITableView?
    /// The row that is open or held by the finger.
    private var current: SwipedRow?
    /// Rows on their way to the closed place. They finish by themselves while another one is in use.
    private var closingRows: [SwipedRow] = []

    private struct Drag {
        let startOffset: CGFloat
        var startedOpen: Bool { startOffset != 0 }
    }
    private var drag: Drag?

    /// Holds touches outside the buttons while a row is open. A plain tap recogniser would give up on a
    /// slow tap, and the chat under the finger would open after all.
    private let outsidePress = UILongPressGestureRecognizer()
    private var outsidePressStart: CGPoint?

    private var displayLink: CADisplayLink?
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    func install(on table: UITableView) {
        self.table = table
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = self
        recognizer.addTarget(self, action: #selector(panChanged))
        table.addGestureRecognizer(recognizer)

        outsidePress.minimumPressDuration = 0
        outsidePress.delegate = self
        outsidePress.addTarget(self, action: #selector(outsidePressChanged))
        table.addGestureRecognizer(outsidePress)
    }

    func close(animated: Bool) {
        if let row = current {
            current = nil
            closingRows.append(row)
            row.buttons?.isUserInteractionEnabled = false
            row.slide(to: 0, velocity: 0)
        }
        if drag != nil {
            // The finger may still be down; its movement no longer means anything.
            drag = nil
            cancelPan()
        }
        if animated {
            if !closingRows.isEmpty { startDisplayLink() }
        } else {
            // Rows closed earlier may still be sliding, and the caller is about to reload the table.
            for row in closingRows { row.reset() }
            closingRows.removeAll()
        }
    }

    private func perform(_ action: ChatSwipeAction) {
        close(animated: true)
        action.handler()
    }

    // MARK: Pan

    @objc private func panChanged() {
        switch recognizer.state {
        case .began: beginDrag()
        case .changed: continueDrag()
        case .ended: endDrag(isCancelled: false)
        case .cancelled, .failed: endDrag(isCancelled: true)
        default: break
        }
    }

    private func beginDrag() {
        guard let table else { return }
        outsidePressStart = nil
        // Stops a list that is still coasting.
        if table.isDecelerating { table.setContentOffset(table.contentOffset, animated: false) }

        guard let path = table.indexPathForRow(at: touchDownPoint(in: table)), let cell = table.cellForRow(at: path) else {
            cancelPan()
            return
        }
        if let current, current.cell === cell {
            current.stopSliding()
        } else {
            if current != nil { close(animated: true) }
            if let index = closingRows.firstIndex(where: { $0.cell === cell }) {
                closingRows.remove(at: index).reset()
            }
            current = SwipedRow(cell: cell)
        }
        drag = Drag(startOffset: current?.offset ?? 0)
        // From here on, so that the row does not jump by the distance the recogniser waited for.
        recognizer.setTranslation(.zero, in: table)
        haptic.prepare()
    }

    private func continueDrag() {
        guard let drag, let row = current, let table else { return }
        let wanted = drag.startOffset + recognizer.translation(in: table).x
        if let side = SwipeSide(offset: wanted), side != row.side { uncover(side, of: row, in: table) }

        let wasArmed = row.isArmed
        // Without buttons on this side the row stays at its closed place.
        row.move(to: row.buttons == nil ? 0 : wanted)
        if row.isArmed != wasArmed {
            haptic.impactOccurred()
            haptic.prepare()
        }
    }

    private func endDrag(isCancelled: Bool) {
        guard let drag, let row = current, let table else { return }
        self.drag = nil
        guard row.offset != 0 else {
            current = nil
            row.reset()
            return
        }
        let outward: CGFloat = row.offset > 0 ? 1 : -1
        let velocity = recognizer.velocity(in: table).x
        let resting = row.restingDistance
        let opens: Bool
        if abs(velocity) >= 100 {
            opens = velocity * outward > 0
        } else {
            opens = !drag.startedOpen || abs(row.offset) > resting
        }

        if !opens {
            close(animated: true)
            row.slide(to: 0, velocity: velocity)
        } else if row.isArmed, !isCancelled, let action = row.buttons?.mainAction {
            perform(action)
        } else {
            row.slide(to: resting * outward, velocity: velocity)
            startDisplayLink()
        }
    }

    /// Asks for the actions of one side and builds their buttons. They stay as they are until the row is
    /// closed or crosses to the other side.
    private func uncover(_ side: SwipeSide, of row: SwipedRow, in table: UITableView) {
        var actions: [ChatSwipeAction] = []
        // The row may have moved since the finger came down, so its place is asked for again.
        if let cell = row.cell, let path = table.indexPath(for: cell), let offered = provider?(path) {
            actions = side == .leading ? offered.leading : offered.trailing
        }
        row.show(actions, on: side, in: table) { [weak self] action in self?.perform(action) }
    }

    private func touchDownPoint(in table: UITableView) -> CGPoint {
        let now = recognizer.location(in: table)
        let moved = recognizer.translation(in: table)
        return CGPoint(x: now.x - moved.x, y: now.y - moved.y)
    }

    private func cancelPan() {
        recognizer.isEnabled = false
        recognizer.isEnabled = true
    }

    // MARK: Touch elsewhere

    @objc private func outsidePressChanged() {
        let place = outsidePress.location(in: nil)
        switch outsidePress.state {
        case .began:
            outsidePressStart = place
        case .changed:
            // A scroll or a swipe, not a tap.
            if let start = outsidePressStart, hypot(place.x - start.x, place.y - start.y) > 10 { outsidePressStart = nil }
        case .ended:
            if outsidePressStart != nil, drag == nil { close(animated: true) }
            outsidePressStart = nil
        default:
            outsidePressStart = nil
        }
    }

    // MARK: Animation

    // The look of the buttons is not a straight function of the distance, so ready-made animations of the
    // row would not match them. Each frame places the row and its buttons together instead.

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: DisplayLinkTarget(owner: self), selector: #selector(DisplayLinkTarget.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    fileprivate func advance(to time: CFTimeInterval) {
        for row in closingRows {
            // A cell that was taken for another row must not slide with it.
            if row.cellIsGone || row.advance(to: time) { row.reset() }
        }
        closingRows.removeAll { !$0.isSliding }
        if let current, current.isSliding { _ = current.advance(to: time) }

        if closingRows.isEmpty, current?.isSliding != true {
            displayLink?.invalidate()
            displayLink = nil
        }
    }
}

extension ChatRowSwipe: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gesture === outsidePress else { return true }
        guard isOpen else { return false }
        guard let buttons = current?.buttons, let touched = touch.view else { return true }
        return !touched.isDescendant(of: buttons)
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === recognizer else { return isOpen }
        guard let table, !table.isHidden, !table.isEditing else { return false }
        let velocity = recognizer.velocity(in: table)
        guard abs(velocity.x) > 2.5 * abs(velocity.y) else { return false }
        if isOpen { return true }
        // Failing here is what hands the movement to the page scroller.
        guard let path = table.indexPathForRow(at: touchDownPoint(in: table)), let offered = provider?(path) else { return false }
        return velocity.x > 0 ? !offered.leading.isEmpty : !offered.trailing.isEmpty
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gesture === outsidePress || other !== table?.panGestureRecognizer
    }
}

/// A display link keeps its target alive; this stands between it and the swipe object.
@MainActor
private final class DisplayLinkTarget: NSObject {
    private weak var owner: ChatRowSwipe?

    init(owner: ChatRowSwipe) {
        self.owner = owner
        super.init()
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let owner else {
            link.invalidate()
            return
        }
        owner.advance(to: link.targetTimestamp)
    }
}

// MARK: - Geometry

/// Named by the array of actions; the directions are physical.
enum SwipeSide {
    case leading    // at the left edge, uncovered by moving the row right
    case trailing

    init?(offset: CGFloat) {
        if offset == 0 { return nil }
        self = offset > 0 ? .leading : .trailing
    }
}

/// Where the buttons are when the row is moved by `distance` (never negative).
struct SwipeLayout {
    static let circle: CGFloat = 50
    static let gap: CGFloat = 10
    static let armingPull: CGFloat = 100

    let side: SwipeSide
    let count: Int
    let rowWidth: CGFloat
    let distance: CGFloat

    static func restingDistance(count: Int) -> CGFloat {
        count == 0 ? 0 : CGFloat(count) * (circle + gap) + gap
    }

    static func mainIndex(side: SwipeSide, count: Int) -> Int {
        side == .leading ? 0 : count - 1
    }

    /// How far the row is pulled beyond its resting place.
    var extra: CGFloat { max(0, distance - Self.restingDistance(count: count)) }
    var isArmed: Bool { extra > Self.armingPull }
    /// The other buttons step back a little when the main one starts to stretch.
    var othersOpacity: CGFloat { 1 - 0.3 * min(extra / 16, 1) }

    /// Horizontal extent of a button. Indexes go from left to right.
    func extent(of index: Int) -> (minX: CGFloat, width: CGFloat) {
        // Counted from the screen edge, where the main button is number 0.
        let place = placeFromEdge(index)
        let isMain = place == 0
        let width = isMain ? Self.circle + extra : Self.circle
        let nearEdge = Self.gap + CGFloat(place) * (Self.circle + Self.gap) + (isMain ? 0 : extra)
        return (side == .leading ? nearEdge : rowWidth - nearEdge - width, width)
    }

    /// From 0 to 1: how far the button has come in. Quick at first and gentle at the end.
    func reveal(of index: Int) -> CGFloat {
        let fullyUncovered = Self.restingDistance(count: placeFromEdge(index) + 1)
        let progress = min(max((distance - fullyUncovered + 20) / 20, 0), 1)
        return 1 - pow(1 - progress, 2.75)
    }

    /// Centre of the main button's icon, from the button's left side. Once letting go would do the action, the
    /// icon of a row pulled to the left moves to the row; pulled to the right, it stays in the middle.
    var mainIconCenter: CGFloat {
        isArmed && side == .trailing ? 20 : (Self.circle + extra) / 2
    }

    private func placeFromEdge(_ index: Int) -> Int {
        side == .leading ? index : count - 1 - index
    }
}

/// A spring without overshoot, 0.6 s long.
private struct SwipeSpring {
    static let duration: CFTimeInterval = 0.6
    /// After `duration` less than a thousandth of the way is left.
    private static let stiffness: CGFloat = 9.5 / 0.6

    let start: CGFloat
    let target: CGFloat
    let velocity: CGFloat
    let startTime = CACurrentMediaTime()

    init(from start: CGFloat, to target: CGFloat, velocity: CGFloat) {
        self.start = start
        self.target = target
        // The finger's speed is carried on, but only toward the target and not so fast as to fly past it.
        let way = target - start
        let limit = abs(way) * Self.stiffness
        self.velocity = way >= 0 ? min(max(velocity, 0), limit) : max(min(velocity, 0), -limit)
    }

    /// The place at a time, or nil when the movement is over.
    func position(at time: CFTimeInterval) -> CGFloat? {
        let elapsed = max(0, time - startTime)
        guard elapsed < Self.duration else { return nil }
        let t = CGFloat(elapsed), k = Self.stiffness
        let away = start - target
        return target + (away + (velocity + k * away) * t) * exp(-k * t)
    }
}

// MARK: - Row

/// One row that is moved aside, with the buttons under it.
@MainActor
private final class SwipedRow {
    private(set) weak var cell: UITableViewCell?
    private(set) var buttons: SwipeButtonsView?
    private(set) var side: SwipeSide?
    private(set) var offset: CGFloat = 0

    private var spring: SwipeSpring?
    private let restingWidth: CGFloat
    private let restingCenterX: CGFloat
    private var lastCenterY: CGFloat

    init(cell: UITableViewCell) {
        self.cell = cell
        restingWidth = cell.bounds.width
        restingCenterX = cell.center.x
        lastCenterY = cell.center.y
    }

    var isArmed: Bool { buttons?.isArmed ?? false }
    var restingDistance: CGFloat { SwipeLayout.restingDistance(count: buttons?.count ?? 0) }
    var isSliding: Bool { spring != nil }

    /// Whether the cell has left the table or was reused elsewhere. Neighbours that come and go move a row
    /// by about its own height; a reused cell appears at the other end of the list.
    var cellIsGone: Bool {
        guard let cell, cell.superview != nil, !cell.isHidden else { return true }
        return abs(cell.center.y - lastCenterY) > 1.5 * cell.bounds.height
    }

    func show(_ actions: [ChatSwipeAction], on side: SwipeSide, in table: UITableView,
              perform: @escaping (ChatSwipeAction) -> Void) {
        buttons?.removeFromSuperview()
        buttons = nil
        self.side = side
        guard !actions.isEmpty, let cell, let parent = cell.superview else { return }
        let view = SwipeButtonsView(actions: actions, side: side, perform: perform)
        parent.insertSubview(view, belowSubview: cell)
        buttons = view
    }

    func move(to newOffset: CGFloat) {
        offset = newOffset
        guard let cell else { return }
        cell.transform = newOffset == 0 ? .identity : CGAffineTransform(translationX: newOffset, y: 0)
        restoreCenter(of: cell)
        lastCenterY = cell.center.y
        if let buttons {
            let size = cell.bounds.size
            buttons.frame = CGRect(x: cell.center.x - size.width / 2, y: cell.center.y - size.height / 2,
                                   width: size.width, height: size.height)
            buttons.update(distance: abs(newOffset))
        }
    }

    /// The table may lay the cell out while it is moved. It sets `frame`, which counts the transform in,
    /// and so shifts the centre; without this the cell would come to rest beside its place.
    private func restoreCenter(of cell: UITableViewCell) {
        var x = restingCenterX
        if cell.bounds.width != restingWidth, let parent = cell.superview { x = parent.bounds.midX }
        if cell.center.x != x { cell.center.x = x }
    }

    func slide(to target: CGFloat, velocity: CGFloat) {
        spring = SwipeSpring(from: offset, to: target, velocity: velocity)
    }

    func stopSliding() {
        spring = nil
    }

    /// Moves on to the given time. Returns true when the row has arrived.
    func advance(to time: CFTimeInterval) -> Bool {
        guard let spring else { return true }
        if let position = spring.position(at: time) {
            move(to: position)
            return false
        }
        self.spring = nil
        move(to: spring.target)
        return true
    }

    /// Back at the closed place at once, with nothing left in the table.
    func reset() {
        spring = nil
        buttons?.removeFromSuperview()
        buttons = nil
        side = nil
        // Not inside someone's animation: the caller counts on the row being closed when this returns.
        UIView.performWithoutAnimation { self.move(to: 0) }
    }
}

// MARK: - Buttons

/// Lies under the cell and covers exactly its row.
@MainActor
private final class SwipeButtonsView: UIView {
    private let actions: [ChatSwipeAction]
    private let side: SwipeSide
    private let buttons: [SwipeButton]
    private(set) var isArmed = false

    init(actions: [ChatSwipeAction], side: SwipeSide, perform: @escaping (ChatSwipeAction) -> Void) {
        self.actions = actions
        self.side = side
        buttons = actions.map { SwipeButton(action: $0, perform: perform) }
        super.init(frame: .zero)
        clipsToBounds = true
        for button in buttons { addSubview(button) }
        bringSubviewToFront(buttons[mainIndex])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    var count: Int { actions.count }
    var mainAction: ChatSwipeAction { actions[mainIndex] }
    private var mainIndex: Int { SwipeLayout.mainIndex(side: side, count: actions.count) }

    func update(distance: CGFloat) {
        let layout = SwipeLayout(side: side, count: count, rowWidth: bounds.width, distance: distance)
        isArmed = layout.isArmed
        for (index, button) in buttons.enumerated() {
            let isMain = index == mainIndex
            let extent = layout.extent(of: index)
            button.place(minX: extent.minX, width: extent.width, centerY: bounds.midY,
                         iconCenter: isMain ? layout.mainIconCenter : extent.width / 2,
                         isArmed: isMain && layout.isArmed)
            button.appear(layout.reveal(of: index), opacity: isMain ? 1 : layout.othersOpacity)
        }
    }
}

/// A coloured circle, or a pill when stretched, with an icon in it and a title below.
@MainActor
private final class SwipeButton: UIControl {
    private static let titleGap: CGFloat = 4
    private static let longestTitle: CGFloat = 80
    private static let tapWidth: CGFloat = 60

    private let pill = UIView()
    private let icon: SwipeIcon
    private let title = UILabel()
    private let activate: () -> Void

    private var isArmed = false
    private var hasComeIn = false

    init(action: ChatSwipeAction, perform: @escaping (ChatSwipeAction) -> Void) {
        icon = SwipeIcon(symbol: action.icon)
        activate = { perform(action) }
        super.init(frame: .zero)

        pill.backgroundColor = action.color
        pill.layer.cornerRadius = SwipeLayout.circle / 2
        pill.isUserInteractionEnabled = false
        title.text = action.title
        title.font = .systemFont(ofSize: 11)
        title.textColor = .pairxMuted
        title.textAlignment = .center
        let size = title.intrinsicContentSize
        title.bounds.size = CGSize(width: min(size.width.rounded(.up), Self.longestTitle), height: size.height.rounded(.up))
        for view in [pill, icon, title] as [UIView] { addSubview(view) }
        bounds.size = CGSize(width: SwipeLayout.circle,
                             height: SwipeLayout.circle + Self.titleGap + title.bounds.height)

        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityLabel = action.title
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func tapped() {
        activate()
    }

    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - Self.tapWidth) / 2), dy: 0).contains(point)
    }

    func place(minX: CGFloat, width: CGFloat, centerY: CGFloat, iconCenter: CGFloat, isArmed: Bool) {
        // Not `frame`: the button may be scaled.
        bounds.size.width = width
        center = CGPoint(x: minX + width / 2, y: centerY)
        pill.frame = CGRect(x: 0, y: 0, width: width, height: SwipeLayout.circle)
        title.center = CGPoint(x: width / 2, y: bounds.height - title.bounds.height / 2)

        let iconPlace = CGPoint(x: iconCenter, y: SwipeLayout.circle / 2)
        if isArmed == self.isArmed {
            icon.center = iconPlace
        } else {
            self.isArmed = isArmed
            title.isHidden = isArmed
            icon.spring(to: iconPlace)
            if isArmed { icon.playAgain() }
        }
    }

    /// `share` is how much of the button has come in, from 0 to 1.
    func appear(_ share: CGFloat, opacity: CGFloat) {
        alpha = share * opacity
        let scale = 0.3 + 0.7 * share
        transform = scale == 1 ? .identity : CGAffineTransform(scaleX: scale, y: scale)
        if !hasComeIn, share >= 1 / 3 {
            hasComeIn = true
            icon.playEntrance()
        } else if hasComeIn, share < 0.1 {
            hasComeIn = false
            icon.rewind()
        }
    }
}

// MARK: - Icon

/// A white icon: an animated drawing where the app has one, otherwise the SF Symbol.
@MainActor
private final class SwipeIcon: UIView {
    private static let side: CGFloat = 30
    /// The drawings have a margin of a tenth of the icon on each side.
    private static let drawingSide: CGFloat = 36

    // The view itself is moved by `spring(to:)`; sizes are animated on this one, so the two do not mix.
    private let content = UIView()
    private var drawing: LottieAnimationView?

    init(symbol: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: SwipeIcon.side, height: SwipeIcon.side))
        isUserInteractionEnabled = false
        content.frame = bounds
        addSubview(content)

        if let animation = SwipeDrawings.animation(for: symbol) {
            let view = LottieAnimationView(animation: animation)
            view.contentMode = .scaleAspectFit
            view.loopMode = .playOnce
            view.frame = CGRect(x: (Self.side - Self.drawingSide) / 2, y: (Self.side - Self.drawingSide) / 2,
                                width: Self.drawingSide, height: Self.drawingSide)
            content.addSubview(view)
            drawing = view
        } else {
            let configuration = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
            let view = UIImageView(image: UIImage(systemName: symbol, withConfiguration: configuration))
            view.tintColor = .white
            view.contentMode = .center
            view.frame = content.bounds
            content.addSubview(view)
        }
        rewind()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Before the button has come in.
    func rewind() {
        let isStill = UIAccessibility.isReduceMotionEnabled
        content.layer.removeAllAnimations()
        if let drawing {
            drawing.stop()
            drawing.currentProgress = isStill ? 1 : 0
        } else {
            content.transform = isStill ? .identity : CGAffineTransform(scaleX: 0.6, y: 0.6)
        }
    }

    func playEntrance() {
        if UIAccessibility.isReduceMotionEnabled {
            showStill()
        } else if let drawing {
            play(drawing)
        } else {
            UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.45, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.content.transform = .identity
            }
        }
    }

    /// Once more, with a short pulse: letting go now does the action.
    func playAgain() {
        guard !UIAccessibility.isReduceMotionEnabled else {
            showStill()
            return
        }
        if let drawing { play(drawing) }
        content.layer.removeAllAnimations()
        content.transform = .identity
        UIView.animateKeyframes(withDuration: 0.36, delay: 0, options: .allowUserInteraction) {
            for (step, scale) in [1.18, 0.95, 1.0].enumerated() {
                UIView.addKeyframe(withRelativeStartTime: Double(step) / 3, relativeDuration: 1.0 / 3) {
                    self.content.transform = CGAffineTransform(scaleX: scale, y: scale)
                }
            }
        }
    }

    /// Jumps to the new place and covers the jump with a shift that springs back to nothing. The place itself
    /// stays free to follow the finger meanwhile.
    func spring(to place: CGPoint) {
        let runningShift = (layer.presentation() ?? layer).affineTransform().tx
        let shift = center.x + runningShift - place.x
        layer.removeAllAnimations()
        center = place
        transform = CGAffineTransform(translationX: shift, y: 0)
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                       options: .allowUserInteraction) {
            self.transform = .identity
        }
    }

    private func showStill() {
        drawing?.stop()
        drawing?.currentProgress = 1
        content.transform = .identity
    }

    private func play(_ drawing: LottieAnimationView) {
        drawing.stop()
        drawing.currentProgress = 0
        drawing.play()
    }
}

/// The animated drawings that come with the app.
@MainActor
private enum SwipeDrawings {
    private static let names = [
        "pin.fill": "pin",
        "pin.slash.fill": "unpin",
        "bell.slash.fill": "mute",
        "bell.fill": "unmute",
        "trash.fill": "delete",
        "archivebox.fill": "archive",
        "tray.and.arrow.up.fill": "unarchive",
        "eye.slash.fill": "hide",
        "rectangle.portrait.and.arrow.right": "leave",
        "bubble.left.fill": "write",
    ]

    /// Files that could not be read are remembered too, as nil: buttons are made during a swipe.
    private static var loaded: [String: LottieAnimation?] = [:]

    static func animation(for symbol: String) -> LottieAnimation? {
        guard let name = names[symbol] else { return nil }
        if let known = loaded[name] { return known }
        let url = Bundle.main.url(forResource: "pairx-swipe-\(name)", withExtension: "json", subdirectory: "PairxBrand")
        let animation = url.flatMap { LottieAnimation.filepath($0.path, animationCache: nil) }
        loaded.updateValue(animation, forKey: name)
        return animation
    }
}
