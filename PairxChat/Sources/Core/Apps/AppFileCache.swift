import Foundation

/// Files of app versions on disk, one directory per account (the UI passes `Caches/pairx-apps/<account-hash>`).
/// A file is named only by its SHA-256 and checked on every read, so a damaged or swapped file is never run and no
/// name can point outside the directory.
public actor AppFileCache {
    /// The most a version may download, as the service's bundle limit.
    public static let maxBytes = 10 << 20
    /// Downloads of one version at a time.
    static let parallel = 4
    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// The cached bytes for `hash`, or nil; a file that no longer matches its hash is deleted.
    public func data(_ hash: String) -> Data? {
        guard AppsHash.isHash(hash) else { return nil }
        let location = directory.appendingPathComponent(hash, isDirectory: false)
        guard let data = try? Data(contentsOf: location) else { return nil }
        guard AppsHash.sha256(data) == hash else {
            try? FileManager.default.removeItem(at: location)
            return nil
        }
        return data
    }

    /// Saves bytes that hash to `hash`; anything else is refused. The write is atomic, so a reader never sees half a file.
    public func store(_ data: Data, hash: String) throws {
        guard AppsHash.isHash(hash), AppsHash.sha256(data) == hash else {
            throw AppsError(code: "internal", message: Strings.Apps.fileDamaged, status: 0)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(hash, isDirectory: false), options: .atomic)
    }

    /// Every file of `version` by its path: cached ones from disk, missing ones through `fetch` (at most four at a time),
    /// all checked against their hashes. A version over 10 MiB is refused before anything is downloaded.
    public func files(for version: AppVersionInfo, fetch: @escaping @Sendable (String) async throws -> Data) async throws -> [String: Data] {
        let tooLarge = AppsError.tooLarge(Strings.Apps.tooLarge)
        guard version.files.allSatisfy({ AppsHash.isHash($0.hash) && $0.size >= 0 }) else { throw AppsError.badReply }
        guard version.files.reduce(0, { $0 + $1.size }) <= Self.maxBytes else { throw tooLarge }
        var byHash: [String: Data] = [:]
        var missing: [String] = []
        for hash in Set(version.files.map(\.hash)) {
            if let cached = data(hash) { byHash[hash] = cached } else { missing.append(hash) }
        }
        try await withThrowingTaskGroup(of: (String, Data).self) { group in
            var queue = missing[...]
            func next() {
                guard let hash = queue.popFirst() else { return }
                group.addTask { (hash, try await fetch(hash)) }
            }
            for _ in 0..<Self.parallel { next() }
            while let (hash, data) = try await group.next() {
                try store(data, hash: hash)
                byHash[hash] = data
                next()
            }
        }
        var result: [String: Data] = [:]
        var total = 0
        for file in version.files {
            guard let data = byHash[file.hash] else { throw AppsError.badReply }
            total += data.count
            result[file.path] = data
        }
        guard total <= Self.maxBytes else { throw tooLarge }
        return result
    }

    /// Removes every cached file of this account (sign-out, «Очистить кэш»).
    public func clear() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The files of a version coming while the person's consent is asked and given. They are only kept here: nothing of the app runs
/// before the opening that follows the consent.
public struct AppFilesAhead: Sendable {
    private let version: AppVersionInfo
    private let task: Task<[String: Data]?, Never>

    public init(_ version: AppVersionInfo, cache: AppFileCache, fetch: @escaping @Sendable (String) async throws -> Data) {
        self.version = version
        task = Task { try? await cache.files(for: version, fetch: fetch) }
    }

    /// Whether these are the files of `version`: another one may have come out meanwhile.
    public func isOf(_ version: AppVersionInfo) -> Bool { version.files == self.version.files }

    /// The files, or nil when they did not come.
    public func files() async -> [String: Data]? { await task.value }

    public func cancel() { task.cancel() }
}
