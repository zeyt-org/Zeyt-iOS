import CryptoKit
import Foundation

/// People's photos (data URLs) kept on the device between launches, one folder per account in Caches, under names that do not
/// say whose they are: a list shows them with its first frame and the server is asked behind it. Signing out erases them
/// (LocalData), and a write still queued then writes nothing.
public final class AvatarFiles: @unchecked Sendable {
    /// People one no longer meets go, the longest unchanged first.
    static let kept = 500
    /// As the largest photo a row decodes (UIAvatarView), in base64.
    static let largest = 700 * 1024
    private static let queue = DispatchQueue(label: "org.pairx.avatars", qos: .utility)

    private let folder: URL
    private let gate: HistoryGate

    public static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pairx-avatars", isDirectory: true)
    }

    public init(account: String, directory: URL = AvatarFiles.directory) {
        folder = Self.folder(account, directory)
        gate = HistoryGate.make(Self.key(account))
        Self.queue.async { [folder] in Self.prune(folder) }
    }

    public func photo(of person: String) -> String? {
        guard let data = try? Data(contentsOf: file(person)), let text = String(data: data, encoding: .utf8), text.hasPrefix("data:image/") else { return nil }
        return text
    }

    /// The server's answer: their photo, or nil when they have none.
    public func save(_ photo: String?, of person: String) {
        let url = file(person), folder = folder, gate = gate
        Self.queue.async {
            gate.write {
                guard let photo, photo.hasPrefix("data:image/"), photo.utf8.count <= Self.largest else { try? FileManager.default.removeItem(at: url); return }
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                #if os(iOS)
                try? Data(photo.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                #else
                try? Data(photo.utf8).write(to: url, options: .atomic)
                #endif
            }
        }
    }

    /// The server's answer, or the very text already shown when it says the same: a second copy of a photo stays in memory
    /// and is compared byte by byte with the first on every render.
    static func settled(_ answer: String?, shown: String?) -> String? { answer == shown ? shown : answer }

    static func erase(account: String, directory: URL = AvatarFiles.directory) {
        HistoryGate.close(key(account))
        try? FileManager.default.removeItem(at: folder(account, directory))
    }

    /// Waits for the queued writes (tests).
    func flush() { Self.queue.sync {} }

    private static func key(_ account: String) -> String { "avatars:" + account }
    private static func folder(_ account: String, _ directory: URL) -> URL { directory.appendingPathComponent(name(account), isDirectory: true) }
    private func file(_ person: String) -> URL { folder.appendingPathComponent(Self.name(person)) }
    private static func name(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
    private static func prune(_ folder: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]), files.count > kept else { return }
        func changed(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        for (url, _) in files.map({ ($0, changed($0)) }).sorted(by: { $0.1 < $1.1 }).prefix(files.count - kept) { try? FileManager.default.removeItem(at: url) }
    }
}
