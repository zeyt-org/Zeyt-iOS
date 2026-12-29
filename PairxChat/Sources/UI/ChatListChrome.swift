import UIKit

/// The chat folders on the same glass capsule as a group's sections (PairxProfileTabsView): «Все чаты»
/// plus personal folders, each with an unread counter, across the whole width (the folders share it out while they fit,
/// and scroll inside it when they do not). Long press opens the folder's menu.
final class ChatFolderTabsView: UIView, UIContextMenuInteractionDelegate {
    struct Tab: Equatable { let id: String?; let title: String; let unread: Int }

    var onSelect: ((String?) -> Void)?
    var menuProvider: ((String?) -> UIMenu?)?
    /// The folders' ids in their new order, when «Готово» ends «Изменить порядок» with a change.
    var onReorder: (([String]) -> Void)?
    private let capsule = PairxProfileTabsView()
    /// «Готово» beside the shaking tabs, on the same glass.
    private let done = UIButton(configuration: PairxGlass.button())
    private(set) var reordering = false
    /// The order the tabs were dragged into, kept until the server's list carries it (or a few seconds pass).
    private var pendingOrder: [String]?
    private var pendingSince = Date.distantPast
    private var tabs: [Tab] = []
    private var selected: String?
    /// «Все чаты» has no folder id; the capsule's tabs are named by strings.
    private static let all = "\u{0}all"

    override init(frame: CGRect) {
        super.init(frame: frame)
        capsule.onSelect = { [weak self] key in
            guard let self else { return }
            let id = key == Self.all ? nil : key
            guard id != self.selected else { return }
            self.selected = id
            self.render()
            self.onSelect?(id)
        }
        capsule.fills = true
        capsule.addInteraction(UIContextMenuInteraction(delegate: self))
        capsule.onReorder = { [weak self] keys in self?.dragged(keys) }
        addSubview(capsule)
        var title = AttributedString(Strings.Common.done)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        done.configuration?.attributedTitle = title
        done.addAction(UIAction { [weak self] _ in self?.setReordering(false) }, for: .touchUpInside)
        done.alpha = 0
        addSubview(done)
    }

    private var orderAtStart: [String] = []
    private var draggedOrder: [String] = []

    /// «Изменить порядок»: the folder tabs shake and are dragged; «Готово» keeps the order.
    func setReordering(_ on: Bool) {
        guard on != reordering else { return }
        reordering = on
        if on {
            orderAtStart = tabs.compactMap(\.id); draggedOrder = orderAtStart
        } else if draggedOrder != orderAtStart {
            pendingOrder = draggedOrder; pendingSince = Date()
            onReorder?(draggedOrder)
        }
        capsule.setReordering(on)
        render()
        // What to do is said once, as the system says it: «Удерживайте и перетащите».
        if on { UIAccessibility.post(notification: .announcement, argument: Strings.ChatList.reorderFoldersHint) }
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
            self.done.alpha = on ? 1 : 0
            self.layoutSubviews()
        }
    }

    private func dragged(_ keys: [String]) {
        draggedOrder = keys.filter { $0 != Self.all }
        // The tabs as dragged, so that an update with the old order does not put them back.
        let byID = Dictionary(tabs.map { (key($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        tabs = keys.compactMap { byID[$0] }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// While reordering, names only: the counters would crowd the shaking tabs beside «Готово».
    private func title(_ tab: Tab) -> String { !reordering && tab.unread > 0 ? "\(tab.title)  \(tab.unread > 99 ? "99+" : String(tab.unread))" : tab.title }
    private func key(_ id: String?) -> String { id ?? Self.all }

    func update(tabs: [Tab], selected: String?) {
        var tabs = tabs
        let ids = tabs.compactMap(\.id)
        // While shaking, and until the server echoes a dragged order, the tabs keep it; counters and names still follow.
        let held = reordering ? draggedOrder : pendingOrder
        if let held, Set(held) == Set(ids) {
            if !reordering, ids == held || Date().timeIntervalSince(pendingSince) > 5 { pendingOrder = nil }
            else { tabs = tabs.filter { $0.id == nil } + held.compactMap { id in tabs.first { $0.id == id } } }
        } else if !reordering {
            pendingOrder = nil
        } else if Set(held ?? []) != Set(ids) {
            // A folder came or went meanwhile: the drag starts over from the server's order.
            draggedOrder = ids; orderAtStart = ids
        }
        guard tabs != self.tabs || selected != self.selected else { return }
        self.tabs = tabs; self.selected = selected
        render()
        setNeedsLayout()
    }

    private func render() {
        capsule.update(tabs: tabs.map { (key($0.id), title($0)) }, selected: key(selected),
                       palette: .resolved(dark: traitCollection.userInterfaceStyle == .dark))
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { render() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Across the screen within its margins, as the search field above it (a half-empty capsule looked odd).
        // Lower than a group's sections (44 pt looked too big here), as the system's segmented control.
        let doneWidth = ceil(done.intrinsicContentSize.width)
        let room = reordering ? doneWidth + 8 : 0
        capsule.frame = CGRect(x: 16, y: (bounds.height - 36) / 2, width: max(0, bounds.width - 32 - room), height: 36)
        done.frame = CGRect(x: bounds.width - 16 - doneWidth, y: (bounds.height - 36) / 2, width: doneWidth, height: 36)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard !reordering, let key = capsule.tabID(at: location), let tab = tabs.first(where: { self.key($0.id) == key }),
              let menu = menuProvider?(tab.id) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
}

/// Bottom actions of the list's edit mode ("Изм."), floating above the tab bar.
final class ChatListEditBar: UIView {
    var onRead: (() -> Void)?
    var onArchive: (() -> Void)?
    var onDelete: (() -> Void)?
    /// Glass like the tab bar it floats over (iOS 26); the bar material before.
    private let material: UIVisualEffectView = {
        if #available(iOS 26.0, *) { return UIVisualEffectView(effect: UIGlassEffect()) }
        return UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    }()
    private let read = UIButton(type: .system)
    private let archive = UIButton(type: .system)
    private let delete = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        material.layer.cornerRadius = 26; material.layer.cornerCurve = .continuous; material.clipsToBounds = true
        addSubview(material)
        read.addAction(UIAction { [weak self] _ in self?.onRead?() }, for: .touchUpInside)
        archive.addAction(UIAction { [weak self] _ in self?.onArchive?() }, for: .touchUpInside)
        delete.addAction(UIAction { [weak self] _ in self?.onDelete?() }, for: .touchUpInside)
        delete.tintColor = .systemRed
        // It had no title at all: the third button of the bar was invisible.
        delete.setTitle(Strings.Common.delete, for: .normal)
        let stack = UIStackView(arrangedSubviews: [read, archive, delete])
        stack.axis = .horizontal; stack.distribution = .equalSpacing
        for b in [read, archive, delete] { b.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium) }
        material.contentView.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: material.contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: material.contentView.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: material.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: material.contentView.bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); material.frame = bounds }

    /// No selection: "Прочитать все" acts on the whole list.
    /// `readable`, `deletable`: what is chosen can be; a community is left from its own row, not deleted with chats.
    func update(selected: Int, archiveTitle: String, readable: Bool = true, deletable: Bool = true) {
        read.setTitle(selected == 0 ? Strings.ChatList.readAll : Strings.ChatList.read, for: .normal)
        read.accessibilityLabel = selected == 0 ? Strings.ChatList.readAllLabel : Strings.ChatList.readSelectedLabel
        archive.setTitle(archiveTitle, for: .normal)
        archive.isEnabled = selected > 0
        read.isEnabled = readable
        delete.isEnabled = selected > 0 && deletable
    }
}
