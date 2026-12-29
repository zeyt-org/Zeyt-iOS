import Foundation

/// «Совместная работа»: whom a chat's link reaches, and the link itself going into a chat
/// that is not on screen, through the outbox like any message.
extension ChatStore {
    /// The chat's people other than me: a group's members, or the person of a dialog. In a protected group, its MLS
    /// roster's accounts only, the server's list giving no more than their names (as the Mac's chatPeople).
    func filesPeople(_ chat: Conversation, me: String?) async -> [FilesChatPerson] {
        if chat.isGroup {
            let sealed = await protectedGroupAccounts(chat.id)
            var out: [FilesChatPerson] = [], cursor: String?
            for _ in 0..<20 {
                guard let page = try? await groupMembers(chat.id, cursor: cursor) else { break }
                out += page.members.compactMap { member in
                    member.mobile_account_id.flatMap { $0 == me ? nil : FilesChatPerson(account: $0, name: member.name) }
                }
                guard let next = page.next_cursor, next != cursor else { break }
                cursor = next
            }
            guard let sealed else { return out }
            let names = Dictionary(out.map { ($0.account, $0.name) }, uniquingKeysWith: { first, _ in first })
            return sealed.filter { $0 != me }.map { FilesChatPerson(account: $0, name: names[$0] ?? $0) }
        }
        guard let account = chat.mobile_account_id, !account.isEmpty, account != me else { return [] }
        return [FilesChatPerson(account: account, name: chat.name)]
    }

    /// A chat the link may go to: not Saved Messages, not a blocked dialog, and in a group the right to write.
    func canSendFilesLink(to chat: Conversation) -> Bool {
        !chat.is_saved && !chat.blocked && (!chat.isGroup || GroupRights.has(chat.rights, GroupRights.send))
    }

    /// The link as a message of its own in `chat`, without opening it; false when the outbox cannot take it now.
    @discardableResult
    func sendFilesLink(_ link: FilesShareLink, to chat: Conversation) -> Bool {
        guard canSendFilesLink(to: chat), outboxReady, hasRoomForWords() else { return false }
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved,
                                  text: link.url, status: .sending)
        if chat.isShared { item.shared = true }
        Task { [weak self] in await self?.transmitKeepingDraft(item) }
        return true
    }
}
