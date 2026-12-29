import SwiftUI
import UserNotifications

/// The device token for chat pushes and what a tapped push opens. It is the notification centre's delegate from
/// launch (`listen`), so a push tapped while the app was closed is not lost: what it opens waits for the signed-in shell.
@MainActor final class AppNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AppNotifications()
    private(set) var installed = false
    private var open: (String) -> Void = { _ in }
    /// A tapped push that came before the shell was ready.
    private var pending: Target?
    /// A chat (and the message to show in it: an app's live card handing me the turn), or a community's channel.
    private enum Target { case conversation(String, message: String? = nil), stories(String), section(space: String, section: String, thread: String?), community(String), friends, signIn(Data) }
    /// Opens the friends screen: a friend request's push and banner. The signed-in shell sets it.
    var openFriends: (() -> Void)?
    private var queue: Task<Void, Never>?
    private var center: UNUserNotificationCenter { .current() }

    /// Called by the app's delegate before launching ends, as Apple requires for the tap that launched the app; «Ответить» and
    /// «Прочитано» of a chat's message (drawn by Notifications) are registered with it.
    func listen() {
        center.delegate = self
        let reply = UNTextInputNotificationAction(identifier: Self.replyAction, title: Strings.Chat.reply, options: [], textInputButtonTitle: Strings.Chat.send, textInputPlaceholder: Strings.Chat.messagePlaceholder)
        let read = UNNotificationAction(identifier: Self.readAction, title: Strings.Space.markRead, options: [])
        center.setNotificationCategories([UNNotificationCategory(identifier: ChatPushNotice.replyCategory, actions: [reply, read], intentIdentifiers: [], options: [])])
        clearReminders()
    }
    private nonisolated static let replyAction = "chat.reply", readAction = "chat.read"

    /// Whose chat notifications the Notification Service Extension draws: the chat signed in here, never the demonstration.
    func chatStarted(account: String, preview: Bool) {
        if !preview { ChatPushShared.setAccount(account) }
        // A cold start: the app was in front before the chats could hear of it (ChatRuntime.cameBack).
        if UIApplication.shared.applicationState == .active { forgetUnsent() }
    }
    /// «Показывать текст сообщений» (Профиль → Уведомления). Turned off, what is on screen goes too: iOS cannot reword it.
    func setShowsText(_ value: Bool) {
        ChatPushShared.setShowsText(value)
        guard !value else { return }
        let center = center
        Task {
            let gone = await center.deliveredNotifications().filter { AppPushTarget.conversation($0.request.content.userInfo) != nil }.map(\.request.identifier)
            if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
        }
    }
    /// Signed out: a push that still comes keeps the safe words, and what was shown leaves the Notification Center;
    /// «Показывать текст» is on again for the next account.
    func signedOut() {
        ChatPushShared.setAccount(nil)
        ChatPushNames.set([:])
        ChatPushShared.setShowsText(true)
        center.removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
    }

    /// A conversation opened from elsewhere in the app («Файлы»'s «Сравнить код»), the way a tapped push opens it: the
    /// chats' tab, then the dialog.
    func openConversation(_ id: String) { open(id) }

    func install(open: @escaping (String) -> Void) {
        installed = true; self.open = open
        center.delegate = self
        guard let target = pending else { return }
        pending = nil
        // Once the shell has finished appearing, as AppLinks hands over a link.
        DispatchQueue.main.async { [weak self] in self?.handle(target) }
    }
    /// Opens a chat from inside the app (a lesson shared from the schedule), as a tapped push does: the chat tab, then the chat.
    func openChat(_ id: String, message: String? = nil) { handle(.conversation(id, message: message)) }
    func uninstall() { installed = false; open = { _ in }; openFriends = nil; pending = nil }

    private func handle(_ target: Target, attempts: Int = 50) {
        guard installed else { pending = target; return }
        switch target {
        case .stories(let author): ChatRuntime.shared.openStories(of: author)
        case .friends: openFriends?()
        // «Новый вход» over the app: «Одобрить» scans the new device's QR.
        case .signIn(let link): AppKeys.shared.signInPushed(link)
        // A community's channel opens on its community's page over the chats, then the channel.
        case .section(let space, _, _), .community(let space):
            guard let store = ChatRuntime.shared.session?.store else {
                if attempts > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.handle(target, attempts: attempts - 1) } }
                return
            }
            // Of a thread: the thread over its channel. Of the community itself (a request to join): its page.
            if case .section(_, let section, let thread) = target { store.openPushedSection(space: space, section: section, thread: thread) } else { store.requestOpenSpace(space) }
        case .conversation(let id, let message):
            // After a cold start the chat session appears with the chat tab, a moment after the shell.
            if ChatRuntime.shared.session == nil, attempts > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.handle(target, attempts: attempts - 1) }
                return
            }
            open(id)
            // «Ваш ход»: the chat opens at the app's card.
            if let message, let store = ChatRuntime.shared.session?.store { store.pendingJump = (id, message, 0); store.checkPendingJump() }
        }
    }

    /// Lesson reminders went with the study screens: the ones an older build scheduled are taken off at
    /// launch and at sign-out; nothing else of the app is scheduled locally.
    func clearReminders() {
        let previous = queue, center = center
        queue = Task {
            await previous?.value
            let ids = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("pairx.lesson.") }
            if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
        }
    }
    /// Asks once, when the chat says the server takes pushes; without permission there is no token.
    func requestPush() {
        Task {
            let center = center
            let status = await center.notificationSettings().authorizationStatus
            let granted = status == .authorized ? true : status == .notDetermined ? ((try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false) : false
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        }
    }
    /// Registers again on launch when permission already exists: the token may have changed.
    func refreshPush() {
        Task { if await center.notificationSettings().authorizationStatus == .authorized { UIApplication.shared.registerForRemoteNotifications() } }
    }
    func received(token: Data) {
        guard installed else { return }
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        ChatRuntime.shared.setPushToken(platform: "apns", token: token.map { String(format: "%02x", $0) }.joined(), environment: environment)
    }
    /// A chat's notifications leave the Notification Center once it is opened or read, here or elsewhere. A thread's go
    /// apart from its channel's (`AppPushTarget.isRead`).
    func removeDelivered(conversations ids: Set<String>) {
        guard installed, !ids.isEmpty else { return }
        let center = center
        Task {
            let gone = await center.deliveredNotifications()
                .filter { AppPushTarget.isRead($0.request.content.userInfo, ids) }.map(\.request.identifier)
            if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
        }
    }
    /// A message of the chat that is open on screen does not show a banner over it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let id = AppPushTarget.conversation(notification.request.content.userInfo)
        let open = await MainActor.run { ChatRuntime.shared.shownConversation }
        return id != nil && id == open ? [] : [.banner, .list, .sound]
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.replyAction || response.actionIdentifier == Self.readAction {
            guard let conversation = AppPushTarget.conversation(info) else { return }
            let message = info["message_id"] as? String
            let text = (response as? UNTextInputNotificationResponse)?.userText
            await act(conversation: conversation, message: message, reply: text, protected: info["e2ee"] as? String == "1", space: AppPushTarget.space(info), thread: AppPushTarget.thread(info))
            return
        }
        // A new story of someone I follow: their stories, over whatever is on screen.
        // A message's notification names its message too (for «Прочитано»), but a tap opens its chat at the first unread
        // message, as a chat opened from the list does; only a card's «Ваш ход» opens at the card.
        let isMessage = response.notification.request.content.categoryIdentifier == ChatPushNotice.replyCategory
        let author = AppPushTarget.story(info), conversation = AppPushTarget.conversation(info), space = AppPushTarget.space(info)
        let message = isMessage ? nil : AppPushTarget.turn(info)
        // An invitation into a group's video chat: the group, then the video chat's lobby.
        if let conversation, let call = AppPushTarget.videoChat(info) {
            await MainActor.run { CallCenter.shared.openInvitation(conversation, call: call) }
            return
        }
        // Someone signs in and waits: «Новый вход» as the open app shows it.
        if let link = AppPushTarget.signIn(info) {
            await MainActor.run { self.handle(.signIn(link)) }
            return
        }
        // Someone asks to be friends: the friends screen, where the request waits for «Принять».
        if AppPushTarget.friendRequest(info) {
            await MainActor.run { self.handle(.friends) }
            return
        }
        await MainActor.run {
            if let author { self.handle(.stories(author)) }
            else if let community = AppPushTarget.community(info) { self.handle(.community(community)) }
            else if let conversation, let space { self.handle(.section(space: space, section: conversation, thread: AppPushTarget.thread(info))) }
            else if let conversation { self.handle(.conversation(conversation, message: message)) }
        }
    }

    /// «Ответить» (`reply`) or «Прочитано» without opening the app, as on Android: the chat's notifications go at once. With this
    /// account's chat in memory, through it: the connection comes up for the reply (`ChatStore.answerNotification`). Otherwise the
    /// reply is kept in the chat's queue, goes on the next launch and the person is told so, and the read waits for the chat
    /// to be opened. The chat is not started here for it: started without the shell it would be left without this device's
    /// keys (AppKeys.attach). iOS holds the app until this returns.
    private func act(conversation: String, message: String?, reply: String?, protected: Bool, space: String?, thread: String?) async {
        let reply = reply?.trimmingCharacters(in: .whitespacesAndNewlines)
        if reply?.isEmpty == true { return }
        guard let account = ChatPushShared.account() else { return }
        await clearDelivered(conversation, thread: thread)
        if let store = ChatRuntime.shared.session.flatMap({ $0.config.account == account && !$0.config.preview ? $0.store : nil }) {
            if let reply { await answer(store, account: account, conversation: conversation, text: reply, readUpTo: message, protected: protected, space: space, thread: thread) }
            else if let message { await store.readFromNotification(conversation: conversation, upTo: message, thread: thread) }
            return
        }
        guard let reply, ChatIDs.isDigits(conversation) else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let closed = protected || ChatPushShared.protectedChats().contains(conversation)
        guard let plain = try? FileOutboxStorage(account: account, documents: documents) else { await replyNotSent(conversation, space: space, thread: thread, words: closed ? nil : reply); return }
        let storage = SealedOutboxStorage(plain: plain)
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: conversation, text: reply, status: .uncertain)
        if space != nil { item.shared = true }
        item.thread_id = thread
        if closed {
            // Without this device's keys the words are not written anywhere: the reply is not kept.
            guard let archive = AppKeys.archive(account: account) else { await replyNotSent(conversation, space: space, thread: thread, words: nil); return }
            storage.use(archive); item.sealed = true
        }
        do { _ = try await Outbox(storage: storage).put(item) }
        catch { await replyNotSent(conversation, space: space, thread: thread, words: item.sealed == true ? nil : reply); return }
        await tellWaits(conversation, space: space, thread: thread)
    }
    private func answer(_ store: ChatStore, account: String, conversation: String, text: String, readUpTo: String?, protected: Bool, space: String?, thread: String?) async {
        let time = BackgroundTime("pairx-reply") { [weak store] in store?.endErrands() }
        defer { time.end() }
        let outcome = await store.answerNotification(conversation: conversation, text: text, readUpTo: readUpTo, shared: space != nil, thread: thread)
        // Signed out meanwhile: nothing of that account is told any more.
        guard ChatPushShared.account() == account else { return }
        switch outcome {
        case .sent:
            // What waited went with it.
            if !store.hasUnsent { forgetUnsent() }
        case .waiting: await tellWaits(conversation, space: space, thread: thread)
        case .refused:
            let closed = protected || ChatPushShared.protectedChats().contains(conversation)
            await replyNotSent(conversation, space: space, thread: thread, words: closed ? nil : text)
        }
    }

    // MARK: What waits for the app to be opened

    /// Notices that a message waits: gone once the app is in front (`forgetUnsent`).
    private nonisolated static let unsent = "chat-unsent"
    /// Where a tap on such a notice leads: the chat, or the community's channel or thread the reply was for.
    private static func place(_ conversation: String, space: String?, thread: String?) -> [String: String] {
        var info = ["type": "chat", "conversation_id": conversation]
        info["space_id"] = space; info["thread_id"] = thread
        return info
    }
    /// Without the message's words or the chat's name: it may be a protected chat, and the words are safe in the queue. A tap
    /// opens the chat.
    private func waits(_ conversation: String, space: String? = nil, thread: String? = nil, identifier: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = Strings.Chat.notSentYet
        content.body = Strings.Chat.notSentYetNote
        content.userInfo = Self.place(conversation, space: space, thread: thread)
        content.sound = .default
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }
    /// The app was put away and its time ran out before a message went: once for each time it is put away. `told` runs when the
    /// system has the notice (without the permission it refuses it, and that is all), or in two seconds; it may run twice.
    func tellUnsent(_ conversation: String, told: @escaping @MainActor @Sendable () -> Void) {
        center.add(waits(conversation, identifier: Self.unsent)) { _ in Task { @MainActor in told() } }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            told()
        }
    }
    /// A reply waits in the queue: one notice for each chat. In front, the app shows it itself.
    private func tellWaits(_ conversation: String, space: String?, thread: String?) async {
        guard UIApplication.shared.applicationState != .active else { return }
        try? await center.add(waits(conversation, space: space, thread: thread, identifier: Self.unsent + "-" + conversation))
    }
    /// The app is in front, or everything went: nothing waits for it to be opened.
    func forgetUnsent() {
        let center = center
        Task {
            let gone = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(Self.unsent) }
            if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
        }
    }

    /// The queue is full or the disk refused: the reply went nowhere, and the person, who is not in the app, hears of it, with
    /// the words (not a protected chat's) to send again. A tap opens the chat.
    private func replyNotSent(_ conversation: String, space: String?, thread: String?, words: String?) async {
        let content = UNMutableNotificationContent()
        content.title = Strings.Chat.notSentTitle
        if let words { content.body = words }
        content.userInfo = Self.place(conversation, space: space, thread: thread)
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: "reply-not-sent-" + UUID().uuidString, content: content, trigger: nil))
    }
    private func clearDelivered(_ conversation: String, thread: String?) async {
        let read: Set<String> = [thread.map { conversation + "/" + $0 } ?? conversation]
        let gone = await center.deliveredNotifications().filter { AppPushTarget.isRead($0.request.content.userInfo, read) }.map(\.request.identifier)
        if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
    }

    /// A chat read on another phone (a silent sealed push, `chat_read` or `thread_read`): its notifications leave this one.
    func receivedSilent(_ push: [AnyHashable: Any]) async {
        guard let key = ChatPushKey.current(create: false), let data = ChatPushSeal.open(push, key: key),
              let read = ChatPushNotice.read(data, account: ChatPushShared.account()) else { return }
        let gone = await center.deliveredNotifications().filter { note in
            let info = note.request.content.userInfo
            guard AppPushTarget.isRead(info, [read.thread.map { read.chat + "/" + $0 } ?? read.chat]) else { return false }
            // Up to `read_id`: a newer message stays.
            guard let upTo = read.upTo, let id = info["message_id"] as? String else { return true }
            return !ChatIDs.before(upTo, id)
        }.map(\.request.identifier)
        if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
    }
}
