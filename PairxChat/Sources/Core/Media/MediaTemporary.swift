import Foundation

/// The temporary files of the chat's media: plain copies of what is being encrypted, ciphertext on its way up or down, and the
/// big files the picker left for the queue. Each goes when its work ends; the app closed in the middle left it, up to 2 GiB at
/// a time, until the system cleared the folder. A story's recorded or picked original (`story-camera-`, `story-pick-`) too.
public enum MediaTemporary {
    /// `EncryptedMedia.temporary`, with the extension MediaSending gives a video for its frame.
    private static let pattern = try! NSRegularExpression(pattern: "^(zeyt-(sealed|part|source|plain|stream)|story-(camera|pick))-[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}(\\.[A-Za-z0-9]+)?$")

    /// What an earlier run left, once a day old: at launch.
    public static func sweep(now: Date = Date(), in folder: URL = FileManager.default.temporaryDirectory, drafts: URL = MediaDraft.drafts) {
        let old = { (file: URL) -> Bool in
            let values = try? file.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
            // A picked video keeps the dates it was filmed at: when it came to the folder is what counts.
            guard let came = values?.addedToDirectoryDate ?? values?.creationDate else { return false }
            return now.timeIntervalSince(came) > 86_400
        }
        remove(in: folder, drafts: drafts, where: old, queued: false)
    }
    /// All of them: the account signed out, nothing of it is on its way.
    public static func removeAll(in folder: URL = FileManager.default.temporaryDirectory, drafts: URL = MediaDraft.drafts) {
        remove(in: folder, drafts: drafts, where: { _ in true }, queued: true)
    }

    /// The Mac's copies of attachments that were opened, dragged out or saved (`zeyt-copy-<id>`, a folder each) that an earlier
    /// run left, once nothing in the folder has changed for a day: another app may still have the document open. Only folders
    /// of exactly that name.
    public static func sweepCopies(now: Date = Date(), in folder: URL = FileManager.default.temporaryDirectory) {
        let files = FileManager.default, keys: Set<URLResourceKey> = [.isDirectoryKey, .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey]
        for copy in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [] {
            let name = copy.lastPathComponent
            guard copies.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil,
                  let values = try? copy.resourceValues(forKeys: keys), values.isDirectory == true else { continue }
            // The file inside keeps the dates of the one it was copied from: only a later change of it counts.
            let inside = ((try? files.contentsOfDirectory(at: copy, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            let dates = [values.addedToDirectoryDate, values.creationDate, values.contentModificationDate].compactMap { $0 } + inside
            guard let last = dates.max(), now.timeIntervalSince(last) > 86_400 else { continue }
            try? files.removeItem(at: copy)
        }
    }
    private static let copies = try! NSRegularExpression(pattern: "^zeyt-copy-[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}$")

    /// A story's original once its editor or batch is done with it. Only one lying in the temporary folder itself: a draft's
    /// source and the queue's files are never touched.
    public static func removeStorySource(_ file: URL, in folder: URL = FileManager.default.temporaryDirectory) {
        let name = file.lastPathComponent
        guard name.hasPrefix("story-"), pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil,
              file.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// `queued`: also the opened copies of what waits in the encrypted queue (`SealedArchive.working`), which are in use at launch.
    private static func remove(in folder: URL, drafts: URL, where old: (URL) -> Bool, queued: Bool) {
        let files = FileManager.default, keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey]
        for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [] {
            let name = file.lastPathComponent
            guard pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil, old(file) else { continue }
            try? files.removeItem(at: file)
        }
        for file in (try? files.contentsOfDirectory(at: drafts, includingPropertiesForKeys: keys)) ?? [] {
            if !queued, file.lastPathComponent.hasPrefix("sealed-") { continue }
            if old(file) { try? files.removeItem(at: file) }
        }
    }
}
