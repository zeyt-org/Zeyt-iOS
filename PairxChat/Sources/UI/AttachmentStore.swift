import Foundation

/// Chat files and videos kept on the phone once downloaded, as a messenger keeps them: a file opens again at once
/// instead of being fetched anew each time, and a download shows its progress on the bubble and can be cancelled.
///
/// The files are MediaCache's, with the photos and voice messages: per account, under the limit chosen in «Хранилище»,
/// erased on sign-out (PairxChatMedia.reset); switching accounts cancels what was in flight. The system may also clear
/// Caches when the phone runs out of space.
@MainActor final class AttachmentStore {
    static let shared = AttachmentStore()
    /// Posted when an attachment's state changes; `object` is its key (`key(for:)`).
    static let changed = Notification.Name("PairxAttachmentStoreChanged")

    enum State: Equatable {
        case remote
        /// The share downloaded, 0…1.
        case loading(Double)
        case local(URL)
    }
    enum Outcome: Equatable { case file(URL), failed, cancelled }

    private var tasks: [String: Task<Outcome, Never>] = [:]
    private var progress: [String: Double] = [:]
    private var meters: [String: TransferMeter] = [:]
    private var cancelled: Set<String> = []
    /// Those nobody tapped (`loadAhead`), and those the person stopped: they wait for a tap in this run.
    private var ahead: Set<String> = [], declined: Set<String> = []
    private var cache: MediaCache { .shared }

    /// One attachment, whatever the account query its address carries: the path of a server file, the file of a demo.
    func key(for url: URL) -> String { cache.key(for: url) }

    /// The downloaded file, if it is on the phone. A demo file is downloaded too (a copy), as in the real chat.
    func localFile(for url: URL) -> URL? { cache.file(for: url) }

    /// What a bubble shows: asked on every pass over the chat, so it only looks and does not mark the file as opened.
    func state(for url: URL) -> State {
        let key = key(for: url)
        if tasks[key] != nil { return .loading(progress[key] ?? 0) }
        return cache.file(for: url, touch: false).map(State.local) ?? .remote
    }

    /// How far a big file's download is, for the words in its bubble; nil when it is small or not on its way.
    func transfer(for url: URL) -> TransferMeter.Reading? {
        guard let reading = meters[key(for: url)]?.reading() else { return nil }
        // Before its first byte a download is not «being prepared»: nothing has come yet.
        return reading.state == .preparing ? TransferMeter.Reading(state: .moving, done: 0, total: reading.total) : reading
    }

    /// Downloads the attachment unless it is here or on its way; the same task for every caller. `size`, when the
    /// message says it, must match what came.
    @discardableResult func download(_ url: URL, name: String, size: Int64?, kind: AttachmentFiles.Kind = .files) -> Task<Outcome, Never> {
        let key = key(for: url)
        // One coming by itself could stop with its bubble: this one takes its place, and its bytes (MediaDispatcher).
        let before = ahead.remove(key).flatMap { tasks[$0] }
        if before == nil, let running = tasks[key] { return running }
        if let file = localFile(for: url) { return Task { .file(file) } }
        guard !PairxChatMedia.account.isEmpty else { return Task { .failed } }
        declined.remove(key)
        let task = begin(url, key: key, name: name, size: size, kind: kind) {
            try await FetchWant.$current.withValue(.opened, operation: $0)
        }
        before?.cancel()
        return task
    }

    /// A file on the screen that comes by itself, where the rules let it (MediaAutoload).
    func loadAhead(_ url: URL, name: String, size: Int64?) {
        let key = key(for: url)
        guard tasks[key] == nil, !declined.contains(key), !PairxChatMedia.account.isEmpty, MediaAutoload.shared.loads(.file, size: size),
              cache.file(for: url, touch: false) == nil else { return }
        ahead.insert(key)
        begin(url, key: key, name: name, size: size, kind: .files) { load in
            try await MediaAutoload.shared.whileAllowed(.file, size: size) { try await FetchWant.$current.withValue(.next, operation: load) }
        }
    }
    /// Its bubble left the screen: one that came by itself stops, and goes on from its bytes when it is back.
    func letGo(_ url: URL) {
        let key = key(for: url)
        guard ahead.remove(key) != nil, let task = tasks.removeValue(forKey: key) else { return }
        cancelled.insert(key)
        task.cancel()
        progress[key] = nil; meters[key] = nil
    }

    private typealias Load = @Sendable () async throws -> URL
    @discardableResult private func begin(_ url: URL, key: String, name: String, size: Int64?, kind: AttachmentFiles.Kind,
                                          _ how: @escaping @Sendable (@escaping Load) async throws -> URL) -> Task<Outcome, Never> {
        let account = PairxChatMedia.account, cache = cache
        cancelled.remove(key)
        progress[key] = 0
        meters[key] = size.flatMap { TransferMeter(total: $0) }
        let task = Task<Outcome, Never> { [weak self] in
            let report: @Sendable (Double) -> Void = { value in Task { @MainActor in AttachmentStore.shared.moved(key, to: value) } }
            do {
                return .file(try await how {
                    try await PairxChatMedia.session.download(for: AttachmentURL.authorizedRequest(url), progress: report) { temporary in
                        defer { try? FileManager.default.removeItem(at: temporary) }
                        if let size, size > 0, (try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) != size {
                            throw URLError(.cannotDecodeContentData)
                        }
                        try Task.checkCancellation()
                        return try cache.store(file: temporary, for: url, kind: kind, name: name, account: account)
                    }
                })
            } catch {
                return await MainActor.run { [weak self] in self?.cancelled.contains(key) == true } ? .cancelled : .failed
            }
        }
        tasks[key] = task
        notify(key)
        Task { [weak self] in
            _ = await task.value
            // Another may have taken its place.
            guard let self, self.tasks[key] == task else { return }
            self.ahead.remove(key)
            self.tasks[key] = nil; self.progress[key] = nil; self.meters[key] = nil; self.cancelled.remove(key)
            self.notify(key)
        }
        return task
    }

    func cancel(_ url: URL) {
        let key = key(for: url)
        guard let task = tasks[key] else { return }
        cancelled.insert(key); declined.insert(key)
        task.cancel()
        if let object = try? AttachmentURL.encryptedObject(url).object.object { EncryptedMedia.shared.discard(object) }
    }

    /// Marks a file as just opened, so the trim keeps it longest.
    func touch(_ file: URL) { cache.files.touch(file) }

    /// Another account is in: what was downloading for the last one stops.
    func switched(to account: String) {
        for (key, task) in tasks { cancelled.insert(key); task.cancel() }
        declined = []
    }

    /// Signed out: the account's media go, photos and voice messages too.
    func erase(account: String) {
        switched(to: "")
        guard !account.isEmpty else { return }
        cache.files.erase(account: account)
    }

    /// «Хранилище» cleared a kind or everything: what is downloading stops, and the bubbles show their arrows again.
    func cleared() {
        switched(to: "")
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private var lastNotified: [String: Double] = [:]
    private func moved(_ key: String, to value: Double) {
        guard tasks[key] != nil else { return }
        progress[key] = value
        meters[key]?.moved(to: value)
        // A few dozen steps for the ring, not one per received packet.
        if abs(value - (lastNotified[key] ?? -1)) >= 0.02 || value >= 1 { notify(key) }
    }
    private func notify(_ key: String) {
        lastNotified[key] = progress[key]
        NotificationCenter.default.post(name: Self.changed, object: key)
    }
}
