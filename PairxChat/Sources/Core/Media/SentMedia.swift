import Foundation

/// A photo, a video, a voice message or a file as it was sent, or its thumbnail: the bytes a reader would download, on the
/// phone already. It goes where downloads are kept, under the address the message will name, so one's own media are never fetched.
public struct SentMedia: Sendable {
    public let object: String
    /// The thumbnail of `object`.
    public let preview: Bool
    public let kind: AttachmentFiles.Kind
    /// The name of a file; nil for the rest.
    public let name: String?
    /// To be moved away.
    public let file: URL

    /// The address without a server: what is kept is found by its path (`AttachmentFiles.identity`).
    public var address: URL? { MediaURL.file(base: URL(string: "https://media.local")!, object: object, preview: preview) }
}

/// Where the phone keeps media (the app's MediaCache).
public protocol SentMediaKeeping: Sendable {
    /// Moves the file in, for this account only.
    func keep(_ media: SentMedia, account: String) async
    /// The message was refused: nobody will open these.
    func drop(_ objects: [String], account: String) async
}

/// The plain bytes of what is being uploaded, kept beside the ciphertext until the message goes: a clone of the file, which
/// takes no room, or the version made for sending, moved.
final class SentCopy: @unchecked Sendable {
    private let lock = NSLock()
    private var held: URL?
    deinit { if let held { try? FileManager.default.removeItem(at: held) } }

    func hold(_ file: URL, moving: Bool) {
        let place = EncryptedMedia.temporary("plain"), manager = FileManager.default
        guard (try? moving ? manager.moveItem(at: file, to: place) : manager.copyItem(at: file, to: place)) != nil else { return }
        let before = lock.withLock { () -> URL? in let old = held; held = place; return old }
        if let before { try? manager.removeItem(at: before) }
    }
    var isEmpty: Bool { lock.withLock { held == nil } }
    /// The file, whose remover the caller is from now on.
    func take() -> URL? { lock.withLock { let file = held; held = nil; return file } }
}
