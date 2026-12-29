import CryptoKit
import Foundation

/// The latest entries of each group's log, as the server had them: commits and removal proposals. A server put back
/// from a copy has forgotten what came after the copy, and these bring the group's public state back to where the group
/// is. No key is among them and they open no message, but they tell who came into a
/// group and when: on the disk they are sealed with the device's own key. They go when they are old, with the group, and
/// with the device's folder at sign-out.
///
/// One file an entry, in a folder of its group. A write that fails leaves a gap; what is before it is no use.
public final class SealedChanges: @unchecked Sendable {
    struct Entry: Equatable {
        var seq: UInt64
        /// As in the log: a commit's is the one it leads to, a proposal's the one it is for.
        var epoch: UInt64
        var commit: Bool
        var message: Data
    }

    struct Limits {
        /// The daily copies outside the server live this long.
        var age: TimeInterval = 14 * 24 * 60 * 60
        var entries = 100
        var groupBytes = 4 << 20
        var allBytes = 32 << 20
    }

    /// The file's name says it all but the message.
    private struct Kept {
        var seq: UInt64, epoch: UInt64, commit: Bool, at: Int64, bytes: Int
        var name: String { "\(seq)-\(epoch)-\(commit ? "commit" : "proposal")-\(at)" }

        init(seq: UInt64, epoch: UInt64, commit: Bool, at: Int64, bytes: Int) {
            self.seq = seq; self.epoch = epoch; self.commit = commit; self.at = at; self.bytes = bytes
        }
        init?(_ url: URL) {
            let parts = url.lastPathComponent.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 4, let seq = UInt64(parts[0]), let epoch = UInt64(parts[1]), parts[2] == "commit" || parts[2] == "proposal",
                  let at = Int64(parts[3]), let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
            self.init(seq: seq, epoch: epoch, commit: parts[2] == "commit", at: at, bytes: max(0, size - SealedChanges.overhead))
        }
    }

    private let folder: URL
    private let key: SymmetricKey
    private let limits: Limits
    private let lock = NSLock()
    /// What is in the folder, by the name of the group's, oldest first; nil until it was looked through.
    private var groups: [String: [Kept]]?
    private var closed = false
    /// What sealing adds to a message.
    private static let overhead = 28

    /// `storageKey`: the one the device's database is sealed with.
    public convenience init(folder: URL, storageKey: Data) { self.init(folder: folder, storageKey: storageKey, limits: Limits()) }

    init(folder: URL, storageKey: Data, limits: Limits) {
        self.folder = folder; self.limits = limits
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: storageKey), info: Data("zeyt kept changes".utf8), outputByteCount: 32)
    }

    /// The device's folder is about to go: nothing is written into it any more.
    func close() { lock.withLock { closed = true } }

    /// Whether it was put here now: an entry that is here already stays as it is.
    @discardableResult
    func keep(_ entry: Entry, of group: Data, at now: Date) -> Bool {
        lock.withLock {
            guard !closed else { return false }
            let name = name(group)
            var all = read()
            let kept = Kept(seq: entry.seq, epoch: entry.epoch, commit: entry.commit, at: Int64(now.timeIntervalSince1970), bytes: entry.message.count)
            // The log goes on only. Anything else is another history of the group, and does not take this one's place.
            if let last = all[name]?.last, entry.seq <= last.seq || entry.epoch < last.epoch { return false }
            // Never makes the device's folder anew: after a sign-out it is gone, and stays gone.
            for folder in [folder, folder.appendingPathComponent(name, isDirectory: true)] {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: Self.attributes)
            }
            do {
                let sealed = try AES.GCM.seal(entry.message, using: key, authenticating: Self.place(name, kept))
                try (sealed.combined ?? Data()).write(to: url(name, kept), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch { return false }
            all[name, default: []].append(kept)
            groups = all
            trim(now, only: name)
            return true
        }
    }

    /// Takes back what `keep` put here: the group did not take the entry.
    func drop(_ seq: UInt64, of group: Data) {
        lock.withLock {
            let name = name(group)
            var all = read()
            for kept in all[name] ?? [] where kept.seq == seq { try? FileManager.default.removeItem(at: url(name, kept)) }
            all[name]?.removeAll { $0.seq == seq }
            groups = all
        }
    }

    func forget(_ group: Data) {
        lock.withLock {
            let name = name(group)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name, isDirectory: true))
            groups?[name] = nil
        }
    }

    /// Lets go of what is too old, though its group is quiet.
    func trim(at now: Date) { lock.withLock { _ = read(); trim(now, only: nil) } }

    /// The unbroken end of what is here, oldest first: after a gap nothing earlier can be told again.
    func entries(of group: Data) -> [Entry] {
        lock.withLock {
            let name = name(group)
            var found: [Entry] = []
            for kept in (read()[name] ?? []).reversed() {
                // The epoch the group was in before the entry found last. Numbers do not tell: the device's own commit
                // may have come after a proposal it had not read, and goes without it.
                if let next = found.last, kept.epoch != (next.commit ? next.epoch - 1 : next.epoch) { break }
                guard let sealed = try? Data(contentsOf: url(name, kept)), let box = try? AES.GCM.SealedBox(combined: sealed),
                      let message = try? AES.GCM.open(box, using: key, authenticating: Self.place(name, kept)) else { break }
                found.append(Entry(seq: kept.seq, epoch: kept.epoch, commit: kept.commit, message: message))
            }
            return found.reversed()
        }
    }

    // MARK: With the lock held

    private func read() -> [String: [Kept]] {
        if let groups { return groups }
        let files = FileManager.default
        var found: [String: [Kept]] = [:]
        for group in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let entries = (try? files.contentsOfDirectory(at: group, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            found[group.lastPathComponent] = entries.compactMap(Kept.init).sorted { $0.seq < $1.seq }
        }
        groups = found
        return found
    }

    /// The oldest go first, so what is left of a group is its end. `only`: of the others just what the device has no
    /// room for.
    private func trim(_ now: Date, only: String?) {
        guard var all = groups else { return }
        let now = Int64(now.timeIntervalSince1970), age = Int64(limits.age)
        func dropFirst(_ name: String) {
            guard let kept = all[name]?.removeFirst() else { return }
            try? FileManager.default.removeItem(at: url(name, kept))
        }
        for (name, entries) in all where only == nil || name == only {
            var bytes = entries.reduce(0) { $0 + $1.bytes }, count = entries.count
            // A time far ahead is of a clock that was wrong.
            for kept in entries where abs(now - kept.at) > age || count > limits.entries || (bytes > limits.groupBytes && count > 1) {
                // Up to the last that has to go.
                while let first = all[name]?.first, first.seq <= kept.seq { dropFirst(name); bytes -= first.bytes; count -= 1 }
            }
            if all[name]?.isEmpty == true {
                all[name] = nil
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name, isDirectory: true))
            }
        }
        var bytes = all.values.joined().reduce(0) { $0 + $1.bytes }
        while bytes > limits.allBytes, let oldest = all.filter({ !$0.value.isEmpty }).min(by: { $0.value[0].at < $1.value[0].at }) {
            bytes -= oldest.value[0].bytes
            dropFirst(oldest.key)
        }
        groups = all
    }

    private func url(_ name: String, _ kept: Kept) -> URL { folder.appendingPathComponent(name, isDirectory: true).appendingPathComponent(kept.name) }
    /// The disk does not tell which group it is.
    private func name(_ group: Data) -> String { HMAC<SHA256>.authenticationCode(for: group, using: key).prefix(16).map { String(format: "%02x", $0) }.joined() }
    private static func place(_ name: String, _ kept: Kept) -> Data { Data("\(name)/\(kept.name)".utf8) }
    private static var attributes: [FileAttributeKey: Any] {
        #if os(iOS)
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        [:]
        #endif
    }
}
