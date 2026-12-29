import Foundation

// «Поделиться» from another app into Pairx, as Android's AppShare/SharePlan: text, links, photos, videos and files from the
// system's share sheet go to a chat picked there. The Share Extension (Share) prepares what is shared in the App Group
// and picks the chat from the list the app left it; the app sends it through the chat's queue once it is open
// (ChatStore.sendShared). Every message's key is made here, so a repeat after an interrupted delivery is the same message
// (`client_message_id`). Self-contained: the extension's target compiles this file alone.

/// A chat the extension may offer: where I may write, and send files when files go.
public struct SharedChat: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var saved: Bool
    public var group: Bool
    /// Files may go here (a group's media right).
    public var media: Bool
    public var archived: Bool
    /// «@username» of a person, or the size of a group.
    public var subtitle: String?
    public init(id: String, name: String, saved: Bool, group: Bool, media: Bool, archived: Bool, subtitle: String?) {
        self.id = id; self.name = name; self.saved = saved; self.group = group; self.media = media; self.archived = archived; self.subtitle = subtitle
    }
}

/// One share waiting for the app: the words, the files beside the manifest, the chat, whose account.
public struct ShareEntry: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case photo, video, file }
    public struct Item: Codable, Equatable, Sendable {
        public var key: String
        public var kind: Kind
        /// The name the message shows for a video or a file; the file beside the manifest is `file`.
        public var name: String
        public var file: String
        public var width: Int?
        public var height: Int?
        public var duration: Double?
        public init(key: String, kind: Kind, name: String, file: String, width: Int? = nil, height: Int? = nil, duration: Double? = nil) {
            self.key = key; self.kind = kind; self.name = name; self.file = file; self.width = width; self.height = height; self.duration = duration
        }
    }
    public var id: String
    public var account: String
    public var conversation: String
    public var text: String
    /// The key of the message the words go in when no file carries them.
    public var textKey: String
    public var items: [Item]
    /// Seconds since 1970.
    public var created: Double
    public init(id: String, account: String, conversation: String, text: String, textKey: String, items: [Item], created: Double) {
        self.id = id; self.account = account; self.conversation = conversation; self.text = text; self.textKey = textKey; self.items = items; self.created = created
    }
}

public enum ShareInbox {
    /// As many files as the chat's queue holds at once, each up to 10 МБ, the words up to what a message holds (Outbox).
    public static let items = 5, fileBytes = 10 * 1024 * 1024, textCodePoints = 4000
    /// A share the app could not deliver in a week is dropped: the chat may be gone.
    static let lifetime: TimeInterval = 7 * 24 * 3600
    public static let group = "group.org.example.zeyt"
    public static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }

    private static func root(_ base: URL?) -> URL? { base?.appendingPathComponent("share-v1", isDirectory: true) }
    private static func inbox(_ base: URL?) -> URL? { root(base)?.appendingPathComponent("inbox", isDirectory: true) }
    private static func chatsFile(_ base: URL?) -> URL? { root(base)?.appendingPathComponent("chats.json") }
    private struct Chats: Codable { var account: String; var chats: [SharedChat] }
    private static let manifest = "manifest.json"

    // MARK: The chats the extension offers

    /// Left by the app for the extension, of the account signed in.
    public static func saveChats(account: String, chats: [SharedChat], base: URL? = container) {
        guard let file = chatsFile(base), let data = try? JSONEncoder().encode(Chats(account: account, chats: chats)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    public static func chats(base: URL? = container) -> (account: String, chats: [SharedChat])? {
        guard let file = chatsFile(base), let data = try? Data(contentsOf: file), let chats = try? JSONDecoder().decode(Chats.self, from: data), !chats.account.isEmpty else { return nil }
        return (chats.account, chats.chats)
    }
    /// Signed out: neither the chats nor anything shared waits here.
    public static func clear(base: URL? = container) {
        guard let root = root(base) else { return }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Shares

    /// A new share's folder: the extension writes its files here, then `commit`s the manifest.
    public static func begin(base: URL? = container) -> (id: String, folder: URL)? {
        let id = UUID().uuidString.lowercased()
        guard let folder = inbox(base)?.appendingPathComponent(id, isDirectory: true),
              (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        return (id, folder)
    }
    /// The manifest goes last: a folder without one is a share not finished.
    public static func commit(_ entry: ShareEntry, base: URL? = container) throws {
        guard let folder = inbox(base)?.appendingPathComponent(entry.id, isDirectory: true) else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(entry).write(to: folder.appendingPathComponent(manifest), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    /// The finished shares of `account`, oldest first. Another account's, an old one and an unfinished one past a day are dropped.
    public static func pending(account: String, base: URL? = container, now: Date = Date()) -> [ShareEntry] {
        guard let inbox = inbox(base), let folders = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        var out: [ShareEntry] = []
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(manifest)) else {
                let made = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if now.timeIntervalSince(made) > 24 * 3600 { try? FileManager.default.removeItem(at: folder) }
                continue
            }
            guard let entry = try? JSONDecoder().decode(ShareEntry.self, from: data), entry.id == folder.lastPathComponent,
                  entry.account == account, now.timeIntervalSince1970 - entry.created < lifetime else {
                try? FileManager.default.removeItem(at: folder); continue
            }
            out.append(entry)
        }
        return out.sorted { $0.created < $1.created }
    }
    /// A file of a share, only by its own name inside the share's folder.
    public static func data(_ item: ShareEntry.Item, of entry: ShareEntry, base: URL? = container) -> Data? {
        guard !item.file.isEmpty, !item.file.contains("/"), !item.file.hasPrefix("."),
              let url = inbox(base)?.appendingPathComponent(entry.id, isDirectory: true).appendingPathComponent(item.file) else { return nil }
        return try? Data(contentsOf: url)
    }
    public static func remove(_ id: String, base: URL? = container) {
        guard UUID(uuidString: id) != nil, let folder = inbox(base)?.appendingPathComponent(id, isDirectory: true) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Words

    /// The subject leads when the text does not carry it (a page's title before its link), cut to what a message holds.
    public static func words(_ text: String?, subject: String?) -> String {
        let body = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (subject ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let joined = title.isEmpty || body.contains(title) ? body : body.isEmpty ? title : title + "\n" + body
        let scalars = joined.unicodeScalars
        guard scalars.count > textCodePoints else { return joined }
        var cut = String.UnicodeScalarView(); cut.append(contentsOf: scalars.prefix(textCodePoints))
        return String(cut).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// What goes: «Фото», «3 файла», «Ссылка».
    public static func summary(text: String, kinds: [ShareEntry.Kind]) -> String {
        guard let first = kinds.first else { return text.range(of: #"^https?://\S+$"#, options: [.regularExpression, .caseInsensitive]) != nil ? Strings.Share.link : Strings.Share.text }
        if kinds.count == 1 { return [.photo: Strings.Share.photo, .video: Strings.Share.video][first] ?? Strings.Share.file }
        guard kinds.allSatisfy({ $0 == first }) else { return Strings.Share.attachments(kinds.count) }
        switch first {
        case .photo: return Strings.Share.photos(kinds.count)
        case .video: return Strings.Share.videos(kinds.count)
        case .file: return Strings.Share.files(kinds.count)
        }
    }
}
