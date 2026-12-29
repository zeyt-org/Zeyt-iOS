import CryptoKit
import Foundation
import ZeytCrypto

/// The engine's operations over the chat connection: bytes
/// go as base64, numbers as strings, as the protocol's JSON writes them.
public struct ChatSealedLink: SealedLink {
    private let client: any ChatClientProtocol
    public init(client: any ChatClientProtocol) { self.client = client }

    private struct Accepted: Decodable { let seq: String }
    private struct Entry: Decodable {
        let seq: String; let epoch: String; let kind: String; let message: String
        /// Set when the message was left out for its size: it is read in slices (`mls_part`).
        let size: Int?
        let reason: String?
        let account: String?
        /// When the server took it, seconds Unix.
        let created_at: String?
    }
    private struct Log: Decodable {
        let entries: [Entry]?
        let more: Bool?
    }
    private struct News: Decodable {
        struct Item: Decodable { let entry: Entry; let ring: String? }
        struct Group: Decodable { let group_id: String; let entries: [Item]?; let seq: String; let ring_read: Bool?; let ring: String? }
        let groups: [Group]?
        struct Behind: Decodable { let group_id: String; let epoch: String }
        let later: [String]?
        let behind: [Behind]?
    }
    private struct Welcomes: Decodable {
        struct Welcome: Decodable {
            let id: String; let group_id: String; let welcome: String; let ring: String?
            let size: Int?; let ratchet_tree: String?; let tree_size: Int?
        }
        let welcomes: [Welcome]?
    }
    private struct Info: Decodable { let group_info: String; let epoch: String?; let size: Int?; let ratchet_tree: String?; let tree_size: Int? }
    private struct Part: Decodable { let bytes: String; let size: Int? }
    private struct Uploaded: Decodable { let received: Int? }
    private struct Ring: Decodable { let ring: String? }
    private struct Own: Decodable { let group_id: String? }
    private struct Started: Decodable { let group_id: String; let started: Bool? }
    private struct Addresses: Decodable {
        struct Address: Decodable { let account_id: String; let address: String }
        let addresses: [Address]?
    }
    private struct Stored: Decodable { let stored: [String]? }
    private struct Copies: Decodable {
        struct Copy: Decodable { let id: String; let sealed: String }
        let copies: [Copy]?
        let more: Bool?
        let newest_version: UInt32?
    }
    private struct Groups: Decodable {
        struct Group: Decodable { let group_id: String; let purpose: String?; let conversation_id: String?; let newest: Bool? }
        let groups: [Group]?
        let more: Bool?
    }
    private struct Outcomes: Decodable { let outcomes: [String]? }
    private struct Received: Decodable { let received: [Int]? }
    private struct Records: Decodable {
        struct Part: Decodable {
            let record: String; let kind: UInt32; let name: String; let digest: String
            let size: Int; let start: Int?; let bytes: String
        }
        struct Place: Decodable { let record: String; let start: Int? }
        let parts: [Part]?
        let next: Place?
    }
    private struct Nothing: Decodable {}

    private func b64(_ data: Data) -> String { data.base64EncodedString() }
    private func bytes(_ text: String) throws -> Data {
        guard let data = Data(base64Encoded: text) else { throw ChatError.server(code: 502, message: Strings.Error.badResponse) }
        return data
    }

    /// A request that changes a group. Only the delivery service's own refusals, which come before it stores anything,
    /// end the change. A broken connection, a timeout, a failure inside the server or a limit at the gateway says
    /// nothing of it: the request, or the same one sent before, may have been taken.
    private func answered<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let error as ChatError {
            switch error.reason {
            case "stale_epoch": throw SealedFailure.stale
            case "stale_ring": throw SealedFailure.staleRing
            case "copies_missing": throw SealedFailure.copiesMissing
            case let reason? where ["refused", "bad_request", "exists", "not_found", "diverged"].contains(reason): throw SealedFailure.refused(reason)
            default: throw error
            }
        }
    }

    private func json(_ copies: [KeyCopyValue]) -> [[String: Any]] {
        copies.map { ["account_id": $0.accountId, "ring_version": Int($0.ringVersion), "sealed": b64($0.sealed)] }
    }

    public func create(group: Data, purpose: String, groupInfo: Data, ring: Data, copies: [KeyCopyValue], replaces: Data?) async throws {
        if Self.tooBig(groupInfo.count + ring.count, copies) {
            var whole = Pairx_Chat_V1_MlsCreateRequest()
            whole.groupID = group; whole.purpose = purpose; whole.groupInfo = groupInfo; whole.ring = ring; whole.copies = Self.proto(copies)
            if let replaces { whole.replaces = replaces }
            let blob = try await upload(try whole.serializedData())
            _ = try await answered { try await client.request("mls_create", ["group_id": b64(group), "blob": b64(blob)], as: Nothing.self) }
            return
        }
        var params: [String: Any] = ["group_id": b64(group), "purpose": purpose, "group_info": b64(groupInfo), "ring": b64(ring)]
        if !copies.isEmpty { params["copies"] = json(copies) }
        if let replaces { params["replaces"] = b64(replaces) }
        _ = try await answered { try await client.request("mls_create", params, as: Nothing.self) }
    }

    public func commit(group: Data, commit: Data, groupInfo: Data, welcome: Data?, ring: Data?, copies: [KeyCopyValue]) async throws -> UInt64 {
        // Too big for one frame of the gateway (a group chat's roster, its copies, its welcome): in parts, then named
        // by its digest. A repeat after a lost answer names the same upload.
        if Self.tooBig(commit.count + groupInfo.count + (welcome?.count ?? 0) + (ring?.count ?? 0), copies) {
            var whole = Pairx_Chat_V1_MlsCommitRequest()
            whole.groupID = group; whole.commit = commit; whole.groupInfo = groupInfo; whole.copies = Self.proto(copies)
            if let welcome { whole.welcome = welcome }
            if let ring { whole.ring = ring }
            let blob = try await upload(try whole.serializedData())
            let accepted = try await answered { try await client.request("mls_commit", ["group_id": b64(group), "blob": b64(blob)], as: Accepted.self) }
            return UInt64(accepted.seq) ?? 0
        }
        var params: [String: Any] = ["group_id": b64(group), "commit": b64(commit), "group_info": b64(groupInfo)]
        if let welcome { params["welcome"] = b64(welcome) }
        if let ring { params["ring"] = b64(ring) }
        if !copies.isEmpty { params["copies"] = json(copies) }
        let accepted = try await answered { try await client.request("mls_commit", params, as: Accepted.self) }
        return UInt64(accepted.seq) ?? 0
    }

    public func giveBack(group: Data, entries: [Data], groupInfo: Data, ring: Data) async throws {
        var params: [String: Any] = ["group_id": b64(group)]
        if Self.tooBig(Self.size(entries) + groupInfo.count + ring.count, []) {
            var whole = Pairx_Chat_V1_MlsReturnRequest()
            whole.groupID = group; whole.entries = entries; whole.groupInfo = groupInfo; whole.ring = ring
            params["blob"] = b64(try await upload(try whole.serializedData()))
        } else {
            params["entries"] = entries.map(b64); params["group_info"] = b64(groupInfo); params["ring"] = b64(ring)
        }
        let request = params
        _ = try await answered { try await client.request("mls_return", request, as: Nothing.self) }
    }

    /// The bytes of a list of messages, with what goes around each.
    static func size(_ entries: [Data]) -> Int { entries.reduce(0) { $0 + $1.count + 8 } }

    /// What fits into one frame of 32 KB as JSON, where bytes are base64 and a copy (≈1.5 KB on X-Wing)
    /// takes its sealed bytes in base64 and some 150 bytes of names around them.
    static func tooBig(_ bytes: Int, _ copies: [KeyCopyValue]) -> Bool {
        bytes * 4 / 3 + copies.reduce(0) { $0 + ($1.sealed.count + 2) / 3 * 4 + 150 } > 24_000
    }

    /// How many requests go before one that does not fit into a frame: the parts of its upload. The gateway counts each, and what people do not see waits for what is left of its minute (`SealedPace`).
    static func parts(_ bytes: Int, _ copies: [KeyCopyValue]) -> Int {
        guard tooBig(bytes, copies) else { return 0 }
        return (bytes + copies.reduce(100) { $0 + $1.sealed.count + $1.accountId.utf8.count + 12 } + uploadPart - 1) / uploadPart
    }

    private static func proto(_ copies: [KeyCopyValue]) -> [Pairx_Chat_V1_MlsKeyCopy] {
        copies.map { copy in
            var one = Pairx_Chat_V1_MlsKeyCopy()
            one.accountID = copy.accountId; one.ringVersion = copy.ringVersion; one.sealed = copy.sealed
            return one
        }
    }

    /// A part of an upload: 16 KiB, a string of 22 KB in a frame of at most 32 KB.
    static let uploadPart = 16 * 1024

    /// Sends a request in parts and returns its digest, which names it. A part out of place is answered with where to
    /// go on; one that did not match its digest is sent again from the start, once.
    private func upload(_ whole: Data) async throws -> Data {
        let digest = Data(SHA256.hash(data: whole))
        var start = 0, again = false
        while start < whole.count {
            let end = min(start + Self.uploadPart, whole.count)
            let params: [String: Any] = ["digest": b64(digest), "size": whole.count, "start": start, "bytes": b64(whole.subdata(in: start..<end))]
            let received = try await client.request("mls_upload", params, as: Uploaded.self).received ?? 0
            if received == 0, end == whole.count {
                guard !again else { throw SealedFailure.unavailable }
                again = true
            }
            start = received
        }
        return digest
    }

    /// What an answer left out for its size, read in slices.
    private func part(group: Data, kind: String, key: String, size: Int) async throws -> Data {
        var whole = Data()
        while whole.count < size {
            let slice = try await client.request("mls_part", ["group_id": b64(group), "kind": kind, "key": key, "start": whole.count], as: Part.self)
            let bytes = try bytes(slice.bytes)
            guard !bytes.isEmpty else { throw ChatError.server(code: 502, message: Strings.Error.badResponse) }
            whole.append(bytes)
        }
        return whole
    }

    public func send(group: Data, message: Data) async throws -> UInt64 {
        let accepted = try await answered { try await client.request("mls_send", ["group_id": b64(group), "message": b64(message)], as: Accepted.self) }
        return UInt64(accepted.seq) ?? 0
    }

    private func entry(_ entry: Entry, of group: Data) async throws -> SealedLog.Entry {
        let message = (entry.size ?? 0) > 0 ? try await part(group: group, kind: "log", key: entry.seq, size: entry.size ?? 0) : try bytes(entry.message)
        return .init(seq: UInt64(entry.seq) ?? 0, epoch: UInt64(entry.epoch) ?? 0, kind: entry.kind, message: message, at: entry.created_at.flatMap(Double.init), reason: entry.reason,
                     account: entry.account)
    }

    public func log(group: Data, after: UInt64) async throws -> SealedLog {
        let page = try await client.request("mls_log", ["group_id": b64(group), "after": String(after), "limit": 500], as: Log.self)
        var entries: [SealedLog.Entry] = []
        for one in page.entries ?? [] { entries.append(try await entry(one, of: group)) }
        return SealedLog(entries: entries, more: page.more ?? false)
    }

    public func sync(_ places: [SealedGroupPlace]) async throws -> SealedNews {
        let groups: [[String: Any]] = places.map { ["group_id": b64($0.group), "after": String($0.after), "epoch": String($0.epoch), "ring": $0.ring] }
        let news = try await client.request("mls_sync", ["groups": groups], as: News.self)
        var found: [Data: SealedNews.Group] = [:]
        for group in news.groups ?? [] {
            let id = try bytes(group.group_id)
            var entries: [SealedNews.Entry] = []
            for item in group.entries ?? [] { entries.append(.init(entry: try await entry(item.entry, of: id), ring: try item.ring.map(bytes))) }
            found[id] = SealedNews.Group(entries: entries, seq: UInt64(group.seq) ?? 0, ringRead: group.ring_read ?? false, ring: try group.ring.map(bytes))
        }
        var behind: [Data: UInt64] = [:]
        for one in news.behind ?? [] { if let epoch = UInt64(one.epoch) { behind[try bytes(one.group_id)] = epoch } }
        return SealedNews(groups: found, later: Set(try (news.later ?? []).map(bytes)), behind: behind)
    }

    public func welcomes() async throws -> [SealedWelcome] {
        let reply = try await client.request("mls_welcomes", [:], as: Welcomes.self)
        var welcomes: [SealedWelcome] = []
        for one in reply.welcomes ?? [] {
            let group = try bytes(one.group_id)
            let welcome = (one.size ?? 0) > 0 ? try await part(group: group, kind: "welcome", key: one.id, size: one.size ?? 0) : try bytes(one.welcome)
            // A personal chat's welcome carries its tree inside: the field is then empty.
            let tree: Data? = (one.tree_size ?? 0) > 0 ? try await part(group: group, kind: "welcome_tree", key: one.id, size: one.tree_size ?? 0)
                : try one.ratchet_tree.flatMap { $0.isEmpty ? nil : try bytes($0) }
            welcomes.append(SealedWelcome(id: one.id, group: group, welcome: welcome, ring: try one.ring.map(bytes), tree: tree))
        }
        return welcomes
    }

    public func taken(welcomes ids: [String]) async throws {
        _ = try await client.request("mls_welcome_taken", ["ids": ids], as: Nothing.self)
    }

    public func groupInfo(group: Data) async throws -> Data { try await groupInfoAndTree(group: group).info }

    public func groupInfoAndTree(group: Data) async throws -> (info: Data, tree: Data?) {
        let reply = try await client.request("mls_group_info", ["group_id": b64(group)], as: Info.self)
        let epoch = reply.epoch ?? "0"
        let info = (reply.size ?? 0) > 0 ? try await part(group: group, kind: "group_info", key: epoch, size: reply.size ?? 0) : try bytes(reply.group_info)
        let tree: Data? = (reply.tree_size ?? 0) > 0 ? try await part(group: group, kind: "tree", key: epoch, size: reply.tree_size ?? 0)
            : try reply.ratchet_tree.flatMap { $0.isEmpty ? nil : try bytes($0) }
        return (info, tree)
    }

    public func ring(group: Data, epoch: UInt64) async throws -> Data? {
        try await client.request("mls_ring", ["group_id": b64(group), "epoch": String(epoch)], as: Ring.self).ring.map(bytes)
    }

    public func put(ring: Data, group: Data, epoch: UInt64) async throws {
        _ = try await answered { try await client.request("mls_ring_put", ["group_id": b64(group), "epoch": String(epoch), "ring": b64(ring)], as: Nothing.self) }
    }

    public func ownGroup() async throws -> Data? {
        try await client.request("mls_own_group", [:], as: Own.self).group_id.map(bytes)
    }

    public func start(conversation: String, group: Data) async throws -> (group: Data, started: Bool) {
        try await start(conversation: conversation, group: group, profile: nil)
    }

    public func start(conversation: String, group: Data, profile: (block: Data, entry: Data)?) async throws -> (group: Data, started: Bool) {
        var more: [String: String] = [:]
        if let profile { more["profile_block"] = b64(profile.block); more["profile_entry"] = b64(profile.entry) }
        return try await start(conversation, group, more)
    }

    public func start(conversation: String, group: Data, replaces: Data?) async throws -> (group: Data, started: Bool) {
        var more: [String: String] = [:]
        if let replaces { more["replaces"] = b64(replaces) }
        return try await start(conversation, group, more)
    }

    private func start(_ conversation: String, _ group: Data, _ more: [String: String]) async throws -> (group: Data, started: Bool) {
        var params: [String: Any] = more
        params["conversation_id"] = conversation; params["group_id"] = b64(group)
        let reply = try await client.request("e2ee_start", params, as: Started.self)
        return (try bytes(reply.group_id), reply.started ?? false)
    }

    public func put(address: Data) async throws {
        _ = try await client.request("mls_copy_address_put", ["address": b64(address)], as: Nothing.self)
    }

    public func addresses(of accounts: [String]) async throws -> [String: [Data]] {
        let found = try await client.request("mls_copy_addresses", ["account_ids": accounts], as: Addresses.self).addresses ?? []
        return Dictionary(try found.map { ($0.account_id, [try bytes($0.address)]) }) { $0 + $1 }
    }

    public func put(copies: [SealedGroupCopies]) async throws -> Set<Data> {
        let groups: [[String: Any]] = copies.map { ["group_id": b64($0.group), "copies": json($0.copies)] }
        return Set(try (try await client.request("mls_copies_put", ["groups": groups], as: Stored.self).stored ?? []).map(bytes))
    }

    public func copies(group: Data, after: String) async throws -> SealedCopies {
        let page = try await client.request("mls_copies", ["group_id": b64(group), "after": after, "limit": 500], as: Copies.self)
        let copies = page.copies ?? []
        return SealedCopies(copies: try copies.map { try bytes($0.sealed) }, next: page.more == true ? copies.last?.id : nil, newest: page.newest_version ?? 0)
    }

    public func groups(after: Data?) async throws -> (groups: [SealedOwnedGroup], more: Bool) {
        var params: [String: Any] = ["limit": 500]
        if let after { params["after"] = b64(after) }
        let page = try await client.request("mls_groups", params, as: Groups.self)
        let groups = try (page.groups ?? []).map {
            SealedOwnedGroup(group: try bytes($0.group_id), purpose: $0.purpose ?? "", conversation: $0.conversation_id, newest: $0.newest ?? false)
        }
        return (groups, page.more ?? false)
    }

    public func outcomes(device: Data, of requests: [SealedUnanswered]) async throws -> [SealedAnswer] {
        let asked: [[String: Any]] = requests.map { request in
            var one: [String: Any] = ["group_id": b64(request.group), "epoch": String(request.epoch)]
            if let commit = request.commit { one["commit_digest"] = b64(commit) }
            return one
        }
        let outcomes = try await client.request("mls_outcomes", ["device_id": b64(device), "requests": asked], as: Outcomes.self).outcomes ?? []
        return outcomes.map { SealedAnswer(rawValue: $0) ?? .unknown }
    }

    public func put(records: [KeyRecordPart], for key: Data) async throws -> [Int] {
        let parts: [[String: Any]] = records.map {
            ["kind": Int($0.kind), "name": b64($0.name), "digest": b64($0.digest), "size": $0.size, "start": $0.start, "bytes": b64($0.bytes)]
        }
        return try await client.request("mls_archive_put", ["account_key": b64(key), "parts": parts], as: Received.self).received ?? []
    }

    public func records(for key: Data, from place: KeyArchivePage.Place) async throws -> KeyArchivePage {
        let page = try await client.request("mls_archive", ["account_key": b64(key), "record": String(place.record), "start": place.start], as: Records.self)
        let parts = try (page.parts ?? []).map {
            KeyRecordPart(record: Int64($0.record) ?? 0, kind: $0.kind, name: try bytes($0.name), digest: try bytes($0.digest), size: $0.size,
                          start: $0.start ?? 0, bytes: try bytes($0.bytes))
        }
        return KeyArchivePage(parts: parts, next: page.next.map { .init(record: Int64($0.record) ?? .max, start: $0.start ?? 0) })
    }
}

/// The key directory for the engine: a person's account key and key packages of the devices to add — never this
/// device's own, which the directory gives with its account's.
struct KeysSealedDirectory: SealedDirectory, @unchecked Sendable {
    let api: KeysAPI
    let device: Data

    func accountKey(_ account: String) async throws -> (version: UInt32, key: Data)? {
        try await api.accountKey(account).map { ($0.version, $0.publicKey) }
    }

    func packages(of accounts: [String]) async throws -> [String: [Data]] { try await claimed(accounts, group: false) }
    func groupPackages(of accounts: [String]) async throws -> [String: [Data]] { try await claimed(accounts, group: true) }

    private func claimed(_ accounts: [String], group: Bool) async throws -> [String: [Data]] {
        let found = try await api.claimPackages(of: accounts, group: group).filter { $0.device != device }
        return Dictionary(grouping: found, by: \.account).mapValues { $0.map(\.package) }
    }

    func notReady(_ accounts: [String]) async throws -> [String: GroupRefusal]? {
        try await api.packagesReady(of: accounts)?.compactMapValues(GroupRefusal.init(state:))
    }
}
