import AVFoundation
import UIKit

/// The inline mode's results just above the composer (7.1 and 14): a line naming the bot
/// with what it is doing, videos, photos and gifs as tiles in a row, articles and files as rows. A result of a protected
/// chat that is being prepared shows its share and a cross that cancels it. With only «@» in the field it lists the inline
/// bots used last. Drawn on the same glass as the members suggested for «@» (MentionSuggestionsView).
final class BotInlinePanel: UIView {
    /// Header and rows grow with the reader's text size.
    static var headerHeight: CGFloat { max(40, ceil(UIFont.preferredFont(forTextStyle: .subheadline).lineHeight) + 20) }
    static let tileHeight: CGFloat = 112
    static var rowHeight: CGFloat {
        max(56, ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight + UIFont.preferredFont(forTextStyle: .footnote).lineHeight) + 16)
    }
    static var buttonHeight: CGFloat {
        max(44, ceil(UIFont.preferredFont(forTextStyle: .subheadline).lineHeight) + 20)
    }
    /// Visible rows cap before scrolling inside `rowsScroll` so the chat behind stays readable.
    static var maxRowsScrollHeight: CGFloat { rowHeight * 4.5 }

    var onPick: ((BotInlineItem) -> Void)?
    var onPreview: ((BotInlineItem) -> Void)?
    var onButton: ((BotInlineButton) -> Void)?
    var onCancel: ((String) -> Void)?
    var onRetry: (() -> Void)?
    var onMore: (() -> Void)?
    var onRecent: ((String) -> Void)?
    /// «Найти бота» under the recent bots: the search of people by username.
    var onFind: (() -> Void)?

    private(set) var state: ChatViewState.BotInlineView?
    private(set) var recent: [ChatViewState.RecentBot] = []
    private let background: UIVisualEffectView
    private let header = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retry = UIButton(configuration: .plain())
    private let actionButton = UIButton(configuration: .plain())
    private let actionDivider = UIView()
    private let tiles = UIScrollView()
    private let tileStack = UIStackView()
    private let rowsScroll = UIScrollView()
    private let rows = UIStackView()
    private var tileViews: [String: BotInlineTile] = [:]
    private var rowViews: [String: BotInlineRow] = [:]
    private var shownItems: [BotInlineItem] = []
    private var shownButton: BotInlineButton?
    /// The results' count when the next page was last asked for without a scroll: asked once per page, so a page that
    /// fails or brings nothing is not asked for again and again.
    private var askedMoreAt: Int?

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) { background = UIVisualEffectView(effect: UIGlassEffect()) }
        else { background = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial)) }
        super.init(frame: frame)
        background.layer.cornerRadius = 22
        background.layer.cornerCurve = .continuous
        background.clipsToBounds = true
        addSubview(background)
        header.font = .preferredFont(forTextStyle: .subheadline)
        header.adjustsFontForContentSizeCategory = true
        // A server's error is said whole: up to three lines, the panel grows with them.
        header.numberOfLines = 3
        header.textColor = .secondaryLabel
        header.accessibilityTraits = .header
        var config = UIButton.Configuration.plain()
        config.title = Strings.Common.retry
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        retry.configuration = config
        retry.isHidden = true
        retry.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)
        spinner.hidesWhenStopped = true
        actionButton.isHidden = true
        actionButton.addAction(UIAction { [weak self] _ in
            guard let self, let button = self.state?.button else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.onButton?(button)
        }, for: .touchUpInside)
        actionDivider.backgroundColor = .separator
        actionDivider.isHidden = true
        tiles.showsHorizontalScrollIndicator = false
        tiles.alwaysBounceHorizontal = true
        tiles.delegate = self
        tileStack.axis = .horizontal
        tileStack.spacing = 6
        tiles.addSubview(tileStack)
        rowsScroll.showsVerticalScrollIndicator = true
        rowsScroll.alwaysBounceVertical = false
        rowsScroll.delegate = self
        rows.axis = .vertical
        rowsScroll.addSubview(rows)
        for v: UIView in [header, spinner, retry, actionButton, actionDivider, tiles, rowsScroll] { background.contentView.addSubview(v) }
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var tileItems: [BotInlineItem] { state?.items.filter(\.isTile) ?? [] }
    private var rowItems: [BotInlineItem] { state?.items.filter { !$0.isTile } ?? [] }
    private var showsActionButton: Bool { recent.isEmpty && state?.button != nil }
    /// Room between the button's line and the pictures under it: they stood right on the line.
    private var tilesGap: CGFloat { showsActionButton && !tileItems.isEmpty ? 10 : 0 }

    var preferredHeight: CGFloat {
        if !recent.isEmpty {
            let total = CGFloat(recent.count + 1) * Self.rowHeight
            return headerHeight + min(total, Self.maxRowsScrollHeight) + 6
        }
        guard state != nil else { return 0 }
        let buttonH = showsActionButton ? Self.buttonHeight + 1 : 0
        let tilesH = tileItems.isEmpty ? 0 : Self.tileHeight + 8
        let rowsH = min(CGFloat(rowItems.count) * Self.rowHeight, Self.maxRowsScrollHeight)
        return headerHeight + buttonH + tilesGap + tilesH + rowsH + 6
    }

    /// The header's height for its words now: one line usually, more for a long error.
    private var headerHeight: CGFloat {
        let width = (bounds.width > 0 ? bounds.width : (window?.bounds.width ?? UIScreen.main.bounds.width) - 24) - 32
            - (retry.isHidden ? 0 : retry.intrinsicContentSize.width) - (spinner.isAnimating ? 28 : 0)
        guard width > 0 else { return Self.headerHeight }
        let text = header.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return max(Self.headerHeight, ceil(text) + 20)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        let inset: CGFloat = 16
        let retryWidth = retry.isHidden ? 0 : retry.intrinsicContentSize.width
        let headerHeight = headerHeight
        header.frame = CGRect(x: inset, y: 0, width: bounds.width - inset * 2 - retryWidth - (spinner.isAnimating ? 28 : 0), height: headerHeight)
        spinner.center = CGPoint(x: bounds.width - inset - 10, y: Self.headerHeight / 2)
        retry.frame = CGRect(x: bounds.width - inset - retryWidth + 8, y: 0, width: retryWidth, height: Self.headerHeight)
        var y = headerHeight
        if showsActionButton {
            actionButton.frame = CGRect(x: 8, y: y, width: bounds.width - 16, height: Self.buttonHeight)
            y += Self.buttonHeight
            actionDivider.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 1 / UIScreen.main.scale)
            y += 1
        } else {
            actionButton.frame = .zero
            actionDivider.frame = .zero
        }
        if !tileItems.isEmpty && recent.isEmpty {
            y += tilesGap
            tiles.frame = CGRect(x: 0, y: y, width: bounds.width, height: Self.tileHeight)
            let size = tileStack.systemLayoutSizeFitting(CGSize(width: UIView.layoutFittingCompressedSize.width, height: Self.tileHeight))
            tileStack.frame = CGRect(x: 10, y: 0, width: size.width, height: Self.tileHeight)
            tiles.contentSize = CGSize(width: size.width + 20, height: Self.tileHeight)
            y += Self.tileHeight + 8
        } else {
            tiles.frame = .zero
        }
        let rowsVisibleHeight = max(0, bounds.height - y - 6)
        rowsScroll.frame = CGRect(x: 0, y: y, width: bounds.width, height: rowsVisibleHeight)
        let rowCount = recent.isEmpty ? rowItems.count : (recent.count + 1)
        let rowsContentHeight = CGFloat(rowCount) * Self.rowHeight
        rows.frame = CGRect(x: 0, y: 0, width: bounds.width, height: rowsContentHeight)
        rowsScroll.contentSize = CGSize(width: bounds.width, height: rowsContentHeight)
        askMoreIfShort()
    }

    /// A page that fits without scrolling would never ask for the next one: it is asked for at once.
    private func askMoreIfShort() {
        guard recent.isEmpty, let state, state.more, !state.loadingMore, state.phase == .results, bounds.height > 0,
              askedMoreAt != state.items.count else { return }
        let tilesShort = !tileItems.isEmpty && tiles.contentSize.width <= tiles.bounds.width + 1
        let rowsShort = !rowItems.isEmpty && rowsScroll.contentSize.height <= rowsScroll.bounds.height + 1
        if (tileItems.isEmpty || tilesShort) && (rowItems.isEmpty || rowsShort) {
            askedMoreAt = state.items.count
            // Not from inside the layout: the answer changes the panel.
            DispatchQueue.main.async { [weak self] in self?.onMore?() }
        }
    }

    /// The panel for the composer's state: results, the recent bots, or nothing.
    func update(_ state: ChatViewState.BotInlineView?, recent: [ChatViewState.RecentBot]) {
        let recent = state == nil ? recent : []
        guard state != self.state || recent != self.recent else { return }
        // Whole results, not their ids: many bots number them 1, 2, 3 in every answer, and the last query's picture would
        // stand where the new one's result is sent from.
        let items = state?.items ?? []
        let rebuild = items != shownItems || recent != self.recent
        // The next page of the same answer comes after what is shown, which stays where the reader scrolled it.
        let added = recent.isEmpty && self.recent.isEmpty && !shownItems.isEmpty && state?.queryID == self.state?.queryID
            && items.starts(with: shownItems)
        let buttonChanged = state?.button != shownButton || recent != self.recent
        // Another query (or none) is asked for anew.
        if state?.queryID != self.state?.queryID || state?.bot != self.state?.bot { askedMoreAt = nil }
        self.state = state
        self.recent = recent
        if rebuild { shownItems = items; if added { addItems() } else { build() } }
        if buttonChanged { shownButton = state?.button; refreshActionButton() }
        refreshStatus()
        for (id, tile) in tileViews { tile.take = state?.takes[id] }
        for (id, row) in rowViews { row.take = state?.takes[id] }
        let show = state != nil || !recent.isEmpty
        if show && isHidden { alpha = 0; isHidden = false }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = show ? 1 : 0
        } completion: { _ in if self.state == nil && self.recent.isEmpty { self.isHidden = true } }
        setNeedsLayout()
    }

    private func refreshActionButton() {
        guard showsActionButton, let button = state?.button else {
            actionButton.isHidden = true
            actionDivider.isHidden = true
            return
        }
        var config = UIButton.Configuration.plain()
        config.title = button.text
        config.baseForegroundColor = .pairxAccent
        let symbol = button.web_app != nil ? "arrow.up.forward.app" : "arrow.right.circle"
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        config.imagePlacement = .leading
        config.imagePadding = 6
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var out = attributes
            out.font = UIFont.preferredFont(forTextStyle: .subheadline).bold
            return out
        }
        actionButton.configuration = config
        actionButton.accessibilityLabel = button.text
        actionButton.accessibilityTraits = .button
        actionButton.isHidden = false
        actionDivider.isHidden = false
    }

    private func refreshStatus() {
        retry.isHidden = true
        spinner.stopAnimating()
        if !recent.isEmpty {
            header.text = Strings.Bots.inlineRecent
            accessibilityLabel = Strings.Bots.inlineRecent
            return
        }
        guard let state else { return }
        accessibilityLabel = Strings.Bots.inlineResults(state.bot)
        let name = NSMutableAttributedString(string: "@" + state.bot, attributes: [.font: UIFont.preferredFont(forTextStyle: .subheadline).bold, .foregroundColor: UIColor.label])
        var note: String?
        switch state.phase {
        case .loading: spinner.startAnimating(); note = state.placeholder
        case .results: note = state.placeholder
        // Nothing typed after the name yet: what the bot asks for, not «Ничего не найдено».
        case .empty: note = state.placeholder ?? Strings.Bots.inlineEmpty
        case .failed(let reason, let message, let again):
            note = reason == "timeout" ? Strings.Bots.inlineNoAnswer : message
            retry.isHidden = !again
        case .idle, .notInline, .consent: break
        }
        if state.loadingMore { spinner.startAnimating() }
        if let note { name.append(NSAttributedString(string: "  " + note, attributes: [.font: UIFont.preferredFont(forTextStyle: .subheadline), .foregroundColor: UIColor.secondaryLabel])) }
        header.attributedText = name
    }

    private func build() {
        tileStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        tileViews.removeAll()
        rowViews.removeAll()
        if !recent.isEmpty {
            for bot in recent {
                rows.addArrangedSubview(row(title: bot.name, subtitle: "@" + bot.username, avatar: (bot.name, bot.user)) { [weak self] in self?.onRecent?(bot.username) })
            }
            rows.addArrangedSubview(row(title: Strings.Bots.inlineFind, subtitle: nil, avatar: nil, symbol: "magnifyingglass") { [weak self] in self?.onFind?() })
            return
        }
        addItems()
        tiles.contentOffset = .zero
        rowsScroll.contentOffset = .zero
    }

    /// The results not drawn yet, after those that are.
    private func addItems() {
        for item in tileItems where tileViews[item.id] == nil {
            let tile = BotInlineTile(item: item)
            tile.onTap = { [weak self] in self?.onPick?(item) }
            tile.onPreview = item.previewable ? { [weak self] in self?.onPreview?(item) } : nil
            tile.onCancel = { [weak self] key in self?.onCancel?(key) }
            tileStack.addArrangedSubview(tile)
            tileViews[item.id] = tile
        }
        for item in rowItems where rowViews[item.id] == nil {
            let row = row(title: item.title ?? item.text ?? item.id, subtitle: item.description, avatar: nil) { [weak self] in self?.onPick?(item) }
            row.onCancel = { [weak self] key in self?.onCancel?(key) }
            rows.addArrangedSubview(row)
            rowViews[item.id] = row
        }
    }

    private func row(title: String, subtitle: String?, avatar: (name: String, user: String?)?, symbol: String = "text.alignleft", action: @escaping () -> Void) -> BotInlineRow {
        let mark: UIView
        if let avatar {
            let picture = UIAvatarView()
            picture.avatarSize = 34
            // The colour the bot has in the chat list (its chat id).
            picture.configure(url: nil, name: avatar.name, colorSeed: UIAvatarView.colorSeed(id: avatar.user, name: avatar.name))
            picture.heightAnchor.constraint(equalToConstant: 34).isActive = true
            mark = picture
        } else {
            let image = UIImageView(image: UIImage(systemName: symbol))
            image.tintColor = .secondaryLabel
            image.contentMode = .center
            mark = image
        }
        mark.widthAnchor.constraint(equalToConstant: 34).isActive = true
        return BotInlineRow(title: title, subtitle: subtitle, mark: mark, action: action)
    }
}

/// One article or file of the results, or a recent bot. While a protected chat's result is prepared the row says how far
/// it is and has a cross that cancels it, as a tile does.
final class BotInlineRow: UIControl {
    var onCancel: ((String) -> Void)?
    var take: ChatViewState.BotInlineView.Take? { didSet { if take != oldValue { showTake() } } }
    private let title: String
    private let subtitle: String?
    private let subtitleLabel = UILabel()
    private let cancel = UIButton(configuration: .plain())

    init(title: String, subtitle: String?, mark: UIView, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: BotInlinePanel.rowHeight).isActive = true
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.textColor = .secondaryLabel
        let texts = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        texts.axis = .vertical
        texts.spacing = 1
        texts.isUserInteractionEnabled = false
        mark.isUserInteractionEnabled = false
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        config.baseForegroundColor = .secondaryLabel
        cancel.configuration = config
        cancel.addAction(UIAction { [weak self] _ in
            guard let self, let key = self.take?.key else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.onCancel?(key)
        }, for: .touchUpInside)
        for view in [mark, texts, cancel] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), mark.centerYAnchor.constraint(equalTo: centerYAnchor),
            texts.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 10), texts.centerYAnchor.constraint(equalTo: centerYAnchor),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: cancel.leadingAnchor),
            cancel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), cancel.centerYAnchor.constraint(equalTo: centerYAnchor),
            cancel.widthAnchor.constraint(equalToConstant: 44), cancel.heightAnchor.constraint(equalToConstant: 44),
        ])
        isAccessibilityElement = true
        accessibilityLabel = [title, subtitle].compactMap { $0 }.joined(separator: ", ")
        accessibilityTraits = .button
        addAction(UIAction { [weak self] _ in if self?.take == nil { action() } }, for: .touchUpInside)
        showTake()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted && take == nil ? 0.6 : 1 } }

    private func showTake() {
        let preparing = take.map { Strings.Bots.inlinePreparing(Int($0.share * 100)) }
        subtitleLabel.text = preparing ?? subtitle
        subtitleLabel.isHidden = subtitleLabel.text == nil
        cancel.isHidden = take == nil
        accessibilityValue = preparing
        accessibilityCustomActions = take == nil ? nil : [UIAccessibilityCustomAction(name: Strings.Bots.inlineCancel) { [weak self] _ in
            guard let self, let key = self.take?.key else { return false }
            self.onCancel?(key); return true
        }]
    }
}

extension BotInlinePanel: UIScrollViewDelegate {
    /// Near the end of the tiles row or the bottom of the rows list, ask the bot for more (`next_offset`).
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let state, state.more, !state.loadingMore else { return }
        if scrollView === tiles {
            guard scrollView.contentSize.width > 0,
                  scrollView.contentOffset.x + scrollView.bounds.width > scrollView.contentSize.width - 160 else { return }
            onMore?()
        } else if scrollView === rowsScroll {
            guard scrollView.contentSize.height > 0,
                  scrollView.contentOffset.y + scrollView.bounds.height > scrollView.contentSize.height - 120 else { return }
            onMore?()
        }
    }
}

/// One video, photo or gif of the results: its picture as Zeyt's server gave it, a video's length, and while a
/// protected chat's result is prepared, its share and a cross.
final class BotInlineTile: UIControl {
    var onTap: (() -> Void)?
    var onPreview: (() -> Void)? { didSet { updateAccessibilityActions() } }
    var onCancel: ((String) -> Void)?
    var take: ChatViewState.BotInlineView.Take? { didSet { if take != oldValue { showTake() } } }

    private let item: BotInlineItem
    private let picture = UIImageView()
    private let length = UILabel()
    private let shade = UIView()
    private let ring = CAShapeLayer()
    private let track = CAShapeLayer()
    private let percent = UILabel()
    private let cancel = UIButton(configuration: .plain())
    private var longPressTriggered = false

    init(item: BotInlineItem) {
        self.item = item
        super.init(frame: .zero)
        let ratio = item.width.flatMap { w in item.height.map { h in h > 0 ? CGFloat(w) / CGFloat(h) : 1 } } ?? 1
        let width = min(max(BotInlinePanel.tileHeight * ratio, 76), 180)
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: BotInlinePanel.tileHeight).isActive = true
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        clipsToBounds = true
        backgroundColor = .pairxSurface
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        addSubview(picture)
        if item.kind == "video", let seconds = item.duration, seconds > 0 {
            length.text = String(format: "%d:%02d", seconds / 60, seconds % 60)
            length.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            length.textColor = .white
            length.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            length.textAlignment = .center
            length.layer.cornerRadius = 8
            length.clipsToBounds = true
            addSubview(length)
        }
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        shade.isHidden = true
        shade.isUserInteractionEnabled = false
        addSubview(shade)
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor.white.cgColor
        ring.lineWidth = 3
        ring.lineCap = .round
        ring.strokeEnd = 0
        track.fillColor = UIColor.clear.cgColor
        track.strokeColor = UIColor.white.withAlphaComponent(0.3).cgColor
        track.lineWidth = 3
        shade.layer.addSublayer(track)
        shade.layer.addSublayer(ring)
        // The share where the length was, the ring with its ✕ in the middle: as a download that can be stopped.
        percent.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        percent.textColor = .white
        percent.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        percent.textAlignment = .center
        percent.layer.cornerRadius = 8
        percent.clipsToBounds = true
        shade.addSubview(percent)
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        config.baseForegroundColor = .white
        cancel.configuration = config
        cancel.accessibilityLabel = Strings.Bots.inlineCancel
        cancel.isHidden = true
        cancel.addAction(UIAction { [weak self] _ in
            guard let self, let key = self.take?.key else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.onCancel?(key)
        }, for: .touchUpInside)
        addSubview(cancel)
        addAction(UIAction { [weak self] _ in
            guard let self, self.take == nil else { return }
            if self.longPressTriggered { self.longPressTriggered = false; return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.onTap?()
        }, for: .touchUpInside)
        if item.previewable {
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            hold.minimumPressDuration = 0.35
            addGestureRecognizer(hold)
            accessibilityHint = Strings.Bots.inlineHoldHint
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = [item.title, length.text].compactMap { $0 }.joined(separator: ", ")
        updateAccessibilityActions()
        BotInlineThumbnails.shared.load(item) { [weak self] image in self?.picture.image = image }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, take == nil else { return }
        longPressTriggered = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onPreview?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = bounds
        shade.frame = bounds
        let size = length.intrinsicContentSize
        length.frame = CGRect(x: 6, y: bounds.height - 22, width: size.width + 12, height: 16)
        let side: CGFloat = 44
        let circle = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        ring.path = UIBezierPath(arcCenter: CGPoint(x: circle.midX, y: circle.midY), radius: side / 2, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        track.path = ring.path
        let share = percent.intrinsicContentSize
        percent.frame = CGRect(x: 6, y: bounds.height - 22, width: share.width + 12, height: 16)
        cancel.frame = circle
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted && take == nil ? 0.7 : 1 } }

    private func showTake() {
        let busy = take != nil
        shade.isHidden = !busy
        cancel.isHidden = !busy
        length.isHidden = busy
        let share = take?.share ?? 0
        ring.strokeEnd = share
        percent.text = "\(Int(share * 100))%"
        setNeedsLayout()
        accessibilityValue = busy ? Strings.Bots.inlinePreparing(Int(share * 100)) : nil
        updateAccessibilityActions()
    }

    private func updateAccessibilityActions() {
        var actions: [UIAccessibilityCustomAction] = []
        if take != nil {
            actions.append(UIAccessibilityCustomAction(name: Strings.Bots.inlineCancel) { [weak self] _ in
                guard let key = self?.take?.key else { return false }
                self?.onCancel?(key); return true
            })
        } else if item.previewable, onPreview != nil {
            actions.append(UIAccessibilityCustomAction(name: Strings.Bots.inlinePreviewTitle) { [weak self] _ in
                self?.onPreview?(); return true
            })
        }
        accessibilityCustomActions = actions.isEmpty ? nil : actions
    }
}

/// The results' pictures: from Zeyt's own server only (the bots service re-encodes them), kept
/// in memory for the session; the demonstration's come from the app's own clip.
@MainActor final class BotInlineThumbnails {
    static let shared = BotInlineThumbnails()
    private let cache = NSCache<NSString, UIImage>()
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }()

    func load(_ item: BotInlineItem, into done: @escaping (UIImage?) -> Void) {
        guard let url = item.thumbnail else { done(nil); return }
        if let kept = cache.object(forKey: url.absoluteString as NSString) { done(kept); return }
        if url.absoluteString == DemoBots.thumbnail {
            Task {
                let image = await Self.demoPicture()
                if let image { self.cache.setObject(image, forKey: url.absoluteString as NSString) }
                done(image)
            }
            return
        }
        guard PairxServer.owns(url) || Brand.sameServer(url.host, PairxServer.origin.host) else { done(nil); return }
        Task {
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 262_144,
                  let image = UIImage(data: data) else { done(nil); return }
            self.cache.setObject(image, forKey: url.absoluteString as NSString)
            done(image)
        }
    }

    /// The first frame of the demonstration's clip.
    private static func demoPicture() async -> UIImage? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("PairxDemo/encore.mp4") else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        guard let image = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image else { return nil }
        return UIImage(cgImage: image)
    }
}

private extension UIFont {
    var bold: UIFont { fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 0) } ?? self }
}
