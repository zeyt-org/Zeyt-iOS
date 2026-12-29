import Combine
import SwiftUI
import UIKit

/// The calls tab in SwiftUI's tab view: the controller below, as the chat tab hosts the chat list.
struct CallsTabView: UIViewControllerRepresentable {
    let model: CallsPresentation
    func makeUIViewController(context: Context) -> CallsListController { CallsListController(model: model) }
    func updateUIViewController(_ controller: CallsListController, context: Context) { controller.render() }
}

/// The calls tab made of the chat list's own parts (PairxChatController+List.swift),
/// so the two tabs read as one app: the navigation bar with «Изм.» and a glass button in one line with the title, the
/// search field that folds away as the list scrolls, the folder tabs as «Все | Пропущенные», chat rows, Telegram's row
/// swipes and the fade under the header.
final class CallsListController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let model: CallsPresentation
    private let nav = UINavigationBar()
    private let status = PairxChatStatusLabel()
    private let searchBar = ChatListSearchBar(showsBrowser: false)
    private let tabs = ChatFolderTabsView()
    let table = UITableView(frame: .zero, style: .plain)
    private let topEdgeBlur = ChatEdgeBlurView(edge: .top)
    private let emptyState = ChatEmptyStateView()
    private let searchEmpty = ChatSearchEmptyView()
    private let rowSwipe = ChatRowSwipe()
    private var observation: AnyCancellable?
    private var rows: [CallHistoryRow] = []
    private var ongoing = false
    private var query = ""
    private var searchActive = false
    private var dark: Bool?

    init(model: CallsPresentation) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.dataSource = self; table.delegate = self
        model.say = { [weak self] line in
            guard let self, self.presentedViewController == nil, self.view.window != nil else { return }
            let alert = UIAlertController(title: line, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
            self.present(alert, animated: true)
        }
        table.separatorStyle = .none
        table.register(ChatListCell.self, forCellReuseIdentifier: ChatListCell.reuseId)
        table.rowHeight = ChatListCell.rowHeight
        table.contentInsetAdjustmentBehavior = .never
        table.sectionHeaderTopPadding = 0
        table.keyboardDismissMode = .onDrag
        table.allowsMultipleSelectionDuringEditing = true
        table.contentInset.bottom = PairxChatController.tabBarInset
        table.hidesBottomScrollEdge()
        table.refreshControl = PairxRefreshControl()
        table.refreshControl?.addTarget(self, action: #selector(refresh), for: .valueChanged)
        rowSwipe.install(on: table)
        rowSwipe.provider = { [weak self] path in self?.swipeActions(path) ?? ([], []) }
        status.font = .preferredFont(forTextStyle: .footnote); status.adjustsFontForContentSizeCategory = true; status.numberOfLines = 2
        status.textAlignment = .center
        status.isUserInteractionEnabled = true
        status.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(refresh)))
        searchBar.onActivate = { [weak self] in self?.setSearch(active: true) }
        searchBar.onChange = { [weak self] text in self?.query = text; self?.render() }
        searchBar.onClose = { [weak self] in self?.setSearch(active: false) }
        tabs.onSelect = { [weak self] id in self?.model.store?.filter = id == "missed" ? .missed : .all }
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        nav.standardAppearance = appearance; nav.scrollEdgeAppearance = appearance
        nav.compactAppearance = appearance; nav.compactScrollEdgeAppearance = appearance
        // Content → edge effect → floating controls, as in the chat list.
        view.addSubview(table)
        view.addSubview(emptyState)
        view.addSubview(topEdgeBlur)
        for v in [tabs, searchBar, nav, status] { view.addSubview(v) }
        observation = model.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.render() } }
        render()
    }

    // MARK: - State

    func render() {
        guard isViewLoaded else { return }
        if dark != model.dark {
            dark = model.dark
            overrideUserInterfaceStyle = model.dark ? .dark : .light
            let palette = PairxChatPalette.resolved(dark: model.dark)
            view.backgroundColor = palette.background; table.backgroundColor = palette.background
            topEdgeBlur.color = palette.background
            view.tintColor = palette.accent; status.textColor = palette.muted
        }
        let store = model.store
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        rows = (store?.rows ?? []).filter { term.isEmpty || Self.title($0.newest).localizedCaseInsensitiveContains(term) || ($0.newest.peer_public_name ?? "").localizedCaseInsensitiveContains(term) }
        ongoing = model.inCall && term.isEmpty
        status.text = store?.error.map { Strings.Calls.retryStatus($0) } ?? (model.supported ? "" : Strings.Calls.historySoon)
        tabs.update(tabs: [.init(id: nil, title: Strings.Privacy.everyone, unread: 0), .init(id: "missed", title: Strings.Calls.missed, unread: store?.unseenMissed ?? 0)],
                    selected: store?.filter == .missed ? "missed" : nil)
        configureNavigation()
        let nothing = store?.loaded == true && rows.isEmpty && !ongoing && store?.error == nil && term.isEmpty
        emptyState.configure(emptyKind, accent: PairxChatPalette.resolved(dark: model.dark).accent, dark: model.dark)
        emptyState.isHidden = !nothing
        let notFound = !term.isEmpty && store?.loaded == true && rows.isEmpty && !ongoing
        searchEmpty.show(notFound ? Strings.Common.nobodyFound : "", nothingFound: notFound, dark: model.dark)
        let background = searchActive ? searchEmpty : nil
        if table.backgroundView !== background { table.backgroundView = background }
        if !table.isEditing || table.indexPathsForSelectedRows == nil { rowSwipe.close(animated: false); table.reloadData() }
        view.setNeedsLayout()
    }

    private var emptyKind: ChatEmptyStateView.Kind { model.store?.filter == .missed ? .missedCalls : .calls }

    private func configureNavigation() {
        let item = UINavigationItem(title: Strings.Tabs.calls)
        guard !searchActive else { nav.setItems([item], animated: false); return }
        if table.isEditing {
            let done = UIBarButtonItem(title: Strings.Common.done, primaryAction: UIAction { [weak self] _ in self?.setEditing(false) })
            done.style = .done
            done.tintColor = .pairxAccentFill
            item.leftBarButtonItem = done
            let selected = table.indexPathsForSelectedRows?.filter { $0.section == 1 } ?? []
            // With rows ticked the button deletes them; with none it offers the whole history.
            let delete = selected.isEmpty
                ? UIBarButtonItem(title: Strings.Calls.clearAll, primaryAction: UIAction { [weak self] _ in self?.confirmClearAll() })
                : UIBarButtonItem(title: Strings.Common.delete, primaryAction: UIAction { [weak self] _ in self?.deleteSelected() })
            delete.tintColor = .systemRed
            item.rightBarButtonItem = delete
        } else {
            let edit = UIBarButtonItem(title: Strings.Common.edit, primaryAction: UIAction { [weak self] _ in self?.setEditing(true) })
            edit.isEnabled = !(model.store?.rows.isEmpty ?? true)
            edit.accessibilityLabel = Strings.Calls.editList
            item.leftBarButtonItem = edit
            let call = UIBarButtonItem(image: UIImage(systemName: "phone.badge.plus"), primaryAction: UIAction { [weak self] _ in self?.presentNewCall() })
            call.accessibilityLabel = Strings.Calls.newCall
            item.rightBarButtonItem = call
        }
        nav.setItems([item], animated: false)
    }

    @objc private func refresh() {
        model.store?.clearError()
        model.store?.load()
        table.refreshControl?.endRefreshing()
    }

    private func setEditing(_ on: Bool) {
        rowSwipe.close(animated: false)
        table.setEditing(on, animated: true)
        configureNavigation()
    }

    private func deleteSelected() {
        let picked = (table.indexPathsForSelectedRows ?? []).filter { $0.section == 1 && rows.indices.contains($0.row) }.map { rows[$0.row] }
        table.setEditing(false, animated: true)
        for row in picked { model.store?.delete(row) }
        render()
    }

    /// «Очистить все» asks first: the calls leave the chats too, and there is no way back.
    private func confirmClearAll() {
        let sheet = UIAlertController(title: Strings.Calls.clearAllQuestion, message: Strings.Calls.clearAllNote, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: Strings.Calls.clearAll, style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.table.setEditing(false, animated: true)
            self.model.store?.clearAll()
            self.render()
        })
        sheet.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        // The question comes out of the button that asked it.
        if let anchor = nav.topItem?.rightBarButtonItem { sheet.popoverPresentationController?.barButtonItem = anchor } else { sheet.popoverPresentationController?.sourceView = nav }
        sheet.overrideUserInterfaceStyle = model.dark ? .dark : .light
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    private func presentNewCall() {
        let sheet = UIHostingController(rootView: CallsNewCall(model: model) { [weak self] in self?.dismiss(animated: true) }
            .environment(\.colorScheme, model.dark ? .dark : .light))
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    // MARK: - Search, as the chat list's

    private func setSearch(active: Bool) {
        guard searchActive != active else { return }
        if active && table.isEditing { setEditing(false) }
        searchActive = active
        if !active { query = ""; searchBar.blur() }
        UIView.transition(with: table, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.render() }
        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.searchBar.setActive(active)
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
            self.table.contentOffset.y = -self.table.contentInset.top
            self.layoutHeader()
        }
        if active { searchBar.focus() }
    }

    // MARK: - Layout, as the chat list's collapsing header

    private var base: CGFloat {
        let barBottom = view.safeAreaInsets.top + 44
        return (status.isHidden ? barBottom : barBottom + statusHeight) + 4
    }
    private var statusHeight: CGFloat { status.sizeThatFits(CGSize(width: view.bounds.width - 24, height: .greatestFiniteMagnitude)).height }
    private var contentTop: CGFloat {
        searchActive ? view.safeAreaInsets.top + 8 + ChatListSearchBar.height + 8 : base + ChatListSearchBar.slotHeight + 44
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        table.frame = view.bounds
        nav.frame = CGRect(x: 0, y: view.safeAreaInsets.top, width: view.bounds.width, height: 44)
        status.frame = CGRect(x: 12, y: nav.frame.maxY, width: view.bounds.width - 24, height: status.isHidden ? 0 : statusHeight)
        let top = contentTop
        if abs(table.contentInset.top - top) > 0.5 {
            let atRest = table.contentOffset.y <= -table.contentInset.top + 0.5
            table.contentInset.top = top
            table.verticalScrollIndicatorInsets.top = top
            if atRest { table.contentOffset.y = -top }
        }
        let room = view.bounds.height - top - PairxChatController.tabBarInset
        let card = emptyState.fittingSize(in: view.bounds.width, room: room)
        emptyState.frame = CGRect(x: (view.bounds.width - card.width) / 2, y: top + max(0, (room - card.height) / 2), width: card.width, height: card.height)
        layoutHeader()
    }

    private func layoutHeader() {
        let width = view.bounds.width
        let slot = ChatListSearchBar.slotHeight
        let offset = table.contentOffset.y + table.contentInset.top
        let collapse = searchActive ? 0 : max(0, min(offset, slot))
        let fraction = collapse / slot
        let barBottom = searchActive ? view.safeAreaInsets.top + 8 + ChatListSearchBar.height : base + slot - 8 - collapse - 8 * fraction
        searchBar.frame = CGRect(x: 0, y: barBottom - ChatListSearchBar.height, width: width, height: ChatListSearchBar.height)
        let field = ChatListSearchBar.height / slot
        searchBar.setExpansion(((1 - fraction) - (1 - field)) / field)
        let tabsTop = base + slot - collapse
        tabs.frame = CGRect(x: 0, y: tabsTop, width: width, height: 44)
        tabs.alpha = searchActive ? 0 : 1
        tabs.isUserInteractionEnabled = !searchActive
        nav.alpha = searchActive ? 0 : 1
        nav.transform = searchActive ? CGAffineTransform(translationX: 0, y: -12) : .identity
        nav.isUserInteractionEnabled = !searchActive
        status.alpha = searchActive ? 0 : 1
        let headerBottom = searchActive ? table.contentInset.top : tabsTop + 44
        // Rows pass under the pinned tabs as under the chat list's: its edge down to them, then 64 pt of fade.
        let under = searchActive ? 0 : max(0, min(1, (offset - slot) / 12))
        topEdgeBlur.fadeLength = 80 - 16 * under
        topEdgeBlur.solidLength = view.safeAreaInsets.top + (headerBottom - view.safeAreaInsets.top) * under
        topEdgeBlur.frame = CGRect(x: 0, y: 0, width: width, height: headerBottom + 30)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if rowSwipe.isOpen && scrollView.isDragging { rowSwipe.close(animated: true) }
        layoutHeader()
    }

    /// A half-collapsed search field settles one way, as in the chat list.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard !searchActive else { return }
        let slot = ChatListSearchBar.slotHeight
        let target = targetContentOffset.pointee.y + table.contentInset.top
        guard target > 0, target < slot else { return }
        targetContentOffset.pointee.y = (target < slot / 2 ? 0 : slot) - table.contentInset.top
    }

    // MARK: - Rows

    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? (ongoing ? 1 : 0) : rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ChatListCell.reuseId, for: indexPath) as! ChatListCell
        if indexPath.section == 0 {
            cell.configureOngoingCall(title: model.callTitle)
            cell.showsSeparator = !rows.isEmpty
            return cell
        }
        let row = rows[indexPath.row], item = row.newest
        let kind = CallRecordText.kind(item.call, outgoing: item.outgoing)
        let length = row.items.count == 1 && !item.call.unanswered ? item.call.duration.map(CallRecordText.length) : nil
        // A call people were added to is named by its people; while it goes on its line says one may come back.
        let running = item.party?.running == true
        // Its line is kept short: the arrow already tells the direction of a call that took place.
        let plain = item.party != nil && !item.call.unanswered
        let summary = running ? Strings.Calls.runningNow
            : [item.party != nil ? Strings.Calls.groupCall : nil, plain ? nil : kind,item.call.video ? Strings.Calls.kindVideo : nil, length].compactMap { $0 }.joined(separator: " · ")
        let name = Self.title(item)
        cell.configureCall(name: name, count: row.items.count, avatarURL: item.party == nil ? model.avatar(item) : nil,
                           colorSeed: UIAvatarView.colorSeed(id: item.party?.call_id ?? item.peer_id, name: name),
                           missed: item.missed, outgoing: item.outgoing, summary: summary, at: Date(timeIntervalSince1970: item.created_at))
        cell.showsSeparator = indexPath.row < rows.count - 1
        return cell
    }

    /// What a row is named by: the other person, or everyone of a call people were added to.
    private static func title(_ item: CallHistoryItem) -> String {
        // The name I gave them is mine to show (ChatStore+PersonalNames.swift); the server sends its own.
        guard let party = item.party else { return ChatRuntime.shared.session?.store.personalName(account: item.peer_account_id) ?? item.peer_name }
        return party.people.isEmpty ? Strings.Calls.groupCall : party.names
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { indexPath.section == 1 }

    func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if indexPath.section == 1, indexPath.row == rows.count - 1, query.isEmpty { model.store?.more() }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if tableView.isEditing { configureNavigation(); return }
        tableView.deselectRow(at: indexPath, animated: true)
        if rowSwipe.isOpen { rowSwipe.close(animated: true); return }
        if indexPath.section == 0 { model.returnToCall(); return }
        guard rows.indices.contains(indexPath.row) else { return }
        // A tap calls back, the way the newest call went.
        let item = rows[indexPath.row].newest
        model.open(item, video: item.call.video)
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        if tableView.isEditing { configureNavigation() }
    }

    /// The chat list's reveal options: «Написать» to the right, «Удалить» to the left, in its colours.
    private func swipeActions(_ path: IndexPath) -> (leading: [ChatSwipeAction], trailing: [ChatSwipeAction]) {
        guard path.section == 1, rows.indices.contains(path.row), !table.isEditing else { return ([], []) }
        let row = rows[path.row]
        let dark = model.dark
        let hex = { (value: UInt32) in UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1) }
        let write = ChatSwipeAction(title: Strings.Profile.message, icon: "bubble.left.fill", color: .pairxAccentFill) { [weak self] in self?.model.message(row.newest) }
        let delete = ChatSwipeAction(title: Strings.Common.delete, icon: "trash.fill", color: hex(dark ? 0xc70c0c : 0xff3824)) { [weak self] in
            self?.model.store?.delete(row)
        }
        return ([write], [delete])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.section == 1, rows.indices.contains(indexPath.row), !tableView.isEditing else { return nil }
        let row = rows[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: Strings.Profile.audioCall, image: UIImage(systemName: "phone")) { _ in self?.model.open(row.newest, video: false) },
                UIAction(title: Strings.Chat.videoCall, image: UIImage(systemName: "video")) { _ in self?.model.open(row.newest, video: true) },
                UIAction(title: Strings.Profile.message, image: UIImage(systemName: "bubble.left")) { _ in self?.model.message(row.newest) },
                UIAction(title: Strings.Common.delete, image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self?.model.store?.delete(row) },
            ])
        }
    }
}
