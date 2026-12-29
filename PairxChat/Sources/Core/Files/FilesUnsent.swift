import Foundation

/// What an earlier turn-on of «Файлы» left on this iPhone when its state can no longer be opened (an app reinstalled, the
/// extension's database sealed with another key): the place is set aside, never erased, and the files that had not
/// reached the storage are kept in the app's own folder until the person puts them into «Файлы» as a private copy
/// («Не отправлено до переустановки»), as Dropbox and iCloud keep unsynced files when they reset a domain.
final class FilesUnsent: @unchecked Sendable {
    /// Where the kept files wait: one folder per rescue, named by its time, with the files' paths inside.
    let folder: URL
    private let files = FileManager.default

    init(folder: URL) { self.folder = folder }

    /// The app's own: Application Support, which a reinstall loses with the app but nothing else touches.
    static let shared = FilesUnsent(folder: (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                                             ?? FileManager.default.temporaryDirectory).appendingPathComponent("FilesUnsent", isDirectory: true))

    /// The folders of the rescues, oldest first.
    var rescues: [URL] {
        ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// How many files wait.
    var count: Int { rescues.reduce(0) { $0 + regularFiles(in: $1).count } }

    /// What is put into «Файлы»: each rescue's top items (files and folders), oldest rescue first.
    var items: [URL] {
        rescues.flatMap { ((try? files.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent } }
    }

    /// Copies the files under `root` that `unsent` says never reached the storage, keeping their paths; the count copied.
    /// A file that cannot be read is left: what is not here cannot be lost by this.
    @discardableResult
    func rescue(from root: URL, now: Date = Date(), unsent: (URL) -> Bool) -> Int {
        let found = regularFiles(in: root).filter(unsent)
        guard !found.isEmpty else { return 0 }
        let into = folder.appendingPathComponent(Self.stamp(now), isDirectory: true)
        var copied = 0
        for file in found {
            let relative = String(file.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let target = into.appendingPathComponent(relative)
            try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? files.copyItem(at: file, to: target)) != nil { copied += 1 }
        }
        return copied
    }

    /// The Mac's way (macOS has it, iOS has not): the system removes the place with `.preserveDirtyUserData` and hands over
    /// a folder of what never reached the storage. Its files are moved in with their paths, as `rescue` keeps them; what
    /// cannot be moved stays where the system put it — nothing is erased. The count kept.
    @discardableResult
    func keep(preserved: URL, now: Date = Date()) -> Int {
        let found = regularFiles(in: preserved)
        guard !found.isEmpty else { return 0 }
        let into = folder.appendingPathComponent(Self.stamp(now), isDirectory: true)
        var kept = 0
        for file in found {
            let relative = String(file.standardizedFileURL.path.dropFirst(preserved.standardizedFileURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let target = into.appendingPathComponent(relative)
            try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? files.moveItem(at: file, to: target)) != nil { kept += 1 }
        }
        if regularFiles(in: preserved).isEmpty { try? files.removeItem(at: preserved) }
        return kept
    }

    /// An earlier turn-on on the Mac, after the system removed its place keeping the unsent (`preserved`, nil when it
    /// kept nothing): those files are kept here, the extension's old state (`space`) moved aside dated. The count kept.
    @discardableResult
    func setAsideEarlier(preserved: URL?, space: URL, now: Date = Date()) throws -> Int {
        let kept = preserved.map { keep(preserved: $0, now: now) } ?? 0
        try Self.setAside(space: space, now: now)
        return kept
    }

    /// After they are in «Файлы»: the kept copies go.
    func forget() { try? files.removeItem(at: folder) }

    /// Moves the extension's old state (`space`) aside beside it, dated, instead of erasing it; one earlier set-aside is
    /// kept at most (the newest before this one wins nothing: it is older still, and goes). The new place, or nil when
    /// there was nothing to move.
    @discardableResult
    static func setAside(space: URL, now: Date = Date()) throws -> URL? {
        let files = FileManager.default
        guard files.fileExists(atPath: space.path) else { return nil }
        let parent = space.deletingLastPathComponent()
        let prefix = space.lastPathComponent + " set aside "
        for older in (try? files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? [] where older.lastPathComponent.hasPrefix(prefix) {
            try? files.removeItem(at: older)
        }
        let aside = parent.appendingPathComponent(prefix + stamp(now), isDirectory: true)
        try files.moveItem(at: space, to: aside)
        return aside
    }

    private func regularFiles(in root: URL) -> [URL] {
        guard let walk = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        return walk.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    private static func stamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return format.string(from: date)
    }
}
