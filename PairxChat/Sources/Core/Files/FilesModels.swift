import Foundation

// What the screens of «Файлы» show. They decide nothing themselves: the
// state of the storage comes from the engine through the File Provider extension, the state of each file from the
// system, which keeps it for the Files app too. Names live only on this device: the server never sees them.

/// One file or folder of «Файлы».
struct FilesEntry: Identifiable, Hashable, Sendable {
    enum State: Hashable, Sendable {
        /// Only in the cloud: comes down when it is opened.
        case cloud
        /// Here and saved.
        case saved
        case saving
        /// Not saved in the cloud yet, with the system's reason when it gave one.
        case onlyHere(String?)
        /// Saved, the engine still checks it.
        case checking
        /// Waits for the person's answer (a question of the engine).
        case decide
        case folder
    }
    /// Its path from the top of «Файлы», `Документы/отчёт.pdf`: unique, and what the screens hold on to.
    let id: String
    let name: String
    let isFolder: Bool
    let size: Int64?
    let modified: Date?
    let state: State
    /// Its content is on this iPhone.
    let downloaded: Bool
    /// The folder it is in, from the top; "" at the top.
    var folder: String { (id as NSString).deletingLastPathComponent }
    var ext: String { (name as NSString).pathExtension.lowercased() }
}

/// The icon of a file by its extension: one table for every platform, the Mac's `FilesKind`. Its raw value
/// names the icon, `type-<kind>`.
extension FilesEntry {
    /// A Zeyt Docs document: a shortcut in «Файлы» that Docs open (FilesForDocs.openers).
    var isZeytDoc: Bool { !isFolder && ext == "zdoc" }
    /// The name a person sees: a Zeyt document without «.zdoc», as Google Drive shows its documents.
    var shownName: String { isZeytDoc ? (name as NSString).deletingPathExtension : name }
}

enum FilesEntryKind: String, Sendable {
    case folder, folderShared = "folder-shared", file, document, pdf, spreadsheet, presentation, image, video, audio, archive, code, package
    /// Zeyt Docs' document and sheet: their own mark with the bird (the designer, 224ba3a47), never Word's or Excel's.
    case zdoc, zsheet

    init(name: String) {
        switch (name as NSString).pathExtension.lowercased() {
        case "zdoc": self = .zdoc
        case "zsheet": self = .zsheet
        case "doc", "docx", "odt", "rtf", "pages", "txt", "md": self = .document
        case "pdf": self = .pdf
        case "xls", "xlsx", "ods", "numbers", "csv", "tsv": self = .spreadsheet
        case "ppt", "pptx", "odp", "key": self = .presentation
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "svg", "raw", "dng", "cr2", "cr3", "nef", "arw": self = .image
        case "mov", "mp4", "m4v", "avi", "mkv", "webm": self = .video
        case "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus": self = .audio
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz": self = .archive
        case "swift", "kt", "java", "js", "ts", "py", "rs", "go", "c", "cpp", "h", "json", "xml", "yml", "yaml", "html", "css", "sh": self = .code
        case "dmg", "pkg", "apk", "aab", "ipa", "exe", "msi", "appimage", "deb": self = .package
        default: self = .file
        }
    }
    init(_ entry: FilesEntry) { self = entry.isFolder ? .folder : FilesEntryKind(name: entry.name) }
}

/// The engine's summary (the extension's `FilesStatus`).
struct FilesSummary: Equatable, Sendable {
    var sending = false
    /// Questions only the person can answer.
    var asked: UInt32 = 0
    var checking: UInt32 = 0
    var damaged: UInt32 = 0
    var reachedAt: UInt64?
    var unreachableSince: UInt64?
}

/// What is on its way up now (the system's progress of the domain's uploads): «Сохраняется: 3 файла» + «1,2 из 4 МБ»
/// and the capsule's percent.
struct FilesTransfer: Equatable, Sendable {
    var files: Int
    var done: Int64
    var total: Int64
    /// 0…1; nil while the size is not known.
    var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
}

/// One content a file has had.
struct FilesVersionRow: Identifiable, Equatable, Sendable {
    let seq: UInt64
    let at: Date
    let size: UInt64?
    let current: Bool
    /// Made on this iPhone.
    let mine: Bool
    /// Can be opened: its key and content are there.
    let available: Bool
    /// The account whose device made it (its signature checked): a shared folder names its author; nil when unknown.
    var account: String? = nil
    var id: UInt64 { seq }
}

/// One removal in the bin: a folder is one, whole.
struct FilesRemovalRow: Identifiable, Equatable, Sendable {
    let seq: UInt64
    let at: Date
    /// The last day it can be brought back.
    let until: Date
    let name: String?
    let folder: Bool
    let count: UInt64
    let size: UInt64
    /// Who removed it in a shared folder, as the server saw the request (a removal is not signed); nil when unknown.
    var account: String? = nil
    var id: UInt64 { seq }
}

/// A device of the person in the storage.
struct FilesDeviceRow: Identifiable, Equatable, Sendable {
    let id: String
    let since: Date
    let me: Bool
    /// From «Устройства»: «Файлы — iPhone 17 Pro» without its prefix; nil when unknown.
    let name: String?
}

/// Where this iPhone is with the storage.
enum FilesPhase: Equatable, Sendable {
    /// «Файлы» are off here.
    case off
    /// On, but the person has not allowed the place in the Files app yet: iOS keeps a new domain off until then.
    case hidden
    /// On, the extension is coming into the storage.
    case joining
    /// Another device of the person must let this one in; `code`: the recovery code can too.
    case waiting(code: Bool)
    case ready
}

/// What turning «Файлы» on came to.
enum FilesEnableResult: Equatable, Sendable {
    case ready, waiting, wrongCode, tooMany, failed
    /// This iPhone made the person's storage: the recovery code next, to seal their key for it (FilesBegin).
    case first
    /// On, but the Files app has not allowed the place yet: nothing is known until it does; the overview says what to do.
    case hidden
    /// The code's step got no answer in time (FilesLate): it may have gone through; nothing is repeated by itself.
    case unanswered
}

/// How the files are ordered in a folder.
enum FilesOrder: String, CaseIterable, Sendable {
    case name, date, size
}

/// What the store asks of the system and the extension: the app's File Provider side (UI/Files/FilesSystemBackend.swift)
/// or the demonstration's (FilesDemo). Paths are entry ids.
@MainActor protocol FilesBackend: AnyObject {
    var isOn: Bool { get }
    func phase() async -> FilesPhase
    /// Every file and folder; false when the list could not be read whole.
    func scan() async -> (entries: [FilesEntry], whole: Bool)
    func summary() async -> FilesSummary?
    /// The engine's marks item by item, by entry id: `.saving`, `.decide`, `.checking`; the system knows
    /// none of these on the iPhone.
    func marks() async -> [String: FilesEntry.State]
    /// What is on its way up now; nil when nothing is or it is not known.
    func transfer() async -> FilesTransfer?
    /// The file's content here, downloading it first if it is only in the cloud; nil when it could not.
    func open(_ id: String) async -> URL?
    func createFolder(named name: String, in folder: String) async -> Bool
    func rename(_ id: String, to name: String) async -> Bool
    func move(_ id: String, to folder: String) async -> Bool
    func delete(_ id: String) async -> Bool
    /// Copies the files (from the photo picker or the Files app) into a folder; how many came in.
    func add(_ files: [URL], to folder: String) async -> Int
    /// Downloads the content without opening it (offline).
    func download(_ id: String) async
    /// Frees the space here; the file stays in the cloud.
    func free(_ id: String) async
    func versions(of id: String) async -> [FilesVersionRow]?
    /// False when the file changed since the list was read: nothing is replaced unseen.
    func restore(_ version: FilesVersionRow, of id: String) async -> Bool
    /// An earlier content written to a file of its own, to be looked at or shared.
    func copy(_ version: FilesVersionRow, of id: String) async -> URL?
    func bin() async -> [FilesRemovalRow]?
    func bringBack(_ removal: FilesRemovalRow) async -> Bool
    func devices() async -> [FilesDeviceRow]?
    func remove(_ device: FilesDeviceRow) async -> Bool
    func enterCode(_ code: String) async -> FilesEnableResult
    func enable(code: String?) async -> FilesEnableResult
    /// Turning on without the code (FilesBegin): `.waiting` for a later device, `.first` for the one that made the
    /// storage (it owes the code), `.hidden` when the Files app has not allowed the place yet.
    func begin() async -> FilesEnableResult
    /// The first device has not sealed the person's key for the recovery code yet: «Файлы» ask for it.
    var codeOwed: Bool { get }
    func disable() async
    /// The offline marks, kept on this iPhone only.
    func kept() -> Set<String>
    func setKept(_ ids: Set<String>)
}
