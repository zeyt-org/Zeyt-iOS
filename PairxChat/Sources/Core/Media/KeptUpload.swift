import Foundation

/// A file's upload as the queue remembers it: the ciphertext, what it was made with, and the storage's upload. An
/// attempt that broke off, or one of an app that was closed, goes on with it: the same bytes under the same
/// `client_request_id`, so the storage gives back the same upload and only the parts it has not got go up
/// (EncryptedMedia.upload).
struct UploadRecord: Codable, Equatable, Sendable {
    var request: String
    /// What the storage named the upload; nil until it has.
    var upload: String?
    /// With the file's key inside: the record is only kept where the queued message itself is.
    var key: Data
    var sha256: Data
    /// The content's own size, and the ciphertext's.
    var size: Int64
    var total: Int64

    /// The same bytes as a new upload: the storage knows the old one no longer.
    func anew() -> UploadRecord {
        var copy = self
        copy.request = UUID().uuidString.lowercased(); copy.upload = nil
        return copy
    }
}

/// Where the queue keeps the upload of one message's file: beside the message, and gone with it.
protocol KeptUpload: Sendable {
    /// The ciphertext.
    var sealed: URL { get }
    /// Whether a new ciphertext may take its place. The one of a protected chat is the queue's only sound copy of the file.
    var replaceable: Bool { get }
    func read() -> UploadRecord?
    /// Nothing is written for a message that has left the queue.
    func write(_ record: UploadRecord)
}

/// The upload of a small file the queue's folder cannot keep (a protected chat's, whose key is written nowhere but in the
/// vault): between the attempts of this run. A new upload each time would take one more of the few places the storage gives
/// to those not finished, for a day.
final class MemoryKeptUpload: KeptUpload, @unchecked Sendable {
    let sealed = EncryptedMedia.temporary("sealed")
    var replaceable: Bool { true }
    private let lock = NSLock()
    private var record: UploadRecord?
    func read() -> UploadRecord? { lock.withLock { record } }
    func write(_ record: UploadRecord) { lock.withLock { self.record = record } }
    deinit { try? FileManager.default.removeItem(at: sealed) }
}

/// The upload of a message in the plain queue (FileOutboxStorage), or of a story (StoryUploadQueue): two files in its folder.
struct FileKeptUpload: KeptUpload {
    let folder: URL
    let slot: String
    /// What the queue itself keeps in the folder while the upload is wanted.
    var owner = "message.json"
    var sealed: URL { folder.appendingPathComponent("sealed-" + slot) }
    var replaceable: Bool { true }
    private var record: URL { folder.appendingPathComponent("upload-\(slot).json") }

    func read() -> UploadRecord? {
        (try? Data(contentsOf: record)).flatMap { try? JSONDecoder().decode(UploadRecord.self, from: $0) }
    }
    func write(_ value: UploadRecord) {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(owner).path) else { return }
        try? JSONEncoder().encode(value).write(to: record, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    /// The next attempt begins anew.
    func forget() { for file in [record, sealed] { try? FileManager.default.removeItem(at: file) } }
}
