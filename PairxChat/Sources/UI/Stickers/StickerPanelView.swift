import Lottie
import UIKit

/// The sticker panel in place of the keyboard, as Signal's: every section in one grid over
/// the panel's whole height, large stickers four to a row, and at the bottom a floating Liquid Glass bar of sets —
/// «Недавние», «Избранное», the app's sets, the person's library — with «＋» at its end. The grid
/// scrolls under the glass. A tap sends a sticker; a long press shows it large, sliding the finger shows its
/// neighbours, and letting go keeps it with what can be done with it.
final class StickerPanelView: UIInputView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private enum Kind: Equatable { case favorites, recents, set(String) }
    private struct Section { let kind: Kind; let title: String; let stickers: [StickerRef]; let icon: StickerRef? }
    private var sections: [Section] = []
    private let grid: UICollectionView
    /// The bar: the system's interactive glass with the sets in it, so a touch anywhere on it — a set, «＋», a hold, a
    /// drag along it — reaches the glass, which lights, swells and settles as the system's own bars do.
    private let dock = UIView()
    private let dockGlass: UIVisualEffectView = {
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect()
            glass.isInteractive = true
            return UIVisualEffectView(effect: glass)
        }
        return UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    }()
    private let strip = DockStrip()
    private var tabs: [UIButton] = []
    private let preview = StickerPreview()
    private var current = 0
    private weak var library: StickerLibraryStore?
    var onSend: ((StickerRef) -> Void)?
    var onShowSet: ((StickerRef) -> Void)?
    /// «＋» at the bar's end: a new sticker from a photo.
    var onCreate: (() -> Void)? { didSet { create.isHidden = onCreate == nil; setNeedsLayout(); updatePromo() } }
    private let create = UIButton(type: .system)

    /// The bar's height and its distance from the panel's bottom (or the home indicator).
    private static let dockHeight: CGFloat = 48
    private static let dockGap: CGFloat = 12

    init(library: StickerLibraryStore?) {
        self.library = library
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 6
        layout.sectionInset = UIEdgeInsets(top: 2, left: 12, bottom: 14, right: 12)
        layout.headerReferenceSize = CGSize(width: 0, height: 30)
        grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        // As tall as the system keyboard it stands in for: switching between them moves nothing.
        let height = SystemKeyboardHeight.current
        super.init(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: height), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.showsVerticalScrollIndicator = false
        grid.register(Cell.self, forCellWithReuseIdentifier: Cell.id)
        grid.register(Header.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: Header.id)
        strip.showsHorizontalScrollIndicator = false
        create.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)), for: .normal)
        create.tintColor = .label
        create.accessibilityLabel = Strings.Chat.makeSticker
        create.addAction(UIAction { [weak self] _ in self?.onCreate?() }, for: .touchUpInside)
        create.isHidden = true
        selector.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.16) : UIColor.black.withAlphaComponent(0.08) }
        selector.isUserInteractionEnabled = false
        strip.layer.mask = fade
        // The system's own capsule, never clipped by hand: its edge light and its swell under the finger stay whole.
        // Before iOS 26, a thin material in the same capsule.
        if #available(iOS 26.0, *) { dockGlass.cornerConfiguration = .capsule() } else {
            dockGlass.layer.cornerRadius = Self.dockHeight / 2
            dockGlass.layer.cornerCurve = .continuous
            dockGlass.clipsToBounds = true
        }
        dock.addSubview(dockGlass)
        dockGlass.contentView.addSubview(strip)
        dockGlass.contentView.addSubview(create)
        // A touch held on a set stays the glass's while it is held; a drag still scrolls the sets.
        strip.delaysContentTouches = false
        strip.canCancelContentTouches = true
        buildPromo()
        for v in [promo, grid, dock] as [UIView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        promoHeight = promo.heightAnchor.constraint(equalToConstant: 0)
        promoTop = promo.topAnchor.constraint(equalTo: topAnchor)
        NSLayoutConstraint.activate([
            promoTop, promoHeight,
            promo.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), promo.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            // The grid reaches the panel's bottom: it scrolls on under the glass.
            grid.topAnchor.constraint(equalTo: promo.bottomAnchor), grid.bottomAnchor.constraint(equalTo: bottomAnchor),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor), grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            dock.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), dock.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            dock.heightAnchor.constraint(equalToConstant: Self.dockHeight),
            // Low over the home indicator, as Signal's and the system's bottom bars.
            dock.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: Self.dockGap),
        ])
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.3
        grid.addGestureRecognizer(hold)
        preview.onClose = { [weak self] in self?.grid.isUserInteractionEnabled = true }
        reload()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// «Недавние» change as stickers go, the library as the server answers: the panel reads both each time.
    // MARK: «Свои стикеры»

    /// Until the person has a set of their own: what they can do, and the button that does it.
    private let promo = UIView()
    private var promoHeight: NSLayoutConstraint!
    private var promoTop: NSLayoutConstraint!
    private let promoBird = PairxAnimationView()

    private func buildPromo() {
        promo.backgroundColor = .secondarySystemFill
        promo.layer.cornerRadius = 20
        promo.layer.cornerCurve = .continuous
        promo.clipsToBounds = true
        let title = UILabel()
        title.text = Strings.Sticker.own
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        let note = UILabel()
        note.text = Strings.Sticker.ownNote
        note.font = .systemFont(ofSize: 13)
        note.textColor = .secondaryLabel
        note.numberOfLines = 2
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = .pairxAccentFill
        config.baseForegroundColor = .pairxOnAccentFill
        config.attributedTitle = AttributedString(Strings.Sticker.make, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]))
        config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
        let make = UIButton(configuration: config)
        make.addAction(UIAction { [weak self] _ in self?.onCreate?() }, for: .touchUpInside)
        make.setContentHuggingPriority(.required, for: .horizontal)
        make.setContentCompressionResistancePriority(.required, for: .horizontal)
        let texts = UIStackView(arrangedSubviews: [title, note])
        texts.axis = .vertical
        texts.spacing = 2
        let row = UIStackView(arrangedSubviews: [promoBird, texts, make])
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        promo.addSubview(row)
        NSLayoutConstraint.activate([
            promoBird.widthAnchor.constraint(equalToConstant: 52), promoBird.heightAnchor.constraint(equalToConstant: 52),
            row.leadingAnchor.constraint(equalTo: promo.leadingAnchor, constant: 10), row.trailingAnchor.constraint(equalTo: promo.trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: promo.centerYAnchor),
        ])
    }

    private func updatePromo() {
        let show = onCreate != nil && !(library?.library.sets.contains { $0.mine } ?? false)
        promo.isHidden = !show
        promoHeight.constant = show ? 76 : 0
        promoTop.constant = show ? 12 : 0
        if show { promoBird.show(.hello, dark: traitCollection.userInterfaceStyle == .dark) }
    }

    func reload() {
        let recent = StickerRecents.list()
        let lib = library?.library ?? .empty
        let favorites = lib.favorites.map(\.ref)
        sections = (favorites.isEmpty ? [] : [Section(kind: .favorites, title: Strings.Sticker.favorites, stickers: favorites, icon: nil)])
            + (recent.isEmpty ? [] : [Section(kind: .recents, title: Strings.Reactions.recent, stickers: recent, icon: nil)])
            + StickerCarriedPlace.merge(
                carried: StickerCatalog.sets.map { Section(kind: .set($0.set), title: $0.title, stickers: $0.refs, icon: $0.refs.first) },
                made: lib.sets.filter { !$0.stickers.isEmpty }.map { set in
                    Section(kind: .set(set.set), title: set.title, stickers: set.refs, icon: set.refs.first { $0.file == set.coverFile } ?? set.refs.first)
                })
        grid.reloadData()
        rebuildStrip()
        updatePromo()
    }

    // MARK: The bar

    /// One size for every set in the bar: round tiles centred on one line, the chosen one on a soft circle.
    private static let tile: CGFloat = 38
    private static let gap: CGFloat = 4
    private static let edge: CGFloat = 5
    private let selector = UIView()
    private let fade = CAGradientLayer()

    private static func symbol(_ name: String) -> UIImage? {
        // As large as «＋» at the bar's end: a star and a clock fill less of their box than a plus, so they are drawn bigger.
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .medium))
    }

    /// A set's tile in the bar. A carried set's cover is an animation drawn small in a corner of a wide canvas (room for
    /// its motion), so its still frame is enlarged and centred until the drawing fills the box a picture of a made set
    /// fills; otherwise the bird looks smaller than its neighbours.
    private static func iconFrame(_ icon: StickerRef?) -> CGRect {
        let side = tile - 8
        let plain = CGRect(x: 4, y: 4, width: side, height: side)
        guard let icon, StickerCatalog.isCarriedSet(icon.set), let ink = StickerInk.box(icon), ink.width > 0, ink.height > 0 else { return plain }
        // A little inside the box: a drawing that reaches its edges touches the round selector at the diagonals.
        let size = min((side - 6) / max(ink.width, ink.height), tile * 3)
        return CGRect(x: tile / 2 - ink.midX * size, y: tile / 2 - ink.midY * size, width: size, height: size)
    }

    private func rebuildStrip() {
        tabs.forEach { $0.removeFromSuperview() }
        let y = (Self.dockHeight - Self.tile) / 2
        let x = Self.edge
        if selector.superview == nil { strip.insertSubview(selector, at: 0) }
        selector.layer.cornerRadius = Self.tile / 2
        tabs = sections.enumerated().map { index, section in
            let button = UIButton(type: .custom)
            switch section.kind {
            case .favorites, .recents:
                button.setImage(Self.symbol(section.kind == .favorites ? "star" : "clock"), for: .normal)
            case .set:
                let icon = StickerView()
                icon.isUserInteractionEnabled = false
                icon.active = false
                icon.show(section.icon)
                icon.frame = Self.iconFrame(section.icon)
                button.addSubview(icon)
            }
            button.accessibilityLabel = section.title
            button.frame = CGRect(x: x + CGFloat(index) * (Self.tile + Self.gap), y: y, width: Self.tile, height: Self.tile)
            button.addAction(UIAction { [weak self] _ in self?.scroll(to: index) }, for: .touchUpInside)
            strip.addSubview(button)
            return button
        }
        strip.contentSize = CGSize(width: (tabs.last?.frame.maxX ?? x) + Self.edge, height: Self.dockHeight)
        current = min(current, max(0, sections.count - 1))
        highlight(animated: false)
        setNeedsLayout()
    }

    /// The soft circle under the section on screen slides to the next one.
    private func highlight(animated: Bool = true) {
        for (index, tab) in tabs.enumerated() {
            tab.tintColor = index == current ? .label : .secondaryLabel
            tab.accessibilityTraits = index == current ? [.button, .selected] : .button
        }
        guard let tab = tabs[safe: current] else { selector.isHidden = true; return }
        selector.isHidden = false
        let move = { self.selector.frame = tab.frame }
        if animated, selector.frame != .zero {
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0, animations: move)
        } else { move() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bar = dock.bounds
        dockGlass.frame = bar
        let plus: CGFloat = create.isHidden ? 0 : Self.tile + 6
        create.frame = CGRect(x: bar.width - plus, y: (Self.dockHeight - Self.tile) / 2, width: Self.tile, height: Self.tile)
        // The sets stay inside the capsule's straight part: its rounded ends belong to the glass.
        strip.frame = CGRect(x: 4, y: 0, width: max(0, bar.width - plus - 8), height: Self.dockHeight)
        // Sets that do not fit fade out at the bar's ends instead of being cut by its curve.
        fade.frame = strip.bounds
        let width = max(strip.bounds.width, 1)
        fade.startPoint = CGPoint(x: 0, y: 0.5); fade.endPoint = CGPoint(x: 1, y: 0.5)
        let overflow = strip.contentSize.width > width + 1
        fade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, (overflow ? UIColor.clear : UIColor.black).cgColor]
        fade.locations = [0, NSNumber(value: Double((width - 22) / width)), 1]
        // The last row scrolls clear of the glass.
        let inset = bounds.height - dock.frame.minY + 6
        if abs(grid.contentInset.bottom - inset) > 0.5, dock.frame.minY > 0 {
            grid.contentInset.bottom = inset
            grid.verticalScrollIndicatorInsets.bottom = inset
        }
    }

    private func scroll(to index: Int) {
        guard sections.indices.contains(index), let attributes = grid.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: index)) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        current = index; highlight()
        let top = min(attributes.frame.minY, max(0, grid.contentSize.height - grid.bounds.height + grid.adjustedContentInset.bottom))
        grid.setContentOffset(CGPoint(x: 0, y: top - grid.adjustedContentInset.top), animated: true)
    }

    /// The tab of the section at the grid's top follows the scroll.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === grid, grid.isTracking || grid.isDecelerating else { return }
        let y = grid.contentOffset.y + grid.adjustedContentInset.top + 40
        var found = 0
        for index in sections.indices {
            if let header = grid.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: index)), header.frame.minY <= y { found = index }
        }
        guard found != current else { return }
        current = found; highlight()
        if let tab = tabs[safe: found] { strip.scrollRectToVisible(tab.frame.insetBy(dx: -30, dy: 0), animated: true) }
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { sections.count }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].stickers.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Cell.id, for: indexPath) as! Cell
        let sticker = sections[indexPath.section].stickers[indexPath.item]
        cell.sticker.show(sticker)
        cell.accessibilityLabel = Strings.Sticker.named(sticker.emoji)
        cell.accessibilityHint = Strings.Sticker.sends
        // What a long press offers, for VoiceOver, where holding is not a gesture.
        let recent = sections[indexPath.section].kind == .recents
        cell.accessibilityCustomActions = actions(for: sticker, recent: recent).dropFirst().map { action in
            UIAccessibilityCustomAction(name: action.title) { _ in action.run(); return true }
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: Header.id, for: indexPath) as! Header
        header.label.text = sections[indexPath.section].title
        return header
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        // Four large stickers to a row on a phone, as Signal's; more on a wide screen.
        let columns: CGFloat = collectionView.bounds.width > 500 ? 7 : 4
        let side = floor((collectionView.bounds.width - 24) / columns)
        return CGSize(width: side, height: side)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onSend?(sections[indexPath.section].stickers[indexPath.item])
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: grid)
        switch gesture.state {
        case .began, .changed:
            guard let path = grid.indexPathForItem(at: point), let window else { return }
            let sticker = sections[path.section].stickers[path.item]
            if preview.superview == nil {
                preview.frame = window.bounds
                window.addSubview(preview)
                preview.appear()
            }
            if preview.sticker != sticker { UISelectionFeedbackGenerator().selectionChanged(); preview.show(sticker, recent: sections[path.section].kind == .recents) }
        case .ended:
            // Let go: the sticker stays large with what can be done with it.
            guard let sticker = preview.sticker else { preview.disappear(); return }
            grid.isUserInteractionEnabled = false
            preview.settle(actions(for: sticker, recent: preview.fromRecents))
        default:
            preview.disappear()
        }
    }

    private func actions(for sticker: StickerRef, recent: Bool) -> [StickerPreview.Action] {
        var list: [StickerPreview.Action] = [.init(title: Strings.Chat.send, icon: "paperplane") { [weak self] in self?.onSend?(sticker) }]
        if StickerCatalog.isMade(sticker), let library {
            let favorite = library.isFavorite(sticker)
            list.append(.init(title: favorite ? Strings.Sticker.unfavorite : Strings.Sticker.favorite, icon: favorite ? "star.slash" : "star") {
                Task { try? await library.favorite(sticker, !favorite) }
            })
        }
        list.append(.init(title: Strings.Sticker.showSet, icon: "square.grid.2x2") { [weak self] in self?.onShowSet?(sticker) })
        if recent {
            list.append(.init(title: Strings.Sticker.removeRecent, icon: "clock.badge.xmark", destructive: true) { [weak self] in
                StickerRecents.remove(sticker); self?.reload()
            })
        }
        return list
    }

    private final class Cell: UICollectionViewCell {
        static let id = "StickerPanelCell"
        let sticker = StickerView()
        override init(frame: CGRect) {
            super.init(frame: frame)
            contentView.addSubview(sticker)
            isAccessibilityElement = true
            accessibilityTraits = .button
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() { super.layoutSubviews(); sticker.frame = contentView.bounds.insetBy(dx: 6, dy: 6) }
        override var isHighlighted: Bool { didSet { UIView.animate(withDuration: 0.12) { self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.88, y: 0.88) : .identity } } }
    }

    private final class Header: UICollectionReusableView {
        static let id = "StickerPanelHeader"
        let label = UILabel()
        override init(frame: CGRect) {
            super.init(frame: frame)
            label.font = .systemFont(ofSize: 14, weight: .semibold)
            label.textColor = .secondaryLabel
            addSubview(label)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() { super.layoutSubviews(); label.frame = bounds.insetBy(dx: 18, dy: 0) }
    }
}

/// The sets' row: a drag that starts on a set scrolls the row instead of being kept by the set's button.
private final class DockStrip: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// A sticker shown large over a dimmed screen while a finger holds it in the panel; let go, it stays with its actions
/// until a tap anywhere.
final class StickerPreview: UIView {
    struct Action {
        let title: String
        let icon: String
        var destructive = false
        let run: () -> Void
    }
    private let dim = UIVisualEffectView(effect: nil)
    private let view = StickerView()
    private let emoji = UILabel()
    private let menu = UIStackView()
    private let menuBackground = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private(set) var sticker: StickerRef?
    private(set) var fromRecents = false
    var onClose: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        addSubview(dim)
        addSubview(view)
        emoji.font = .systemFont(ofSize: 34)
        emoji.textAlignment = .center
        addSubview(emoji)
        menuBackground.layer.cornerRadius = 14; menuBackground.layer.cornerCurve = .continuous; menuBackground.clipsToBounds = true
        menuBackground.alpha = 0
        menu.axis = .vertical
        menuBackground.contentView.addSubview(menu)
        addSubview(menuBackground)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tappedOutside(_:))))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ sticker: StickerRef, recent: Bool = false) {
        self.sticker = sticker
        fromRecents = recent
        view.show(sticker)
        emoji.text = sticker.emoji
    }

    func appear() {
        view.transform = CGAffineTransform(scaleX: 0.6, y: 0.6); view.alpha = 0; emoji.alpha = 0
        UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
            self.dim.effect = UIBlurEffect(style: .systemThinMaterial)
            self.view.transform = .identity; self.view.alpha = 1; self.emoji.alpha = 1
        }
    }

    /// The finger is off: the actions appear under the sticker, and the preview takes taps.
    func settle(_ actions: [Action]) {
        menu.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, action) in actions.enumerated() {
            if index > 0 {
                let line = UIView(); line.backgroundColor = .separator
                line.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true
                menu.addArrangedSubview(line)
            }
            var config = UIButton.Configuration.plain()
            config.title = action.title
            config.image = UIImage(systemName: action.icon)
            config.imagePlacement = .trailing
            config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
            config.baseForegroundColor = action.destructive ? .systemRed : .label
            let button = UIButton(configuration: config)
            button.contentHorizontalAlignment = .fill
            button.addAction(UIAction { [weak self] _ in self?.disappear(); action.run() }, for: .touchUpInside)
            menu.addArrangedSubview(button)
        }
        isUserInteractionEnabled = true
        setNeedsLayout(); layoutIfNeeded()
        menuBackground.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        UIView.animate(withDuration: 0.2, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
            self.menuBackground.alpha = 1; self.menuBackground.transform = .identity
        }
    }

    @objc private func tappedOutside(_ gesture: UITapGestureRecognizer) {
        if !menuBackground.frame.contains(gesture.location(in: self)) { disappear() }
    }

    func disappear() {
        guard superview != nil else { return }
        sticker = nil
        isUserInteractionEnabled = false
        onClose?()
        UIView.animate(withDuration: 0.18, animations: {
            self.dim.effect = nil; self.view.alpha = 0; self.emoji.alpha = 0; self.menuBackground.alpha = 0
            self.view.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        }, completion: { _ in self.removeFromSuperview(); self.view.show(nil) })
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dim.frame = bounds
        let side = min(260, bounds.width - 80)
        view.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        view.center = CGPoint(x: bounds.midX, y: bounds.midY - 80)
        emoji.frame = CGRect(x: 0, y: view.center.y - side / 2 - 56, width: bounds.width, height: 44)
        let width: CGFloat = 250
        let height = menu.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        menuBackground.frame = CGRect(x: bounds.midX - width / 2, y: view.frame.maxY + 16, width: width, height: height)
        menu.frame = menuBackground.bounds
    }
}

/// Where a carried sticker's still frame is drawn, as a share of its square box (the frame `StickerView` shows while
/// inactive: the first, or the middle one with Reduce Motion). Measured once per sticker, off screen.
@MainActor enum StickerInk {
    private static var boxes: [String: CGRect?] = [:]

    static func box(_ sticker: StickerRef) -> CGRect? {
        let key = sticker.set + "/" + sticker.name
        if let known = boxes[key] { return known }
        let found = measure(sticker)
        boxes[key] = found
        return found
    }

    private static func measure(_ sticker: StickerRef) -> CGRect? {
        guard let url = StickerCatalog.animation(sticker),
              let animation = LottieAnimation.filepath(url.path, animationCache: DefaultAnimationCache.sharedCache) else { return nil }
        let side = 96
        let view = LottieAnimationView(animation: animation, configuration: LottieConfiguration(renderingEngine: .mainThread))
        view.frame = CGRect(x: 0, y: 0, width: side, height: side)
        view.contentMode = .scaleAspectFit
        view.currentFrame = UIAccessibility.isReduceMotionEnabled ? animation.endFrame / 2 : animation.startFrame
        view.forceDisplayUpdate()
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { view.layer.render(in: $0.cgContext) }
        // Alpha alone, one byte a point.
        guard let cg = image.cgImage else { return nil }
        var alpha = [UInt8](repeating: 0, count: side * side)
        let drawn = alpha.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var minX = side, minY = side, maxX = -1, maxY = -1
        for y in 0..<side { for x in 0..<side where alpha[y * side + x] > 24 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= minX, maxY >= minY else { return nil }
        let unit = CGFloat(side)
        // The bitmap's rows run top down, as the view's do.
        return CGRect(x: CGFloat(minX) / unit, y: CGFloat(minY) / unit, width: CGFloat(maxX - minX + 1) / unit, height: CGFloat(maxY - minY + 1) / unit)
    }
}
