import Foundation

/// This is not loaded by itself on this network, or no longer: it waits for a tap.
public struct MediaNotLoaded: Error, Equatable, Sendable { public init() {} }

/// The rules of this device at work (MediaRules): the network now, the server's last table and the person's choices, both kept in
/// the device's settings. Screens ask it, never the network. Usable from any thread.
public final class MediaAutoload: @unchecked Sendable {
    public static let shared = MediaAutoload()
    /// Posted on the main queue when what may be loaded has changed: what is on the screen is decided anew.
    public static let changed = Notification.Name("ZeytMediaAutoloadChanged")

    private static let servedKey = "zeyt.media.rules.v1", chosenKey = "zeyt.media.choices.v1"

    /// Something loading by itself, to be stopped when a new network or a new rule does not allow it any more.
    private final class Going {
        let what: MediaWhat, size: Int64?, stop: () -> Void
        var refused = false
        init(_ what: MediaWhat, _ size: Int64?, _ stop: @escaping () -> Void) { self.what = what; self.size = size; self.stop = stop }
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var path: MediaNetwork?
    private var table: MediaRules
    private var chosen: MediaChoices
    private var going: [UUID: Going] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        table = defaults.data(forKey: Self.servedKey).flatMap(MediaRules.served) ?? .builtIn
        chosen = defaults.data(forKey: Self.chosenKey).flatMap { try? JSONDecoder().decode(MediaChoices.self, from: $0) } ?? MediaChoices()
    }

    /// The network now; nil until the system has told it, which counts as a mobile one.
    public var network: MediaNetwork? {
        get { lock.withLock { path } }
        set { change { path = newValue } }
    }
    /// What the server said in `ready`, kept for the times without a connection; nil or another version: the built-in table.
    public func served(_ json: Data?) {
        let rules = json.flatMap(MediaRules.served)
        defaults.set(rules == nil ? nil : json, forKey: Self.servedKey)
        change { table = rules ?? .builtIn }
    }
    /// The rules without the person's choices, for the screen.
    public var offered: MediaRules { lock.withLock { table } }
    public var choices: MediaChoices {
        get { lock.withLock { chosen } }
        set {
            defaults.set(newValue == MediaChoices() ? nil : try? JSONEncoder().encode(newValue), forKey: Self.chosenKey)
            change { chosen = newValue }
        }
    }
    public var rules: MediaRules { lock.withLock { chosen.over(table) } }

    public func loads(_ what: MediaWhat, size: Int64?) -> Bool { lock.withLock { allows(what, size) } }
    /// Under the lock.
    private func allows(_ what: MediaWhat, _ size: Int64?) -> Bool { chosen.over(table).loads(what, size: size, on: path ?? .mobile) }

    /// Does `work`, a load nobody tapped, while the rules let it: `MediaNotLoaded` when they do not, at once or on the way. The
    /// same file opened by the person meanwhile goes on for them (MediaDispatcher).
    public func whileAllowed<T: Sendable>(_ what: MediaWhat, size: Int64?, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        guard loads(what, size: size) else { throw MediaNotLoaded() }
        let task = Task { try await work() }, id = UUID(), mine = Going(what, size) { task.cancel() }
        let stays = lock.withLock { () -> Bool in
            mine.refused = !allows(what, size)
            if !mine.refused { going[id] = mine }
            return !mine.refused
        }
        if !stays { task.cancel() }
        defer { lock.withLock { going[id] = nil } }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            throw lock.withLock({ mine.refused }) && !Task.isCancelled ? MediaNotLoaded() : error
        }
    }

    private func change(_ edit: () -> Void) {
        let (moved, stopped): (Bool, [Going]) = lock.withLock {
            let before = (path, chosen.over(table))
            edit()
            guard before != (path, chosen.over(table)) else { return (false, []) }
            let refused = going.values.filter { !allows($0.what, $0.size) }
            refused.forEach { $0.refused = true }
            return (true, refused)
        }
        guard moved else { return }
        stopped.forEach { $0.stop() }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }
}
