import Foundation

/// The smart reserve: the photos and short videos of the unread messages in the chats
/// opened most, fetched while the phone has nothing better to do. All of it is decided here, on the phone; the server sees only
/// the usual requests for links.
///
/// One file at a time, and only while everything `room` looks at allows it. It never pushes anything out of the cache.
@MainActor public final class MediaReserve {
    /// A file to fetch: no key and no word of its message.
    public struct Item: Equatable, Sendable {
        public let object: String
        public let size: Int64
        public let video: Bool
        /// The bytes of its thumbnail; 0 without one.
        public let thumbnail: Int64
        var bytes: Int64 { size + thumbnail }
        init(object: String, size: Int64, video: Bool, thumbnail: Int64 = 0) {
            self.object = object; self.size = size; self.video = video; self.thumbnail = thumbnail
        }
        /// Nil for what is never fetched ahead: a file, a voice message, a round video.
        public init?(_ file: MediaFile) {
            guard file.valid, file.kind == "photo" || file.kind == "video" && file.round != true else { return nil }
            self.init(object: file.object, size: file.size, video: file.kind == "video", thumbnail: file.thumbnail?.size ?? 0)
        }
    }

    /// The phone as it is now.
    public struct Phone: Equatable, Sendable {
        public var network: MediaNetwork?
        /// A call, something going up, or any other download.
        public var busy: Bool
        /// 0…1; nil when the system does not say.
        public var battery: Double?
        public var charging: Bool
        public var lowPower: Bool
        public var free: Int64?
        /// The cache's limit («Хранилище»), 0 for none, and what is in it.
        public var limit: Int64
        public var used: Int64 = 0
        /// Bytes a second, as measured on this network.
        public var speed: Double?
        public init(network: MediaNetwork?, busy: Bool, battery: Double?, charging: Bool, lowPower: Bool, free: Int64?, limit: Int64, speed: Double?) {
            self.network = network; self.busy = busy; self.battery = battery; self.charging = charging; self.lowPower = lowPower
            self.free = free; self.limit = limit; self.speed = speed
        }
    }

    /// What may be fetched now.
    struct Room: Equatable { var bytes: Int64; var videos: Bool }

    nonisolated static let leastBattery = 0.2, leastFree: Int64 = 1 << 30, cacheShare = 0.8
    /// Slower than this, in bytes a second, videos wait.
    nonisolated static let slow = 256.0 * 1024

    /// Nil when nothing may be fetched. `spent`: what these 24 hours have taken already.
    nonisolated static func room(_ phone: Phone, _ rule: MediaRules.Reserve, spent: Int64) -> Room? {
        guard rule.enabled, rule.chats > 0, phone.network == .wifi, !phone.busy, !phone.lowPower else { return nil }
        if let battery = phone.battery, battery < leastBattery, !phone.charging { return nil }
        guard let free = phone.free else { return nil }
        var bytes = min(rule.dailyBytes - spent, free - leastFree)
        if phone.limit > 0 { bytes = min(bytes, Int64(Double(phone.limit) * cacheShare) - phone.used) }
        return bytes > 0 ? Room(bytes: bytes, videos: (phone.speed ?? slow) >= slow) : nil
    }

    /// What the app gives it: the phone, nil while there is no way to the files; the bytes in the cache; the files of the unread
    /// messages in so many chats, in the order to fetch them; whether one is on the phone; and the fetching itself.
    public struct Source {
        var phone: @MainActor () -> Phone?
        var used: @MainActor () async -> Int64
        var items: @MainActor (Int) async -> [Item]
        var has: @MainActor (Item) -> Bool
        var fetch: @Sendable (Item) async throws -> Void
        public init(phone: @escaping @MainActor () -> Phone?, used: @escaping @MainActor () async -> Int64, items: @escaping @MainActor (Int) async -> [Item],
                    has: @escaping @MainActor (Item) -> Bool, fetch: @escaping @Sendable (Item) async throws -> Void) {
            self.phone = phone; self.used = used; self.items = items; self.has = has; self.fetch = fetch
        }
    }

    /// How often it looks whether there is something to fetch.
    static let pause: TimeInterval = 20

    private let source: Source
    private let habits: ChatHabits
    private let autoload: MediaAutoload
    private let now: () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var running: Task<Void, Never>?
    private var fetching: Task<Void, Error>?
    private var observer: NSObjectProtocol?
    /// Counted into the day already, and those that did not come: they are not tried again while the app stays on the screen.
    private var counted: Set<String> = [], failed: Set<String> = []

    public convenience init(store: ChatStore, source: Source) {
        self.init(habits: store.history.habits, source: source)
    }
    init(habits: ChatHabits, source: Source, autoload: MediaAutoload = .shared, now: @escaping () -> Date = { Date() },
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.habits = habits; self.source = source; self.autoload = autoload; self.now = now; self.sleep = sleep
    }

    /// The app is on the screen.
    public func start() {
        guard running == nil else { return }
        failed = []
        // Off Wi-Fi on the way, it stops at once: the rules of the new network may still let a photo in.
        observer = NotificationCenter.default.addObserver(forName: MediaAutoload.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.networkChanged() }
        }
        running = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let more = await self?.round() else { return }
                if !more { do { try await sleep(Self.pause) } catch { return } }
            }
        }
    }
    /// The app is not on the screen any more, or the account is gone. What has come of a big file waits for the next time.
    public func stop() {
        running?.cancel(); running = nil
        fetching?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
    func networkChanged() { if autoload.network != .wifi { fetching?.cancel() } }

    /// Fetches one file, if there is one and its time. True when it came: another may follow at once.
    func round() async -> Bool {
        let rules = autoload.rules
        guard let phone = source.phone(), Self.room(phone, rules.reserve, spent: habits.spent(now: now())) != nil else { return false }
        let missing = await source.items(rules.reserve.chats).filter { item in
            !failed.contains(item.object) && rules.loads(item.video ? .video : .photo, size: item.size, on: .wifi) && !source.has(item)
        }
        guard !missing.isEmpty else { return false }
        let used = phone.limit > 0 ? await source.used() : 0
        // Looked at again: the cache was counted meanwhile.
        guard !Task.isCancelled, var after = source.phone() else { return false }
        after.used = used
        guard let room = Self.room(after, rules.reserve, spent: habits.spent(now: now())),
              let item = missing.first(where: { $0.bytes <= room.bytes && (room.videos || !$0.video) }) else { return false }
        // Counted as it is asked for: one that breaks off has used the line too.
        if counted.insert(item.object).inserted { habits.spend(item.bytes, now: now()) }
        let task = Task { [autoload, fetch = source.fetch] in
            try await FetchWant.$current.withValue(.reserve) {
                try await autoload.whileAllowed(item.video ? .video : .photo, size: item.size) { try await fetch(item) }
            }
        }
        fetching = task
        defer { if fetching == task { fetching = nil } }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            return true
        } catch {
            // Stopped, it is taken up again; anything else waits for the next time the app comes to the screen.
            if !task.isCancelled, !(error is MediaNotLoaded) { failed.insert(item.object) }
            return false
        }
    }
}
