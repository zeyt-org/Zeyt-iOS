import Foundation

/// How soon a file is wanted, the least urgent first.
public enum FetchWant: Int, CaseIterable, Comparable, Sendable {
    /// The smart reserve and the beginnings of videos.
    case reserve
    /// Needed in a moment: a video on the screen whole, the photo beside the one in the viewer, the next story.
    case next
    /// On the screen: a thumbnail, a photo in its bubble.
    case shown
    /// The person tapped it: the viewer, playback, «download».
    case opened

    /// Of the downloads begun in this task.
    @TaskLocal public static var current: FetchWant = .shown

    public static func < (a: FetchWant, b: FetchWant) -> Bool { a.rawValue < b.rawValue }

    /// The same said to URLSession about its own connections.
    var priority: Float {
        switch self {
        case .reserve: return 0.1
        case .next: return 0.25
        case .shown: return 0.5
        case .opened: return 0.75
        }
    }
}

/// How soon the downloads of a task are wanted when that changes on the way: the viewer's next photo becomes the one looked at.
/// Goes before `FetchWant.current`.
public final class FetchWish: @unchecked Sendable {
    @TaskLocal public static var current: FetchWish?

    private let lock = NSLock()
    private var value: FetchWant
    private var followers: [UUID: @Sendable (FetchWant) -> Void] = [:]

    public init(_ want: FetchWant) { value = want }

    public var want: FetchWant {
        get { lock.withLock { value } }
        set {
            let told: [@Sendable (FetchWant) -> Void] = lock.withLock {
                guard value != newValue else { return [] }
                value = newValue
                return Array(followers.values)
            }
            for tell in told { tell(newValue) }
        }
    }

    func follow(_ id: UUID, _ tell: @escaping @Sendable (FetchWant) -> Void) { lock.withLock { followers[id] = tell } }
    func unfollow(_ id: UUID) { lock.withLock { _ = followers.removeValue(forKey: id) } }

    /// What this task wants now.
    static var now: FetchWant { current?.want ?? FetchWant.current }
}

/// One download in the dispatcher's queue, as its requests know it.
final class FetchLine: @unchecked Sendable {
    /// The download this task belongs to, if it goes through the dispatcher.
    @TaskLocal static var current: FetchLine?

    let id = UUID()
    private weak var dispatcher: MediaDispatcher?
    private let lock = NSLock()
    private var wanted: FetchWant
    private var keeps = false
    private var tasks: [ObjectIdentifier: URLSessionTask] = [:]

    init(_ want: FetchWant, dispatcher: MediaDispatcher? = nil) { wanted = want; self.dispatcher = dispatcher }

    /// It is being stopped only because those who waited have left, or for something more urgent: what has come is worth keeping.
    var left: Bool { get { lock.withLock { keeps } } set { lock.withLock { keeps = newValue } } }

    var want: FetchWant {
        get { lock.withLock { wanted } }
        set {
            lock.withLock {
                guard wanted != newValue else { return }
                wanted = newValue
                for task in tasks.values { task.priority = newValue.priority }
            }
        }
    }

    func add(_ task: URLSessionTask) {
        lock.withLock { tasks[ObjectIdentifier(task)] = task; task.priority = wanted.priority }
    }
    func remove(_ task: URLSessionTask) { lock.withLock { tasks[ObjectIdentifier(task)] = nil } }

    var speed: MediaSpeed? { dispatcher?.speed }

    /// Between two tries of a download: its place goes to others meanwhile, and the next try waits for its turn.
    static func pause(_ seconds: TimeInterval) async throws {
        if let line = current, let dispatcher = line.dispatcher { return try await dispatcher.pause(line, seconds) }
        if seconds > 0 { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    }
}

/// The requests of one video that plays, for the dispatcher one download: they take one place together, as soon as the most
/// impatient of them wants it, and go and stop together. How many there are at once is the video's own matter (EncryptedStream).
final class FetchGroup: @unchecked Sendable {
    /// When it was asked for among the other downloads; under the dispatcher's lock.
    fileprivate var order = 0
}

/// The one place the chats' and stories' media are asked for: it decides what goes now, what
/// waits and what stops for something more urgent. It knows nothing of messages or screens.
///
/// A file asked for by several at once comes once, as soon as the most impatient of them wants it, and stops when the last of
/// them has left. What was stopped for something more urgent goes on by itself; how it goes on is the download's own matter
/// (EncryptedMedia.ciphertext adds to its kept part, a video's request to its segments).
public final class MediaDispatcher: @unchecked Sendable {
    public static let shared = MediaDispatcher()

    public typealias Progress = @Sendable (Double) -> Void
    typealias Fetch = @Sendable (@escaping Progress) async throws -> URL
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    /// Big downloads at once, of them those only needed in a moment; and the places of thumbnails.
    static let bigPlaces = 4, nextPlaces = 2, smallPlaces = 4
    /// Up to this many bytes a file is a small one: a thumbnail (MediaThumbnail.valid).
    public static let smallBytes: Int64 = 262_144

    private enum State { case waiting, running, resting }
    /// One run of a download: from its turn to its end or to its stop.
    private final class Attempt: @unchecked Sendable {
        private let lock = NSLock()
        private var over = false
        private var cancel: (() -> Void)?
        var stopped: Bool { lock.withLock { over } }
        func follow(_ cancel: @escaping () -> Void) {
            let late = lock.withLock { () -> Bool in self.cancel = cancel; return over }
            if late { cancel() }
        }
        func stop() {
            let cancel = lock.withLock { () -> (() -> Void)? in over = true; return self.cancel }
            cancel?()
        }
    }
    private final class Entry {
        let line: FetchLine
        let small: Bool
        let group: FetchGroup?
        var order: Int
        var state = State.waiting
        var turn: CheckedContinuation<Void, Error>?
        var attempt: Attempt?
        init(_ line: FetchLine, small: Bool, group: FetchGroup? = nil, order: Int) { self.line = line; self.small = small; self.group = group; self.order = order }
    }
    private struct Waiter { var want: FetchWant; let progress: Progress?; let continuation: CheckedContinuation<URL, Error> }
    private struct Work {
        let line: FetchLine
        let task: Task<Void, Never>
        var waiters: [UUID: Waiter]
        var share = 0.0
    }

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]
    private var works: [String: Work] = [:]
    /// Files that have come and are being put in their place by so many of those who waited, and who waits for that.
    private var placing: [String: Int] = [:]
    private var settling: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Files the storage has not got for this account: only a person's tap asks for them again.
    private var gone: Set<String> = []
    private var number = 0
    private var calling = false
    private var uploads = 0
    /// Changes being made that are looked at only together (`together`).
    private var changing = 0
    private let sleep: Sleep
    /// How quickly its downloads come.
    let speed = MediaSpeed()

    init(sleep: @escaping Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) { self.sleep = sleep }

    // MARK: Files

    /// The file `fetch` makes, or the one others who asked for the same `key` are waiting for already: each gets a file of its
    /// own, to move or to remove.
    func file(_ key: String, small: Bool = false, progress: Progress? = nil, fetch: @escaping Fetch) async throws -> URL {
        let file = try await coming(key, small: small, progress: progress, fetch: fetch)
        placed(key)
        return file
    }

    /// The same for one who keeps the file: `place` puts it where `here` finds it. Who looked for it just before it came and asks
    /// just after gets a copy of the kept one: it does not come again.
    func file<T: Sendable>(_ key: String, small: Bool = false, progress: Progress? = nil, fetch: @escaping Fetch, here: @escaping @Sendable () -> URL?,
                 place: @Sendable (URL) async throws -> T) async throws -> T {
        let file = try await coming(key, small: small, progress: progress) { told in
            await self.settled(key)
            if let kept = here() {
                let copy = EncryptedMedia.temporary("plain")
                if (try? FileManager.default.copyItem(at: kept, to: copy)) != nil { return copy }
            }
            return try await fetch(told)
        }
        defer { placed(key) }
        return try await place(file)
    }

    /// One of those who waited has done with its file.
    private func placed(_ key: String) {
        let told: [CheckedContinuation<Void, Never>] = lock.withLock {
            let left = (placing[key] ?? 0) - 1
            placing[key] = left > 0 ? left : nil
            return left > 0 ? [] : settling.removeValue(forKey: key) ?? []
        }
        for waiter in told { waiter.resume() }
    }
    /// Nobody is putting this file in its place.
    private func settled(_ key: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if placing[key] == nil { return true }
                settling[key, default: []].append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    /// Whoever gets its file says so once it is done with it (`placed`).
    private func coming(_ key: String, small: Bool, progress: Progress?, fetch: @escaping Fetch) async throws -> URL {
        let name = UUID(), wish = FetchWish.current, want = FetchWish.now
        if want < .opened, isGone(key) { throw ChatError.server(code: 404, message: Strings.Media.attachmentUnavailable) }
        wish?.follow(name) { [weak self] want in self?.wants(key, name, want) }
        defer { wish?.unfollow(name) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                join(key, name, Waiter(want: want, progress: progress, continuation: continuation), small: small, fetch: fetch)
                // Changed, or cancelled, before it was there to be found.
                if let now = wish?.want, now != want { wants(key, name, now) }
                if Task.isCancelled { leave(key, name) }
            }
        } onCancel: { self.leave(key, name) }
    }

    func waits(for key: String) -> Bool { lock.withLock { works[key] != nil } }
    /// How many wait for it.
    func waiters(of key: String) -> Int { lock.withLock { works[key]?.waiters.count ?? 0 } }
    /// The storage said it has no such file for this account.
    public func isGone(_ key: String) -> Bool { lock.withLock { gone.contains(key) } }

    private func join(_ key: String, _ name: UUID, _ waiter: Waiter, small: Bool, fetch: @escaping Fetch) {
        let come: Double = lock.withLock {
            number += 1
            if var work = works[key] {
                work.waiters[name] = waiter
                works[key] = work
                rank(work)
                entries[work.line.id]?.order = number
                return work.share
            }
            let line = FetchLine(waiter.want, dispatcher: self)
            entries[line.id] = Entry(line, small: small, order: number)
            let task = Task<Void, Never> {
                let result: Result<URL, Error>
                do {
                    result = .success(try await self.turns(line) { try await fetch { share in self.moved(key, line.id, to: share) } })
                } catch { result = .failure(error) }
                self.ended(key, line.id, result)
            }
            works[key] = Work(line: line, task: task, waiters: [name: waiter])
            return 0
        }
        arrange()
        if come > 0 { waiter.progress?(come) }
    }

    /// As soon as the most impatient of those who wait for it wants it. Under the lock.
    private func rank(_ work: Work) {
        if let want = work.waiters.values.map(\.want).max() { work.line.want = want }
    }

    /// Opened on the way, it is the last asked for. Under the lock.
    private func ask(again id: UUID) {
        number += 1
        entries[id]?.order = number
    }

    private func wants(_ key: String, _ name: UUID, _ want: FetchWant) {
        lock.withLock {
            guard var work = works[key], work.waiters[name] != nil else { return }
            let before = work.line.want
            work.waiters[name]?.want = want
            works[key] = work
            rank(work)
            if before != .opened, work.line.want == .opened { ask(again: work.line.id) }
        }
        arrange()
    }

    private func leave(_ key: String, _ name: UUID) {
        let (left, idle, entry): (Waiter?, Work?, Entry?) = lock.withLock {
            guard var work = works[key], let waiter = work.waiters.removeValue(forKey: name) else { return (nil, nil, nil) }
            guard work.waiters.isEmpty else { works[key] = work; rank(work); return (waiter, nil, nil) }
            works[key] = nil
            work.line.left = true
            // Its place is free at once, whatever its requests still take to end.
            return (waiter, work, entries.removeValue(forKey: work.line.id))
        }
        entry?.turn?.resume(throwing: CancellationError())
        idle?.task.cancel()
        arrange()
        left?.continuation.resume(throwing: CancellationError())
    }

    private func moved(_ key: String, _ id: UUID, to share: Double) {
        let told: [Progress] = lock.withLock {
            guard var work = works[key], work.line.id == id else { return [] }
            work.share = share
            works[key] = work
            return work.waiters.values.compactMap(\.progress)
        }
        for progress in told { progress(share) }
    }

    private func ended(_ key: String, _ id: UUID, _ result: Result<URL, Error>) {
        let waiters: [Waiter] = lock.withLock {
            guard let work = works[key], work.line.id == id else { return [] }
            works[key] = nil
            switch result {
            case .success: gone.remove(key)
            case .failure(let error): if (error as? ChatError)?.code == 404 { gone.insert(key) }
            }
            // Looked at together with `works`: whoever asks now finds one or the other.
            if case .success = result, !work.waiters.isEmpty { placing[key, default: 0] += work.waiters.count }
            return Array(work.waiters.values)
        }
        switch result {
        case .failure(let error):
            for waiter in waiters { waiter.continuation.resume(throwing: error) }
        case .success(let file):
            guard let last = waiters.last else { try? FileManager.default.removeItem(at: file); return }
            // A copy costs nothing here: the file system shares the bytes.
            for waiter in waiters.dropLast() {
                let copy = EncryptedMedia.temporary("plain")
                do { try FileManager.default.copyItem(at: file, to: copy) } catch {
                    placed(key)
                    waiter.continuation.resume(throwing: error)
                    continue
                }
                waiter.continuation.resume(returning: copy)
            }
            last.continuation.resume(returning: file)
        }
    }

    // MARK: Other downloads

    /// A download that is nobody else's (a request of a video that plays, an attachment of the chat's own server): `work` when
    /// its turn comes, and once more after it was stopped for something more urgent.
    public func run<T: Sendable>(small: Bool = false, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await run(small: small, in: nil, work)
    }
    /// `group`: the video whose request it is.
    func run<T: Sendable>(small: Bool = false, in group: FetchGroup?, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let wish = FetchWish.current, line = FetchLine(FetchWish.now, dispatcher: self)
        lock.withLock {
            let before = group.flatMap(wanted)
            number += 1
            entries[line.id] = Entry(line, small: small, group: group, order: number)
            // A video keeps its place in the order from one request to the next.
            if let group, before == nil || before != .opened && line.want == .opened { group.order = number }
        }
        wish?.follow(line.id) { [weak self, weak line] want in
            guard let self, let line else { return }
            self.wants(line, want)
        }
        defer { wish?.unfollow(line.id) }
        if let now = wish?.want, now != line.want { wants(line, now) }
        arrange()
        return try await turns(line, checked: true, work)
    }

    private func wants(_ line: FetchLine, _ want: FetchWant) {
        lock.withLock {
            let group = entries[line.id]?.group, before = group.flatMap(wanted) ?? line.want
            line.want = want
            guard before != .opened, want == .opened else { return }
            if let group { number += 1; group.order = number } else { ask(again: line.id) }
        }
        arrange()
    }
    /// As soon as the most impatient of a video's requests is wanted; nil without any. Under the lock.
    private func wanted(_ group: FetchGroup) -> FetchWant? { entries.values.filter { $0.group === group }.map(\.line.want).max() }

    /// Several wishes changed in one step: nothing goes or stops for what is only half said.
    func together(_ changes: () -> Void) {
        lock.withLock { changing += 1 }
        changes()
        lock.withLock { changing -= 1 }
        arrange()
    }

    // MARK: Turns

    private func turns<T: Sendable>(_ line: FetchLine, checked: Bool = false, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        defer { lock.withLock { entries[line.id] = nil }; arrange() }
        while true {
            try await turn(line)
            let attempt = Attempt()
            guard begin(line, attempt) else { continue }
            let task = Task<T, Error> { try await FetchLine.$current.withValue(line) { try await work() } }
            attempt.follow { task.cancel() }
            switch await withTaskCancellationHandler(operation: { await task.result }, onCancel: { task.cancel() }) {
            case .success(let value):
                // Another account is in: what came for the last one is not handed on. A file is removed by `ended`.
                if checked, lock.withLock({ entries[line.id] == nil }) { throw CancellationError() }
                return value
            case .failure(let error):
                // Stopped for something more urgent: it goes on when its turn comes again.
                if attempt.stopped, !Task.isCancelled { continue }
                throw error
            }
        }
    }

    /// Returns once this download may go; throws when it is cancelled or was dropped with its account.
    private func turn(_ line: FetchLine) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let known: Result<Void, Error>? = lock.withLock {
                    guard let entry = entries[line.id], !Task.isCancelled else { return .failure(CancellationError()) }
                    if entry.state == .running { return .success(()) }
                    entry.turn = continuation
                    return nil
                }
                if let known { continuation.resume(with: known) }
            }
        } onCancel: {
            let turn = self.lock.withLock { () -> CheckedContinuation<Void, Error>? in
                defer { self.entries[line.id]?.turn = nil }
                return self.entries[line.id]?.turn
            }
            turn?.resume(throwing: CancellationError())
        }
    }

    /// False when it was stopped again before it began.
    private func begin(_ line: FetchLine, _ attempt: Attempt) -> Bool {
        lock.withLock {
            guard let entry = entries[line.id], entry.state == .running else { return false }
            entry.attempt = attempt
            line.left = false
            return true
        }
    }

    fileprivate func pause(_ line: FetchLine, _ seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        lock.withLock { if let entry = entries[line.id], entry.state == .running { entry.state = .resting } }
        arrange()
        do { if seconds > 0 { try await sleep(seconds) } } catch { wake(line); throw error }
        wake(line)
        try await turn(line)
    }
    private func wake(_ line: FetchLine) {
        lock.withLock { if let entry = entries[line.id], entry.state == .resting { entry.state = .waiting } }
        arrange()
    }

    /// Lets go what may go now and stops what may not.
    private func arrange() {
        let (turns, stops): ([CheckedContinuation<Void, Error>], [Attempt]) = lock.withLock {
            guard changing == 0 else { return ([], []) }
            var items: [Item] = [], places: [ObjectIdentifier: Int] = [:]
            for entry in entries.values where entry.state != .resting {
                var item = Item(id: entry.line.id, want: entry.line.want, small: entry.small, running: entry.state == .running, order: entry.order)
                if let group = entry.group {
                    if let place = places[ObjectIdentifier(group)] {
                        items[place].want = max(items[place].want, item.want)
                        items[place].running = items[place].running || item.running
                        items[place].members.append(item.id)
                        continue
                    }
                    places[ObjectIdentifier(group)] = items.count
                    item.order = group.order
                }
                items.append(item)
            }
            let going = Self.plan(items, call: calling, upload: uploads > 0)
            let chosen = Set(items.filter { going.contains($0.id) }.flatMap { [$0.id] + $0.members })
            var turns: [CheckedContinuation<Void, Error>] = [], stops: [Attempt] = []
            for entry in entries.values {
                if entry.state == .waiting, chosen.contains(entry.line.id) {
                    entry.state = .running
                    if let turn = entry.turn { turns.append(turn); entry.turn = nil }
                } else if entry.state == .running, !chosen.contains(entry.line.id) {
                    entry.state = .waiting
                    entry.line.left = true
                    if let attempt = entry.attempt { stops.append(attempt); entry.attempt = nil }
                }
            }
            return (turns, stops)
        }
        turns.forEach { $0.resume() }
        stops.forEach { $0.stop() }
    }

    /// `members`: the other requests of the same video, which go and stop with it.
    struct Item: Equatable { var id: UUID; var want: FetchWant; var small = false; var running = false; var order: Int; var members: [UUID] = [] }

    /// Which of these go now: the more urgent first, of equals those going already, then the last asked for. Of those opened the
    /// last asked for go in any case: a fifth takes the place of the first.
    static func plan(_ items: [Item], call: Bool, upload: Bool) -> Set<UUID> {
        let sorted = items.sorted { a, b in
            if a.want != b.want { return a.want > b.want }
            if a.want != .opened, a.running != b.running { return a.running }
            return a.order > b.order
        }
        let opened = sorted.first?.want == .opened
        var chosen: Set<UUID> = [], big = 0, small = 0, shown = 0, next = 0
        for item in sorted {
            switch item.want {
            case .opened:
                if !item.small {
                    guard big < bigPlaces else { continue }
                    big += 1
                }
            case .shown where item.small, .next where item.small:
                guard small < smallPlaces, item.want == .shown || !(opened || call) else { continue }
                small += 1
            case .shown:
                guard big < bigPlaces, !opened || shown < 1 else { continue }
                big += 1; shown += 1
            case .next:
                // One that became less urgent on the way ends where it is: stopped, it would free the line for nobody.
                guard big < bigPlaces, next < nextPlaces || item.running, !opened, !call else { continue }
                big += 1; next += 1
            case .reserve:
                // One, and only when nothing else is asked for.
                guard sorted.first?.want == .reserve, chosen.isEmpty, !call, !upload else { continue }
            }
            chosen.insert(item.id)
        }
        return chosen
    }

    /// Something is asked for, a call goes on or a file goes up: no time for the reserve.
    public var isBusy: Bool { lock.withLock { calling || uploads > 0 || !entries.isEmpty } }
    /// Bytes a second on this network, once measured.
    public var measured: Double? { speed.now }

    // MARK: What it gives way to

    /// A call is going on: only what is on the screen or was opened is fetched.
    public var inCall: Bool {
        get { lock.withLock { calling } }
        set { lock.withLock { calling = newValue }; arrange() }
    }
    /// A file of the person's begins (or has ended) going up: the reserve stands meanwhile.
    func upload(_ begins: Bool) {
        lock.withLock { uploads = max(0, uploads + (begins ? 1 : -1)) }
        arrange()
    }

    /// Another account is in, or none: everybody is let go, and nothing that still comes is handed on.
    func stop() {
        let (works, entries): ([Work], [Entry]) = lock.withLock {
            defer { self.works.removeAll(); self.entries.removeAll(); gone.removeAll() }
            return (Array(self.works.values), Array(self.entries.values))
        }
        for work in works { work.task.cancel() }
        for entry in entries {
            entry.turn?.resume(throwing: CancellationError())
            entry.attempt?.stop()
        }
        for work in works { for waiter in work.waiters.values { waiter.continuation.resume(throwing: CancellationError()) } }
    }
}
