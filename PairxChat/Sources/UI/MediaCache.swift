import Foundation
import UIKit

/// Chat media kept on the phone, one place for every kind (photos, videos, files, voice messages, round videos): what
/// was downloaded once is not downloaded again, for this account, until the cache limit or «Очистить» removes it.
///
/// The files are Core's AttachmentFiles under Caches/pairx-attachments. The limit is the device's choice in «Хранилище»
/// (none unless chosen, as «Хранить медиа» keeps media always); past it the attachments opened longest ago go first. Signing out erases the
/// account's folder (PairxChatMedia.reset). Usable from any thread.
final class MediaCache: @unchecked Sendable {
    static let shared = MediaCache()

    /// The choices «Хранилище» offers, in bytes; 0 is «Без ограничений». Gigabytes as the page counts what is kept (and
    /// iPhone Storage counts): a decimal 5 GB limit reads «5 ГБ» beside a total that can reach it, not «5,37 ГБ».
    static let limits: [Int64] = [1, 5, 10, 20, 50].map { Int64($0) * 1_000_000_000 } + [0]
    /// Nothing is removed by itself until the person sets a limit or a keep period.
    static let defaultLimit: Int64 = 0
    private static let limitKey = "pairx.storage.limit.v1"
    /// «Хранить медиа»: three days, a week, a month, or 0 for always (the default).
    static let keepChoices: [Int] = [3, 7, 30, 0]
    private static let keepKey = "pairx.storage.keep.v1"

    let files: AttachmentFiles
    private static let extensions: [AttachmentFiles.Kind: String] = [.photos: ".jpg", .voice: ".m4a", .circles: ".mp4", .videos: ".mp4"]
    private let lock = NSLock()
    private var trimScheduled = false
    /// One file is put in its place at a time: several who asked for the same one get it at the same moment.
    private let placing = NSLock()
    private let queue = DispatchQueue(label: "org.pairx.media-cache", qos: .utility)

    init(root: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pairx-attachments", isDirectory: true)) {
        files = AttachmentFiles(root: root)
        // «Хранить медиа» counts days: the app coming back is when old media are looked for, besides new downloads.
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.trimSoon(delay: 3)
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { _ in EncryptedStreams.shared.slim() }
    }

    /// The most the media may take on this device; 0 keeps everything.
    var limit: Int64 {
        get {
            // Only one of the offered choices: anything else (an earlier build's value) reads as the default.
            let saved = (UserDefaults.standard.object(forKey: Self.limitKey) as? NSNumber)?.int64Value
            return saved.flatMap { Self.limits.contains($0) ? $0 : nil } ?? Self.defaultLimit
        }
        set { UserDefaults.standard.set(NSNumber(value: newValue), forKey: Self.limitKey); trimSoon(delay: 0) }
    }

    /// How many days media stay after they were last opened; 0 keeps them until the size limit or a clearing.
    var keepDays: Int {
        get {
            let saved = UserDefaults.standard.integer(forKey: Self.keepKey)
            return Self.keepChoices.contains(saved) ? saved : 0
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.keepKey); trimSoon(delay: 0) }
    }

    func key(for url: URL) -> String { AttachmentFiles.key(AttachmentFiles.identity(of: url)) }

    /// The kept file of this address for the signed-in account, marked as just opened unless `touch` is false (a bubble
    /// only showing whether its file is on the phone has not opened it, and «Хранить медиа» must still let it go).
    func file(for url: URL, touch: Bool = true) -> URL? {
        let account = PairxChatMedia.account
        guard !account.isEmpty, let file = files.localFile(account: account, key: key(for: url)) else { return nil }
        if touch { files.touch(file) }
        return file
    }

    /// The kept file of this address for a download whose turn has come: another may have brought it meanwhile.
    func here(_ url: URL, account: String) -> @Sendable () -> URL? {
        let files = files, key = key(for: url)
        return { account.isEmpty || account != PairxChatMedia.account ? nil : files.localFile(account: account, key: key) }
    }

    /// The kept bytes of this address, if any.
    func data(for url: URL) -> Data? {
        file(for: url).flatMap { try? Data(contentsOf: $0) }
    }

    /// Keeps downloaded bytes for this address; nothing for another account than the one they were fetched for.
    func store(_ data: Data, for url: URL, kind: AttachmentFiles.Kind, account: String) {
        guard !account.isEmpty, account == PairxChatMedia.account, !data.isEmpty else { return }
        // The player tells the format by the extension the address lacks (`/chat/media/<id>`).
        let base = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
        let name = URL(fileURLWithPath: base).pathExtension.isEmpty ? base + Self.extensions[kind, default: ""] : base, key = key(for: url)
        placing.withLock {
            if files.localFile(account: account, key: key) == nil { _ = try? files.store(data, account: account, kind: kind, key: key, name: name) }
        }
        trimSoon()
    }

    /// Keeps a downloaded file (moved in) for this address under its own name.
    @discardableResult
    func store(file temporary: URL, for url: URL, kind: AttachmentFiles.Kind, name: String, account: String) throws -> URL {
        guard !account.isEmpty, account == PairxChatMedia.account else { throw CancellationError() }
        let key = key(for: url)
        let file = try placing.withLock { try files.store(temporary, account: account, kind: kind, key: key, name: name) }
        trimSoon()
        return file
    }

    /// Removes what is kept for this address.
    func remove(for url: URL, account: String) {
        guard !account.isEmpty else { return }
        for kind in AttachmentFiles.Kind.allCases { try? FileManager.default.removeItem(at: files.folder(account: account, kind: kind, key: key(for: url))) }
    }

    /// The file of this address: the kept one, or downloaded through the chat's transport, once for all who ask for it
    /// (MediaDispatcher), and kept as `kind`.
    func file(for url: URL, kind: AttachmentFiles.Kind) async throws -> URL {
        if AttachmentURL.isDemo(url) { return url }
        if let file = file(for: url) { return file }
        _ = try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url), keep: kind)
        guard let file = file(for: url) else { throw URLError(.cannotCreateFile) }
        return file
    }

    /// The trim walks the folders: after a burst of downloads, once.
    func trimSoon(delay: TimeInterval = 5) {
        let schedule: Bool = lock.withLock { if trimScheduled { return false }; trimScheduled = true; return true }
        guard schedule else { return }
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.trimScheduled = false }
            let account = PairxChatMedia.account
            guard !account.isEmpty else { return }
            var removed = self.files.tidy(account: account)
            // Nothing chosen (the default): no walk over the folders after each download.
            let days = self.keepDays, limit = self.limit
            if days > 0 { removed += self.files.trim(account: account, olderThan: Date(timeIntervalSinceNow: -Double(days) * 86_400)) }
            if limit > 0 { removed += self.files.trim(account: account, limit: limit) }
            // «Хранилище» measures everything again only when something went.
            if removed > 0 { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) } }
        }
    }

    /// Posted after the kept media changed size (a trim, a clearing); «Хранилище» reads the sizes again.
    static let changed = Notification.Name("PairxMediaCacheChanged")
}

/// One's own photos, videos, voice messages and files, kept as they were sent: opened, they are on the phone already.
extension MediaCache: SentMediaKeeping {
    func keep(_ media: SentMedia, account: String) async {
        defer { try? FileManager.default.removeItem(at: media.file) }
        guard let address = media.address else { return }
        // The same names a download gives them.
        let name = media.name ?? (media.kind == .videos ? Strings.Profile.videoFileName : media.object + Self.extensions[media.kind, default: ""])
        _ = try? store(file: media.file, for: address, kind: media.kind, name: name, account: account)
    }
    func drop(_ objects: [String], account: String) async {
        for object in objects {
            for preview in [false, true] {
                if let address = MediaURL.file(base: URL(string: "https://media.local")!, object: object, preview: preview) { remove(for: address, account: account) }
            }
        }
    }
}
