import UIKit

/// Several messages at once: «Выбрать» in a
/// message's menu, or two fingers drawn across the chat, begins it; a tap selects or unselects; the bar in the
/// composer's place deletes, copies or forwards what is selected. An album counts as one message here and is acted
/// on whole.
extension PairxChatController {
    func setUpSelection() {
        selectionBar.isHidden = true
        collection.actions.onSelectionChange = { [weak self] _ in self?.selectionChanged() }
        selectionBar.onDelete = { [weak self] in self?.whenFree { [weak self] in self?.deleteSelected() } }
        selectionBar.onCopy = { [weak self] in self?.copySelected() }
        selectionBar.onForward = { [weak self] in self?.forwardSelected() }
    }

    func beginSelection(_ messageId: Int) {
        view.endEditing(true)
        UISelectionFeedbackGenerator().selectionChanged()
        collection.setSelectionMode(true, selecting: [messageId])
        selectionChanged()
    }

    @objc func cancelSelection() {
        collection.setSelectionMode(false)
        selectionChanged()
    }

    func selectionChanged() {
        if selecting { view.endEditing(true) }
        selectionBar.setCount(collection.selectedMessageIds.count, canForward: selectedMessages().allSatisfy { $0.poll.map { $0.anonymous } ?? true })
        renderCurrent()
    }

    /// The selected messages as they will be acted on: albums whole, in the chat's order.
    func selectedMessages() -> [PairxMessage] {
        guard let messages = snapshot?.messages else { return [] }
        let chosen = Set(collection.selectedMessageIds.map(String.init))
        let albums = Set(messages.filter { chosen.contains($0.id) }.compactMap(\.album_id))
        return messages.filter { (chosen.contains($0.id) || $0.album_id.map(albums.contains) == true) && $0.service_text == nil }
    }

    private func selectedIDs() -> [Int]? {
        let ids = selectedMessages().compactMap { Int($0.id) }
        guard !ids.isEmpty else { return nil }
        guard ids.count <= 100 else { photoNotice(SelectionText.tooMany, "exclamationmark.circle"); return nil }
        return ids
    }

    private func forwardSelected() {
        guard let ids = selectedIDs() else { return }
        collection.setSelectionMode(false)
        forwarding = ids
        selectionChanged()
    }

    /// As one message's «Удалить»: for the reader, or for everyone when every one of them may be.
    private func deleteSelected() {
        guard let ids = selectedIDs(), let value = snapshot, let chat = value.selected else { return }
        let messages = selectedMessages()
        let moderates = chat.isGroup && GroupRights.has(chat.rights, GroupRights.deleteMessages)
        let everyone = !chat.is_saved && messages.allSatisfy { $0.sender_id == value.selfID || moderates }
        let count = messages.count
        let title = count == 1 ? Strings.Chat.deleteMessageQuestion : Strings.Chat.deleteMessagesQuestion(count)
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        let joined = ids.map(String.init).joined(separator: ",")
        let done = { [weak self] (scope: String) in
            // The selection closes first, so the messages draw back from where they stand without it.
            self?.cancelSelection()
            self?.emit("deleteMany", id: joined, text: scope)
        }
        alert.addAction(UIAlertAction(title: chat.is_saved ? Strings.Common.delete : Strings.ChatList.deleteForMe, style: .destructive) { _ in done("self") })
        if everyone { alert.addAction(UIAlertAction(title: Strings.Chat.deleteForEveryone, style: .destructive) { _ in done("all") }) }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = selectionBar
        present(alert, animated: true)
    }

    /// One message's text alone; several: each with its author and time.
    private func copySelected() {
        guard let value = snapshot, let chat = value.selected else { return }
        let messages = selectedMessages()
        guard !messages.isEmpty else { return }
        // An album's caption stands for the album.
        var seenAlbums = Set<String>()
        let shown = messages.filter { message in message.album_id.map { seenAlbums.insert($0).inserted } ?? true }
        let date = DateFormatter()
        date.locale = AppLanguage.locale
        date.dateFormat = "dd.MM.yyyy HH:mm"
        func body(_ message: PairxMessage) -> String {
            if !message.text.isEmpty { return message.text }
            if let forward = message.forward_text, !forward.isEmpty { return forward }
            if message.album_id != nil { return Strings.Chat.album }
            if message.photo_id != nil { return Strings.Chat.previewPhoto }
            guard let media = message.media else { return "" }
            switch media.kind {
            case "video": return Strings.Chat.previewVideo
            case "video_circle": return Strings.Composer.videoMessage
            case "voice": return Strings.Chat.previewVoice
            default: return media.name
            }
        }
        func author(_ message: PairxMessage) -> String {
            if message.sender_id == value.selfID { return Strings.Chat.you }
            return chat.isGroup ? (message.sender_name ?? Strings.ChatSearch.member) : chat.name
        }
        let text = shown.count == 1 ? body(shown[0]) : shown.map { message in
            "\(author(message)), [\(date.string(from: Date(timeIntervalSince1970: message.created_at)))]\n\(body(message))"
        }.joined(separator: "\n\n")
        UIPasteboard.general.string = text
        cancelSelection()
        photoNotice(shown.count == 1 ? Strings.Chat.textCopied : Strings.Chat.messagesCopied, "doc.on.doc")
    }
}
