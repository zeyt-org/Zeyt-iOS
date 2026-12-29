import UIKit

/// One circle of the bar over the chat list.
struct StoryBarItem: Equatable {
    enum Kind: Equatable { case mine, peer, hidden }
    var kind: Kind
    var userID: String
    var name: String
    var ring: StoryRingView.Model
    var hasStories: Bool
}

/// The stories bar at the top of the chat list: my
/// story first (with «+»), then friends with new stories, then those seen, then «Скрытые». It is hidden over the search
/// field until the list is pulled down (PairxChatController.layoutListHeader). A tap opens the viewer, holding a friend
/// offers to hide their stories or open the profile.
final class StoriesBarView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    static let height: CGFloat = 104

    var onOpen: ((String) -> Void)?
    var onAdd: (() -> Void)?
    var onHidden: (() -> Void)?
    var onHide: ((String, Bool) -> Void)?
    var onProfile: ((String) -> Void)?
    /// My story is on its way or failed: what to do with it.
    var onQueue: (() -> Void)?

    private var items: [StoryBarItem] = []
    private let collection: UICollectionView
    /// How far the strip is out (0 hidden … 1 open) and where the title's faces are, by person, in this view's space.
    private var progress: CGFloat = 1
    private var faces: [String: CGRect] = [:]

    override init(frame: CGRect) {
        let layout = StoryBarLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 80, height: 96)
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.alwaysBounceHorizontal = true
        // The circles fly in from the title, above the strip's own bounds.
        collection.clipsToBounds = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(StoryBarCell.self, forCellWithReuseIdentifier: StoryBarCell.reuseID)
        addSubview(collection)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        collection.frame = bounds
    }

    func update(_ next: [StoryBarItem], text: UIColor, muted: UIColor, backdrop: UIColor) {
        // A new theme with the same people still repaints the names (they kept the previous theme's colour).
        let recoloured = StoryBarCell.textColor != text || StoryBarCell.mutedColor != muted || StoryBarCell.backdrop != backdrop
        StoryBarCell.textColor = text
        StoryBarCell.mutedColor = muted
        StoryBarCell.backdrop = backdrop
        guard next != items || recoloured else { return }
        let sameShape = next.map(\.userID) == items.map(\.userID)
        items = next
        if sameShape {
            for cell in collection.visibleCells.compactMap({ $0 as? StoryBarCell }) {
                if let path = collection.indexPath(for: cell), path.item < items.count { cell.apply(items[path.item]) }
            }
        } else {
            collection.reloadData()
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: StoryBarCell.reuseID, for: indexPath) as! StoryBarCell
        cell.apply(items[indexPath.item])
        cell.morph(progress, from: faces[items[indexPath.item].userID], in: self)
        return cell
    }

    /// The pull drives the strip: the people whose faces sit in the title's capsule fly out of it and
    /// grow into their circles, the rest drop into place and appear; on the way back they shrink into the capsule again.
    func morph(_ value: CGFloat, faces: [String: CGRect]) {
        progress = max(0, min(1, value))
        self.faces = faces
        isUserInteractionEnabled = progress > 0.98
        for cell in collection.visibleCells.compactMap({ $0 as? StoryBarCell }) {
            guard let path = collection.indexPath(for: cell), path.item < items.count else { continue }
            cell.morph(progress, from: faces[items[path.item].userID], in: self)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let item = items[indexPath.item]
        UISelectionFeedbackGenerator().selectionChanged()
        switch item.kind {
        case .mine:
            if item.ring.failed || (item.ring.progress != nil && !item.hasStories) { onQueue?() }
            else if item.hasStories { onOpen?(item.userID) } else { onAdd?() }
        case .peer: onOpen?(item.userID)
        case .hidden: onHidden?()
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let path = indexPaths.first, path.item < items.count else { return nil }
        let item = items[path.item]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            switch item.kind {
            case .mine:
                return UIMenu(children: [UIAction(title: Strings.Story.add, image: UIImage(systemName: "plus.circle")) { _ in self?.onAdd?() }])
            case .peer:
                return UIMenu(children: [
                    UIAction(title: Strings.Profile.message, image: UIImage(systemName: "bubble.left")) { _ in self?.onProfile?(item.userID) },
                    UIAction(title: Strings.Story.hide, image: UIImage(systemName: "eye.slash")) { _ in self?.onHide?(item.userID, true) },
                ])
            case .hidden:
                return nil
            }
        }
    }
}

/// Earlier circles lie over later ones: while they fly out of the title they still overlap, the first face on top as
/// in the capsule.
private final class StoryBarLayout: UICollectionViewFlowLayout {
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        super.layoutAttributesForElements(in: rect)?.map(stacked)
    }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        super.layoutAttributesForItem(at: indexPath).map(stacked)
    }
    private func stacked(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        guard attributes.zIndex != -attributes.indexPath.item else { return attributes }
        let copy = attributes.copy() as! UICollectionViewLayoutAttributes
        copy.zIndex = -attributes.indexPath.item
        return copy
    }
}

private final class StoryBarCell: UICollectionViewCell {
    static let reuseID = "StoryBarCell"
    static var textColor: UIColor = .label
    static var mutedColor: UIColor = .secondaryLabel
    /// The list's background: under a flying circle, so the one beneath does not show through its ring, as in the capsule.
    static var backdrop: UIColor = .systemBackground
    private let ring = StoryRingView()
    private let name = UILabel()
    private let plus = UIImageView(image: UIImage(systemName: "plus.circle.fill"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 11)
        name.textAlignment = .center
        plus.tintColor = UIColor(cgColor: StoryRingView.gradient[0])
        plus.layer.cornerRadius = 10
        plus.clipsToBounds = true
        ring.layer.cornerRadius = 34
        contentView.addSubview(ring)
        contentView.addSubview(name)
        contentView.addSubview(plus)
        // One element per circle for VoiceOver, not the ring and the name apart.
        isAccessibilityElement = true
        accessibilityTraits = .button
        ring.isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Bounds and centre, not the frame: the ring carries the transform of the pull.
        ring.bounds = CGRect(x: 0, y: 0, width: 68, height: 68)
        ring.center = CGPoint(x: bounds.width / 2, y: 2 + 34)
        name.frame = CGRect(x: -2, y: 2 + 68 + 5, width: bounds.width + 4, height: 15)
        plus.frame = CGRect(x: bounds.width / 2 + 34 - 22, y: 2 + 68 - 22, width: 20, height: 20)
    }

    /// `value` 0…1 of the pull; `face` is where this person's small face sits in the title (in `host`'s space), if it does.
    func morph(_ value: CGFloat, from face: CGRect?, in host: UIView) {
        guard value < 1 else {
            ring.transform = .identity; ring.backgroundColor = nil; contentView.alpha = 1; name.alpha = 1; plus.alpha = 1
            return
        }
        ring.backgroundColor = Self.backdrop
        if let face {
            // The circle's centre and size move from the face to their own place as the finger goes: first down, out of
            // the title's line (so they do not cross «Чаты» sliding to the middle), then apart, along a curve.
            let natural = contentView.convert(ring.center, to: host)
            let small = face.width / max(1, ring.bounds.width)
            let scale = small + (1 - small) * value
            let down = 1 - pow(1 - value, 3), apart = value * value
            let dx = (face.midX - natural.x) * (1 - apart), dy = (face.midY - natural.y) * (1 - down)
            ring.transform = CGAffineTransform(translationX: dx, y: dy).scaledBy(x: scale, y: scale)
            contentView.alpha = value > 0 ? 1 : 0
            name.alpha = Self.late(value)
            plus.alpha = Self.late(value)
        } else {
            // The others drop in from above, growing and appearing a little after the faces set off.
            let scale = 0.55 + 0.45 * value
            ring.transform = CGAffineTransform(translationX: 0, y: -36 * (1 - value)).scaledBy(x: scale, y: scale)
            contentView.alpha = max(0, (value - 0.2) / 0.8)
            name.alpha = Self.late(value)
            plus.alpha = Self.late(value)
        }
    }

    /// Names and the «+» come last, once the circles are almost in place (they would cross the search field before).
    private static func late(_ value: CGFloat) -> CGFloat { max(0, (value - 0.75) / 0.25) }

    func apply(_ item: StoryBarItem) {
        ring.apply(item.ring)
        switch item.kind {
        case .mine: name.text = Strings.Story.yours
        case .peer:
            // The first name; a title like «Mr. X» kept whole rather than «Mr.».
            let first = item.name.components(separatedBy: " ").first ?? item.name
            name.text = first.count < 3 || first.hasSuffix(".") ? item.name : first
        case .hidden: name.text = Strings.Story.hidden
        }
        name.textColor = item.ring.unread > 0 || item.kind == .mine ? Self.textColor : Self.mutedColor
        plus.isHidden = item.kind != .mine || item.ring.progress != nil
        // The list's own background behind the «+», in both themes.
        plus.backgroundColor = Self.backdrop
        let label = item.kind == .mine ? (item.hasStories ? Strings.Story.yours : Strings.Story.add) : (name.text ?? "")
        accessibilityLabel = item.kind == .peer && item.ring.unread > 0 ? Strings.Stories.newLabel(label) : label
    }

    override var isHighlighted: Bool {
        // The press shows on the whole cell: the ring's own transform belongs to the pull.
        didSet { UIView.animate(withDuration: 0.15) { self.contentView.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity } }
    }
}

/// The list's title with stories hidden over it, a Pairx take on Telegram's: «Чаты» and, while friends have new stories,
/// a capsule with their faces and «3 новые». A tap on it plays every new story in a row; pulling the list down opens the
/// strip to choose, and the faces fly out of the capsule into the strip as the finger goes. With the strip open, or
/// nothing new, only «Чаты» is left.
final class StoriesTitleView: UIView {
    var onPlayNew: (() -> Void)?
    private let label = UILabel()
    private let pill = UIView()
    /// The capsule is glass, as the bar's «Изм.» and compose buttons beside it.
    private let pillGlass = PairxGlass.view(interactive: true)
    private let pillText = UILabel()
    private var rings: [StoryRingView] = []
    private var faces = 0
    private var people: [String] = []
    private var count = 0
    /// How far the stories strip is out: 0 at rest, 1 open.
    private var progress: CGFloat = 0
    private var surface = UIColor.secondarySystemBackground
    private static let side: CGFloat = 24, step: CGFloat = 15, gap: CGFloat = 8, pillHeight: CGFloat = 30

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.text = Strings.ChatList.title
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.adjustsFontForContentSizeCategory = false
        label.accessibilityTraits = .header
        addSubview(label)
        pill.layer.cornerRadius = Self.pillHeight / 2
        pill.layer.cornerCurve = .continuous
        pillGlass.clipsToBounds = true
        pillGlass.layer.cornerRadius = Self.pillHeight / 2
        pillGlass.layer.cornerCurve = .continuous
        pillGlass.isUserInteractionEnabled = false
        pill.addSubview(pillGlass)
        // A recognizer, not a control action: inside the navigation bar a quick tap on a control is sometimes lost.
        pill.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        pill.isAccessibilityElement = true
        pill.accessibilityTraits = .button
        pill.accessibilityHint = Strings.Stories.watchAllHint
        pillText.font = .systemFont(ofSize: 13, weight: .semibold)
        pillText.isUserInteractionEnabled = false
        pill.addSubview(pillText)
        addSubview(pill)
        pill.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private var hasPill: Bool { count > 0 }
    private var pillWidth: CGFloat {
        let stack = faces == 0 ? 0 : Self.side + Self.step * CGFloat(faces - 1)
        return 4 + stack + 6 + ceil(pillText.intrinsicContentSize.width) + 12
    }
    override var intrinsicContentSize: CGSize {
        CGSize(width: ceil(label.intrinsicContentSize.width) + (hasPill ? Self.gap + pillWidth : 0), height: 44)
    }
    override func sizeThatFits(_ size: CGSize) -> CGSize { intrinsicContentSize }

    /// People with new stories in the bar's order; the count is of their new stories.
    func update(_ items: [StoryBarItem], text: UIColor, accent: UIColor, surface: UIColor) {
        label.textColor = text
        pillText.textColor = accent
        self.surface = surface
        let fresh = items.filter { $0.kind == .peer && $0.ring.unread > 0 }
        let total = fresh.reduce(0) { $0 + $1.ring.unread }
        let shown = Array(fresh.prefix(3))
        while rings.count < shown.count {
            let ring = StoryRingView()
            ring.lineWidth = 1.5
            ring.isUserInteractionEnabled = false
            ring.layer.cornerRadius = Self.side / 2
            // The first face lies on top; all of them over the glass.
            pill.insertSubview(ring, aboveSubview: pillGlass)
            rings.append(ring)
        }
        for (index, ring) in rings.enumerated() {
            ring.isHidden = index >= shown.count
            ring.backgroundColor = surface
            guard index < shown.count else { continue }
            var model = shown[index].ring
            model.progress = nil
            model.failed = false
            ring.apply(model)
        }
        let changed = total != count || shown.count != faces
        count = total
        faces = shown.count
        people = shown.map(\.userID)
        pillText.text = Self.phrase(total)
        pill.accessibilityLabel = Strings.Story.newCount(total)
        applyVisibility()
        if changed { invalidateIntrinsicContentSize(); superview?.setNeedsLayout() }
        setNeedsLayout()
    }

    /// The pull's progress: the faces leave for the strip (it draws them while they fly), the capsule and its words
    /// fade, and «Чаты» slides to the middle.
    func setMorph(_ value: CGFloat) {
        let next = max(0, min(1, value))
        guard next != progress else { return }
        progress = next
        applyVisibility()
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// Where the faces are, by person, in `view`'s space: the strip's circles start and end there.
    func faceFrames(in view: UIView) -> [String: CGRect] {
        guard hasPill, window != nil, view.window != nil else { return [:] }
        var frames: [String: CGRect] = [:]
        for (index, user) in people.enumerated() where index < rings.count {
            let ring = rings[index]
            frames[user] = pill.convert(CGRect(x: ring.center.x - Self.side / 2, y: ring.center.y - Self.side / 2, width: Self.side, height: Self.side), to: view)
        }
        return frames
    }

    private func applyVisibility() {
        pill.isHidden = !hasPill
        // Before iOS 26 there is no glass: the capsule keeps the surface colour.
        let fade = max(0, 1 - progress * 4)
        pillGlass.alpha = fade
        pill.backgroundColor = PairxGlass.available ? .clear : surface.withAlphaComponent(fade)
        pillText.alpha = max(0, 1 - progress * 6)
        for ring in rings { ring.alpha = progress > 0 ? 0 : 1 }
        pill.isUserInteractionEnabled = hasPill && progress == 0
    }

    static func phrase(_ count: Int) -> String {
        Strings.Stories.newCount(count)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let labelWidth = ceil(label.intrinsicContentSize.width)
        // The width stays (the navigation bar does not lay out again). The capsule keeps its place, where the faces start
        // from; «Чаты» slides to the middle as the strip comes out.
        let rest = ((bounds.width - labelWidth - (hasPill ? Self.gap + pillWidth : 0)) / 2).rounded()
        let centred = ((bounds.width - labelWidth) / 2).rounded()
        // «Чаты» sets off once the faces are below it (StoryBarCell.morph) and arrives before the strip is out.
        let t = max(0, min(1, (progress - 0.2) / 0.6))
        let slide = hasPill ? t * t * (3 - 2 * t) : 1
        label.frame = CGRect(x: rest + (centred - rest) * slide, y: 0, width: labelWidth, height: bounds.height)
        pill.bounds = CGRect(x: 0, y: 0, width: pillWidth, height: Self.pillHeight)
        pill.center = CGPoint(x: rest + labelWidth + Self.gap + pillWidth / 2, y: bounds.midY)
        pillGlass.frame = pill.bounds
        var face = 4 + Self.side / 2
        for ring in rings where !ring.isHidden {
            ring.bounds = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
            ring.center = CGPoint(x: face, y: Self.pillHeight / 2)
            face += Self.step
        }
        let stack = faces == 0 ? 0 : Self.side + Self.step * CGFloat(faces - 1)
        pillText.frame = CGRect(x: 4 + stack + 6, y: 0, width: ceil(pillText.intrinsicContentSize.width), height: Self.pillHeight)
    }

    /// The navigation bar may give the title less than it asked: the capsule then hangs past this view's edge and still
    /// takes its taps.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || (hasPill && progress == 0 && pill.frame.insetBy(dx: -4, dy: -6).contains(point))
    }

    @objc private func tapped() {
        guard hasPill, progress == 0 else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        onPlayNew?()
    }
}

extension StoriesKit {
    /// The bar's circles from the store, the queue and the chat's avatars. `me` is one's own name and account: the
    /// own circle shows one's photo or initials (not those of «Вы»).
    func barItems(me: (name: String, account: String)? = nil, avatar: (String?) -> String?) -> [StoryBarItem] {
        let store = self.store
        func model(_ peer: StoryPeer?, user: String) -> StoryRingView.Model {
            let person = store.users[user]
            let known = store.stories(of: user)
            let read = Int64(peer?.max_read_id ?? "") ?? 0
            let total = max(peer?.storyCount ?? 0, known.count)
            let unreadKnown = known.filter { $0.numericID > read }.count
            let unread = peer?.hasUnread == true ? max(1, unreadKnown + max(0, total - known.count)) : 0
            return StoryRingView.Model(name: person?.name ?? store.name(of: user), avatar: avatar(person?.mobile_account_id), seed: Int(user) ?? 0,
                                       segments: max(1, total), unread: min(unread, max(1, total)), closeFriends: peer?.close_friends ?? false,
                                       progress: nil, failed: false)
        }
        var items: [StoryBarItem] = []
        var mine = model(store.mine, user: store.selfID)
        if let me {
            if !me.name.isEmpty { mine.name = me.name }
            if mine.avatar == nil { mine.avatar = avatar(me.account) }
        }
        if let uploading = queue.items.first {
            mine.progress = uploading.phase == .failed ? nil : max(0.02, uploading.progress * 0.95)
            mine.failed = uploading.phase == .failed
        }
        if store.mine == nil { mine.segments = 0; mine.unread = 0 }
        items.append(StoryBarItem(kind: .mine, userID: store.selfID, name: Strings.Chat.you, ring: mine, hasStories: store.mine != nil))
        for peer in store.bar where peer.user_id != store.selfID {
            items.append(StoryBarItem(kind: .peer, userID: peer.user_id, name: store.name(of: peer.user_id), ring: model(peer, user: peer.user_id), hasStories: true))
        }
        if store.hiddenCount > 0 {
            let ring = StoryRingView.Model(name: Strings.Story.hidden, avatar: nil, seed: 0, segments: 1, unread: 0, closeFriends: false, progress: nil, failed: false,
                                           symbol: "eye.slash.fill")
            items.append(StoryBarItem(kind: .hidden, userID: "hidden", name: Strings.Story.hidden, ring: ring, hasStories: true))
        }
        return items
    }
}
