import UIKit

/// The chat's «+» menu before iOS 26, sized as Messages' attachment list: large rows with round coloured icons, in a
/// system popover from «+». From iOS 26 a sheet with the photos takes its place (AttachSheet.swift). A tap outside
/// closes it; a row tapped closes it and then runs. A held «+» opens the recent photos instead, as Messages' does.
final class AttachMenuController: UIViewController, UIPopoverPresentationControllerDelegate, UIGestureRecognizerDelegate,
                                  UIScrollViewDelegate {
    struct Item {
        let title: String
        let icon: String
        let color: UIColor
        let run: () -> Void
        /// Shown inside the «+» sheet of iOS 26; nil for what only acts.
        var page: AttachPage? = nil
    }

    // Messages' panel as measured on its recording (iPhone 17 Pro Max): rows 66 pt apart, 21 pt over the
    // first and under the last, a 38 pt icon 34 pt in, the title 27 pt after it, the panel 318 pt wide, 11 pt off the
    // screen's edge and at most 455 pt tall (a longer list scrolls).
    static let rowHeight: CGFloat = 66
    static let padding: CGFloat = 21
    static let iconSide: CGFloat = 38
    static let iconLeading: CGFloat = 34
    static var textLeading: CGFloat { iconLeading + iconSide + 27 }
    static let edgeMargin: CGFloat = 11
    static let maxHeight: CGFloat = 455

    static func rowFont(for traits: UITraitCollection) -> UIFont {
        // Messages' size; larger text sizes grow it only so far, the rows keep their height.
        UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 23), maximumPointSize: 27, compatibleWith: traits)
    }

    /// As wide as the longest title needs, never narrower than Messages' list.
    static func width(of items: [Item], traits: UITraitCollection) -> CGFloat {
        let font = rowFont(for: traits)
        let longest = items.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(318, textLeading + ceil(longest) + 28)
    }

    /// The menu is gone, by a row or without one.
    var onClose: (() -> Void)?

    private let items: [Item]
    private let list = UIScrollView()
    private var rows: [AttachMenuRow] = []
    private var highlighted: Int? {
        didSet {
            guard oldValue != highlighted else { return }
            for (index, row) in rows.enumerated() { row.setHighlighted(index == highlighted) }
            if highlighted != nil, oldValue != nil { selection.selectionChanged() }
        }
    }
    private var chosen = false
    private var scrolling = false
    private let selection = UISelectionFeedbackGenerator()

    init(items: [Item], source: UIView) {
        self.items = items
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .popover
        if let popover = popoverPresentationController {
            popover.sourceView = source
            popover.sourceRect = source.bounds
            popover.permittedArrowDirections = [.down, .up]
            popover.delegate = self
        }
        preferredContentSize = CGSize(width: Self.width(of: items, traits: source.traitCollection),
                                      height: CGFloat(items.count) * Self.rowHeight + Self.padding * 2)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        list.showsVerticalScrollIndicator = false
        list.delegate = self
        list.frame = view.bounds
        list.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(list)
        for (index, item) in items.enumerated() {
            let row = AttachMenuRow(item: item)
            row.onActivate = { [weak self] in self?.choose(index) }
            rows.append(row)
            list.addSubview(row)
        }
        // One finger for the list, as a menu's: it lights the row under it and picks it when lifted.
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0
        press.delegate = self
        view.addGestureRecognizer(press)
        selection.prepare()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = list.bounds.width
        for (index, row) in rows.enumerated() {
            row.frame = CGRect(x: 0, y: Self.padding + CGFloat(index) * Self.rowHeight, width: width, height: Self.rowHeight)
        }
        let content = CGFloat(rows.count) * Self.rowHeight + Self.padding * 2
        list.contentSize = CGSize(width: width, height: content)
        list.isScrollEnabled = content > list.bounds.height + 1
    }

    // MARK: Presentation

    /// A popover on the phone too, not a sheet.
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        onClose?()
        onClose = nil
    }

    /// Closes without a choice (the chat put away), at once or as the system folds a popover.
    func close(animated: Bool) {
        guard presentingViewController != nil else { return }
        dismiss(animated: animated) { [weak self] in
            self?.onClose?()
            self?.onClose = nil
        }
    }

    /// A row picked: the menu folds and then its action runs, as it may present a screen of its own.
    private func choose(_ index: Int) {
        guard !chosen, items.indices.contains(index) else { return }
        chosen = true
        view.isUserInteractionEnabled = false
        let run = items[index].run
        dismiss(animated: true) { [weak self] in
            self?.onClose?()
            self?.onClose = nil
            run()
        }
    }

    // MARK: The finger

    /// The finger over the menu, in the menu's own coordinates (`ended` when it lifts).
    private func track(_ point: CGPoint, ended: Bool) {
        guard !chosen, isViewLoaded, view.window != nil else { return }
        let index = row(at: point)
        if ended {
            if let index { choose(index) } else { highlighted = nil }
        } else {
            highlighted = index
        }
    }

    @objc private func pressed(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: view)
        switch gesture.state {
        case .began:
            scrolling = false
            highlighted = row(at: point)
        case .changed:
            highlighted = scrolling ? nil : row(at: point)
        case .ended:
            if scrolling { highlighted = nil; return }
            track(point, ended: true)
        default:
            highlighted = nil
        }
    }

    private func row(at point: CGPoint) -> Int? {
        guard view.bounds.contains(point) else { return nil }
        let inList = view.convert(point, to: list)
        return rows.firstIndex { $0.frame.contains(inList) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other === list.panGestureRecognizer
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        scrolling = true
        highlighted = nil
    }
}

/// One row of the «+» menu: a round icon in its colour and the title, lit while the finger is on it.
private final class AttachMenuRow: UIView {
    static let iconSide = AttachMenuController.iconSide
    static let iconLeading = AttachMenuController.iconLeading
    static var textLeading: CGFloat { AttachMenuController.textLeading }

    var onActivate: (() -> Void)?
    private let highlight = UIView()
    private let circle = UIView()
    private let icon = UIImageView()
    private let label = UILabel()

    init(item: AttachMenuController.Item) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = item.title
        accessibilityTraits = .button

        highlight.backgroundColor = UIColor.label.withAlphaComponent(0.1)
        highlight.layer.cornerRadius = 20
        highlight.layer.cornerCurve = .continuous
        highlight.alpha = 0
        addSubview(highlight)

        circle.backgroundColor = item.color
        circle.layer.cornerRadius = Self.iconSide / 2
        addSubview(circle)
        icon.image = PairxGlyph.uiImage(item.icon, pointSize: 18, weight: .semibold)?.withRenderingMode(.alwaysTemplate)
        icon.tintColor = .white
        icon.contentMode = .center
        circle.addSubview(icon)

        label.text = item.title
        label.font = AttachMenuController.rowFont(for: traitCollection)
        label.textColor = .label
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        highlight.frame = bounds.insetBy(dx: 8, dy: 2)
        circle.frame = CGRect(x: Self.iconLeading, y: (bounds.height - Self.iconSide) / 2, width: Self.iconSide, height: Self.iconSide)
        icon.frame = circle.bounds
        label.frame = CGRect(x: Self.textLeading, y: 0, width: max(0, bounds.width - Self.textLeading - 16), height: bounds.height)
    }

    func setHighlighted(_ on: Bool) {
        UIView.animate(withDuration: on ? 0.08 : 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.highlight.alpha = on ? 1 : 0
        }
    }

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}
