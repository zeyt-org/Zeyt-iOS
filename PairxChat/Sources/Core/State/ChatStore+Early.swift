import Foundation

/// An item of an album goes up as soon as it is made ready, while the rest is still being made: into the media storage only,
/// where nothing of the message is seen. The message then finds it there, or goes on with what is left of it (`sendAlbum`);
/// what fails here goes up there.
final class EarlyUpload {
    let file = EarlyKeptUpload(), thumbnail = EarlyKeptUpload()
    let kept: MediaSending.Kept
    let pulse = TransferPulse()
    var work: Task<Void, Never>?
    /// It has a place among the uploads.
    var begun = false
    var done = false
    var fraction = 0.0
    init() { kept = MediaSending.Kept(file: file, thumbnail: thumbnail) }
}

/// The upload of a file whose message is not in the queue yet. `handOver` once it is: from then on the queue has the ciphertext
/// and the record too, and the app closed in the middle goes on from there.
final class EarlyKeptUpload: KeptUpload, @unchecked Sendable {
    let sealed = EncryptedMedia.temporary("sealed")
    var replaceable: Bool { true }
    private let lock = NSLock()
    private var record: UploadRecord?, next: KeptUpload?, linked = false
    func read() -> UploadRecord? { lock.withLock { record } }
    func write(_ record: UploadRecord) { lock.withLock { self.record = record; pass() } }
    func handOver(to place: KeptUpload) { lock.withLock { guard next == nil, place.replaceable else { return }; next = place; pass() } }
    private func pass() {
        guard let next, let record else { return }
        if !linked {
            // The same bytes under a second name: whichever is removed first leaves the other.
            try? FileManager.default.removeItem(at: next.sealed)
            guard (try? FileManager.default.linkItem(at: sealed, to: next.sealed)) != nil else { return }
            linked = true
        }
        next.write(record)
    }
    deinit { try? FileManager.default.removeItem(at: sealed) }
}

/// One ring for a whole album, by the bytes: a big video among photos would hold it still. Its items may move side by side.
final class AlbumRing: @unchecked Sendable {
    private let lock = NSLock(), sizes: [Double], report: UploadProgress
    private var shares: [Double]
    init(_ sizes: [Double], report: @escaping UploadProgress) { self.sizes = sizes; self.report = report; shares = sizes.map { _ in 0 } }
    func moved(_ index: Int, _ share: Double) {
        let whole = lock.withLock { () -> Double in
            shares[index] = max(shares[index], min(1, share))
            return zip(shares, sizes).reduce(0) { $0 + $1.0 * $1.1 } / sizes.reduce(0, +)
        }
        report(whole)
    }
}

extension ChatStore {
    /// How long nothing of an early upload may move before it gives its place back.
    private static let earlyPatience = 90

    /// `message`: as it is shown, with that item ready. The last one made needs no start: the message goes at once.
    func uploadEarly(_ message: PendingMessage, _ key: String) {
        guard isPreparing(message), connected, storageReady, earlyUploads[key] == nil, var entry = message.album?.first(where: { $0.key == key }),
              (try? uploadRoute(message)) == .storage else { return }
        var clone: URL?
        if let file = entry.media?.file {
            // The queue will take the file away under its own name: a clone takes no room.
            let place = EncryptedMedia.temporary("plain")
            guard (try? FileManager.default.copyItem(at: file, to: place)) != nil else { return }
            clone = place; entry.media?.file = place
        }
        let upload = EarlyUpload(), item = entry, conversation = message.conversation, place = "early-" + key, big = clone != nil
        earlyUploads[key] = upload
        let progress: UploadProgress = { fraction in upload.pulse.beat(); Task { @MainActor in upload.fraction = max(upload.fraction, fraction) } }
        let work = TransferPulse.$current.withValue(upload.pulse) { Task { [weak self] in
            defer { if let clone { try? FileManager.default.removeItem(at: clone) } }
            guard let self else { return }
            defer { upload.done = true; self.leaveUploads(place) }
            do {
                try await self.uploadPlace(place, big: big)
                // Asked after the wait: the chat may have turned protected, and the connection gone.
                guard self.connected, self.storageReady, try self.uploadRoute(message) == .storage else { return }
                upload.begun = true
                if let media = item.media {
                    _ = try await MediaSending.media(media, poster: item.poster, conversation: conversation, kept: upload.kept, request: self.uploadRequest, progress: progress)
                } else if let photo = item.photo {
                    _ = try await MediaSending.photo(try MediaValidation.photoBytes(base64: photo.image), conversation: conversation, kept: upload.kept, request: self.uploadRequest, progress: progress)
                }
            } catch {}
        } }
        upload.work = work
        Task {
            var left = Self.earlyPatience, seen = 0
            while left > 0, !upload.done {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let moved = upload.pulse.count
                if moved != seen || !upload.begun { seen = moved; left = Self.earlyPatience } else { left -= 1 }
            }
            if !upload.done { work.cancel() }
        }
    }

    /// The message goes now. What still waits for a place goes with it; what is on its way goes on, and its place counts for it.
    /// True when a big file of the message is among those.
    func settleEarly(_ album: [AlbumItemDraft]) -> Bool {
        var big = false
        for entry in album {
            guard let upload = earlyUploads[entry.key] else { continue }
            if !upload.begun { upload.work?.cancel(); earlyUploads[entry.key] = nil } else if !upload.done, entry.media?.file != nil { big = true }
        }
        return big
    }

    /// The queue has the message: from now on it keeps the uploads too, as it keeps its own (`keptUpload`).
    func adoptEarly(_ item: PendingMessage, _ album: [AlbumItemDraft]) async {
        for (index, entry) in album.enumerated() {
            guard let upload = earlyUploads[entry.key] else { continue }
            if uploadsKept[item.key]?[entry.key] == nil { uploadsKept[item.key, default: [:]][entry.key] = upload.kept }
            let slot = "album-\(index)-" + (entry.media != nil ? "media" : "photo"), plain = item.sealed != true
            if plain || entry.media?.file != nil, let place = await outbox.keptUpload(item, slot: slot) { upload.file.handOver(to: place) }
            if plain, let place = await outbox.keptUpload(item, slot: slot + "-thumbnail") { upload.thumbnail.handOver(to: place) }
        }
    }

    /// Waits until the item's early upload is over, however it ended; given up with the message's own attempt.
    func joinEarly(_ key: String, progress: UploadProgress) async throws {
        guard let upload = earlyUploads[key] else { return }
        defer { if earlyUploads[key] === upload { earlyUploads[key] = nil } }
        var seen = 0
        while !upload.done {
            let moved = upload.pulse.count
            if moved != seen { seen = moved; progress(upload.fraction) }
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { upload.work?.cancel(); throw error }
        }
    }

    /// Nobody waits for them any more.
    func forgetEarly(_ keys: [String]) { for key in keys { earlyUploads.removeValue(forKey: key)?.work?.cancel() } }
}
