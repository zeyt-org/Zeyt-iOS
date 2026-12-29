import FileProvider
import Foundation

/// What Zeyt asks the «Файлы» extension over the File Provider service: the engine's
/// state, from the process that keeps its database. The screens never open that database themselves.
@objc protocol FilesServiceProtocol {
    /// JSON of the engine's summary (`FilesStatus`), or nil while the storage is not open on this Mac yet.
    func status(reply: @escaping (Data?) -> Void)
    /// JSON `FilesMarks`: the items (File Provider identifiers) on their way, waiting for the person, not checked yet — for the iPhone, whose system says none of this; nil while the storage is not open.
    func marks(reply: @escaping (Data?) -> Void)
    /// «Доступно без сети» changed on the Mac (FilesShared.kept, written by the app first): the extension reads it again
    /// and tells the system the new policy of these items (File Provider identifiers). False on the iPhone, whose app
    /// keeps its own marks.
    func keptChanged(_ items: [String], reply: @escaping (Bool) -> Void)
    #if DEBUG
    /// A check's stand-in for a batch of signatures (Docs): each item's SHA-256, without the engine. Measures the
    /// service's own cost (scripts or FilesCheck `--files-probe`); never in a release build.
    func probe(_ items: [Data], reply: @escaping ([Data]) -> Void)
    #endif
    /// JSON `[FilesVersion]` of an item (its File Provider identifier), newest first.
    func versions(item: String, reply: @escaping (Data?) -> Void)
    /// An earlier content as the file's new version: true when it is; false when the file changed since (show again).
    func restoreVersion(item: String, seq: UInt64, reply: @escaping (Bool) -> Void)
    /// An earlier content written to `to`, a new file in the app group's «Versions» folder: true when it is all there.
    func saveVersion(item: String, seq: UInt64, to: String, reply: @escaping (Bool) -> Void)
    /// JSON `FilesJoin`: whether this Mac is in the storage, or waits to be let in.
    func join(reply: @escaping (Data?) -> Void)
    /// A waiting Mac lets itself in with the recovery code as typed: a `FilesCodeAnswer` raw value.
    func enterCode(_ code: String, reply: @escaping (Int) -> Void)
    /// Seals the person's key for the recovery code the app has just checked, once: 1 sealed, 0 there was a copy, -1 failed.
    func sealCode(_ code: String, reply: @escaping (Int) -> Void)
    /// JSON `[FilesMac]`: the person's Macs in the storage.
    func devices(reply: @escaping (Data?) -> Void)
    /// Lets the person's waiting devices in now, as the extension does every half minute while it runs: the
    /// iPhone's app asks when it comes forward, so a device confirmed for the chats comes into «Файлы» without the
    /// recovery code. How many were let in, or -1 (not in the storage here, or it failed).
    func admitWaiting(reply: @escaping (Int) -> Void)
    /// Removes another Mac: JSON `{"session": …}` (its session, for Zeyt to end), or nil when it was not removed.
    func removeDevice(_ author: String, reply: @escaping (Data?) -> Void)
    /// JSON `[FilesRemoval]`: the bin.
    func bin(reply: @escaping (Data?) -> Void)
    /// Brings a removal back whole; the number of items, or -1.
    func restore(seq: UInt64, reply: @escaping (Int) -> Void)
    /// «Отключить файлы на этом Mac»: this Mac removes itself from the storage with its own signature.
    func leave(reply: @escaping (Bool) -> Void)
    /// JSON `FilesCodeReplacement` of a replacement of the recovery code that goes on, or nil when none.
    func codeReplacement(reply: @escaping (Data?) -> Void)
    /// Begins replacing the code, or goes on with this Mac's: when it can be finished (seconds Unix), or -1.
    func beginCodeReplacement(reply: @escaping (Int64) -> Void)
    /// Stops the replacement, from any Mac of the person.
    func cancelCodeReplacement(reply: @escaping (Bool) -> Void)
    /// Finishes it with the new code: 1 done, 0 its hour goes on, -1 failed.
    func finishCodeReplacement(_ code: String, reply: @escaping (Int) -> Void)

    // Shared folders.

    /// Other people's account keys (hex; an empty one revokes), from the app's KeysStore, at every start and when a
    /// person acts or a key changes there: the extension keeps them sealed, to seal a share's key for them and check what
    /// they sign.
    func pinAccountKeys(_ keys: [String: String], reply: @escaping (Bool) -> Void)
    /// JSON `FilesShares`: the person's shares and invitations, or nil.
    func shares(reply: @escaping (Data?) -> Void)
    /// JSON `FilesShareInfo` of a share, or nil.
    func shareInfo(_ share: String, reply: @escaping (Data?) -> Void)
    /// Accepts an invitation and mounts the share: its File Provider identifier, or nil.
    func acceptInvitation(_ id: String, reply: @escaping (String?) -> Void)
    func declineInvitation(_ id: String, reply: @escaping (Bool) -> Void)
    /// A new shared folder at the top of the tree: its File Provider identifier, or nil.
    func createShare(_ name: String, reply: @escaping (String?) -> Void)
    /// `source`: the chat the access comes from, or empty.
    func invite(share: String, account: String, role: String, source: String, reply: @escaping (Bool) -> Void)
    /// `invite` with why it was refused: nil when done, else the server's code (`member`, `forbidden`, `stale_key`,
    /// `not_latest`, `rate_limited`, `not_member`, `share_deleted`, …), `offline` with no answer, `failed` otherwise —
    /// for the screen to tell the person what to do (texts: drive-design). Done too when it waits for the person to use
    /// «Файлы» (no key of theirs to seal for yet): their invitation is `sealed` false in `shareInfo`, and the screen says
    /// `files.invite_not_set_up`; it reaches them by itself.
    func inviteWhy(share: String, account: String, role: String, source: String, reply: @escaping (String?) -> Void)
    func setRole(share: String, account: String, role: String, reply: @escaping (Bool) -> Void)
    func removeMember(share: String, account: String, reply: @escaping (Bool) -> Void)
    func leaveShare(_ share: String, reply: @escaping (Bool) -> Void)
    /// Makes a folder or file of the person's tree (its File Provider identifier) shared: the mount's identifier, or nil,
    /// and a FilesDocAnswer — `docMoving` while a device moves a Zeyt Docs document inside into another volume.
    func shareItem(_ item: String, reply: @escaping (String?, Int) -> Void)
    func revokeInvitation(share: String, invitation: String, reply: @escaping (Bool) -> Void)
    /// JSON `[FilesAccessRequest]` of a share (for managers), or nil.
    func accessRequests(_ share: String, reply: @escaping (Data?) -> Void)
    /// «Запросить доступ» to a share the person is not in.
    func requestAccess(share: String, role: String, reply: @escaping (Bool) -> Void)
    func dismissRequest(share: String, account: String, reply: @escaping (Bool) -> Void)

    // Links for people without Zeyt.

    /// JSON `[FilesLink]` of a share (for its members who edit or manage), or nil.
    func links(_ share: String, reply: @escaping (Data?) -> Void)
    /// «Получить ссылку», by a manager: its address, or nil. `password`: empty for none; `expiresAt`: Unix seconds, 0 for none.
    func createLink(share: String, password: String, expiresAt: Int64, reply: @escaping (String?) -> Void)
    func revokeLink(share: String, link: String, reply: @escaping (Bool) -> Void)
    /// «Перевыпустить ссылку» (a manager who could read it left): the old address stops, a new one with the same term
    /// comes back, or nil. `password`: empty for none.
    func reissueLink(share: String, link: String, password: String, reply: @escaping (String?) -> Void)
    /// JSON `[FilesUsage]`: how much each member's versions take of a share, largest first — for its owner; nil
    /// otherwise.
    func shareUsage(_ share: String, reply: @escaping (Data?) -> Void)

    // Zeyt Docs: snapshots as blobs (isomorph/crates/remote/src/doc_blob.rs). The documents' app seals the file itself and
    // leaves it in the app group's container; the extension sends it and never sees a key.

    /// Sends the snapshot sealed at `path` into `volume` (the person's volume's id or a share's) and removes the file:
    /// its blob's id, or nil.
    func putDocBlob(volume: String, path: String, reply: @escaping (String?, Int) -> Void)
    /// A whole blob of `volume` written to a new file `to` in the app group's container: true when it is all there.
    func getDocBlob(volume: String, blob: String, to: String, reply: @escaping (Bool) -> Void)
    /// The volume key's generation of now in `volume`, or -1.
    func currentGeneration(volume: String, reply: @escaping (Int64) -> Void)
    /// A new epoch of a document: the record and its signature for the server, and k_e for the documents' app — the
    /// volume's key never leaves the extension. All three nil when it fails.
    func sealDocEpoch(volume: String, docId: Data, epoch: UInt32, reply: @escaping (Data?, Data?, Data?, Int) -> Void)
    /// `sealDocEpoch` with no request when `offline`: under the newest generation of the volume's key the extension holds
    /// now (a document created without the network). Should the key have changed meanwhile, the server refuses the epoch
    /// (`stale_key`) and Docs seals it again. FilesDocAnswer.offline when no generation is held yet.
    func sealDocEpoch(volume: String, docId: Data, epoch: UInt32, offline: Bool, reply: @escaping (Data?, Data?, Data?, Int) -> Void)
    /// An epoch's k_e once its record checked (this volume, a vouched device, a generation this person has), or nil.
    func openDocEpoch(volume: String, record: Data, signature: Data, reply: @escaping (Data?, Int) -> Void)
    /// Signs records of a document with this device: JSON `[FilesDocSign]` in, JSON `[Data]` (signatures) out, or nil
    /// when any is refused (a label the app does not sign, another author or volume, too many: 64 in a call, 1200 a minute
    /// with 600 of presence apart). The device's seed never leaves the extension.
    func signDoc(volume: String, records: Data, reply: @escaping (Data?, Int) -> Void)
    /// JSON `[FilesDocMember]`: the volume's people, their pinned account keys and device records — public; and a
    /// FilesDocAnswer. One who left the share (or was removed, or it was deleted) gets `notYours` once it is out of
    /// «Файлы», `refused` while the server already says so; `offline` only without the network.
    func docMembers(volume: String, reply: @escaping (Data?, Int) -> Void)
    /// `docMembers` for one document (`docId`, 16 bytes): a removed device has `removedAt`, the document's number of its
    /// last record before the removal — its records numbered up to it are believed, none after (0: none). The same
    /// answers as `docMembers`.
    func docDevices(volume: String, docId: Data, reply: @escaping (Data?, Int) -> Void)
    /// The storage's address, a short-lived access token of the extension's session (never the refresh secret; ask
    /// again for a fresh one) and this device's author for records' headers: the account and the 16-byte device id.
    func driveAccess(reply: @escaping (String?, String?, String?, Data?) -> Void)
    /// The document a node is bound to (`zeyt.doc-id` opened here): its id, or nil with `found` true for a node with no
    /// document; `found` false for a node the volume does not have.
    func openDocId(volume: String, node: Data, reply: @escaping (Data?, Bool) -> Void)
    /// «Создать документ»: a new node of Docs (`kind` "doc" or "sheet") named `name` in the folder `parent` (the system's
    /// identifier, of the person's tree or a share). Its volume's id, its 16 bytes and its shortcut's identifier; all nil
    /// when refused.
    func createDocNode(parent: String, name: String, kind: String, reply: @escaping (String?, Data?, String?, Int) -> Void)
    /// Binds a node of Docs to its document (`docId`, 16 bytes): `zeyt.doc-id` sealed here with the node's key. A repeat
    /// is true; another document for a bound node is refused.
    func bindDocNode(volume: String, node: Data, docId: Data, reply: @escaping (Int) -> Void)
    /// Docs' «Документ в корзине»: when the node of Docs (16 bytes) leaves the bin for good — seconds Unix, as the bin of
    /// «Файлы» says it (FilesRemoval.until) — or 0 when it is not in the bin; and a FilesDocAnswer: `inRemovedFolder` with
    /// the removed folder's date when the node went with a folder. Then also the folder's name (nil when it does not open
    /// here) and its removal's seq (0 otherwise): «Вернуть папку «X»» brings the folder back whole with the
    /// bin's own `restore(seq:)` — `shareRestore(share:seq:)` in a share — after asking, never the document alone.
    func docNodeBin(volume: String, node: Data, reply: @escaping (Int64, String?, UInt64, Int) -> Void)
    /// «Вернуть»: the node of Docs comes back from the bin with its document, as the bin of «Файлы» brings it back.
    /// FilesDocAnswer: refused for one who only looks, «не ваш том», `failed` when it is not in the bin,
    /// `inRemovedFolder` (and nothing done) when it went with a folder.
    func restoreDocNode(volume: String, node: Data, reply: @escaping (Int) -> Void)
    /// «Дать доступ» from a document (`node`, 16 bytes) to `account` with `role` ("view" or "edit"). A document in a shared
    /// folder: an invitation to the whole folder — the reply names it (`folder`), for the screen to say «Дать доступ к
    /// папке «X»». Refused with FilesDocAnswer.refused and `reason`: "personal" (the document is in the person's own
    /// «Файлы»: one document alone cannot be given yet) or "role" (only «Управление» and the owner invite). Given
    /// (FilesDocAnswer.done), the reason may be "not_set_up": the person does not use «Файлы» yet, and the invitation
    /// reaches them by itself once they do (`files.invite_not_set_up`).
    func grantNode(volume: String, node: Data, account: String, role: String, reply: @escaping (String?, String?, Int) -> Void)

    /// «Размер с версиями» of a node of Docs (16 bytes): its document's bytes now and with its versions, edits
    /// and comments kept — what «Место» counts for it; both 0 for a node no document is bound to yet; and a
    /// FilesDocAnswer (`notYours`, `offline`).
    func docSize(volume: String, node: Data, reply: @escaping (Int64, Int64, Int) -> Void)
    /// Why a node of Docs' folder is not in «Файлы» (§14.9 «Верните папку «Y»»): `state` "bin" (it went to the bin: its
    /// name and removal's `seq` for `restore(seq:)` / `shareRestore`), "left" (a shared folder this person took out of
    /// «Файлы» and is still in: its name and `share` for `rejoinShare`), "removed" (not in it any more — left, removed or
    /// deleted: only a new invitation, no name) or "none"; and a FilesDocAnswer.
    func removedFolder(volume: String, node: Data, reply: @escaping (String, String?, UInt64, String?, Int) -> Void)
    /// «Добавить в мои «Файлы»» again for a shared folder this person took out and is still in: the mount's identifier, or
    /// nil with a FilesDocAnswer (`refused` when this person is not in it any more).
    func rejoinShare(_ share: String, reply: @escaping (String?, Int) -> Void)
    /// The shortcut's identifier of the document `docId` (16 bytes) in `volume`, by its binding in the volume's nodes of
    /// Docs (links to a document, «Доступно без сети»); nil with `done` when no node is bound to it here, and a
    /// FilesDocAnswer (`notYours` for a volume that is not the person's here).
    func itemOf(volume: String, docId: Data, reply: @escaping (String?, Int) -> Void)
    /// JSON `[FilesDocMoved]`: «Документы перенесены» — documents whose nodes this device moved to another volume (a folder
    /// made shared, a move between volumes), oldest first, kept until Docs moved their streams (docs-move-between-volumes
    /// .md); nil when it cannot be read.
    func docsMoved(reply: @escaping (Data?) -> Void)
    /// Docs committed the move of `docId` (16 bytes), or the server already answers «moved»: it leaves the list. A repeat
    /// is fine. Only after the commit: after an abort it stays, for the next try.
    func docMoveDone(docId: Data, reply: @escaping (Bool) -> Void)

    /// JSON `[FilesTwoVersions]`: the «Две версии» questions of the person's files and shares,
    /// newest first — a file changed on two devices, the server's content in its place and this person's other content
    /// beside it as a copy. Every device of the person asks the same question; nil when it cannot be read.
    func twoVersions(reply: @escaping (Data?) -> Void)
    /// The answer to a «Две версии» question by its copy's identifier: `keep` "original" — the file stays, the copy goes
    /// to the bin; "copy" — the copy's content becomes the file's new version (the same file, its links whole), the copy
    /// goes to the bin, and the file's earlier content stays in «Прежние версии»; "both" — the two stay as they are. The
    /// bin keeps it 30 days. A FilesDocAnswer: `refused` for one who only looks at the share or for a
    /// question already answered, `offline`, `notYours` when the copy is gone.
    func keepVersion(copy: String, keep: String, reply: @escaping (Int) -> Void)

    /// The mark on conflicted copies and on edits a share refused, in the person's language: the app's
    /// `files.copy_label` with this Mac's name («копия с MacBook Ани»). False when it cannot stand in a file's name.
    /// Kept by the bridge for the next start; the app gives it at every start and when the language changes.
    func setCopyLabel(_ label: String, reply: @escaping (Bool) -> Void)

    // A share's bin (the design notes in a shared folder). Its files' versions go by their identifiers
    // through `versions`, `restoreVersion` and `saveVersion` above.

    /// JSON `[FilesRemoval]` of a share's bin, or nil.
    func shareBin(_ share: String, reply: @escaping (Data?) -> Void)
    /// Brings a removal of a share's bin back whole; the number of items, or -1 (also for one who may only look).
    func shareRestore(share: String, seq: UInt64, reply: @escaping (Int) -> Void)
}

/// How much one member's versions take of a share: `account` nil for contents without an author.
struct FilesUsage: Codable, Equatable {
    var account: String?
    var bytes: UInt64
}

/// One record of a document to sign (`signDoc`): what is signed is `header | body`; `body` empty for a binding or a
/// manifest, signed whole.
struct FilesDocSign: Codable, Equatable {
    var label: String
    var header: Data
    var body: Data
}

/// Why a call of Zeyt Docs (`putDocBlob`, `sealDocEpoch`, `openDocEpoch`, `signDoc`, `createDocNode`, `bindDocNode`)
/// came to what it did: the last value of its reply, so Docs tells the person the right thing.
enum FilesDocAnswer {
    /// Done.
    static let done = 0
    /// Refused: one who only looks at the share, one the server no longer has in it (left, removed, the share deleted),
    /// a caller that is not Zeyt, or a record or label the extension does not sign or a document already bound to another.
    static let refused = 1
    /// No network, or the service did not answer: try again later.
    static let offline = 2
    /// Not one of this person's volumes in «Файлы» (or no such node in it).
    static let notYours = 3
    /// Anything else.
    static let failed = 4
    /// The node of Docs is inside a folder that was removed: it comes back only with the folder, from the bin of «Файлы»
    /// (`docNodeBin`, `restoreDocNode`).
    static let inRemovedFolder = 5
    /// A device is moving a Zeyt Docs document into that node right now: it is not made
    /// shared or moved to another volume until that move ends (`shareItem`, a move between volumes). Try again later.
    static let docMoving = 6
    /// This device is removed from «Файлы» (the server's `device_removed`: another device of the person removed it, or
    /// its session ended). Not a folder's «нет доступа»: Docs closes the document, offers no copy to save and erases
    /// what it keeps of it here; the extension has erased what «Файлы» kept.
    static let deviceRemoved = 7
}

/// A person the documents' app checks signatures with (`docMembers`).
struct FilesDocMember: Codable, Equatable {
    struct Device: Codable, Equatable {
        var author: String
        /// Signed by the account key: the app checks it with `accountKey`.
        var record: Data
        var removed: Bool
        /// From `docDevices`: the document's number of the removed device's last record before the removal; nil while
        /// not removed, and always from `docMembers`.
        var removedAt: UInt64? = nil
    }
    var account: String
    var accountKey: Data
    var devices: [Device]
}

/// A link for people without Zeyt: its whole address carries the secret in the fragment.
struct FilesLink: Codable, Equatable, Identifiable {
    var id: String
    var url: String
    var password: Bool
    /// Unix seconds; nil: no term.
    var expiresAt: Int64?
    var expired: Bool
    var downloads: UInt64
    var createdBy: String
    var createdAt: Int64
    /// A manager who could read its secret is no longer one: offer «Перевыпустить ссылку». `url` is empty for one with
    /// «Правка»: only managers read the links' addresses.
    var exposed: Bool?
}

struct FilesAccessRequest: Codable, Equatable, Identifiable {
    var account: String
    var role: String
    var id: String { account }
}

/// «Общие»: the person's shares and invitations.
struct FilesShares: Codable, Equatable {
    var shares: [FilesShare]
    var invitations: [FilesInvitation]
}

struct FilesShare: Codable, Equatable, Identifiable {
    var id: String
    var kind: String
    var owner: String
    var role: String
    var mounted: Bool
    var name: String?
    var isFolder: Bool { kind == "folder" }
    /// Its folder in the Finder (the mount): `s<share>/0-0`.
    var item: String { "s\(id)/0-0" }
}

struct FilesInvitation: Codable, Equatable, Identifiable {
    var id: String
    var share: String
    var role: String
    var inviter: String
    var sealed: Bool
    /// The share's name when the invitation opens it.
    var name: String?
}

struct FilesShareInfo: Codable, Equatable {
    struct Member: Codable, Equatable, Identifiable {
        var account: String
        var role: String
        var source: String?
        var id: String { account }
    }
    struct Pending: Codable, Equatable, Identifiable {
        var id: String
        var invitee: String
        var role: String
        var sealed: Bool
        /// Until when it waits for the invitee to use «Файлы» (Unix seconds): gone then, renewed by inviting them again.
        /// Shown as a date in the device's time zone (`files.pending_no_files`). Nil once sealed.
        var waitsUntil: Int64? = nil
    }
    var owner: String
    var role: String
    var members: [Member]
    var invitations: [Pending]
    var requests: UInt64
}

/// A replacement of the recovery code that goes on: begun on this Mac or another one.
struct FilesCodeReplacement: Codable, Equatable {
    var mine: Bool
    var readyAt: Int64
}

enum FilesService {
    static let name = NSFileProviderServiceName("org.zeyt.mac.files.status.v1")
}

/// The door of the extension's service, on the Mac and the iPhone (Docs): a new connection answers this one question, nothing else before. The caller shows
/// it is Zeyt's app — on the Mac the connection's code signature, on the iPhone (where the system hands the service to any
/// app the person opened a file of «Файлы» in) the secret: 32 random bytes the Zeyt apps keep in the team's shared
/// keychain group (FilesShared.gateSecret; `secret` is empty on the Mac) — and names the account it is signed in to. Only when that is the account of the extension's storage does the reply
/// carry the endpoint of the whole service, with FilesDocAnswer.done; another account gets FilesDocAnswer.notYours and
/// the extension lets the storage go, as at signing out; a caller that is not Zeyt gets FilesDocAnswer.refused.
@objc protocol FilesGateProtocol {
    func open(_ secret: Data, account: String, reply: @escaping (NSXPCListenerEndpoint?, Int) -> Void)
}

/// One content a file has had.
struct FilesVersion: Codable, Equatable, Identifiable {
    var seq: UInt64
    var at: Int64
    var size: UInt64?
    var current: Bool
    var mine: Bool
    var available: Bool
    /// The account whose device made it (signature checked): the app names them, «Вы» for its own; nil when it does not
    /// open.
    var account: String?
    var id: UInt64 { seq }
}

/// A document whose node went to another volume (`docsMoved`): Docs moves its stream to `toVolume`, bound to `node`
/// (16 bytes) there.
struct FilesDocMoved: Codable, Equatable {
    var docId: Data
    var fromVolume: String
    var toVolume: String
    var node: Data
    /// The shortcut's identifier now.
    var item: String
    /// "convert" (its folder made shared, the same node) or "move_between" (a new node there, the old one in the bin).
    var kind: String
    /// The node on the earlier place (16 bytes): `node` after "convert", the old node after "move_between" — where
    /// `removedFolder` looks for «Верните папку «Y»».
    var fromNode: Data
}

/// One side of a «Две версии» question (`twoVersions`): who made its content and when, as «Версии» say it.
struct FilesVersionSide: Codable, Equatable {
    /// The item's File Provider identifier.
    var item: String
    var name: String
    var size: UInt64?
    /// Seconds Unix of its content; 0 when it cannot be read now.
    var at: Int64
    /// The account whose device made it; nil when it does not open.
    var account: String?
    /// Made by this device.
    var mine: Bool
}

/// One «Две версии» question: the file in its place and the copy beside it, since `since` (seconds Unix).
struct FilesTwoVersions: Codable, Equatable, Identifiable {
    var original: FilesVersionSide
    var copy: FilesVersionSide
    var since: UInt64
    var id: String { copy.item }
}

/// One removal in the bin.
struct FilesRemoval: Codable, Equatable, Identifiable {
    var seq: UInt64
    var at: Int64
    var until: Int64
    var name: String?
    var folder: Bool
    var count: UInt64
    var size: UInt64
    var id: UInt64 { seq }
    /// Who removed it, as the server saw the request — its word, as roles are (a removal is not signed); nil before
    /// the server kept it.
    var account: String?
}

/// The engine's summary (isomorph/crates/bridge `DriveStatus`), as the extension sends it.
/// Whether this Mac is in the person's storage. `code`: while it waits, the recovery code can let it in.
struct FilesJoin: Codable, Equatable {
    var joined: Bool
    var waiting: Bool
    var code: Bool
    /// The state here is sealed with another key (an earlier turn-on left it, FilesExtension.stale): the app sets it
    /// aside and turns «Файлы» on again as a new device. Absent from an older extension.
    var stale: Bool? = nil
    /// This device is removed from the storage and what «Файлы» kept here is erased (FilesShared.wasRemoved): the app says
    /// so; «Файлы» come on again only as a new device. Absent from an older extension.
    var removed: Bool? = nil
}

/// A Mac of the person in the storage.
struct FilesMac: Codable, Equatable, Identifiable {
    var author: String
    var at: Int64
    var me: Bool
    var removed: Bool
    var session: String?
    var id: String { author }
}

enum FilesCodeAnswer: Int {
    case joined = 0, wrong = 1, tooMany = 2, noCopy = 3, failed = -1
}

/// The engine's marks item by item (the bridge's `marks`), File Provider identifiers.
struct FilesMarks: Codable, Equatable {
    var sending: [String] = []
    var asked: [String] = []
    var checking: [String] = []
}

struct FilesStatus: Codable, Equatable {
    var sending = false
    var asked: UInt32 = 0
    var lost: UInt32 = 0
    var checking: UInt32 = 0
    var damaged: UInt32 = 0
    var aside: UInt32 = 0
    var reachedAt: UInt64?
    var unreachableSince: UInt64?
    /// People in shares whose key changed since the app pinned it: «Требует внимания», nothing is written for them.
    var keyChanged: [String] = []
    /// Files and folders of a folder moved into or out of a share that are still on their way.
    var moving: UInt32 = 0

    init(sending: Bool = false, asked: UInt32 = 0, lost: UInt32 = 0, checking: UInt32 = 0, damaged: UInt32 = 0, aside: UInt32 = 0,
         reachedAt: UInt64? = nil, unreachableSince: UInt64? = nil, keyChanged: [String] = [],
         moving: UInt32 = 0) {
        self.sending = sending; self.asked = asked; self.lost = lost; self.checking = checking; self.damaged = damaged
        self.aside = aside; self.reachedAt = reachedAt; self.unreachableSince = unreachableSince; self.keyChanged = keyChanged
        self.moving = moving
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sending = try c.decodeIfPresent(Bool.self, forKey: .sending) ?? false
        asked = try c.decodeIfPresent(UInt32.self, forKey: .asked) ?? 0
        lost = try c.decodeIfPresent(UInt32.self, forKey: .lost) ?? 0
        checking = try c.decodeIfPresent(UInt32.self, forKey: .checking) ?? 0
        damaged = try c.decodeIfPresent(UInt32.self, forKey: .damaged) ?? 0
        aside = try c.decodeIfPresent(UInt32.self, forKey: .aside) ?? 0
        reachedAt = try c.decodeIfPresent(UInt64.self, forKey: .reachedAt)
        unreachableSince = try c.decodeIfPresent(UInt64.self, forKey: .unreachableSince)
        // An extension of before shares sends none.
        keyChanged = try c.decodeIfPresent([String].self, forKey: .keyChanged) ?? []
        moving = try c.decodeIfPresent(UInt32.self, forKey: .moving) ?? 0
    }
}
