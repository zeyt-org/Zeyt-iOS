import UIKit

/// Bottom bar of in-chat search, shown in place of the
/// composer: results/chat toggle, "N из M" counter and older/newer arrows.
/// The arrangement is Pairx's; the.
final class ChatSearchResultsPanel: UIView {
    static let height: CGFloat = 60
    var onOlder: (() -> Void)?
    var onNewer: (() -> Void)?
    var onToggleList: (() -> Void)?

    private let listButton = ChatSearchResultsPanel.circle("list.bullet", label: Strings.ChatSearch.showList)
    private let olderButton = ChatSearchResultsPanel.circle("chevron.up", label: Strings.ChatSearch.previous)
    private let newerButton = ChatSearchResultsPanel.circle("chevron.down", label: Strings.ChatSearch.next)
    private let counter = UIVisualEffectView(effect: ChatSearchResultsPanel.glass())
    private let counterLabel = UILabel()

    private static func glass() -> UIVisualEffect {
        if #available(iOS 26.0, *) { return UIGlassEffect() }
        return UIBlurEffect(style: .systemThinMaterial)
    }
    private static func circle(_ symbol: String, label: String) -> UIButton {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .glass() } else {
            config = .filled(); config.baseBackgroundColor = .pairxSurface
        }
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        config.baseForegroundColor = .pairxText
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config)
        button.accessibilityLabel = label
        return button
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        counter.clipsToBounds = true
        counter.layer.cornerRadius = 22
        counter.layer.cornerCurve = .continuous
        counterLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        counterLabel.textColor = .pairxText
        counterLabel.textAlignment = .center
        counter.contentView.addSubview(counterLabel)
        counter.isAccessibilityElement = true
        counter.accessibilityTraits = [.button, .updatesFrequently]
        counter.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleList)))
        listButton.addAction(UIAction { [weak self] _ in self?.onToggleList?() }, for: .touchUpInside)
        olderButton.addAction(UIAction { [weak self] _ in self?.onOlder?() }, for: .touchUpInside)
        newerButton.addAction(UIAction { [weak self] _ in self?.onNewer?() }, for: .touchUpInside)
        for v in [listButton, counter, olderButton, newerButton] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16, size: CGFloat = 44, gap: CGFloat = 8, y: CGFloat = 8
        listButton.frame = CGRect(x: side, y: y, width: size, height: size)
        newerButton.frame = CGRect(x: bounds.width - side - size, y: y, width: size, height: size)
        olderButton.frame = newerButton.frame.offsetBy(dx: -(size + gap), dy: 0)
        counter.frame = CGRect(x: listButton.frame.maxX + gap, y: y, width: max(0, olderButton.frame.minX - gap - listButton.frame.maxX - gap), height: size)
        counterLabel.frame = counter.bounds
    }

    func update(text: String, canOlder: Bool, canNewer: Bool, list: Bool, hasResults: Bool) {
        // Before a query the capsule says what it is for instead of standing empty.
        counterLabel.text = text.isEmpty ? Strings.ChatSearch.typeQuery : text
        counterLabel.textColor = text.isEmpty ? .secondaryLabel : .pairxText
        counterLabel.font = text.isEmpty ? .systemFont(ofSize: 15) : .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        counter.accessibilityLabel = text.isEmpty ? Strings.Chat.searchHint : text
        counter.accessibilityHint = hasResults ? (list ? Strings.ChatSearch.backToChat : Strings.ChatSearch.showList) : nil
        olderButton.isEnabled = canOlder
        newerButton.isEnabled = canNewer
        listButton.isEnabled = hasResults
        listButton.configuration?.image = UIImage(systemName: list ? "bubble.left.and.bubble.right" : "list.bullet",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        listButton.accessibilityLabel = list ? Strings.ChatSearch.backToChat : Strings.ChatSearch.showList
    }

    @objc private func toggleList() { if listButton.isEnabled { onToggleList?() } }
}

/// In-chat search and conversation capsules: the header turns
/// into a glass search field, results are stepped through in place with the
/// history highlighted, and a jump-to-bottom capsule follows the scroll.
extension PairxChatController {
    func setUpConversationChrome() {
        chatSearchBar.alpha = 0
        chatSearchBar.isUserInteractionEnabled = false
        chatSearchBar.onChange = { [weak self] query in self?.emit("query", text: String(query.prefix(128))) }
        chatSearchBar.onClose = { [weak self] in self?.emit("back") }
        chatSearchPanel.alpha = 0
        chatSearchPanel.isUserInteractionEnabled = false
        chatSearchPanel.onOlder = { [weak self] in self?.stepChatSearch(older: true) }
        chatSearchPanel.onNewer = { [weak self] in self?.stepChatSearch(older: false) }
        chatSearchPanel.onToggleList = { [weak self] in
            guard let self else { return }
            self.view.endEditing(true)
            self.chatSearchList.toggle()
            UIView.transition(with: self.view, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.renderCurrent() }
        }
        jumpButton.alpha = 0
        jumpButton.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        jumpButton.accessibilityLabel = Strings.ChatSearch.toLatest
        jumpButton.onTap = { [weak self] in self?.scrollToNewest() }
        // «@»: through my unread mentions in a group, oldest first.
        mentionButton.accessibilityLabel = Strings.ChatSearch.toMention
        mentionButton.onTap = { [weak self] in self?.jump("nextMention") }
        collection.actions.onNearBottomChanged = { [weak self] near in
            guard let self else { return }
            self.chatNearBottom = near
            self.updateJumpButton()
            // The end it passes on the way to its unread messages is not read.
            if !near || !self.collection.awaitsPlace { self.emit("nearBottom", text: near ? "1" : "0") }
        }
        collection.actions.onUnreadCountChanged = { [weak self] count in self?.jumpButton.unreadCount = count }
        collection.actions.onSeen = { [weak self] id in self?.emit("seen", id: String(id)) }
    }

    /// Tracks search mode and query before visibility is decided.
    /// Returns true when search was just opened or closed.
    func syncChatSearch(_ value: ChatViewState) -> Bool {
        let active = value.selected != nil && forwarding == nil && value.messageSearch
        if active != chatSearchActive {
            chatSearchActive = active
            chatSearchIndex = nil; chatSearchList = false; chatSearchPendingOlder = false
            chatSearchQuery = value.searchQuery
            if waitingJump?.action == "searchJump" { waitingJump = nil }
            return true
        }
        if active && value.searchQuery != chatSearchQuery {
            chatSearchQuery = value.searchQuery
            chatSearchIndex = nil; chatSearchPendingOlder = false
            if waitingJump?.action == "searchJump" { waitingJump = nil }
        }
        return false
    }

    func updateConversationChrome(_ value: ChatViewState, searchToggled: Bool) {
        let active = chatSearchActive
        if searchToggled {
            if active { chatSearchBar.field.text = value.searchQuery }
            chatSearchBar.isUserInteractionEnabled = active
            chatSearchPanel.isUserInteractionEnabled = active
            UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.chatSearchBar.setActive(active)
                self.chatSearchBar.alpha = active ? 1 : 0
                self.chatSearchPanel.alpha = active ? 1 : 0
                self.chatSearchPanel.transform = active ? .identity : CGAffineTransform(translationX: 0, y: 24)
                self.composer.alpha = active ? 0 : 1
                self.view.setNeedsLayout()
                self.view.layoutIfNeeded()
            }
            if active { chatSearchBar.focus() } else { chatSearchBar.blur() }
        }
        defer { updateJumpButton() }
        guard active else { return }
        let results = value.searchResults
        if let index = chatSearchIndex, index >= results.count { chatSearchIndex = results.isEmpty ? nil : results.count - 1 }
        if !value.loading {
            if chatSearchPendingOlder, let index = chatSearchIndex, index + 1 < results.count {
                chatSearchPendingOlder = false
                selectChatSearchResult(index + 1, results)
            } else if chatSearchIndex == nil, !results.isEmpty {
                // Like Telegram, typing lands on the newest match right away. What the server still finds in a protected
                // chat is from before its protection: it goes below the device's own matches and moves none of them.
                selectChatSearchResult(0, results)
            }
        }
        let term = value.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let index = chatSearchIndex ?? 0
        let text: String
        if term.isEmpty { text = "" }
        else if results.isEmpty { text = value.searchBusy ? Strings.ChatSearch.searching : Strings.ChatList.noResults }
        else { text = Strings.ChatSearch.counter(index + 1, results.count, value.searchHasMore ? "+" : "") }
        chatSearchPanel.update(text: text,
                               canOlder: !results.isEmpty && (index + 1 < results.count || value.searchHasMore),
                               canNewer: !results.isEmpty && index > 0,
                               list: chatSearchList, hasResults: !results.isEmpty)
    }

    func selectChatSearchResult(_ index: Int, _ results: [PairxMessage]) {
        guard results.indices.contains(index) else { return }
        chatSearchIndex = index
        jump("searchJump", id: results[index].id)
    }

    /// Goes to a message. The store takes one jump at a time and refuses another while the first loads its page, so a quick
    /// second tap (the next result, the next pin, the next mention) was lost with an error: it waits for the first to
    /// end, the last one asked for wins. A message already loaded is gone to at once.
    func jump(_ action: String, id: String = "") {
        guard let s = snapshot else { return }
        if jumpAsked, s.loading, !s.messages.contains(where: { $0.id == id }) { waitingJump = (action, id); return }
        waitingJump = nil
        jumpAsked = true
        emit(action, id: id)
    }
    /// The history has loaded what it was loading: the jump that waited goes.
    func historyRested() {
        jumpAsked = false
        guard let next = waitingJump, let chat = snapshot?.selected?.id else { return }
        // After this pass: the store must not draw this screen again from inside it.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.snapshot?.selected?.id == chat, let waiting = self.waitingJump, waiting == next else { return }
            self.jump(waiting.action, id: waiting.id)
        }
    }

    private func stepChatSearch(older: Bool) {
        guard let s = snapshot, let index = chatSearchIndex else { return }
        view.endEditing(true)
        if older {
            if index + 1 < s.searchResults.count { selectChatSearchResult(index + 1, s.searchResults) }
            else if s.searchHasMore { chatSearchPendingOlder = true; emit("searchMore") }
        } else if index > 0 {
            selectChatSearchResult(index - 1, s.searchResults)
        }
        UISelectionFeedbackGenerator().selectionChanged()
        if chatSearchList { chatSearchList = false }
        renderCurrent()
    }

    /// To the newest messages; from a part away from them they come back first, already loaded, and the list goes to their end.
    func scrollToNewest() {
        collection.forgetReadingPlace()
        guard snapshot?.part != nil else { collection.scrollToBottom(animated: true); return }
        collection.goesToNewest = true
        emit("newest")
    }
    func updateJumpButton() {
        let inChat = snapshot?.selected != nil && forwarding == nil && !chatSearchActive
        jumpButton.isUserInteractionEnabled = inChat && !chatNearBottom
        jumpButton.setVisible(inChat && !chatNearBottom)
        let mentions = inChat ? snapshot?.mentionCount ?? 0 : 0
        mentionButton.unreadCount = mentions
        mentionButton.isUserInteractionEnabled = mentions > 0
        mentionButton.setVisible(mentions > 0)
        view.setNeedsLayout()
    }

    /// Results list rows look like chat rows: sender, text, date.
    func chatSearchResultCell(_ tableView: UITableView, _ indexPath: IndexPath, _ s: ChatViewState) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ChatListCell.reuseId, for: indexPath) as! ChatListCell
        let message = s.searchResults[indexPath.row]
        let peer = s.selected.flatMap { presentations[$0.id] }
        let mine = message.sender_id == s.selfID
        // In a group each result names its author, not the group.
        let sender = mine ? ConversationFriend(id: Int(s.selfID) ?? 0, fullName: Strings.Chat.you)
            : s.selected?.isGroup == true ? ConversationFriend(id: Int(message.sender_id) ?? 0, fullName: message.sender_name ?? Strings.ChatSearch.member, avatarUrl: message.sender_avatar_url)
            : peer?.friend ?? ConversationFriend(id: 0, fullName: s.selected?.name ?? "")
        let text = message.text.isEmpty ? message.forward_text ?? message.media?.name ?? Strings.Chat.previewPhoto : message.text
        let data = ConversationData(id: peer?.id ?? 0, friend: sender, lastMessageText: text,
                                    lastMessageAt: Self.isoFormatter.string(from: Date(timeIntervalSince1970: message.created_at)))
        cell.configure(item: .dm(data), isOnline: false, currentUserId: Int(s.selfID))
        cell.showsSeparator = indexPath.row < s.searchResults.count - 1
        if chatSearchIndex == indexPath.row { cell.accessibilityTraits.insert(.selected) }
        return cell
    }

    /// Unread messages in other chats, shown on the back capsule.
    func otherChatsUnread(_ value: ChatViewState) -> Int {
        value.conversations.reduce(0) { sum, c in
            guard c.id != value.selected?.id, !c.is_saved, c.is_muted != true, c.is_archived != true else { return sum }
            return sum + max(c.unread, c.marked_unread == true ? 1 : 0)
        }
    }

    /// The "…" capsule opens a menu in place.
    /// The call button of a personal chat: audio or video; the send queue, which had the ellipsis' menu, comes along.
    func callMenu() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self, let s = self.snapshot else { completion([]); return }
            var items: [UIMenuElement] = [
                UIAction(title: Strings.Profile.audioCall, image: UIImage(systemName: "phone")) { [weak self] _ in self?.emit("call", text: "audio") },
                UIAction(title: Strings.Chat.videoCall, image: UIImage(systemName: "video")) { [weak self] _ in self?.emit("call", text: "video") },
            ]
            if !s.pending.isEmpty {
                items.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: Strings.Chat.sendQueue, image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in self?.showPendingQueue() },
                ]))
            }
            completion(items)
        }])
    }
    /// The queue of unsent messages, held on a group's video chat or alone where no other button stands.
    func queueMenu() -> UIMenu {
        UIMenu(children: [UIAction(title: Strings.Chat.sendQueue, image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in self?.showPendingQueue() }])
    }
    func optionsMenu() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self, let s = self.snapshot else { completion([]); return }
            var items: [UIMenuElement] = []
            if let selected = s.selected {
                // «Избранное»: its page with the saved photos, files and voice, as the title opens it.
                if selected.is_saved {
                    items.append(UIAction(title: Strings.ChatSearch.mediaAndFiles, image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in self?.emit("info") })
                }
                // A group's page and its sound; both are on the page as well.
                if selected.isGroup {
                    items.append(UIAction(title: Strings.ChatSearch.groupInfo, image: UIImage(systemName: "info.circle")) { [weak self] _ in self?.emit("info") })
                    let muted = selected.is_muted == true
                    items.append(UIAction(title: muted ? Strings.ChatList.unmute : Strings.ChatList.muteShort, image: UIImage(systemName: muted ? "bell" : "bell.slash")) { [weak self] _ in
                        self?.emit("muteChat", id: selected.id, text: muted ? "false" : "true")
                    })
                }
                // A thread over its chat: following it, and its maker's and moderators' own.
                if let thread = selected.thread {
                    items.append(UIAction(title: thread.following ? Strings.ChatSearch.unfollow : Strings.ChatSearch.follow, image: UIImage(systemName: thread.following ? "bell.slash" : "bell")) { [weak self] _ in
                        self?.emit("threadEdit", id: thread.root_id, text: thread.following ? "unfollow" : "follow")
                    })
                    if selected.thread_manages {
                        items.append(UIAction(title: Strings.ChatSearch.rename, image: UIImage(systemName: "pencil")) { [weak self] _ in self?.askThreadRename(thread) })
                        items.append(UIMenu(title: Strings.ChatSearch.autoArchive, image: UIImage(systemName: "archivebox"), children: [(86400, Strings.ChatSearch.afterDay), (259200, Strings.ChatSearch.after3Days), (604800, Strings.ChatSearch.afterWeek)].map { seconds, title in
                            UIAction(title: title, state: thread.archive_after == seconds ? .on : .off) { [weak self] _ in
                                self?.emit("threadEdit", id: thread.root_id, text: "archive_after", extra: ["value": String(seconds)])
                            }
                        }))
                        items.append(UIAction(title: thread.archived ? Strings.ChatList.unarchive : Strings.ChatSearch.archive, image: UIImage(systemName: thread.archived ? "tray.and.arrow.up" : "tray.and.arrow.down")) { [weak self] _ in
                            self?.emit("threadEdit", id: thread.root_id, text: thread.archived ? "unarchive" : "archive")
                        })
                    }
                    if selected.keeps_order {
                        items.append(UIAction(title: thread.locked ? Strings.Chat.openThread : Strings.ChatSearch.closeThread, image: UIImage(systemName: thread.locked ? "lock.open" : "lock")) { [weak self] _ in
                            self?.emit("threadEdit", id: thread.root_id, text: thread.locked ? "unlock" : "lock")
                        })
                    }
                } else if selected.threads_supported {
                    items.append(UIAction(title: Strings.ChatSearch.threads, image: UIImage(systemName: "bubble.left.and.bubble.right")) { [weak self] _ in self?.emit("threads") })
                }
                items.append(UIAction(title: Strings.ChatSearch.toLatest, image: UIImage(systemName: "arrow.down.to.line")) { [weak self] _ in self?.scrollToNewest() })
                if !s.pending.isEmpty {
                    items.append(UIAction(title: Strings.Chat.sendQueue, image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in self?.showPendingQueue() })
                }
                // A person is blocked or reported here; a group is reported on its page, and blocking is for people.
                if !selected.is_saved && !selected.isGroup {
                    items.append(UIMenu(options: .displayInline, children: [
                        UIAction(title: selected.blocked ? Strings.Chat.unblock : Strings.Chat.block,
                                 image: UIImage(systemName: selected.blocked ? "hand.raised.slash" : "hand.raised"),
                                 attributes: selected.blocked ? [] : .destructive) { [weak self] _ in
                            if selected.blocked { self?.offerUnblock() } else { self?.confirmBlock() }
                        },
                    ]))
                    if s.reportsSupported == true {
                        items.append(UIMenu(title: Strings.Chat.report, image: UIImage(systemName: "exclamationmark.bubble"), children: PairxChatController.reportReasons.map { reason in
                            UIAction(title: reason.title) { [weak self] _ in self?.emit("reportUser", text: reason.id) }
                        }))
                    }
                }
            } else if !s.pending.isEmpty {
                items.append(UIAction(title: Strings.Chat.sendQueue, image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in self?.showPendingQueue() })
            }
            completion(items)
        }])
    }
}
