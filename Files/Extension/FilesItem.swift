import FileProvider
import UniformTypeIdentifiers

/// The names under which the system's fields are kept. An empty value is a field that was removed.
enum Field {
    static let created = "created", modified = "modified", used = "used"
    static let tags = "tags", flags = "flags", typeAndCreator = "type"
    static let extended = "x:"

    static func bytes(_ date: Date?) -> Data {
        date.map { Data(withUnsafeBytes(of: $0.timeIntervalSinceReferenceDate.bitPattern.littleEndian, Array.init)) } ?? Data()
    }

    static func date(_ data: Data?) -> Date? {
        number(data).map { Date(timeIntervalSinceReferenceDate: Double(bitPattern: $0)) }
    }

    static func bytes(_ number: UInt64) -> Data {
        Data(withUnsafeBytes(of: number.littleEndian, Array.init))
    }

    static func number(_ data: Data?) -> UInt64? {
        guard let data, data.count == 8 else { return nil }
        return data.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// The fields of an item that the system asks to save. `known` is what is saved now, to see what was removed.
    static func read(_ item: NSFileProviderItem, _ fields: NSFileProviderItemFields, known: [String: Data]) -> [String: Data] {
        var out: [String: Data] = [:]
        if fields.contains(.creationDate) { out[created] = bytes(item.creationDate ?? nil) }
        if fields.contains(.contentModificationDate) { out[modified] = bytes(item.contentModificationDate ?? nil) }
        if fields.contains(.lastUsedDate) { out[used] = bytes(item.lastUsedDate ?? nil) }
        if fields.contains(.tagData) { out[tags] = (item.tagData ?? nil) ?? Data() }
        if fields.contains(.fileSystemFlags) { out[flags] = item.fileSystemFlags.map { bytes(UInt64($0.rawValue)) } ?? Data() }
        if fields.contains(.typeAndCreator), let value = item.typeAndCreator {
            out[typeAndCreator] = bytes(UInt64(value.type) << 32 | UInt64(value.creator))
        }
        if fields.contains(.extendedAttributes) {
            for name in known.keys where name.hasPrefix(extended) { out[name] = Data() }
            for (name, value) in item.extendedAttributes ?? [:] {
                // An empty attribute is not the same as none.
                out[extended + name] = Data([1]) + value
            }
        }
        return out
    }
}

func systemId(_ id: String) -> NSFileProviderItemIdentifier {
    id == driveRoot() ? .rootContainer : NSFileProviderItemIdentifier(id)
}

func driveId(_ id: NSFileProviderItemIdentifier) -> String {
    id == .rootContainer ? driveRoot() : id.rawValue
}

final class Item: NSObject, NSFileProviderItem {
    private let item: DriveItem

    init(_ item: DriveItem) {
        self.item = item
    }

    var itemIdentifier: NSFileProviderItemIdentifier { systemId(item.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { systemId(item.parent) }
    var filename: String { item.name }
    var itemVersion: NSFileProviderItemVersion {
        #if os(macOS)
        // Kept or not is part of what the system knows of the item: a change of it is a new version.
        NSFileProviderItemVersion(contentVersion: item.contentVersion, metadataVersion: item.placeVersion + fields + Data([kept ? 1 : 0]))
        #else
        NSFileProviderItemVersion(contentVersion: item.contentVersion, metadataVersion: item.placeVersion + fields)
        #endif
    }

    /// A part of the metadata version that says only whether some field was changed. The provider does not need it.
    private var fields: Data {
        var sum: UInt64 = 14_695_981_039_346_656_037
        for (name, value) in item.attributes.sorted(by: { $0.key < $1.key }) {
            for byte in Array(name.utf8) + [0] + Array(value) + [0] { sum = (sum ^ UInt64(byte)) &* 1_099_511_628_211 }
        }
        for byte in item.name.utf8 { sum = (sum ^ UInt64(byte)) &* 1_099_511_628_211 }
        return Field.bytes(sum)
    }

    var contentType: UTType {
        guard item.size != nil else { return .folder }
        return UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
    }

    /// Files are downloaded when they are opened, and their space can be freed again (the root's policy, inherited).
    /// «Доступно без сети» on the Mac (FilesShared.kept): downloaded at once, kept, updated as it changes; what is inside
    /// a kept folder inherits it, as in Dropbox. The iPhone has only the policy that also frees a file changed elsewhere,
    /// and keeps its marks in its app (Files).
    #if os(macOS)
    var contentPolicy: NSFileProviderContentPolicy { kept ? .downloadEagerlyAndKeepDownloaded : .inherited }
    private var kept: Bool { KeptItems.shared.contains(item.id) }
    /// Finder's «Доступно без сети» and «Только в облаке» (NSExtensionFileProviderActions) choose by it.
    var userInfo: [AnyHashable: Any]? { ["kept": kept] }
    #else
    var contentPolicy: NSFileProviderContentPolicy { .downloadLazilyAndEvictOnRemoteUpdate }
    #endif
    var documentSize: NSNumber? { item.size.map { NSNumber(value: $0) } }
    /// A share where the person may only look is read-only in the Finder.
    var capabilities: NSFileProviderItemCapabilities {
        guard item.writable else { return [.allowsReading] }
        // A shortcut of Zeyt Docs: its content is never written; it is renamed, moved, deleted and put in the Trash as a
        // file (its node goes to the bin and comes back with its document).
        if isDocShortcut { return [.allowsReading, .allowsReparenting, .allowsRenaming, .allowsDeleting, .allowsTrashing] }
        // The Trash (FilesTrash.swift) for what is in a volume; a share's top only leaves «Файлы» (unmount): without
        // trashing, Finder offers to delete it at once, which is what leaving is.
        if isShared { return [.allowsReading, .allowsWriting, .allowsReparenting, .allowsRenaming, .allowsDeleting] }
        return [.allowsReading, .allowsWriting, .allowsReparenting, .allowsRenaming, .allowsDeleting, .allowsTrashing]
    }

    /// The root of a share in the person's tree (`s<share>/0-0`): the Finder marks it as shared.
    var isShared: Bool { item.id.hasPrefix("s") && item.id.hasSuffix("/0-0") }

    /// A node of Zeyt Docs shown as «Имя.zdoc» / «Имя.zsheet» (isomorph/crates/bridge/src/docs.rs): `d<a>-<b>` in the
    /// person's volume, `s<share>/d<a>-<b>` in a share. Docs opens it.
    var isDocShortcut: Bool { item.id.hasPrefix("d") || item.id.contains("/d") }

    var creationDate: Date? { Field.date(item.attributes[Field.created]) }
    var contentModificationDate: Date? { Field.date(item.attributes[Field.modified]) }
    var lastUsedDate: Date? { Field.date(item.attributes[Field.used]) }
    var tagData: Data? { item.attributes[Field.tags] }
    var fileSystemFlags: NSFileProviderFileSystemFlags {
        let flags = Field.number(item.attributes[Field.flags]).map { NSFileProviderFileSystemFlags(rawValue: UInt($0)) }
            ?? [.userReadable, .userWritable]
        #if os(iOS)
        // iOS cannot download into a file without the write flag («cannotMaterialize», POSIX 13: a shortcut never
        // opened, stand 13): there the capabilities alone keep it read-only, and an edit is dropped (Drive.docModify).
        return flags
        #else
        return item.writable && !isDocShortcut ? flags : flags.subtracting(.userWritable)
        #endif
    }

    var typeAndCreator: NSFileProviderTypeAndCreator {
        let both = Field.number(item.attributes[Field.typeAndCreator]) ?? 0
        return NSFileProviderTypeAndCreator(type: UInt32(both >> 32), creator: UInt32(both & 0xffff_ffff))
    }

    var extendedAttributes: [String: Data] {
        var out: [String: Data] = [:]
        for (name, value) in item.attributes where name.hasPrefix(Field.extended) {
            out[String(name.dropFirst(Field.extended.count))] = Data(value.dropFirst())
        }
        return out
    }
}

final class Root: NSObject, NSFileProviderItem {
    var itemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    var parentItemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    var filename: String { "Zeyt" }
    var contentType: UTType { .folder }
    var capabilities: NSFileProviderItemCapabilities { [.allowsReading, .allowsWriting] }
    #if os(macOS)
    var contentPolicy: NSFileProviderContentPolicy { .downloadLazily }
    #else
    var contentPolicy: NSFileProviderContentPolicy { .downloadLazilyAndEvictOnRemoteUpdate }
    #endif
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data("root".utf8), metadataVersion: Data("root".utf8))
    }
}

#if os(macOS)
/// The kept items (FilesShared.kept) as the extension serves them, and those whose policy changed that the working set
/// has not told the system yet.
final class KeptItems: @unchecked Sendable {
    static let shared = KeptItems()
    private let lock = NSLock()
    private var ids = FilesShared.kept()
    private var changed: Set<String> = []

    func contains(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return ids.contains(id) }

    /// The app wrote the marks again: read them; these and any other that changed wait for the working set.
    func reload(changed told: [String]) {
        let now = FilesShared.kept()
        lock.lock(); defer { lock.unlock() }
        changed.formUnion(now.symmetricDifference(ids)); changed.formUnion(told)
        ids = now
    }

    /// The storage here was let go or erased: the marks went with FilesShared.clear, and from memory too.
    func forget() {
        lock.lock(); defer { lock.unlock() }
        ids = []; changed = []
    }

    func takeChanged() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        let out = changed; changed = []
        return out
    }
}
#endif
