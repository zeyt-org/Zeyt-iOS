import Intents
import UserNotifications

/// Draws a sealed chat push, as Android's app draws its own: Apple
/// carried «Pairx · Новое сообщение» and ciphertext; this opens it with the phone's key and shows who wrote what, the group,
/// one thread per chat, «Ответить» and «Прочитано», and the author as a person of a conversation (communication notification).
/// A push it cannot open, of another account, or with «Показывать текст» off keeps the safe words.
final class NotificationService: UNNotificationServiceExtension {
    private var handler: ((UNNotificationContent) -> Void)?
    private var fallback: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        handler = contentHandler
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        fallback = content
        guard let key = ChatPushKey.current(create: false), let data = ChatPushSeal.open(request.content.userInfo, key: key) else {
            contentHandler(content); return
        }
        let account = ChatPushShared.account()
        if let story = ChatPushNotice.story(data, account: account) {
            contentHandler(apply(story, to: content)); return
        }
        if let request = ChatPushNotice.friendRequest(data, account: account) {
            contentHandler(apply(request, to: content)); return
        }
        if let signIn = ChatPushNotice.signIn(data, account: account) {
            contentHandler(apply(signIn, to: content)); return
        }
        if let group = data["e2ee_group"], !group.isEmpty, let entry = data["e2ee_entry"], !entry.isEmpty,
           !SealedNotices.markDelivered(group: group, entry: entry) {
            contentHandler(content); return
        }
        guard let notice = ChatPushNotice.from(data, account: account, showsText: ChatPushShared.showsText(), notices: KeychainSealedNoticeStore(),
                                                  protected: ChatPushShared.protectedChats(), names: ChatPushNames.get()) else {
            contentHandler(content); return
        }
        let drawn = apply(notice, to: content)
        contentHandler(communication(notice, drawn) ?? drawn)
    }

    /// Time is up: what Apple carried shows as it is.
    override func serviceExtensionTimeWillExpire() {
        if let handler, let fallback { handler(fallback) }
    }

    private func apply(_ notice: ChatPushNotice, to content: UNMutableNotificationContent) -> UNMutableNotificationContent {
        content.title = notice.title
        content.subtitle = notice.subtitle
        content.body = notice.body
        content.threadIdentifier = notice.thread
        content.userInfo = notice.userInfo
        if let category = notice.category { content.categoryIdentifier = category }
        if notice.silent { content.sound = nil }
        return content
    }

    /// The author as a person of the conversation; without the right to it the plain one.
    private func communication(_ notice: ChatPushNotice, _ content: UNMutableNotificationContent) -> UNNotificationContent? {
        guard let name = notice.sender else { return nil }
        let handle = INPersonHandle(value: notice.senderID ?? name, type: .unknown)
        let sender = INPerson(personHandle: handle, nameComponents: nil, displayName: name, image: nil, contactIdentifier: nil, customIdentifier: notice.senderID)
        // iOS shows a conversation as a group (its name over the author) only with more than one recipient; with none it
        // titles the notification by the author alone. The recipients are me and the author; nobody else is named.
        let recipients = notice.group == nil ? nil : [INPerson(personHandle: INPersonHandle(value: "me", type: .unknown), nameComponents: nil, displayName: nil,
                                                               image: nil, contactIdentifier: nil, customIdentifier: nil, isMe: true), sender]
        // Never donate decrypted message text (`content: nil`) to Siri/CoreDuet; the visible body stays in `UNMutableNotificationContent`.
        let intent = INSendMessageIntent(recipients: recipients, outgoingMessageType: .outgoingMessageText, content: nil,
                                         speakableGroupName: notice.group.map { INSpeakableString(spokenPhrase: $0) }, conversationIdentifier: notice.thread,
                                         serviceName: nil, sender: sender, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.donate(completion: nil)
        return try? content.updating(from: intent)
    }
}
