import Foundation

// What the screens of shared folders on the phones show (the iPhone's plan in the
// drive notes, «Общие папки на iPhone»). Names differ from the Mac's, which
// compiles this package too.

/// A share the person is in: a folder or a file shared alone.
struct FilesShareRow: Identifiable, Equatable, Sendable {
    let id: String
    let name: String?
    let isFolder: Bool
    let owner: String
    /// `owner`, `manage`, `edit` or `view`.
    let role: String
    /// Accepted and in the tree (`s<id>/0-0`).
    let mounted: Bool
    var item: String { "s\(id)/0-0" }
}

/// An invitation to answer.
struct FilesInviteRow: Identifiable, Equatable, Sendable {
    let id: String
    let share: String
    let name: String?
    let inviter: String
    let role: String
    /// The share's key is sealed for me: it can be accepted now. Otherwise it waits for the inviter to open Zeyt.
    let sealed: Bool
}

/// A share's people, what the people's sheet shows.
struct FilesShareDetail: Equatable, Sendable {
    struct Member: Identifiable, Equatable, Sendable {
        let account: String
        var role: String
        /// The chat the access came from, when it did.
        let source: String?
        var id: String { account }
    }
    struct Pending: Identifiable, Equatable, Sendable {
        let id: String
        let invitee: String
        var role: String
        /// The share's key is sealed for them; otherwise «Пригласим, когда включит «Файлы»».
        let sealed: Bool
    }
    let owner: String
    /// My role.
    let role: String
    var members: [Member]
    var pending: [Pending]
}

/// «Вера просит доступ · Просмотр» (for managers).
struct FilesAccessAsk: Identifiable, Equatable, Sendable {
    let account: String
    let role: String
    var id: String { account }
}

/// Someone who got the access from a group chat and is no longer in it.
struct FilesShareDeparture: Identifiable, Equatable, Sendable {
    let share: String
    let account: String
    let chat: String
    let chatName: String
    var id: String { share + "|" + account }
}

/// What the people's sheet is for: a share, or a personal file or folder that becomes one with the first invitation.
struct FilesShareTarget: Identifiable, Equatable, Sendable {
    var share: String?
    /// The entry's id (its path in «Файлы») when it is not a share yet.
    var entry: String?
    var name: String
    var isFolder: Bool
    var id: String { share ?? entry ?? name }
}

/// A person to invite, from the chats' contacts and friends.
struct FilesSharePerson: Identifiable, Equatable, Sendable {
    let account: String
    let name: String
    let username: String?
    var id: String { account }
}

/// A link for people without Zeyt (Proton Drive's public links): its whole address carries the secret
/// in the fragment, and only managers read it. The extension's JSON (`FilesLink` of Files/Shared) decodes into it.
struct FilesPublicLink: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var url: String
    var password: Bool
    /// Unix seconds; nil: no term.
    var expiresAt: Int64?
    var expired: Bool
    var downloads: UInt64
    var createdBy: String
    var createdAt: Int64
    /// A manager who could read its secret is no longer one: «Перевыпустить ссылку».
    var exposed: Bool?
    var isExposed: Bool { exposed == true && !expired }
}

/// How much one member's versions take of a share, the bin and earlier versions included: `account`
/// nil for contents without an author.
struct FilesUsageRow: Equatable, Sendable {
    var account: String?
    var bytes: Int64
}

/// `docMoving`: another device is moving a Zeyt document into it right now; nothing changed, try again soon
/// (Strings.Files.docMoving, FilesDocAnswer 6).
/// `refused`: the server's code for why an invitation was not made (FilesServiceProtocol.inviteWhy) — `member` (has the
/// access already: not an error), `forbidden`, `bad_invitee`, `rate_limited`, `not_member`, `share_deleted`, `offline`.
enum FilesShareOutcome: Equatable, Sendable { case done, keyChanged, failed, docMoving, refused(String)
    /// No answer in time (FilesLate): the invitation may be made; the people are read again.
    case unanswered
}

/// A person's account key as the protected chats pinned it.
enum FilesShareKey: Equatable, Sendable { case pinned(String), changed, unknown }

/// What the share store asks: the extension's service and the chats (UI/Files/FilesShareSystem.swift), or the
/// demonstration's (FilesShareDemo).
@MainActor protocol FilesShareBackend: AnyObject {
    var me: String? { get }
    func shares() async -> (rows: [FilesShareRow], invites: [FilesInviteRow])?
    func detail(_ share: String) async -> FilesShareDetail?
    func asks(_ share: String) async -> [FilesAccessAsk]?
    func accept(_ invite: String) async -> Bool
    func decline(_ invite: String) async -> Bool
    /// A personal entry becomes a share: the share's id; `docMoving` while a Zeyt document is being
    /// moved into it by another device (FilesDocAnswer 6), for a moment.
    func makeShared(_ entry: String) async -> (share: String?, docMoving: Bool)
    /// nil when the invitation is made, else why not (FilesServiceProtocol.inviteWhy): the server's code, `offline`,
    /// `failed`.
    func inviteWhy(share: String, account: String, role: String, source: String) async -> String?
    func setRole(share: String, account: String, role: String) async -> Bool
    func remove(share: String, account: String) async -> Bool
    func leave(_ share: String) async -> Bool
    func revoke(share: String, invitation: String) async -> Bool
    func dismiss(share: String, account: String) async -> Bool
    /// The people's keys as the protected chats pinned them; the pinned ones go to the extension.
    func pin(_ accounts: [String]) async -> [String: FilesShareKey]
    func name(_ account: String) async -> String?
    func people(_ query: String) async -> [FilesSharePerson]
    /// The share an entry of «Файлы» is in, nil for a personal one — or for one the system could not place.
    func share(ofEntry entry: String) async -> String?
    /// Whose an entry is, when known: the person's own, or in a share; nil when the system could not say (offline, not
    /// synced yet). «Доступ только у вас» is said for `.own` alone, never for not knowing.
    func place(ofEntry entry: String) async -> FilesEntryPlace?
    /// Where a mounted share is in «Файлы»: its entry's id.
    func entry(ofShare share: String) async -> String?
    /// A group chat's members and its name, for «… вышел из чата»; nil when it is no group or did not answer.
    func group(_ chat: String) async -> (name: String, members: Set<String>)?
    /// «Запросить доступ» from a card in a chat: a request with «Просмотр» to the share's managers.
    func requestAccess(_ share: String) async -> Bool
    /// The system's identifier of an entry of «Файлы» (`s<share>/<node>` inside a share), and back.
    func item(ofEntry entry: String) async -> String?
    func entry(ofItem item: String) async -> String?
    /// Links for people without Zeyt, the extension's `links`/`createLink`/`revokeLink`/`reissueLink`.
    /// `password` empty for none; `expiresAt` Unix seconds, 0 for none. An address, or nil.
    func links(_ share: String) async -> [FilesPublicLink]?
    func createLink(share: String, password: String, expiresAt: Int64) async -> String?
    func revokeLink(share: String, link: String) async -> Bool
    func reissueLink(share: String, link: String, password: String) async -> String?
    /// A shared folder's bin (`shareBin`), and a removal brought back whole (`shareRestore`): false also for «Просмотр».
    func bin(_ share: String) async -> [FilesRemovalRow]?
    func bringBack(share: String, seq: UInt64) async -> Bool
    /// «Место» (`shareUsage`): how much each member's versions take of the owner's storage, largest first; nil when
    /// it did not answer or I am not the owner.
    func usage(_ share: String) async -> [FilesUsageRow]?
}

/// Where an entry of «Файлы» lives: the person's own volume, or a share (its id).
enum FilesEntryPlace: Equatable, Sendable {
    case own
    case share(String)
}
