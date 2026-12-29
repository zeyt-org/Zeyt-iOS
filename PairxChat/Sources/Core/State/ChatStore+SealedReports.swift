import Foundation

/// A report on a message of a protected chat. The server cannot read the message, so
/// the app gives what it opened of it and of up to twenty before it, each with its author's signature: the server checks
/// them and keeps the words for the operator. Nothing is given for an open chat, and nothing without a report.
extension ChatStore {
    /// How many messages before the reported one go with it (messaging-rs `DISCLOSED_MOST`, less the reported one).
    static let reportContext = 20
    /// The gateway takes frames of up to 32 KiB; the reported message goes whatever it takes, the ones before it while they fit.
    static let reportBytes = 24 * 1024

    /// The evidence for a report on this message, the reported one first; empty when it is not a protected chat's or this
    /// device cannot open it.
    func reportEvidence(_ id: String) async -> [[String: Any]] {
        guard let reported = visible(id), reported.sealed != nil, let number = Int64(id), let conversation = selected else { return [] }
        let before = messages.filter { message in message.sealed != nil && Int64(message.id).map { $0 < number } == true }
            .sorted { (Int64($0.id) ?? 0) > (Int64($1.id) ?? 0) }
            .prefix(Self.reportContext)
        var out: [[String: Any]] = [], bytes = 0
        for message in [reported] + before {
            guard let opened = await reportOpened(message, in: conversation) else {
                // Without the reported message the others prove nothing.
                if out.isEmpty { return [] }
                continue
            }
            let size = opened.content.count + opened.signature.count + opened.cert.count
            if !out.isEmpty, bytes + size > Self.reportBytes { break }
            bytes += size
            out.append(["message_id": message.id, "content": opened.content.base64EncodedString(),
                        "signature": opened.signature.base64EncodedString(), "cert": opened.cert.base64EncodedString()])
        }
        return out
    }

    /// The block opened again with the same checks as when it was shown: the archive keeps the words, not the signature.
    private func reportOpened(_ message: Message, in conversation: Conversation) async -> SealedChats.Opened? {
        guard let chats = sealedChats, let block = message.sealed, let peer = sealedPeerOf(conversation), let chat = Int64(message.conversation_id),
              let group = Data(base64Encoded: block.group_id), let bytes = Data(base64Encoded: block.block) else { return nil }
        guard let opened = try? await chats.open(.message, conversation: chat, group: group, peer: peer, entry: Data(block.entry_id.utf8),
                                                 author: sealedAuthor(message.sender_id, message.sender_account_id, peer),
                                                 recordedAt: UInt64(max(0, message.created_at)), block: bytes, at: sealedPlace(message, in: conversation)),
              let content = try? SealedContent(decoding: opened.content), Self.sealedMatchesSlot(content, block: block, message: message) else { return nil }
        return opened
    }
}
