import Foundation
import ZeytCrypto

/// A file of the media storage read as it plays (point 4): the player asks
/// for bytes of the content, and only the segments that hold them are fetched from the bucket (HTTP ranges) and
/// decrypted by the core (`MediaReader`), each checked by its own tag and its place in the file before a byte of it is
/// handed on. A 2 GiB video starts as soon as its first segments have come.
///
/// The object's header, its whole size and its first segments come in one request, and a segment is handed on the moment
/// it is whole, not when its request ends. Where the first segment says that the movie's index lies at the end of the file
/// (MovieFile), the end is fetched at once, before the player finds that out. While a read goes on, the segments after it
/// are fetched ahead.
///
/// How soon each request goes is the dispatcher's matter (MediaDispatcher): those a player waits for before everything else;
/// once it has `PlaybackNeed.enough` seconds in hand, its reading ahead takes turns with the other downloads; a beginning
/// fetched before anybody tapped goes last.
///
/// The last segments read stay in memory, and what has come is also written to a temporary file: played again or sought
/// back, it is not fetched again, and once all of it is there it can become the kept file (`whenWhole`).
public actor EncryptedStream {
    public let object: EncryptedObject
    private let media: EncryptedMedia
    private var reader: MediaReader?
    private struct Opener { let id: Int; let asked: Bool; let continuation: CheckedContinuation<MediaReader, Error> }
    private var openers: [Opener] = []
    private var opening = false
    private var segments: [UInt64: Data] = [:]
    private var order: [UInt64] = []
    private var copy: SegmentFile?
    private let copyHandle: @Sendable (URL) throws -> FileHandle
    private var whole: (@Sendable (URL) -> Void)?

    /// Which networks a request may take: one a person asked for, any; one made ahead, none in Low Data Mode; and what is
    /// taken ahead beyond the very beginning, no mobile network either.
    enum Reach: Sendable { case asked, ahead, unmetered }

    /// One request of consecutive segments, handed on one by one.
    private struct Run { let first: UInt64; var next: UInt64; let last: UInt64; let reach: Reach; let sink: SegmentSink; let wish = FetchWish(.reserve); var task: Task<Void, Never>? }
    private var runs: [Int: Run] = [:]
    /// To the dispatcher they are one download.
    private let group = FetchGroup()
    /// The reads going on: where each is, where it ends and how much of it is in hand.
    private struct Read {
        var at: UInt64
        let last: UInt64
        var need: PlaybackNeed
        /// Nobody watches: all of the video is fetched ahead of a tap (`load`).
        var ahead = false
        /// How soon it is wanted when nobody waits for it.
        var want = FetchWant.next
        var hurries: Bool { !ahead && !need.gathered }
    }
    private var reads: [Int: Read] = [:]
    /// Somebody has asked for its bytes, not only for its beginning ahead of a tap.
    private var played = false
    /// Looks again at what a player has in hand, when that must have run low.
    private var looking: Task<Void, Never>?
    private struct Waiter { let id: Int; let segment: UInt64; let continuation: CheckedContinuation<Data, Error> }
    private var waiters: [Waiter] = []
    private var number = 0

    /// Segments of content kept in memory: about 4 MiB.
    private static let kept = 64
    /// The first request: 256 KiB of ciphertext, a fifth of a second at 10 Mbit/s.
    static let firstRun: UInt64 = 4
    /// Segments fetched in one request after it: 1 MiB.
    static let run: UInt64 = 16
    /// How far ahead of a read segments are fetched at least, on any network a person asked for the video over.
    static let near: UInt64 = 32
    /// And at most: 12 MiB, twelve seconds of 8 Mbit/s.
    static let far: UInt64 = 192
    /// What is fetched ahead lasts so many seconds.
    static let secondsAhead = 12.0
    /// And on a slow line so many.
    static let mostAhead = 30.0
    /// Requests ahead at once, where each comes quickly.
    private let most: Int
    private var width = 1
    /// The network refused what was asked for ahead (mobile, Low Data Mode): until then no more than `near`.
    private var sparing = Date.distantPast
    /// The next request goes when no more than this is still on its way: it then follows without a pause, and does not
    /// share the line with what is needed first.
    private static let low: UInt64 = 6

    /// The window of this video, in segments: by its bit rate, and by how quickly media come (MediaSpeed).
    private var window: UInt64

    public init(_ object: EncryptedObject, media: EncryptedMedia = .shared) { self.init(object, media: media, requests: 3) }
    init(_ object: EncryptedObject, media: EncryptedMedia, requests: Int, copyHandle: @escaping @Sendable (URL) throws -> FileHandle = { try FileHandle(forUpdating: $0) }) {
        self.object = object; self.media = media; most = requests; self.copyHandle = copyHandle
        window = Self.window(size: object.size, duration: object.duration, speed: media.dispatcher.speed.now)
    }

    static func window(size: Int64, duration: Double?, speed: Double? = nil) -> UInt64 {
        guard let duration, duration > 0 else { return near }
        let rate = Double(size) / duration
        return UInt64(min(Double(far), max(Double(near), (rate * lasting(rate: rate, speed: speed) / Double(SegmentSink.segmentBytes)).rounded(.up))))
    }
    /// How many seconds are fetched ahead of a video of `rate` bytes a second: on a line that brings it hardly faster than it plays,
    /// more, to play over the line's pauses.
    static func lasting(rate: Double, speed: Double?) -> Double {
        guard let speed, rate > 0 else { return secondsAhead }
        let times = min(max(speed / rate, 1), 3)
        return secondsAhead + (mostAhead - secondsAhead) * (3 - times) / 2
    }

    deinit { runs.values.forEach { $0.task?.cancel() }; looking?.cancel() }

    /// The content's size.
    public var size: Int64 { object.size }

    /// Fetches what the first frame needs: the first segments and, of a movie with its index at the end, the index; on an
    /// unmetered network also what the player wants before the picture moves, up to 1 MiB. Asked before the player is there
    /// (a video on screen); failures are ignored, the player's own reads say them. Nothing in Low Data Mode. Returns when all
    /// of it is here; cancelled (the video was scrolled away), what is still on its way stops.
    public func warm() async {
        await withTaskCancellationHandler { await fetchBeginning() } onCancel: { Task { await self.cool() } }
    }
    private func fetchBeginning() async {
        guard !Task.isCancelled, reader == nil, !opening, let reader = try? await open(asked: false) else { return }
        let last = min(Self.run - 1, reader.size() > 0 ? reader.segmentOf(offset: reader.size() - 1) : 0)
        if !Task.isCancelled, let first = (0...last).first(where: { !has($0) && !coming($0) }) {
            fetch(from: first, wanted: last, reader: reader, reach: .unmetered)
        }
        for task in runs.values.compactMap(\.task) { await task.value }
    }
    /// The beginning is not needed after all, unless somebody opened the video meanwhile.
    private func cool() {
        guard !played else { return }
        runs.values.forEach { $0.task?.cancel() }
    }

    /// Fetches all of it before anybody taps, in its turn among what is needed soon; `whenWhole` gets the file. What a player reads
    /// meanwhile is not fetched twice. Cancelled, it stops, and goes on from there the next time.
    public func load(want: FetchWant = .next) async throws {
        let reader = try await open(asked: false)
        guard reader.size() > 0 else { return }
        let last = reader.segmentOf(offset: reader.size() - 1)
        number += 1
        let id = number
        reads[id] = Read(at: 0, last: last, need: PlaybackNeed(at: 0, secondsInSegment: nil), ahead: true, want: want)
        defer { reads[id] = nil; dropUnwanted(); rank() }
        for index in 0...last {
            try Task.checkCancellation()
            // Without room for its copy it would all be fetched for nothing.
            guard copy?.keeps == true else { throw CocoaError(.fileWriteOutOfSpace) }
            reads[id]?.at = index
            rank()
            if !has(index) { _ = try await segment(index, reader: reader) }
        }
    }

    /// Called once with the whole content in a file of its own, for the caller to move away, when every segment of it has come.
    public func whenWhole(_ action: @escaping @Sendable (URL) -> Void) {
        whole = action
        finishCopy()
    }

    private func open(asked: Bool = true) async throws -> MediaReader {
        if let reader { return reader }
        number += 1
        let id = number
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                openers.append(Opener(id: id, asked: asked, continuation: continuation))
                if asked { played = true }
                // Begun ahead of the tap, it is waited for now.
                guard !opening else { rank(); return }
                opening = true
                start(0, through: Self.firstRun - 1, reach: asked ? .asked : .ahead)
            }
        } onCancel: { Task { await self.giveUp(id) } }
    }

    /// Up to `length` bytes of the content from `offset`; fewer only at its end.
    public func read(offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        let output = Pieces()
        try await deliver(from: offset, to: offset + Int64(length)) { output.add($0) }
        return output.data
    }

    private final class Pieces: @unchecked Sendable {
        private(set) var data = Data()
        func add(_ piece: Data) { data.append(piece) }
    }

    /// Hands the content's bytes `offset..<end` to `hand`, in order, as their segments come.
    public func deliver(from offset: Int64, to end: Int64, _ hand: @Sendable (Data) -> Void) async throws {
        let reader = try await open()
        let end = min(Int64(reader.size()), end)
        guard offset >= 0, offset < end else { return }
        var index = reader.segmentOf(offset: UInt64(offset))
        let last = reader.segmentOf(offset: UInt64(end - 1))
        // Not less than what a read going on counts on.
        let ahead = Self.window(size: object.size, duration: object.duration, speed: media.dispatcher.speed.now)
        window = reads.isEmpty ? ahead : max(window, ahead)
        number += 1
        let id = number
        reads[id] = Read(at: index, last: last, need: PlaybackNeed(at: index, secondsInSegment: seconds))
        defer { reads[id] = nil; rank() }
        played = true
        while index <= last {
            try Task.checkCancellation()
            reads[id]?.at = index
            look()
            let plain = try await segment(index, reader: reader)
            let range = reader.plainRange(index: index)
            let from = max(Int64(range.start), offset) - Int64(range.start), to = min(Int64(range.end), end) - Int64(range.start)
            if from < to { hand(plain.subdata(in: plain.startIndex + Int(from)..<plain.startIndex + Int(to))) }
            index += 1
        }
    }

    // MARK: How soon

    /// How long a segment plays, where the message says the video's length.
    private var seconds: Double? {
        object.duration.flatMap { $0 > 0 && object.size > 0 ? $0 * Double(SegmentSink.segmentBytes) / Double(object.size) : nil }
    }

    /// Whether every player has enough in hand; if so, looked at again by the time one runs low.
    private func look(now: Date = Date()) {
        for id in reads.keys { if let at = reads[id]?.at { reads[id]?.need.look(at: at, now: now) } }
        rank()
        looking?.cancel()
        looking = nil
        let watched = reads.values.filter { !$0.ahead }
        guard !watched.isEmpty, watched.allSatisfy(\.need.gathered) else { return }
        let pause = watched.map { $0.need.inHand(at: $0.at, now: now) - PlaybackNeed.little }.min() ?? 0
        looking = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((max(0, pause) + 0.1) * 1_000_000_000))
            if !Task.isCancelled { await self?.look() }
        }
    }

    private func rank() { media.dispatcher.together { for run in runs.values { run.wish.want = want(run) } } }
    private func want(_ run: Run) -> FetchWant {
        if reader == nil { return openers.contains(where: \.asked) ? .opened : .reserve }
        let wanting = reads.values.filter { $0.at <= run.last && run.next <= min($0.last, $0.at + window - 1) }
        if let soonest = wanting.map(\.want).max() { return wanting.contains(where: \.hurries) ? .opened : soonest }
        // The movie's index, or what a read just ended had asked for.
        return played && run.reach == .asked ? .opened : .reserve
    }

    // MARK: Segments

    private func held(_ index: UInt64) -> Data? { segments[index] ?? copy?.read(index) }
    private func has(_ index: UInt64) -> Bool { segments[index] != nil || copy?.has(index) == true }
    private func coming(_ index: UInt64) -> Bool { runs.values.contains { $0.next <= index && index <= $0.last } }

    /// One segment's content: held, or waited for; what comes after it in the read under way is fetched ahead.
    private func segment(_ index: UInt64, reader: MediaReader) async throws -> Data {
        if let held = held(index) { fetchAhead(); return held }
        if !coming(index) {
            dropUnwanted()
            fetch(from: index, wanted: reads.values.filter { $0.at == index }.map(\.last).max() ?? index, reader: reader)
        }
        fetchAhead()
        number += 1
        let id = number
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                waiters.append(Waiter(id: id, segment: index, continuation: continuation))
            }
        } onCancel: { Task { await self.giveUp(id) } }
    }

    private func giveUp(_ id: Int) {
        if let place = openers.firstIndex(where: { $0.id == id }) {
            openers.remove(at: place).continuation.resume(throwing: CancellationError())
            // Nobody has had anything of it: what is still on its way is as urgent as those who are left want it.
            if reader == nil { played = openers.contains(where: \.asked) }
            rank()
        }
        guard let place = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: place).continuation.resume(throwing: CancellationError())
    }

    /// For each read, the first segments ahead of it that neither are here nor on their way.
    private func fetchAhead() {
        guard let reader else { return }
        // Without room for a copy on the disk only `kept` segments are held: more ahead would push itself out and be fetched again.
        let window = sparing > Date() || copy?.keeps != true ? Self.near : window
        for read in reads.values {
            let edge = min(read.last, read.at + window - 1)
            guard read.at <= edge else { continue }
            // One request follows another; where they come quickly, up to three go at once.
            while true {
                var underway: UInt64 = 0, missing: UInt64?
                for index in read.at...edge where !has(index) {
                    if coming(index) { underway += 1 } else { missing = index; break }
                }
                let line = Self.low + UInt64(width - 1) * Self.run
                guard let missing, underway <= line else { break }
                fetch(from: missing, wanted: edge, reader: reader, reach: missing < read.at + Self.near ? .asked : .unmetered)
            }
        }
    }

    /// Requests from `index` on, as far as `wanted`, a run's length, or the next segment that is here or coming.
    private func fetch(from index: UInt64, wanted: UInt64, reader: MediaReader, reach: Reach = .asked) {
        let limit = min(wanted, index + Self.run - 1, reader.segmentCount() - 1)
        var last = index
        while last < limit, !has(last + 1), !coming(last + 1) { last += 1 }
        start(index, through: last, reach: reach)
    }

    /// A read jumped elsewhere: what was on its way for a place nobody reads any more no longer takes the line.
    private func dropUnwanted() {
        for (id, run) in runs where !waiters.contains(where: { run.next <= $0.segment && $0.segment <= run.last })
            && !reads.values.contains(where: { $0.at <= run.last && run.next <= min($0.last, $0.at + window - 1) }) && run.next >= Self.firstRun {
            run.task?.cancel()
            runs[id] = nil
        }
    }

    private func start(_ first: UInt64, through last: UInt64, reach: Reach) {
        number += 1
        let id = number, sink = SegmentSink(object: object, reader: reader, first: first, last: last), media = media, group = group
        let run = Run(first: first, next: first, last: last, reach: reach, sink: sink), wish = run.wish
        runs[id] = run
        rank()
        runs[id]?.task = Task { [weak self] in
            let (pieces, sender) = AsyncThrowingStream<SegmentSink.Piece, Error>.makeStream()
            sink.hand = { sender.yield($0) }
            let awaited: @Sendable () async -> Bool = { [weak self] in await self?.isAwaited(id) ?? false }
            let work = Task {
                do {
                    try await FetchWish.$current.withValue(wish) {
                        try await media.dispatcher.run(in: group) { try await media.range(of: sink, reach: reach, awaited: awaited) }
                    }
                    sender.finish()
                } catch { sender.finish(throwing: error) }
            }
            await withTaskCancellationHandler {
                do {
                    for try await piece in pieces { await self?.came(piece, run: id) }
                    await self?.ended(id, nil)
                } catch { await self?.ended(id, error) }
            } onCancel: { work.cancel() }
        }
    }

    /// Whether somebody waits for what this request is to bring, asked while there is no network. One nobody waits for is
    /// dropped here and now, so that whoever comes next asks anew.
    private func isAwaited(_ id: Int) -> Bool {
        guard let run = runs[id] else { return false }
        if reader == nil ? !openers.isEmpty : waiters.contains(where: { run.next <= $0.segment && $0.segment <= run.last }) { return true }
        // Stopped and let go again by the dispatcher meanwhile, it would go on for nobody.
        run.task?.cancel()
        runs[id] = nil
        width = 1
        if reader == nil { opening = false }
        return false
    }

    private func came(_ piece: SegmentSink.Piece, run id: Int) {
        if reader == nil {
            reader = piece.reader
            opening = false
            if copy == nil { copy = SegmentFile(piece.reader, open: copyHandle) }
            let all = openers; openers = []
            all.forEach { $0.continuation.resume(returning: piece.reader) }
        }
        runs[id]?.next = piece.index + 1
        if segments[piece.index] == nil { order.append(piece.index) }
        segments[piece.index] = piece.plain
        while order.count > Self.kept { segments[order.removeFirst()] = nil }
        copy?.write(piece.plain, piece.index)
        for waiter in waiters where waiter.segment == piece.index { waiter.continuation.resume(returning: piece.plain) }
        waiters.removeAll { $0.segment == piece.index }
        if piece.index == 0 { fetchIndex(piece.plain, piece.reader) }
        fetchAhead()
        finishCopy()
    }

    /// The movie's index lies after its picture data: it is asked for now, while the first segments are still coming.
    private func fetchIndex(_ head: Data, _ reader: MediaReader) {
        guard object.mime.hasPrefix("video/"), let offset = MovieFile.indexOffset(head: head, size: object.size) else { return }
        let first = reader.segmentOf(offset: UInt64(offset))
        if !has(first), !coming(first) { fetch(from: first, wanted: reader.segmentOf(offset: UInt64(object.size - 1)), reader: reader) }
    }

    private func ended(_ id: Int, _ error: Error?) {
        // A run dropped for a jump has nobody waiting for it.
        guard let run = runs.removeValue(forKey: id) else { return }
        if error != nil { width = 1; if run.reach == .unmetered { sparing = Date().addingTimeInterval(30) } }
        // A whole request: how quickly it came says whether the line has room for more of them.
        else if run.last - run.first + 1 >= Self.run {
            let took = Date().timeIntervalSince(run.sink.began)
            width = took < 1.5 ? min(most, width + 1) : took > 3 ? 1 : width
        }
        if reader == nil {
            let failed = run.reach == .asked ? openers : openers.filter { !$0.asked }
            openers = run.reach == .asked ? [] : openers.filter(\.asked)
            opening = !openers.isEmpty
            // Refused to a request made ahead, but by now a person waits for it: it goes over any network.
            if opening { start(0, through: Self.firstRun - 1, reach: .asked) }
            failed.forEach { $0.continuation.resume(throwing: error ?? CancellationError()) }
        }
        guard run.next <= run.last else { return }
        let lost = waiters.filter { run.next <= $0.segment && $0.segment <= run.last && !coming($0.segment) }
        guard !lost.isEmpty else { return }
        if run.reach != .asked, let reader {
            for segment in Set(lost.map(\.segment)).sorted() where !coming(segment) { fetch(from: segment, wanted: run.last, reader: reader) }
            return
        }
        waiters.removeAll { waiter in lost.contains { $0.id == waiter.id } }
        lost.forEach { $0.continuation.resume(throwing: error ?? ChatError.server(code: 502, message: Strings.Media.incomplete)) }
    }

    private func finishCopy() {
        guard let whole, let copy, let file = copy.takeWhole() else { return }
        self.whole = nil
        whole(file)
    }

    /// Memory is short: the segments go from it, those in the file stay.
    func slim() { if copy != nil { segments = [:]; order = [] } }

    /// The account went: nothing more is fetched, and what was kept goes.
    func close() {
        runs.values.forEach { $0.task?.cancel() }
        looking?.cancel(); looking = nil
        runs = [:]; segments = [:]; order = []; copy = nil; whole = nil
        let all = waiters; waiters = []
        all.forEach { $0.continuation.resume(throwing: CancellationError()) }
        let open = openers; openers = []; opening = false
        open.forEach { $0.continuation.resume(throwing: CancellationError()) }
    }
}

/// Whether a player still needs the bytes of its read before the other downloads: what it was given, counted in seconds of the
/// video, against the time since it asked. A player that has enough by its own measure ends its read.
struct PlaybackNeed {
    /// It has gathered enough at so many seconds, and needs more again below so few.
    static let enough = EncryptedStream.secondsAhead, little = 4.0
    private let from: UInt64, began: Date, secondsInSegment: Double?
    private(set) var gathered = false

    init(at segment: UInt64, secondsInSegment: Double?, now: Date = Date()) { from = segment; began = now; self.secondsInSegment = secondsInSegment }

    /// Seconds of the video handed over and not played yet, if it plays since the read began.
    func inHand(at segment: UInt64, now: Date) -> Double {
        guard let secondsInSegment, segment >= from else { return 0 }
        return Double(segment - from) * secondsInSegment - now.timeIntervalSince(began)
    }
    mutating func look(at segment: UInt64, now: Date) {
        let seconds = inHand(at: segment, now: now)
        gathered = gathered ? seconds > Self.little : seconds >= Self.enough
    }
}

/// The checked segments of one video written to their places in a temporary file as they come.
final class SegmentFile {
    /// The files being written or read now: whatever else of this name lies there, a killed app left.
    private static let live = Live()
    private final class Live: @unchecked Sendable {
        private let lock = NSLock()
        private var names: Set<String> = []
        func add(_ name: String) { lock.withLock { _ = names.insert(name) } }
        func remove(_ name: String) { lock.withLock { _ = names.remove(name) } }
        func has(_ name: String) -> Bool { lock.withLock { names.contains(name) } }
    }
    static func isLive(_ name: String) -> Bool { live.has(name) }

    private let reader: MediaReader
    private let url = EncryptedMedia.temporary("stream")
    private let handle: FileHandle
    private var present: Set<UInt64> = []
    private var taken = false
    /// Whether what came last found room on the phone.
    private(set) var keeps = true

    init?(_ reader: MediaReader, open: (URL) throws -> FileHandle = { try FileHandle(forUpdating: $0) }) {
        self.reader = reader
        #if os(iOS)
        let attributes: [FileAttributeKey: Any]? = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        let attributes: [FileAttributeKey: Any]? = nil
        #endif
        Self.live.add(url.lastPathComponent)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: attributes), let handle = try? open(url) else {
            Self.live.remove(url.lastPathComponent)
            return nil
        }
        self.handle = handle
    }
    deinit {
        try? handle.close()
        if !taken { try? FileManager.default.removeItem(at: url) }
        Self.live.remove(url.lastPathComponent)
    }

    func has(_ index: UInt64) -> Bool { present.contains(index) }

    func write(_ plain: Data, _ index: UInt64) {
        let range = reader.plainRange(index: index), length = Int(range.end - range.start)
        guard !taken, !present.contains(index) else { return }
        // No room on the phone: the video plays all the same, without its copy.
        do {
            try handle.seek(toOffset: range.start)
            try handle.write(contentsOf: plain.prefix(length))
            present.insert(index); keeps = true
        } catch { keeps = false }
    }

    func read(_ index: UInt64) -> Data? {
        guard present.contains(index) else { return nil }
        let range = reader.plainRange(index: index), length = Int(range.end - range.start)
        if length == 0 { return Data() }
        guard (try? handle.seek(toOffset: range.start)) != nil, let data = try? handle.read(upToCount: length), data.count == length else {
            present.remove(index)
            return nil
        }
        return data
    }

    /// The segments that hold content: after them an object has only padding, which nobody reads.
    private var needed: UInt64 { reader.size() == 0 ? 0 : reader.segmentOf(offset: reader.size() - 1) + 1 }

    /// The file, once it holds all the content: the caller's from then on (it stays readable here after it is moved).
    func takeWhole() -> URL? {
        let needed = needed
        guard !taken, needed > 0, present.count >= needed, (0..<needed).allSatisfy(present.contains) else { return nil }
        taken = true
        return url
    }
}

/// Turns the bytes of one request into checked segments. A request that broke off goes on from the first segment that
/// was not whole.
final class SegmentSink: @unchecked Sendable {
    struct Piece: Sendable { let index: UInt64; let plain: Data; let reader: MediaReader }

    let object: EncryptedObject
    var hand: (@Sendable (Piece) -> Void)?
    private let lock = NSLock()
    private var reader: MediaReader?
    private var next: UInt64
    private let last: UInt64
    private var buffer = Data()
    private var asked = Date()
    /// When its bytes were asked for last: before that it may have waited for its turn.
    var began: Date { get { lock.withLock { asked } } set { lock.withLock { asked = newValue } } }

    static let segmentBytes: Int64 = 65_536

    init(object: EncryptedObject, reader: MediaReader?, first: UInt64, last: UInt64) {
        self.object = object; self.reader = reader; next = first; self.last = last
    }

    var done: Bool { lock.withLock { reader.map { next > min(last, $0.segmentCount() - 1) } ?? false } }

    /// The ciphertext still to ask for; what came of an unfinished segment is dropped.
    func range() -> Range<Int64> {
        lock.withLock {
            buffer = Data()
            // The first segment is asked for with the header in front of it.
            guard let reader else { return 0..<Int64(last + 1) * Self.segmentBytes }
            let from = next == 0 ? 0 : Int64(reader.ciphertextRange(index: next).start)
            return from..<Int64(reader.ciphertextRange(index: min(last, reader.segmentCount() - 1)).end)
        }
    }

    /// Bytes of the object of `total` bytes, in order from the start of `range()`.
    func take(_ data: Data, total: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        let header = Int(mediaHeaderSize())
        if reader == nil {
            guard buffer.count >= header else { return }
            do { reader = try MediaReader(key: object.key, header: buffer.prefix(header), ciphertextSize: UInt64(total), size: UInt64(object.size)) }
            catch { throw ChatError.server(code: 0, message: Strings.Media.incomplete) }
        }
        guard let reader else { return }
        var used = 0
        while next <= min(last, reader.segmentCount() - 1) {
            let range = reader.ciphertextRange(index: next), skip = next == 0 ? header : 0, length = Int(range.end - range.start)
            guard buffer.count - used >= skip + length else { break }
            let start = buffer.startIndex + used + skip
            let plain: Data
            do { plain = try reader.openSegment(index: next, ciphertext: buffer.subdata(in: start..<start + length)) }
            catch { throw ChatError.server(code: 0, message: Strings.Media.incomplete) }
            hand?(Piece(index: next, plain: plain, reader: reader))
            used += skip + length
            next += 1
        }
        if used > 0 { buffer = buffer.subdata(in: buffer.startIndex + used..<buffer.endIndex) }
    }
}

extension EncryptedMedia {
    /// The segments `sink` wants, handed on as they come. Both ways to the bucket are asked when the first is slow to
    /// answer; a request that broke off goes on where it stopped. One a person waits for also waits for the network, as a
    /// download does: `streamPatience` at most since something last came, and only while `awaited` says so. Its place is free
    /// meanwhile (MediaDispatcher), and the time it then waits for its turn is not the network's.
    func range(of sink: SegmentSink, reach: EncryptedStream.Reach = .asked, awaited: @escaping @Sendable () async -> Bool = { true }) async throws {
        var refused = false, idle = 0
        var end = Date().addingTimeInterval(streamPatience), begun = sink.range().lowerBound
        sink.began = Date()
        /// Returns when it is time to try again; throws `error` when it is not worth it.
        func rest(after error: Error) async throws {
            // Stopped by the dispatcher or given up: that says nothing of the network.
            try Task.checkCancellation()
            if sink.done { return }
            let now = sink.range().lowerBound
            if now > begun { begun = now; idle = 0; end = Date().addingTimeInterval(streamPatience) }
            guard reach == .asked, Date() < end, await awaited() else { throw error }
            idle += 1
            // The link may end meanwhile: it is asked for again once more.
            refused = false
            let pause = Double(min(idle, 3)) * streamPause, from = Date()
            try await FetchLine.pause(pause)
            end += max(0, Date().timeIntervalSince(from) - pause)
            guard await awaited() else { throw error }
        }
        while !sink.done {
            let url: URL
            do { url = try await link(sink.object.object) } catch let error as ChatError where [0, 504].contains(error.code) {
                // The chat has no connection to ask by.
                try await rest(after: error)
                continue
            }
            guard allowed(url) else { throw ChatError.server(code: 0, message: Strings.Media.unsafeAddress) }
            let session = currentSession
            let status: Int
            // Tried again soon, here or by the dispatcher: a byte still on its way from this time is not taken then.
            let gate = Gate()
            defer { gate.close() }
            do {
                status = try await BucketRoute.shared.read({ way, lead -> Int in
                    var request = try self.readRequest(url, way: way)
                    if reach != .asked { request.allowsConstrainedNetworkAccess = false }
                    if reach == .unmetered { request.allowsExpensiveNetworkAccess = false }
                    let range = sink.range()
                    request.setValue(MediaRange.header(offset: range.lowerBound, length: Int64(range.count)), forHTTPHeaderField: "Range")
                    return try await BodyFetch(lead: lead) { body, data in
                        // A server that ignores ranges sends all of it: read only as far as asked.
                        guard body.start == range.lowerBound, let total = body.total else { throw ChatError.server(code: 502, message: Strings.Media.incomplete) }
                        try gate.pass { try sink.take(data, total: total) }
                        return !sink.done
                    }.run(request, session: session)
                }, status: { $0 })
            } catch let error where Self.isNetworkGone(error) {
                gate.close()
                try await rest(after: error)
                continue
            }
            switch status {
            case 200, 206:
                // The answer ended before the segments did: the object is shorter than its message says.
                guard sink.done else { throw ChatError.server(code: 502, message: Strings.Media.incomplete) }
            case 403 where !refused:
                refused = true
                forgetLink(sink.object.object)
            default:
                throw ChatError.server(code: status, message: Strings.Media.attachmentUnavailable)
            }
        }
    }

    /// Not what the bucket or the file say: only these are worth waiting for.
    private static func isNetworkGone(_ error: Error) -> Bool {
        if BucketRoute.isWayFailure(error) { return true }
        guard let code = (error as? URLError)?.code else { return false }
        return code == .notConnectedToInternet || code == .dataNotAllowed
    }
}

/// What still comes through it once it is closed is refused.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    func close() { lock.withLock { closed = true } }
    func pass(_ work: () throws -> Void) throws {
        try lock.withLock {
            if closed { throw CancellationError() }
            try work()
        }
    }
}

/// One GET of the bucket, its body handed on as it comes (on the session's queue, in order). Only the attempt that leads
/// (BucketRoute.read) reads its body.
final class BodyFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// What the answer holds: the object's byte its body starts at, and the object's whole size when the bucket says it.
    struct Body { let start: Int64; let total: Int64? }

    private let lead: @Sendable () -> Bool
    /// False once no more is needed: an answer that goes on past that is cut off.
    private let receive: @Sendable (Body, Data) throws -> Bool
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int, Error>?
    private var body = Body(start: 0, total: nil)
    private var status = 0
    private var satisfied = false
    /// Set before the request goes.
    private var speed: MediaSpeed?

    init(lead: @escaping @Sendable () -> Bool = { true }, receive: @escaping @Sendable (Body, Data) throws -> Bool) {
        self.lead = lead; self.receive = receive
    }

    /// The answer's status; the body of anything but 200 and 206 is not read.
    func run(_ request: URLRequest, session: URLSession) async throws -> Int {
        let task = session.dataTask(with: request), line = FetchLine.current
        task.delegate = self
        if let line { line.add(task) } else { task.priority = FetchWant.current.priority }
        speed = line?.speed
        speed?.began()
        defer { line?.remove(task); speed?.ended() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private func finish(_ result: Result<Int, Error>) {
        lock.withLock { () -> CheckedContinuation<Int, Error>? in defer { continuation = nil }; return continuation }?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        status = http?.statusCode ?? 0
        guard status == 200 || status == 206 else { finish(.success(status)); completionHandler(.cancel); return }
        if status == 206 {
            let range = http?.value(forHTTPHeaderField: "Content-Range")
            guard let start = MediaRange.start(contentRange: range) else { finish(.failure(URLError(.badServerResponse))); completionHandler(.cancel); return }
            body = Body(start: start, total: MediaRange.total(contentRange: range))
        } else {
            body = Body(start: 0, total: response.expectedContentLength > 0 ? response.expectedContentLength : nil)
        }
        guard lead() else { finish(.failure(CancellationError())); completionHandler(.cancel); return }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !satisfied else { return }
        speed?.came(data.count)
        do {
            guard try !receive(body, data) else { return }
            satisfied = true
            finish(.success(status))
            // A range ends by itself and leaves its connection to the next one; cut off, it might have to be made anew.
            if status == 200 { dataTask.cancel() }
        } catch {
            satisfied = true
            finish(.failure(error))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(error.map { .failure($0) } ?? .success(status))
    }
}

/// Streams by object for the players: one reader per file while it plays.
public final class EncryptedStreams: @unchecked Sendable {
    public static let shared = EncryptedStreams()
    private let lock = NSLock()
    private var streams: [String: EncryptedStream] = [:]
    /// Objects in the order their streams were last asked for: the first is the oldest.
    private var order: [String] = []
    /// A few videos at a time: the one playing and those on screen, warmed before they are asked for.
    private static let most = 6
    /// Those no longer kept here, as long as a player or a download holds them: asked for again, the same one goes on, and
    /// nothing is fetched a second time.
    private struct Held { weak var stream: EncryptedStream? }
    private var held: [String: Held] = [:]

    public func stream(_ object: EncryptedObject) -> EncryptedStream {
        lock.withLock {
            order.removeAll { $0 == object.object }
            order.append(object.object)
            if let stream = streams[object.object] { return stream }
            // The one asked for longest ago goes; a player holds its own.
            while streams.count >= Self.most, let oldest = order.first(where: { streams[$0] != nil }) {
                held[oldest] = Held(stream: streams[oldest])
                streams[oldest] = nil
                order.removeAll { $0 == oldest }
            }
            let stream = held.removeValue(forKey: object.object)?.stream ?? EncryptedStream(object)
            held = held.filter { $0.value.stream != nil }
            streams[object.object] = stream
            return stream
        }
    }

    /// Whether the video has a stream already, warmed or playing.
    func has(_ object: EncryptedObject) -> Bool { lock.withLock { streams[object.object] != nil } }

    /// Memory is short.
    public func slim() {
        let all = lock.withLock { Array(streams.values) }
        Task { for stream in all { await stream.slim() } }
    }

    /// «Хранилище» was cleared: the streams nobody holds go, with their files; the others as soon as they are let go.
    public func letGo() {
        let all = lock.withLock { () -> [EncryptedStream] in
            for (object, stream) in streams { held[object] = Held(stream: stream) }
            defer { streams.removeAll(); order.removeAll() }
            return Array(streams.values)
        }
        withExtendedLifetime(all) {}
    }

    public func forget() {
        let all = lock.withLock { () -> [EncryptedStream] in
            defer { streams.removeAll(); order.removeAll(); held.removeAll() }
            return Array(streams.values) + held.values.compactMap(\.stream)
        }
        Task { for stream in all { await stream.close() } }
    }
}
