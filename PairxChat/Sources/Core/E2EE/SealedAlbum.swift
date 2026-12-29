import Foundation

/// A protected chat's album on screen. It is one message with several files; the
/// feed, the gallery and the selection draw an album as several messages that share `album_id`, one file each, the
/// first carrying the caption, the reply and the reactions (`AlbumFold`). So the message is laid out as such parts
/// here, at the edge of the screen, and nowhere else: the store, the archive and the server know one message.
///
/// The parts after the first have ids of their own that are no message's; whatever is done to one of them is done to
/// the album's message (`host`).
public enum SealedAlbum {
    private static let lock = NSLock()
    /// Above every id the server makes for decades (41 bits of milliseconds shifted by 22 stay below it until 2059).
    private static let base: Int64 = 1 << 62
    private static var made: [String: String] = [:]
    private static var hosts: [String: String] = [:]

    /// The id of the album's part `index` (1…): the same for the life of the process.
    static func partID(of message: String, index: Int) -> String {
        lock.withLock {
            let key = message + "/" + String(index)
            if let known = made[key] { return known }
            let id = String(base + Int64(hosts.count) + 1)
            made[key] = id; hosts[id] = message
            return id
        }
    }

    /// The message a part belongs to; any other id is its own.
    public static func host(_ id: String) -> String { lock.withLock { hosts[id] } ?? id }
    public static func isPart(_ id: String) -> Bool { lock.withLock { hosts[id] != nil } }
    /// A part with its album's id, for what is asked of the message by its place in the chat (read or not).
    public static func asHost(_ message: Message) -> Message {
        let id = host(message.id)
        guard id != message.id else { return message }
        var out = message; out.id = id
        return out
    }
    /// A list of ids with every part replaced by its album's message, each once, in their order.
    public static func hosts(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.map(host).filter { seen.insert($0).inserted }
    }

    /// The message as the screen's album: itself with its first file, then one part for each further file.
    public static func parts(_ message: Message) -> [Message] {
        guard let files = message.files, files.count > 1 else { return [message] }
        let album = "sealed-" + message.id
        var first = message
        first.file = files[0]; first.files = nil; first.album_id = album
        return [first] + files.dropFirst().enumerated().map { offset, file in
            var part = Message(id: partID(of: message.id, index: offset + 1), conversation_id: message.conversation_id, sender_id: message.sender_id, text: "",
                               created_at: message.created_at, client_message_id: nil)
            part.sender_name = message.sender_name; part.sender_account_id = message.sender_account_id
            part.file = file; part.album_id = album
            part.sealed = message.sealed; part.sealedState = message.sealedState
            part.expires_at = message.expires_at
            return part
        }
    }
}
