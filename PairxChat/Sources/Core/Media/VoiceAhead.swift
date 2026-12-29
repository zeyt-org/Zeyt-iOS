import Foundation

/// Which voice messages are fetched before they are tapped, so that a tap plays at once: of the open chat the newest not
/// heard yet, then the newest others; of a queue that plays, the next ones. The caller sees to the network (nothing in Low
/// Data Mode) and leaves protected chats out.
enum VoiceAhead {
    static let opened = 5, following = 2
    /// No message larger than this; on a mobile network, of an opened chat, no more than a video's beginning takes there
    /// (EncryptedStream.firstRun): about a minute of speech.
    static let largest: Int64 = 2 * 1024 * 1024, largestMetered: Int64 = 256 * 1024

    struct Voice: Equatable, Sendable {
        var id: String
        var mine = false
        var heard = false
        /// Bytes; 0 when not known.
        var size: Int64 = 0
    }

    /// `chat`: its voice messages from the oldest to the newest.
    static func opening(_ chat: [Voice], unmetered: Bool) -> [String] {
        let others = chat.reversed().filter { !$0.mine }
        let unheard = others.filter { !$0.heard }
        guard unmetered else { return unheard.filter { $0.size > 0 && $0.size <= largestMetered }.prefix(opened).map(\.id) }
        return (unheard + others.filter(\.heard)).filter { $0.size <= largest }.prefix(opened).map(\.id)
    }

    /// What plays by itself after `id`: the person listens, so the network's price is not asked.
    static func next(_ queue: [Voice], after id: String) -> [String] {
        guard let at = queue.firstIndex(where: { $0.id == id }) else { return [] }
        return queue[(at + 1)...].prefix(following).filter { $0.size <= largest }.map(\.id)
    }
}
