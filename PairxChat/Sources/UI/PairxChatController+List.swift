import UIKit

/// Chat list: search, folders, archive, swipe actions,
/// context menu and edit mode. The JS side validates and performs every
/// server change; this file only presents state and emits intents.
extension PairxChatController {
    /// Height the shell's floating tab bar covers at the bottom of the list.
    static let tabBarInset: CGFloat = 110
    static let isoFormatter = ISO8601DateFormatter()

    /// Row management needs the server feature and a live connection.
    var listManageable: Bool { snapshot?.chatList == true && snapshot?.connected == true && forwarding == nil }

    func setUpList() {
        rowSwipe.install(on: table)
        installChatPeek()
        setUpArchiveSwipe()
        rowSwipe.provider = { [weak self] path in self?.swipeActions(path) ?? ([], []) }
        table.allowsMultipleSelectionDuringEditing = true
        table.hidesBottomScrollEdge()
        // The edit mode's selection circle is a fill under a white tick: the brand blue, not the pale accent of dark links.
        table.tintColor = .pairxAccentFill
        editBar.isHidden = true
        folderTabs.isHidden = true
        folderTabs.onSelect = { [weak self] id in self?.selectFolder(id) }
        folderTabs.menuProvider = { [weak self] id in self?.folderMenu(id) }
        folderTabs.onReorder = { [weak self] ids in
            guard let data = try? JSONSerialization.data(withJSONObject: ids) else { return }
            self?.emit("reorderFolders", text: String(decoding: data, as: UTF8.self))
        }
        listSearchBar.isHidden = true
        listSearchBar.onActivate = { [weak self] in self?.setListSearch(active: true) }
        listSearchBar.onChange = { [weak self] query in
            guard let self else { return }
            self.listUI.query = query
            self.listUI.browserMatches = BrowserRuntime.shared.searchLibrary(query: query, limit: 3)
            self.emit("listQuery", text: query)
            self.searchCatalog(query)
            self.renderCurrent()
        }
        listSearchBar.onClose = { [weak self] in self?.setListSearch(active: false) }
        listSearchBar.onBrowser = { [weak self] in
            guard let self else { return }
            let query = self.listUI.query.trimmingCharacters(in: .whitespacesAndNewlines)
            self.listSearchBar.blur()
            self.setListSearch(active: false)
            if !query.isEmpty {
                if let direct = BrowserAddress.directURL(from: query) {
                    BrowserRuntime.shared.open(url: direct)
                } else {
                    BrowserRuntime.shared.search(query)
                }
            } else if BrowserRuntime.shared.tabs.isEmpty {
                BrowserRuntime.shared.openNewTab()
            } else {
                BrowserRuntime.shared.restore()
            }
        }
        editBar.onRead = { [weak self] in self?.editRead() }
        editBar.onArchive = { [weak self] in self?.editArchive() }
        editBar.onDelete = { [weak self] in self?.editDelete() }
    }

    func resetList() {
        listUI = ChatListUIState()
        if table.isEditing { table.setEditing(false, animated: false) }
        listSearchBar.blur()
        listSearchBar.setActive(false)
        foldersController?.dismiss(animated: false)
    }

    /// Drops list state that no longer points at anything (last archived chat
    /// returned, folder deleted on another device).
    func normalizeListUI() {
        guard let s = snapshot else { return }
        if !s.conversations.contains(where: { $0.is_archived == true && !$0.is_request }) && !s.communities.contains(where: \.summary.is_archived) {
            listUI.archive = false; listUI.archiveRevealed = false
        }
        if !s.conversations.contains(where: \.is_request) {
            listUI.requests = false
        }
        if let folder = listUI.folder, let folders = s.folders, !folders.contains(where: { $0.id == folder }) { listUI.folder = nil }
    }

    func layoutEditBar() {
        let editing = table.isEditing && !table.isHidden
        editBar.isHidden = !editing
        let inset = Self.tabBarInset + (editing ? 64 : 0)
        if table.contentInset.bottom != inset {
            table.contentInset.bottom = inset
            table.verticalScrollIndicatorInsets.bottom = inset
        }
        editBar.frame = CGRect(x: 16, y: view.bounds.maxY - Self.tabBarInset - 60, width: view.bounds.width - 32, height: 52)
    }

    /// List-specific status line; nil keeps the connection/loading status.
    func listStatus(_ value: ChatViewState) -> String? {
        guard value.error.isEmpty, value.chatList == true || value.folders != nil else { return nil }
        if listUI.searchActive { return nil }
        if let error = value.folderError, !error.isEmpty { return error }
        if listUI.folder != nil, ChatListModel.sections(value, listUI).first?.rows.isEmpty != false {
            return Strings.ChatList.folderEmpty
        }
        return nil
    }

    func configureListNavigation(_ item: UINavigationItem, _ value: ChatViewState) {
        guard value.chatListShown else { return }
        let done = UIBarButtonItem(title: Strings.Common.done, primaryAction: UIAction { [weak self] _ in self?.setListEditing(false) })
        done.style = .done
        // The brand blue of main buttons; the bar's default tint drew the prominent «Готово» in the system's cyan.
        done.tintColor = .pairxAccentFill
        let edit = UIBarButtonItem(title: Strings.Common.edit, primaryAction: UIAction { [weak self] _ in self?.setListEditing(true) })
        // Without the list's server side the rows cannot be changed: the button waits, dimmed, in its place.
        edit.isEnabled = value.chatList == true
        edit.accessibilityLabel = Strings.ChatList.editLabel
        if listUI.requests {
            item.title = Strings.ChatList.requests
            let back = UIBarButtonItem(image: UIImage(systemName: "chevron.backward"), primaryAction: UIAction { [weak self] _ in self?.exitRequests() })
            back.accessibilityLabel = Strings.ChatList.requestsBack
            item.leftBarButtonItem = back
            item.rightBarButtonItems = []
            return
        }
        if listUI.archive {
            item.title = Strings.ChatList.archive
            let back = UIBarButtonItem(image: UIImage(systemName: "chevron.backward"), primaryAction: UIAction { [weak self] _ in self?.exitArchive() })
            back.accessibilityLabel = Strings.ChatList.backToChats
            item.leftBarButtonItem = back
            item.rightBarButtonItems = [table.isEditing ? done : edit]
            return
        }
        if listUI.searchActive { return }
        // The stories bar folds into this title (UI/Stories/StoriesBarView.swift).
        if storiesTitleShown { item.titleView = storiesTitle }
        item.leftBarButtonItem = table.isEditing ? done : edit
        if table.isEditing {
            let folders = UIBarButtonItem(title: Strings.ChatList.folders, primaryAction: UIAction { [weak self] _ in self?.presentFolders() })
            folders.accessibilityLabel = Strings.ChatList.setUpFolders
            item.rightBarButtonItems = [folders]
        }
    }

    /// `animated` false: the rows are reloaded whatever changed (a list that was not kept up while hidden).
    func rebuildList(animated: Bool = true) {
        guard let s = snapshot else { rowSwipe.close(animated: false); listSections = []; table.reloadData(); return }
        let previous = listSections
        if let forwarding {
            // Forwarding picks from every chat; archive and folders stay out of the way. A poll goes to groups only: the server refuses it in a personal chat and in Notes.
            let ids = Set(forwarding.map(String.init))
            let groupsOnly = replyPick == nil && s.messages.contains { ids.contains($0.id) && $0.poll != nil }
            // A community's chats are picked in a sheet: not for «Ответить в другом чате» nor a poll.
            let term = forwardQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let named: (String) -> Bool = { term.isEmpty || $0.localizedCaseInsensitiveContains(term) }
            let fits: (ChatListRow) -> Bool = { row in
                switch row {
                case .archive, .requests: return false
                case .savedPlaceholder: return !groupsOnly && named(Strings.ChatList.notes)
                case .chat(let c): return !c.is_request && (!groupsOnly || c.isGroup) && named(c.name)
                case .community(let c): return !groupsOnly && self.replyPick == nil && named(c.summary.title)
                default: return term.isEmpty
                }
            }
            let sections = ChatListModel.sections(s, ChatListUIState()).map { section in
                ChatListSection(title: section.title, rows: section.rows
                    + (section.title == nil ? s.conversations.filter { $0.is_archived == true }.map { .chat($0) } : []))
            }
            // The order is taken once, before the search narrows it: rows never move under the finger (PickerOrder).
            if forwardOrder.isEmpty { forwardOrder = sections.flatMap { $0.rows.map(\.key) } }
            listSections = sections.map { section in
                ChatListSection(title: section.title, rows: PickerOrder.arrange(section.rows, frozen: forwardOrder, key: \.key).filter(fits))
            }.filter { !$0.rows.isEmpty }
        } else {
            listSections = ChatListModel.sections(s, listUI, archiveHidden: archiveHidden)
        }
        let context = "\(listUI.archive)|\(listUI.requests)|\(listUI.folder ?? "")"
        defer { listContext = context }
        let shift = archiveShift
        archiveShift = 0
        if shift == 0, animated, animateList(from: previous, in: s, sameContext: context == listContext) { updateEditBar(); return }
        // Rows are reused on reload; a revealed row must not carry its offset over.
        rowSwipe.close(animated: false)
        let selected = table.isEditing ? Set((table.indexPathsForSelectedRows ?? []).compactMap { path in
            previous.indices.contains(path.section) && previous[path.section].rows.indices.contains(path.row) ? previous[path.section].rows[path.row].key : nil
        }) : []
        table.reloadData()
        if table.isEditing { reselect(selected) }
        updateEditBar()
        if shift != 0 { table.contentOffset.y += shift }
    }

    /// A chat that gets a message moves up, a new one slides in and a removed one fades out, instead of
    /// the whole list snapping to its new order. Only the plain list of one folder or the archive animates; search,
    /// forwarding, edit mode, a switch of folder and Reduce Motion reload as before. False: nothing was applied.
    private func animateList(from old: [ChatListSection], in s: ChatViewState, sameContext: Bool) -> Bool {
        let new = listSections
        guard sameContext, view.window != nil, !table.isHidden, !searching, !s.messageSearch, forwarding == nil, !listUI.searchActive,
              !table.isEditing, !UIAccessibility.isReduceMotionEnabled, !old.isEmpty, old.count == new.count,
              table.numberOfSections == old.count,
              zip(old, new).allSatisfy({ $0.title == $1.title }) else { return false }
        // The chats' first arrival (the cache read at launch, the first sync) shows them at once; only
        // a list that already had chats animates its changes (they slid down out of the Pairx row).
        guard old.contains(where: { $0.rows.contains(where: Self.isChatRow) }) else { return false }
        // The communities come in their own list, after the chats when none were cached: their first arrival shows at once too.
        let hasCommunity = { (sections: [ChatListSection]) in sections.contains { $0.rows.contains { if case .community = $0 { return true }; return false } } }
        if !hasCommunity(old), hasCommunity(new) { return false }
        var deletes: [IndexPath] = [], inserts: [IndexPath] = [], moves: [(IndexPath, IndexPath)] = []
        for (section, pair) in zip(old, new).enumerated() {
            let before = pair.0.rows.map(\.key), after = pair.1.rows.map(\.key)
            // Keys repeat only in states that never animate; a repeat would make the diff ambiguous.
            guard Set(before).count == before.count, Set(after).count == after.count,
                  table.numberOfRows(inSection: section) == before.count else { return false }
            for change in after.difference(from: before).inferringMoves() {
                switch change {
                case .remove(let offset, _, let moved):
                    if let moved { moves.append((IndexPath(row: offset, section: section), IndexPath(row: moved, section: section))) }
                    else { deletes.append(IndexPath(row: offset, section: section)) }
                case .insert(let offset, _, let moved):
                    if moved == nil { inserts.append(IndexPath(row: offset, section: section)) }
                }
            }
        }
        // An open swipe stays while its row stays where it is.
        if !(deletes.isEmpty && inserts.isEmpty && moves.isEmpty) { rowSwipe.close(animated: true) }
        table.performBatchUpdates {
            table.deleteRows(at: deletes, with: .fade)
            table.insertRows(at: inserts, with: .fade)
            for (from, to) in moves { table.moveRow(at: from, to: to) }
        }
        // The rows that stayed take their new text, badge and time in place.
        if let visible = table.indexPathsForVisibleRows, !visible.isEmpty { table.reconfigureRows(at: visible) }
        return true
    }

    private static func isChatRow(_ row: ChatListRow) -> Bool {
        switch row {
        case .chat, .community: return true
        default: return false
        }
    }

    func updateListChrome(_ value: ChatViewState) {
        let listVisible = value.selected == nil && !value.messageSearch && forwarding == nil
        let headerVisible = listVisible && value.chatListShown && !listUI.archive && !listUI.requests
        if headerVisible != listHeaderVisible { listHeaderVisible = headerVisible; view.setNeedsLayout() }
        listSearchBar.isHidden = !headerVisible
        if !headerVisible && listUI.searchActive { listSearchBar.blur() }
        if headerVisible && listUI.searchActive {
            // Telegram shows search feedback in the results area, not in the header.
            let term = listUI.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let error = value.listSearch?.error ?? ""
            let nothing = error.isEmpty && !term.isEmpty && value.listSearch?.busy != true && ChatListModel.sections(value, listUI).isEmpty
            searchEmpty.show(!error.isEmpty ? error : nothing ? Strings.ChatList.noResults : "", nothingFound: nothing, dark: value.dark)
            if table.backgroundView !== searchEmpty { table.backgroundView = searchEmpty }
        } else if table.backgroundView != nil {
            table.backgroundView = nil
        }
        let folders = value.folders ?? []
        // Tabs keep their place while search is open; they only fade out.
        let showTabs = listVisible && !listUI.archive && !listUI.requests && !folders.isEmpty
        if showTabs {
            var tabs = [ChatFolderTabsView.Tab(id: nil, title: Strings.ChatList.allChats, unread: ChatListModel.unreadChats(value, folder: nil))]
            tabs += folders.map { ChatFolderTabsView.Tab(id: $0.id, title: $0.name, unread: ChatListModel.unreadChats(value, folder: $0)) }
            folderTabs.update(tabs: tabs, selected: listUI.folder)
        }
        // Leaving the list (a chat, the archive, search) keeps the order dragged so far, as «Готово» would.
        if !showTabs || listUI.searchActive, folderTabs.reordering { folderTabs.setReordering(false) }
        if showTabs != folderTabsVisible { folderTabsVisible = showTabs; view.setNeedsLayout() }
        folderTabs.isHidden = !showTabs
        if !listVisible && table.isEditing { table.setEditing(false, animated: false) }
        foldersController?.update(folders: folders, conversations: value.folderEntries, error: value.folderError ?? "")
    }

    // MARK: - Rows

    func listRow(_ indexPath: IndexPath) -> ChatListRow? {
        guard listSections.indices.contains(indexPath.section) else { return nil }
        let rows = listSections[indexPath.section].rows
        return rows.indices.contains(indexPath.row) ? rows[indexPath.row] : nil
    }

    func listCell(_ tableView: UITableView, _ indexPath: IndexPath, _ s: ChatViewState) -> UITableViewCell {
        guard let row = listRow(indexPath) else { return UITableViewCell() }
        // «Все приложения» and «Показать ещё»: accent text centred in the row, in the system's content configuration.
        func more(_ title: String) -> UITableViewCell {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = .clear
            var content = UIListContentConfiguration.cell()
            content.text = title
            content.textProperties.color = .pairxAccent
            content.textProperties.alignment = .center
            cell.contentConfiguration = content
            cell.accessibilityTraits = .button
            return cell
        }
        if case .moreApps = row { return more(Strings.ChatList.allApps) }
        if case .moreHits = row { return more(s.listSearch?.busy == true ? Strings.Common.loading : Strings.Common.showMore) }
        let cell = tableView.dequeueReusableCell(withIdentifier: ChatListCell.reuseId, for: indexPath) as! ChatListCell
        let me = Int(s.selfID)
        cell.accessibilityCustomActions = nil
        switch row {
        case .requests(let req):
            cell.configureRequests(count: req.count, names: req.names, lastAt: req.lastAt.map { Date(timeIntervalSince1970: $0) })
        case .archive(let archive):
            cell.configureArchive(count: archive.count, unread: archive.unread, names: archive.names,
                                  lastAt: archive.lastAt.map { Date(timeIntervalSince1970: $0) }, hidden: archiveHidden)
            cell.accessibilityCustomActions = swipeActions(indexPath).trailing.map { option in
                UIAccessibilityCustomAction(name: Strings.ChatList.archiveAction(option.title)) { _ in option.handler(); return true }
            }
        case .savedPlaceholder:
            let saved = ConversationData(id: 0, friend: ConversationFriend(id: 0, fullName: Strings.ChatList.notes), isSaved: true)
            cell.configure(item: .dm(saved), isOnline: false, currentUserId: me)
        case .chat(let c):
            if let data = presentations[c.id] { cell.configure(item: .dm(data), isOnline: false, currentUserId: me) }
            // The swipe's options for VoiceOver, which cannot swipe a row: its rotor's actions.
            let options = swipeActions(indexPath)
            cell.accessibilityCustomActions = (options.leading + options.trailing).map { option in
                UIAccessibilityCustomAction(name: option.title) { _ in option.handler(); return true }
            }
            if !c.isGroup, !c.is_saved, !tableView.isEditing, forwarding == nil, let ring = storyRing?(c.peer_id) {
                cell.storyRing = ring
                cell.onStoryAvatar = { [weak self] in self?.onStoryAvatar?(c.peer_id) }
                // The ring's tap, for VoiceOver, which reaches the row as a whole.
                let stories = UIAccessibilityCustomAction(name: Strings.ChatList.openStories) { [weak self] _ in self?.onStoryAvatar?(c.peer_id); return true }
                cell.accessibilityCustomActions = [stories] + (cell.accessibilityCustomActions ?? [])
            }
        case .community(let c):
            cell.configureCommunity(c.summary, photoURL: c.photo, activity: c.activity)
            let options = swipeActions(indexPath)
            cell.accessibilityCustomActions = (options.leading + options.trailing).map { option in
                UIAccessibilityCustomAction(name: option.title) { _ in option.handler(); return true }
            }
        case .findCommunity(let name):
            cell.configureFindCommunity(name: name)
        case .browserMatch(let match):
            cell.configureBrowserMatch(match, favicon: BrowserRuntime.shared.favicon(forHost: match.host))
        case .browserSearch(let query):
            cell.configureBrowserSearch(query: query, directURL: BrowserAddress.directURL(from: query), engineTitle: BrowserRuntime.shared.searchEngine?.title)
        case .person(let person):
            // A stranger is shown by the username; a tap opens their page (PersonProfile).
            let handle = person.username.map { "@" + $0 }.flatMap { $0 == person.name ? nil : $0 }
            let data = ConversationData(id: Int(person.id) ?? 0, friend: ConversationFriend(id: Int(person.id) ?? 0, fullName: person.name),
                                        lastMessageText: handle ?? Strings.Group.openProfile)
            cell.configure(item: .dm(data), isOnline: false, currentUserId: me, found: true)
        case .hit(let hit, let c):
            if let space = hit.space_id, c == nil {
                // In a community's channel: the community's photo, and both names, the community's first.
                let title = [hit.space_title, hit.section_name].compactMap { $0 }.joined(separator: " · ")
                let seed = UIAvatarView.colorSeed(id: space, name: hit.space_title ?? "")
                let photo = snapshot?.communities.first { $0.summary.id == space }?.photo
                let data = ConversationData(id: seed, friend: ConversationFriend(id: seed, fullName: title, avatarUrl: photo), lastMessageText: hit.text,
                                            lastMessageAt: Self.isoFormatter.string(from: Date(timeIntervalSince1970: hit.created_at)))
                cell.configure(item: .dm(data), isOnline: false, currentUserId: me, found: true)
                cell.squarePhoto()
                break
            }
            guard let c, let base = presentations[c.id] else { break }
            // The found message replaces the preview; unread state belongs to the chat row.
            let data = ConversationData(id: base.id, friend: base.friend, lastMessageText: hit.text,
                                        lastMessageAt: Self.isoFormatter.string(from: Date(timeIntervalSince1970: hit.created_at)),
                                        isSaved: base.isSaved)
            cell.configure(item: .dm(data), isOnline: false, currentUserId: me, found: true)
        case .app(let app):
            // An app reads like a found chat: its letter square, name, and the line the catalog shows.
            // The app's colour by its name, as its icon in the catalog and in the chat (AppIconView).
            let seed = UIAvatarView.colorSeed(id: nil, name: app.name)
            let data = ConversationData(id: seed, friend: ConversationFriend(id: seed, fullName: app.name),
                                        lastMessageText: app.summary ?? app.category_title ?? Strings.ChatList.app)
            cell.configure(item: .dm(data), isOnline: false, currentUserId: me, found: true)
            // An official app by its blue seal, as in the catalog, instead of «Zeyt ✓».
            if app.isOfficial { cell.prefixPreview(symbol: "checkmark.seal.fill", color: .systemBlue) }
        case .pairx:
            // In the chats it carries the scanner button; among the search's results it reads as an app.
            let search = listUI.searchActive
            cell.configurePairx(scanner: !search, pinned: !search)
            cell.onScan = search ? nil : { [weak self] in self?.openPairx("scan") }
            let options = swipeActions(indexPath)
            cell.accessibilityCustomActions = (search ? [] : [UIAccessibilityCustomAction(name: Strings.Study.openScanner) { [weak self] _ in self?.openPairx("scan"); return true }])
                + options.trailing.map { option in UIAccessibilityCustomAction(name: option.title) { _ in option.handler(); return true } }
        case .chatApp(let app):
            let line = app.summary.flatMap { $0.isEmpty ? nil : $0 } ?? app.publisher.map { Strings.Apps.appBy($0) } ?? Strings.ChatList.app
            cell.configureChatApp(name: app.title, line: line, official: app.isOfficial)
            if let hash = app.icon {
                Task { @MainActor [weak cell, weak self] in
                    guard let image = await AppsRuntime.shared.icon(hash), let cell, let self,
                          case .chatApp(let shown)? = self.listRow(tableView.indexPath(for: cell) ?? indexPath), shown.id == app.id else { return }
                    cell.setAppIcon(image)
                }
            }
            let options = swipeActions(indexPath)
            cell.accessibilityCustomActions = options.trailing.map { option in UIAccessibilityCustomAction(name: option.title) { _ in option.handler(); return true } }
        case .moreHits, .moreApps:
            break
        }
        cell.showsSeparator = indexPath.row < listSections[indexPath.section].rows.count - 1
        return cell
    }

    func listDidSelect(_ tableView: UITableView, _ indexPath: IndexPath) {
        if rowSwipe.isOpen { tableView.deselectRow(at: indexPath, animated: false); rowSwipe.close(animated: true); return }
        guard let row = listRow(indexPath) else { return }
        if tableView.isEditing {
            if !Self.chosen(row) { tableView.deselectRow(at: indexPath, animated: false) }
            updateEditBar()
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        if let forwarding {
            // «Ответить в другом чате»: the chat picked opens with the reply ready (PairxChatController+Quotes.swift).
            if let pick = replyPick, let message = forwarding.first {
                switch row {
                case .chat(let c): pickedReplyChat(c.id, message: message, pick: pick)
                case .savedPlaceholder: pickedReplyChat("", message: message, pick: pick)
                default: return
                }
                self.forwarding = nil; renderCurrent(); return
            }
            switch row {
            case .chat(let c): emit("forward", id: forwarding.map(String.init).joined(separator: ","), text: c.id)
            case .savedPlaceholder: emit("forward", id: forwarding.map(String.init).joined(separator: ","), text: "")
            // A community: its chats in a sheet over the open chat (ChatHostController+Forward.swift).
            case .community(let c): emit("forwardSpace", id: forwarding.map(String.init).joined(separator: ","), text: c.summary.id)
            default: return
            }
            self.forwarding = nil; renderCurrent(); return
        }
        switch row {
        case .requests:
            listUI.requests = true
            slideList(forward: true)
            renderCurrent()
            table.setContentOffset(CGPoint(x: 0, y: -table.contentInset.top), animated: false)
        case .archive:
            listUI.archive = true
            slideList(forward: true)
            renderCurrent()
            table.setContentOffset(CGPoint(x: 0, y: -table.contentInset.top), animated: false)
        case .savedPlaceholder: emit("openSaved")
        case .chat(let c): emit("open", id: c.id)
        case .community(let c): emit("openSpace", id: c.summary.id)
        case .findCommunity(let name): emit("findSpace", text: name)
        case .person(let person): emit("createPerson", id: person.id)
        case .hit(let hit, _): emit("openMessage", id: hit.id, text: hit.conversation_id)
        case .moreHits: emit("listSearchMore")
        case .app(let app): onCatalog?(app, listUI.query)
        case .moreApps: onCatalog?(nil, listUI.query)
        case .pairx: openPairx(nil)
        case .chatApp(let app): openChatApp(app.id)
        case .browserMatch(let match):
            listSearchBar.blur()
            setListSearch(active: false)
            BrowserRuntime.shared.open(url: match.url)
        case .browserSearch(let query):
            listSearchBar.blur()
            setListSearch(active: false)
            if let direct = BrowserAddress.directURL(from: query) {
                BrowserRuntime.shared.open(url: direct)
            } else {
                BrowserRuntime.shared.search(query)
            }
        }
    }

    /// A mini app from its row in the chats: the person's own context, as from «Приложения» (AppsRuntime.open).
    func openChatApp(_ id: String) {
        rowSwipe.close(animated: true)
        AppsRuntime.shared.open(appID: id, dark: snapshot?.dark == true, from: self)
    }

    /// Takes an app out of the chats; the service's words if it could not.
    func removeChatApp(_ id: String) {
        Task { @MainActor [weak self] in
            if let problem = await AppsRuntime.shared.setInChats(id, false) { self?.showListProblem(problem) }
        }
    }

    private func showListProblem(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
        present(alert, animated: true)
    }

    /// The mini app Pairx, with a start parameter (`scan`) or on its home (AppPairx.swift).
    func openPairx(_ start: String?) {
        rowSwipe.close(animated: true)
        PairxEntry.shared.open?(start)
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        if tableView.isEditing { updateEditBar() }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard !searching, listSections.indices.contains(section) else { return nil }
        return listSections[section].title
    }

    func tableView(_ tableView: UITableView, willDisplayHeaderView header: UIView, forSection section: Int) {
        guard let header = header as? UITableViewHeaderFooterView else { return }
        var background = UIBackgroundConfiguration.listPlainHeaderFooter()
        background.backgroundColor = view.backgroundColor
        header.backgroundConfiguration = background
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        guard !searching, listManageable, !listUI.searchActive, let row = listRow(indexPath) else { return false }
        return Self.chosen(row)
    }

    // MARK: - Swipe actions

    /// The shell's page scroller would take every horizontal pan first, so the
    /// row actions never appeared. A horizontal swipe over the
    /// list belongs to the chat rows; tabs still switch from the tab bar.
    func linkPagerToRowSwipes() {
        guard linkedPager == nil, view.window != nil else { return }
        var ancestor = view.superview
        while let current = ancestor {
            if let pager = current as? UIScrollView, pager.isPagingEnabled, pager !== table {
                pager.panGestureRecognizer.require(toFail: rowSwipe.recognizer)
                linkedPager = pager
                return
            }
            ancestor = current.superview
        }
    }

    // UIKit's own row swipe stays off: ChatRowSwipe owns horizontal swipes.
    func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        UISwipeActionsConfiguration(actions: [])
    }
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        UISwipeActionsConfiguration(actions: [])
    }

    /// Options and theme colours (itemDisclosureActions): swipe
    /// right — pin; swipe left — mute, delete, archive.
    func swipeActions(_ path: IndexPath) -> (leading: [ChatSwipeAction], trailing: [ChatSwipeAction]) {
        guard !searching, !listUI.searchActive, forwarding == nil else { return ([], []) }
        let dark = snapshot?.dark == true
        let hex = { (value: UInt32) in UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1) }
        let constructive = hex(dark ? 0x08a723 : 0x00c900), inactive = hex(dark ? 0x666666 : 0xbcbcc3)
        let neutral = hex(dark ? 0xcd7800 : 0xf09a37), destructive = hex(dark ? 0xc70c0c : 0xff3824)
        // The archive row: swiped left it hides; pulled out while hidden, it can be pinned back.
        // The choice stays on this device, so it needs no connection.
        if case .archive? = listRow(path) {
            let hidden = archiveHidden
            let toggle = ChatSwipeAction(title: hidden ? Strings.ChatList.pin : Strings.ChatList.hide, icon: hidden ? "pin.fill" : "eye.slash.fill",
                                         color: hidden ? constructive : inactive) { [weak self] in self?.setArchiveHidden(!hidden) }
            return ([], [toggle])
        }
        // Pairx's row is this device's choice, as the archive's: it goes with a swipe and comes back from Pairx's menu.
        if case .pairx? = listRow(path) {
            let remove = ChatSwipeAction(title: Strings.Study.remove, icon: "eye.slash.fill", color: inactive) { PairxEntry.shared.setInChats(false) }
            return ([], [remove])
        }
        if case .chatApp(let app)? = listRow(path) {
            let remove = ChatSwipeAction(title: Strings.Study.remove, icon: "minus.circle.fill", color: inactive) { [weak self] in self?.removeChatApp(app.id) }
            return ([], [remove])
        }
        if listManageable, case .community(let community)? = listRow(path) {
            let s = community.summary
            let pin = ChatSwipeAction(title: s.is_pinned ? Strings.ChatList.unpin : Strings.ChatList.pin, icon: s.is_pinned ? "pin.slash.fill" : "pin.fill", color: constructive) { [weak self] in
                self?.emit("pinSpace", id: s.id, text: s.is_pinned ? "false" : "true")
            }
            let mute = ChatSwipeAction(title: s.is_muted ? Strings.ChatList.unmuteShort : Strings.ChatList.muteShort, icon: s.is_muted ? "bell.fill" : "bell.slash.fill", color: neutral) { [weak self] in
                self?.emit("muteSpace", id: s.id, text: s.is_muted ? "false" : "true")
            }
            let leave = ChatSwipeAction(title: Strings.ChatList.leave, icon: "rectangle.portrait.and.arrow.right", color: destructive) { [weak self] in
                guard let self else { return }
                self.confirmLeaveSpace(s, source: self.table)
            }
            let archive = ChatSwipeAction(title: s.is_archived ? Strings.ChatList.unarchiveShort : Strings.ChatList.archiveShort, icon: s.is_archived ? "tray.and.arrow.up.fill" : "archivebox.fill", color: inactive) { [weak self] in
                self?.emit("archiveSpace", id: s.id, text: s.is_archived ? "false" : "true")
            }
            return ([pin], [mute, leave, archive])
        }
        guard listManageable, let c = listRow(path)?.conversation else { return ([], []) }
        if c.is_request {
            let delete = ChatSwipeAction(title: Strings.Chat.requestDelete, icon: "trash.fill", color: destructive) { [weak self] in
                guard let self else { return }
                let alert = UIAlertController(title: Strings.Chat.requestDeleteTitle, message: Strings.Chat.requestDeleteNote, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
                alert.addAction(UIAlertAction(title: Strings.Chat.requestDelete, style: .destructive) { [weak self] _ in
                    self?.emit("requestDecline", id: c.id, text: "delete")
                })
                self.ask(alert)
            }
            return ([], [delete])
        }
        let pinned = c.is_pinned == true
        let pin = ChatSwipeAction(title: pinned ? Strings.ChatList.unpin : Strings.ChatList.pin, icon: pinned ? "pin.slash.fill" : "pin.fill", color: constructive) { [weak self] in
            self?.emit("pinChat", id: c.id, text: pinned ? "false" : "true")
        }
        guard !c.is_saved else { return ([pin], []) }
        let muted = c.is_muted == true
        let mute = ChatSwipeAction(title: muted ? Strings.ChatList.unmuteShort : Strings.ChatList.muteShort, icon: muted ? "bell.fill" : "bell.slash.fill", color: neutral) { [weak self] in
            self?.emit("muteChat", id: c.id, text: muted ? "false" : "true")
        }
        let delete = ChatSwipeAction(title: Strings.Common.delete, icon: "trash.fill", color: destructive) { [weak self] in
            guard let self else { return }
            self.confirmDeleteChat(c, source: self.table)
        }
        let archived = c.is_archived == true
        let archive = ChatSwipeAction(title: archived ? Strings.ChatList.unarchiveShort : Strings.ChatList.archiveShort, icon: archived ? "tray.and.arrow.up.fill" : "archivebox.fill", color: inactive) { [weak self] in
            self?.emit("archiveChat", id: c.id, text: archived ? "false" : "true")
        }
        // Swipe right only pins; read state stays in the context menu and edit mode.
        return ([pin], [mute, delete, archive])
    }

    // MARK: - Context menu

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        if !tableView.isEditing, !searching, forwarding == nil, case .pairx? = listRow(indexPath) {
            let inChats = PairxEntry.shared.inChats
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: Strings.Common.open, image: UIImage(systemName: "arrow.up.forward.app")) { _ in self?.openPairx(nil) },
                    UIAction(title: Strings.Study.scanner, image: UIImage(systemName: "qrcode.viewfinder")) { _ in self?.openPairx("scan") },
                    UIAction(title: inChats ? Strings.Study.removeFromChats : Strings.Study.addToChats, image: UIImage(systemName: inChats ? "minus.circle" : "plus.bubble")) { _ in
                        PairxEntry.shared.setInChats(!inChats)
                    },
                ])
            }
        }
        if !tableView.isEditing, !searching, forwarding == nil, case .chatApp(let app)? = listRow(indexPath) {
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: Strings.Common.open, image: UIImage(systemName: "arrow.up.forward.app")) { _ in self?.openChatApp(app.id) },
                    UIAction(title: Strings.Apps.removeFromChats, image: UIImage(systemName: "minus.circle"), attributes: .destructive) { _ in self?.removeChatApp(app.id) },
                ])
            }
        }
        if !tableView.isEditing, listManageable, !searching, case .community(let community)? = listRow(indexPath) {
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                return UIMenu(children: self.communityMenu(community.summary, source: tableView.cellForRow(at: indexPath)))
            }
        }
        // A chat's row is looked into instead (ChatPeek.swift): the preview carries the row's actions under it.
        return nil
    }

    /// A chat row's actions, under its preview (ChatPeek.swift): pin, sound, read, archive, folders and delete.
    func chatPeekItems(_ c: PairxConversation, source: UIView?) -> [ChatPeekController.Item] {
        var items: [ChatPeekController.Item] = []
        func add(_ title: String, _ symbol: String, destructive: Bool = false, _ run: @escaping () -> Void) {
            items.append(.init(action: ChatContextAction(title: title, image: UIImage(systemName: symbol), isDestructive: destructive, handler: run)))
        }
        let pinned = c.is_pinned == true
        add(pinned ? Strings.ChatList.unpin : Strings.ChatList.pin, pinned ? "pin.slash" : "pin") { [weak self] in
            self?.emit("pinChat", id: c.id, text: pinned ? "false" : "true")
        }
        if !c.is_saved {
            let muted = c.is_muted == true, archived = c.is_archived == true, unread = ChatListModel.isUnread(c)
            add(muted ? Strings.ChatList.unmute : Strings.ChatList.mute, muted ? "bell" : "bell.slash") { [weak self] in
                self?.emit("muteChat", id: c.id, text: muted ? "false" : "true")
            }
            add(unread ? Strings.ChatList.markRead : Strings.ChatList.markUnread, unread ? "checkmark.message" : "message.badge") { [weak self] in
                self?.emit(unread ? "readChat" : "unreadChat", id: c.id, text: unread ? "" : "true")
            }
            add(archived ? Strings.ChatList.unarchive : Strings.ChatList.archiveLong, archived ? "tray.and.arrow.up" : "archivebox") { [weak self] in
                self?.emit("archiveChat", id: c.id, text: archived ? "false" : "true")
            }
        }
        items.append(.init(action: ChatContextAction(title: Strings.ChatList.addToFolder, image: UIImage(systemName: "folder.badge.plus"), isDestructive: false) {},
                           submenu: { [weak self] in self?.folderActions(for: c.id) ?? [] }))
        if !c.is_saved {
            add(Strings.Common.delete, "trash", destructive: true) { [weak self] in self?.confirmDeleteChat(c, source: source) }
        }
        return items
    }

    /// «Добавить в папку» in a chat's preview: each folder ticked when the chat is in it, and a new folder with it.
    private func folderActions(for id: String) -> [ChatContextAction] {
        let folders = snapshot?.folders ?? []
        var actions: [ChatContextAction] = folders.map { folder in
            let inside = shows(id, in: folder)
            // A folder cannot become empty; delete it from the folder settings instead.
            let locked = inside && folder.rules.kinds.isEmpty && folder.conversation_ids == [id]
            var action = ChatContextAction(title: folder.name, image: UIImage(systemName: inside ? "checkmark" : "folder"), isDestructive: false) { [weak self] in
                self?.toggle(chat: id, in: folder.id)
            }
            action.isEnabled = !locked
            return action
        }
        var new = ChatContextAction(title: Strings.ChatList.newFolder, image: UIImage(systemName: "folder.badge.plus"), isDestructive: false) { [weak self] in
            self?.presentFolders(newWith: id)
        }
        new.isEnabled = folders.count < 10
        actions.append(new)
        return actions
    }

    /// A community's row as a chat's: pin, sound, archive and folders; leaving it in place of deleting.
    private func communityMenu(_ s: SpaceSummary, source: UIView?) -> [UIMenuElement] {
        let unread = snapshot?.spaceRead == true && (s.unread || s.unread_mentions > 0)
        let read: [UIMenuElement] = !unread ? [] : [UIAction(title: Strings.ChatList.markRead, image: UIImage(systemName: "checkmark.message")) { [weak self] _ in
            self?.emit("readSpace", id: s.id)
        }]
        return read + [
            UIAction(title: s.is_pinned ? Strings.ChatList.unpin : Strings.ChatList.pin, image: UIImage(systemName: s.is_pinned ? "pin.slash" : "pin")) { [weak self] _ in
                self?.emit("pinSpace", id: s.id, text: s.is_pinned ? "false" : "true")
            },
            UIAction(title: s.is_muted ? Strings.ChatList.unmute : Strings.ChatList.mute, image: UIImage(systemName: s.is_muted ? "bell" : "bell.slash")) { [weak self] _ in
                self?.emit("muteSpace", id: s.id, text: s.is_muted ? "false" : "true")
            },
            UIAction(title: s.is_archived ? Strings.ChatList.unarchive : Strings.ChatList.archiveLong, image: UIImage(systemName: s.is_archived ? "tray.and.arrow.up" : "archivebox")) { [weak self] _ in
                self?.emit("archiveSpace", id: s.id, text: s.is_archived ? "false" : "true")
            },
            folderSubmenu(for: s.id),
            UIMenu(options: .displayInline, children: [
                UIAction(title: Strings.ChatList.leaveCommunity, image: UIImage(systemName: "rectangle.portrait.and.arrow.right"), attributes: .destructive) { [weak self] _ in
                    self?.confirmLeaveSpace(s, source: source)
                },
            ]),
        ]
    }

    /// A question asked again while the last one still goes away.
    private func ask(_ alert: UIAlertController) { whenFree { [weak self] in self?.present(alert, animated: true) } }

    func confirmLeaveSpace(_ s: SpaceSummary, source: UIView?) {
        let store = ChatRuntime.shared.session?.store
        // The row does not tell the owner from an admin: the community is read first, so that its owner knows what becomes of it.
        if let known = store?.space(s.id), known.isOwner { askLeaveSpace(s, note: known.leaveNote, source: source); return }
        guard let store, s.rights == SpaceRights.all else { askLeaveSpace(s, note: Strings.ChatList.leaveCommunityNote, source: source); return }
        Task { @MainActor [weak self] in
            let space = try? await store.loadSpace(s.id)
            let owner = space.map(\.isOwner) ?? true
            self?.askLeaveSpace(s, note: owner ? space?.leaveNote ?? Strings.Space.leaveOwnerNote : Strings.ChatList.leaveCommunityNote, source: source)
        }
    }

    private func askLeaveSpace(_ s: SpaceSummary, note: String, source: UIView?) {
        let alert = UIAlertController(title: Strings.ChatList.leaveNamed(s.title), message: note, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: Strings.ChatList.leaveCommunity, style: .destructive) { [weak self] _ in self?.emit("leaveSpace", id: s.id) })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = source ?? view
        ask(alert)
    }

    private func folderSubmenu(for id: String) -> UIMenu {
        let folders = snapshot?.folders ?? []
        var items: [UIMenuElement] = folders.map { folder in
            let inside = shows(id, in: folder)
            // A folder cannot become empty; delete it from the folder settings instead.
            let locked = inside && folder.rules.kinds.isEmpty && folder.conversation_ids == [id]
            return UIAction(title: folder.name, image: UIImage(systemName: "folder"), attributes: locked ? .disabled : [], state: inside ? .on : .off) { [weak self] _ in
                self?.toggle(chat: id, in: folder.id)
            }
        }
        items.append(UIAction(title: Strings.ChatList.newFolder, image: UIImage(systemName: "folder.badge.plus"), attributes: folders.count >= 10 ? .disabled : []) { [weak self] _ in
            self?.presentFolders(newWith: id)
        })
        return UIMenu(title: Strings.ChatList.addToFolder, image: UIImage(systemName: "folder.badge.plus"), children: items)
    }

    /// The folder's type of a chat or community of the list; nil when it has none.
    private func folderKind(of id: String) -> (kind: FolderKind?, archived: Bool) {
        guard let entry = snapshot?.folderEntries.first(where: { $0.id == id }) else { return (nil, false) }
        return (entry.kind == "community" ? .communities : entry.folderKind, entry.is_archived == true)
    }
    /// The chat is in the folder by hand or by its type, the muted and read flags aside: «Добавить в папку» speaks of
    /// what the folder holds, not of what it shows now.
    private func shows(_ id: String, in folder: ChatViewState.Folder) -> Bool {
        let (kind, archived) = folderKind(of: id)
        return folder.membership.contains(id: id, kind: kind, muted: false, unread: true, archived: archived)
    }
    /// A chat goes in by hand, and one in by its type is left out by hand.
    private func toggle(chat id: String, in folderID: String) {
        guard let folder = snapshot?.folders?.first(where: { $0.id == folderID }) else { return }
        var ids = folder.conversation_ids
        var rules = folder.rules
        let (kind, archived) = folderKind(of: id)
        let byType = kind.map { rules.kinds.contains($0) && !(rules.exclude_archived && archived) } == true
        if shows(id, in: folder) {
            ids.removeAll { $0 == id }
            if byType, !rules.exclude_ids.contains(id) { rules.exclude_ids.append(id) }
        } else {
            rules.exclude_ids.removeAll { $0 == id }
            if !byType { ids.append(id) }
        }
        guard !ids.isEmpty || !rules.kinds.isEmpty, ids.count <= 100, rules.exclude_ids.count <= 100 else { return }
        emit("saveFolder", id: folder.id, text: chatFolderJSON(id: folder.id, name: folder.name, ids: ids, excludeMuted: folder.exclude_muted,
                                                              excludeRead: folder.exclude_read, rules: rules))
    }

    func confirmDeleteChat(_ c: PairxConversation, source: UIView?) {
        // A group is left; its owner may also delete it for everyone.
        if c.isGroup {
            let owner = c.role == "owner"
            let alert = UIAlertController(title: Strings.ChatList.leaveGroupNamed(c.name),
                                          message: owner ? Strings.ChatList.ownerNoteDelete : Strings.ChatList.rejoinNote,
                                          preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: Strings.ChatList.leaveGroup, style: .destructive) { [weak self] _ in self?.emit("deleteChat", id: c.id, text: "me") })
            if owner { alert.addAction(UIAlertAction(title: Strings.ChatList.deleteGroupForAll, style: .destructive) { [weak self] _ in self?.emit("deleteChat", id: c.id, text: "all") }) }
            alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
            alert.popoverPresentationController?.sourceView = source ?? view
            ask(alert)
            return
        }
        let alert = UIAlertController(title: Strings.ChatList.deleteChatWith(c.name), message: Strings.ChatList.deleteHistoryNote, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: Strings.ChatList.deleteForMe, style: .destructive) { [weak self] _ in self?.emit("deleteChat", id: c.id, text: "me") })
        alert.addAction(UIAlertAction(title: Strings.ChatList.deleteForBoth, style: .destructive) { [weak self] _ in self?.emit("deleteChat", id: c.id, text: "all") })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = source ?? view
        ask(alert)
    }

    // MARK: - Search, archive, folders

    /// Activation: the header slides away, the field springs under
    /// the status bar and results cross-fade in; closing reverses it.
    func setListSearch(active: Bool) {
        guard listUI.searchActive != active else { return }
        if active && table.isEditing { setListEditing(false) }
        listUI.searchActive = active
        if !active {
            listUI.query = ""
            listUI.browserMatches = []
            emit("listQuery", text: "")
            searchCatalog("")
            listSearchBar.blur()
        }
        UIView.transition(with: table, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.renderCurrent() }
        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.listSearchBar.setActive(active)
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
            self.table.contentOffset.y = -self.table.contentInset.top
            self.layoutListHeader()
        }
        if active { listSearchBar.focus() }
    }

    /// The catalog answers the same words as the chats, after the typing settles; two letters at least.
    func searchCatalog(_ query: String) {
        catalogSearch?.cancel()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2, forwarding == nil, let backend = AppsRuntime.shared.backend else {
            if !listUI.apps.isEmpty { listUI.apps = []; listUI.moreApps = false }
            return
        }
        catalogSearch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            let page = try? await backend.catalog(query: term, category: nil, offset: 0)
            guard !Task.isCancelled, let self, self.listUI.searchActive,
                  self.listUI.query.trimmingCharacters(in: .whitespacesAndNewlines) == term else { return }
            self.listUI.apps = page?.apps ?? []
            self.listUI.moreApps = page?.next != nil
            self.renderCurrent()
        }
    }

    // MARK: - Collapsing header

    /// The stories strip's full height while the list can show it (not while searching, editing or forwarding).
    var storiesHeight: CGFloat {
        storiesStrip != nil && listHeaderVisible && !listUI.searchActive && !listUI.archive && !table.isEditing && forwarding == nil ? StoriesBarView.height : 0
    }
    private var storiesInset: CGFloat { storiesExpanded ? storiesHeight : 0 }

    /// Top content inset: navigation bar, then the open stories strip, the search slot and folder tabs.
    func listContentTop() -> CGFloat {
        let base = status.frame.maxY + 4
        if chatSearchActive { return view.safeAreaInsets.top + 8 + ChatListSearchBar.height + 8 }
        guard listHeaderVisible else { return base + listPlayerRoom }
        if listUI.searchActive { return view.safeAreaInsets.top + 8 + ChatListSearchBar.height + 8 + listPlayerRoom }
        return base + storiesInset + ChatListSearchBar.slotHeight + (folderTabsVisible ? 44 : 0) + listPlayerRoom
    }

    /// Opens or puts away the stories strip: only the inset changes, the content stays where it is on screen.
    func setStoriesExpanded(_ value: Bool) {
        guard storiesExpanded != value else { return }
        storiesExpanded = value
        let top = listContentTop()
        table.contentInset.top = top
        table.verticalScrollIndicatorInsets.top = top
        layoutListHeader()
    }

    /// Positions the search field and tabs from the list offset: the first 60pt of scrolling collapse
    /// the field, then the tabs stay pinned under the navigation bar.
    func layoutListHeader() {
        let width = view.bounds.width
        let base = status.frame.maxY + 4
        let slot = ChatListSearchBar.slotHeight
        let active = listHeaderVisible && listUI.searchActive
        let offset = table.contentOffset.y + table.contentInset.top
        // Stories sit over everything, hidden: pulling the list down draws them out from under the title; once open,
        // the first scroll of the list puts them away again.
        let storyHeight = storiesHeight
        let shown = storyHeight == 0 ? 0 : storiesExpanded ? max(0, min(storyHeight - offset, storyHeight)) : max(0, min(-offset, storyHeight))
        // The strip lies where it ends up; the pull's progress moves its circles (out of the title's faces) instead of
        // sliding a clipped picture.
        let progress = storyHeight > 0 ? shown / storyHeight : 0
        storiesHost.frame = CGRect(x: 0, y: base, width: width, height: StoriesBarView.height)
        storiesHost.isHidden = progress == 0
        storiesStrip?.frame = storiesHost.bounds
        storiesTitle.setMorph(progress)
        if let strip = storiesStrip { strip.morph(progress, faces: progress > 0 ? storiesTitle.faceFrames(in: strip) : [:]) }
        let collapse = listHeaderVisible && !active ? max(0, min(offset - storiesInset, slot)) : 0
        let fraction = collapse / slot
        let barBottom = active
            ? view.safeAreaInsets.top + 8 + ChatListSearchBar.height
            : base + shown + slot - 8 - collapse - 8 * fraction
        listSearchBar.frame = CGRect(x: 0, y: barBottom - ChatListSearchBar.height, width: width, height: ChatListSearchBar.height)
        let field = ChatListSearchBar.height / slot
        listSearchBar.setExpansion(((1 - fraction) - (1 - field)) / field)
        let tabsTop = base + shown + (listHeaderVisible ? slot - collapse : 0)
        folderTabs.frame = CGRect(x: 0, y: tabsTop, width: width, height: 44)
        folderTabs.alpha = active ? 0 : 1
        let headerHidden = active || chatSearchActive
        if systemBar { syncSystemBar(animated: view.window != nil) }
        nav.alpha = headerHidden ? 0 : 1
        nav.transform = headerHidden ? CGAffineTransform(translationX: 0, y: -12) : .identity
        nav.isUserInteractionEnabled = !headerHidden
        status.alpha = headerHidden ? 0 : 1
        // What is playing follows the header as it collapses, under the tabs.
        let tabsBottom = active ? barBottom + 8 : tabsTop + (folderTabsVisible ? 44 : 0)
        placeListPlayer(top: listHeaderVisible ? tabsBottom + 2 : base)
        guard hasFloatingChrome, !table.isHidden else { return }
        let headerBottom = active ? table.contentInset.top : tabsBottom + listPlayerRoom
        // At rest the long fade keeps the first row clear; once rows scroll on under the pinned tabs, the fade shortens
        // so they are covered there as under the clock, instead of reading through the glass.
        // Once the tabs are pinned, rows pass under them as under Telegram's bar: its edge down to the tabs, then 64 pt of fade.
        let under = active ? 0 : max(0, min(1, (offset - storiesInset - slot) / 12))
        topEdgeBlur.fadeLength = 80 - 16 * under
        topEdgeBlur.solidLength = view.safeAreaInsets.top + (headerBottom - view.safeAreaInsets.top) * under
        topEdgeBlur.frame = CGRect(x: 0, y: 0, width: width, height: headerBottom + 30)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === table else { return }
        if rowSwipe.isOpen && scrollView.isDragging { rowSwipe.close(animated: true) }
        guard listHeaderVisible else { return }
        // Scrolled past the open strip: it is put away, and the top of the list is the hidden state again.
        if storiesExpanded, table.contentOffset.y + table.contentInset.top >= storiesHeight { setStoriesExpanded(false) }
        // A pull far enough to bring a hidden archive out is felt once; let go there, it comes out.
        if scrollView.isDragging, let pull = archiveRevealPull {
            let armed = -(table.contentOffset.y + table.contentInset.top) >= pull
            if armed != archivePullArmed {
                archivePullArmed = armed
                if armed { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
            }
        }
        layoutListHeader()
    }

    /// A pull past half the stories strip (or a quick one) leaves it open; a half-open strip or half-collapsed
    /// search field settles one way.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === table else { return }
        let pulledArchive = archivePullArmed
        archivePullArmed = false
        guard listHeaderVisible, !listUI.searchActive else { return }
        let slot = ChatListSearchBar.slotHeight
        let height = storiesHeight
        let now = table.contentOffset.y + table.contentInset.top
        if pulledArchive, archiveRevealPull != nil {
            // The long pull opened the stories on its way; the list settles on the archive.
            revealArchive()
            if height > 0, !storiesExpanded { setStoriesExpanded(true) }
            targetContentOffset.pointee.y = -table.contentInset.top
            return
        }
        if height > 0, !storiesExpanded, now < 0, -now > height * 0.5 || (velocity.y < -0.3 && -now > 24) {
            setStoriesExpanded(true)
            UISelectionFeedbackGenerator().selectionChanged()
            targetContentOffset.pointee.y = -table.contentInset.top
            return
        }
        let target = targetContentOffset.pointee.y + table.contentInset.top
        // An open strip that would stay partly out settles: an upward move puts it away even when the list is too short
        // to scroll (it then slides up with the bounce), otherwise it opens fully.
        if storiesExpanded, height > 0, target < height {
            if velocity.y > 0.2 || now > height * 0.4 || target > height / 2 {
                setStoriesExpanded(false)
                targetContentOffset.pointee.y = max(0, target - height) - table.contentInset.top
            } else {
                targetContentOffset.pointee.y = -table.contentInset.top
            }
            return
        }
        let search = target - storiesInset
        guard search > 0, search < slot else { return }
        targetContentOffset.pointee.y = (search < slot / 2 ? 0 : slot) + storiesInset - table.contentInset.top
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === table, !decelerate { putAwayRevealedArchive() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if scrollView === table { putAwayRevealedArchive() }
    }

    // MARK: - Hidden archive

    /// The archive row hidden with a swipe: it leaves the list, a pull down past the stories brings it out
    /// over the chats, and it goes back once scrolled away. Kept per account on this device; the server knows nothing.
    var archiveHidden: Bool {
        guard let id = snapshot?.selfID, !id.isEmpty else { return false }
        return UserDefaults.standard.bool(forKey: "pairx.chats.archiveHidden." + id)
    }

    /// How far the list must be pulled past its top to bring a hidden archive out: past the closed stories, then 40 pt,
    /// Telegram's distance. Nil while there is no hidden archive to bring out here.
    private var archiveRevealPull: CGFloat? {
        guard archiveHidden, !listUI.archiveRevealed, !listUI.archive, listUI.folder == nil, forwarding == nil, !table.isEditing,
              snapshot?.conversations.contains(where: { $0.is_archived == true }) == true else { return nil }
        return (storiesExpanded ? 0 : storiesHeight) + 40
    }

    /// The archive comes in above the chats without moving them; the list then settles on it.
    private func revealArchive() {
        listUI.archiveRevealed = true
        archiveShift = table.rowHeight
        rebuildList()
    }

    /// Scrolled out of sight, a pulled-out hidden archive leaves the list again. Only once the search field has folded
    /// too, so taking the row out moves nothing on screen.
    private func putAwayRevealedArchive() {
        guard listUI.archiveRevealed, archiveHidden, case .archive? = listRow(IndexPath(row: 0, section: 0)),
              table.contentOffset.y + table.contentInset.top >= table.rowHeight + ChatListSearchBar.slotHeight + 12 else { return }
        listUI.archiveRevealed = false
        archiveShift = -table.rowHeight
        rebuildList()
    }

    private func setArchiveHidden(_ hidden: Bool) {
        guard let id = snapshot?.selfID, !id.isEmpty else { return }
        UserDefaults.standard.set(hidden, forKey: "pairx.chats.archiveHidden." + id)
        // Hidden, the row folds away and the chats move up; pinned back, it simply stays.
        listUI.archiveRevealed = false
        rebuildList()
        // The row that stays offers the other way now, VoiceOver's actions too.
        if !hidden, case .archive? = listRow(IndexPath(row: 0, section: 0)) { table.reconfigureRows(at: [IndexPath(row: 0, section: 0)]) }
        PhotoToast.show(hidden ? Strings.ChatList.archiveHidden : Strings.ChatList.archivePinned,
                        symbol: hidden ? "archivebox" : "pin", in: view, above: Self.tabBarInset + 12)
    }

    private func exitArchive() {
        if table.isEditing { table.setEditing(false, animated: false) }
        listUI.archive = false
        slideList(forward: false)
        renderCurrent()
    }

    private func exitRequests() {
        if table.isEditing { table.setEditing(false, animated: false) }
        listUI.requests = false
        slideList(forward: false)
        renderCurrent()
    }

    /// The archive comes in and goes back as a conversation does (ConversationTransition): the whole screen — its title,
    /// search and folders too, not the rows alone — slides over the list with a shadow while the list moves a third aside
    /// and darkens, on the same spring. Before only the rows were pushed in 0.3 s, the header switched
    /// at once and both moved the full width: it looked abrupt beside a chat's way back. A cross-fade with Reduce Motion.
    /// Called right before the list changes: what is on screen now is taken as a picture and the screen beneath is the new.
    private func slideList(forward: Bool) {
        guard let container = view.superview, view.window != nil, let before = view.snapshotView(afterScreenUpdates: false) else { return }
        before.frame = view.frame
        let width = view.bounds.width
        if UIAccessibility.isReduceMotionEnabled {
            container.insertSubview(before, aboveSubview: view)
            UIView.animate(withDuration: 0.25, animations: { before.alpha = 0 }, completion: { _ in before.removeFromSuperview() })
            return
        }
        // Forward the archive arrives over the list; back the archive leaves over it. The one on top casts the shadow.
        let top: UIView = forward ? view : before, below: UIView = forward ? before : view
        if forward { container.insertSubview(before, belowSubview: view) } else { container.insertSubview(before, aboveSubview: view) }
        let shade = UIView(frame: below.bounds)
        shade.backgroundColor = .black; shade.isUserInteractionEnabled = false
        below.addSubview(shade)
        top.layer.shadowColor = UIColor.black.cgColor; top.layer.shadowOpacity = 0.12; top.layer.shadowRadius = 10
        top.layer.shadowOffset = CGSize(width: -3, height: 0); top.layer.shadowPath = UIBezierPath(rect: top.bounds).cgPath
        let aside = CGAffineTransform(translationX: -width * 0.3, y: 0), away = CGAffineTransform(translationX: width, y: 0)
        top.transform = forward ? away : .identity
        below.transform = forward ? .identity : aside
        shade.alpha = forward ? 0 : 0.1
        // Only the second tap of a double one is kept off the rows coming under the finger, not every tap until the spring rests.
        view.isUserInteractionEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            if let self, self.archiveSwipe == nil { self.view.isUserInteractionEnabled = true }
        }
        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.allowUserInteraction], animations: {
            top.transform = forward ? .identity : away
            below.transform = forward ? aside : .identity
            shade.alpha = forward ? 0.1 : 0
        }, completion: { [weak self] _ in
            before.removeFromSuperview(); shade.removeFromSuperview()
            guard let self else { return }
            self.view.transform = .identity
            self.view.layer.shadowOpacity = 0; self.view.layer.shadowPath = nil
            self.view.isUserInteractionEnabled = true
        })
    }

    private func selectFolder(_ id: String?) {
        guard listUI.folder != id else { return }
        listUI.folder = id
        renderCurrent()
        table.setContentOffset(CGPoint(x: 0, y: -table.contentInset.top), animated: false)
    }

    private func folderMenu(_ id: String?) -> UIMenu? {
        var items: [UIMenuElement] = []
        if let id {
            items.append(UIAction(title: Strings.ChatList.editFolder, image: UIImage(systemName: "pencil")) { [weak self] _ in
                guard let folder = self?.snapshot?.folders?.first(where: { $0.id == id }) else { return }
                self?.presentFolders(edit: folder)
            })
            items.append(UIAction(title: Strings.ChatList.deleteFolder, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                guard let self, let folder = self.snapshot?.folders?.first(where: { $0.id == id }) else { return }
                let alert = UIAlertController(title: Strings.ChatList.deleteFolderNamed(folder.name), message: Strings.ChatList.deleteFolderNote, preferredStyle: .actionSheet)
                alert.addAction(UIAlertAction(title: Strings.ChatList.deleteFolder, style: .destructive) { [weak self] _ in self?.emit("deleteFolder", id: folder.id) })
                alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
                alert.popoverPresentationController?.sourceView = self.folderTabs
                self.ask(alert)
            })
        }
        // Telegram's: the tabs shake and are dragged into place right where they are.
        if (snapshot?.folders?.count ?? 0) > 1 {
            items.append(UIAction(title: Strings.ChatList.reorderFolders, image: UIImage(systemName: "arrow.left.arrow.right")) { [weak self] _ in
                self?.folderTabs.setReordering(true)
            })
        }
        items.append(UIAction(title: Strings.ChatList.setUpFolders, image: UIImage(systemName: "folder.badge.gearshape")) { [weak self] _ in self?.presentFolders() })
        return UIMenu(children: items)
    }

    /// «Папки с чатами» from the profile's settings (ChatFolderSettings): the same sheet, over whatever is on screen.
    func presentFolders(from presenter: UIViewController) {
        presenter.whenFree { [weak self, weak presenter] in
            guard let self, let presenter, let s = self.snapshot else { return }
            presenter.present(self.foldersSheet(s, edit: nil, newWith: nil), animated: true)
        }
    }

    func presentFolders(edit folder: ChatViewState.Folder? = nil, newWith chat: String? = nil) {
        whenFree { [weak self] in
            guard let self, let s = self.snapshot else { return }
            if self.table.isEditing { self.setListEditing(false) }
            self.present(self.foldersSheet(s, edit: folder, newWith: chat), animated: true)
        }
    }

    private func foldersSheet(_ s: ChatViewState, edit folder: ChatViewState.Folder?, newWith chat: String?) -> UIViewController {
        let emit: ChatFolderAction = { [weak self] action, id, text in
            self?.foldersController?.changeBegins()
            self?.emit(action, id: id, text: text)
        }
        let list = ChatFoldersController(folders: s.folders ?? [], conversations: s.folderEntries, onAction: emit)
        let navigation = UINavigationController(rootViewController: list)
        if folder != nil || chat != nil {
            navigation.viewControllers = [list, ChatFolderEditorController(folder: folder, conversations: s.folderEntries, preselected: chat, onAction: emit)]
        }
        navigation.overrideUserInterfaceStyle = s.dark ? .dark : .light
        navigation.modalPresentationStyle = .pageSheet
        foldersController = list
        return navigation
    }

    // MARK: - Edit mode

    func setListEditing(_ on: Bool) {
        guard on != table.isEditing else { return }
        rowSwipe.close(animated: false)
        if on {
            view.endEditing(true)
            if listUI.searchActive { setListSearch(active: false) }
        }
        table.setEditing(on, animated: true)
        updateEditBar()
        renderCurrent()
        view.setNeedsLayout()
    }

    func selectedChatIDs() -> [String] {
        (table.indexPathsForSelectedRows ?? []).compactMap { listRow($0)?.conversation?.id }
    }

    /// The communities among them.
    private func selectedSpaces() -> [String] {
        (table.indexPathsForSelectedRows ?? []).compactMap { path in
            if case .community(let c)? = listRow(path) { return c.summary.id }
            return nil
        }
    }
    /// Chats and communities are chosen in «Изменить», not the archive's or an app's row.
    private static func chosen(_ row: ChatListRow) -> Bool {
        if case .community = row { return true }
        return row.conversation != nil
    }

    private func reselect(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        for (section, value) in listSections.enumerated() {
            for (row, item) in value.rows.enumerated() where Self.chosen(item) && keys.contains(item.key) {
                table.selectRow(at: IndexPath(row: row, section: section), animated: false, scrollPosition: .none)
            }
        }
    }

    func updateEditBar() {
        let chats = table.isEditing ? selectedChatIDs().count : 0, spaces = table.isEditing ? selectedSpaces().count : 0
        editBar.update(selected: chats + spaces, archiveTitle: listUI.archive ? Strings.ChatList.unarchiveShort : Strings.ChatList.archiveShort,
                       readable: spaces == 0 || chats > 0 || snapshot?.spaceRead == true, deletable: spaces == 0)
    }

    private func editRead() {
        let selected = selectedChatIDs(), picked = selectedSpaces(), all = selected.isEmpty && picked.isEmpty
        let targets = all
            ? listSections.flatMap(\.rows).compactMap(\.conversation).filter(ChatListModel.isUnread).map(\.id)
            : selected
        for id in targets { emit("readChat", id: id) }
        if snapshot?.spaceRead == true {
            let spaces = listSections.flatMap(\.rows).compactMap { row -> String? in
                guard case .community(let c) = row, ChatListModel.isUnread(c) else { return nil }
                return all || picked.contains(c.summary.id) ? c.summary.id : nil
            }
            for id in spaces { emit("readSpace", id: id) }
        }
        setListEditing(false)
    }

    private func editArchive() {
        let archived = listUI.archive
        let spaces = selectedSpaces()
        for id in selectedChatIDs() { emit("archiveChat", id: id, text: archived ? "false" : "true") }
        for id in spaces { emit("archiveSpace", id: id, text: archived ? "false" : "true") }
        setListEditing(false)
    }

    private func editDelete() {
        let ids = selectedChatIDs()
        guard !ids.isEmpty else { return }
        // Deleting a group «у меня» is leaving it, so the question says so, as the single row's does.
        let chosen = ids.compactMap { id in snapshot?.conversations.first { $0.id == id } }
        let groups = chosen.filter(\.isGroup)
        let owner = groups.contains { $0.role == "owner" } ? " " + Strings.ChatList.ownerNote : ""
        let title: String, message: String, action: String
        if !groups.isEmpty && groups.count == ids.count {
            title = groups.count == 1 ? Strings.ChatList.leaveGroupNamed(groups[0].name) : Strings.ChatList.leaveGroups(groups.count)
            message = Strings.ChatList.rejoinNote + owner; action = Strings.ChatList.leave
        } else if !groups.isEmpty {
            title = Strings.ChatList.deleteChats(ids.count)
            message = Strings.ChatList.deleteAndLeaveNote(groups.count) + owner; action = Strings.ChatList.deleteAndLeave
        } else {
            title = Strings.ChatList.deleteChats(ids.count); message = Strings.ChatList.deletedForYouNote; action = Strings.Common.delete
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: action, style: .destructive) { [weak self] _ in
            for id in ids { self?.emit("deleteChat", id: id, text: "me") }
            self?.setListEditing(false)
        })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = editBar
        ask(alert)
    }
}

/// «Переслать в…»: a search over the chats to pick from, over the list while it is the picker.
extension PairxChatController: UISearchBarDelegate {
    func forwardingChanged() {
        pickerSwipe.isEnabled = forwarding != nil
        forwardQuery = ""
        forwardSearch.text = ""
        if forwarding != nil {
            table.tableHeaderView = forwardSearch
        } else {
            forwardSearch.resignFirstResponder()
            table.tableHeaderView = nil
        }
    }
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        guard searchBar === forwardSearch else { return }
        forwardQuery = searchText
        rebuildList()
    }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }
}
