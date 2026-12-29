import Foundation

/// A sticker of a set people make: `id` is its name in `StickerRef`.
public struct MadeSticker: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var emoji: [String]
    public var file: String
    /// A video sticker.
    public var video: Bool

    public init(id: String, emoji: [String], file: String, video: Bool = false) { self.id = id; self.emoji = emoji; self.file = file; self.video = video }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        emoji = try c.decodeIfPresent([String].self, forKey: .emoji) ?? []
        file = try c.decode(String.self, forKey: .file)
        video = try c.decodeIfPresent(Bool.self, forKey: .video) ?? false
    }
}

/// A set as the reader sees it: `set` is its name in links; `mine` — they made it; `added` — in their panel
/// (`archived` — kept out of it).
public struct MadeStickerSet: Codable, Equatable, Sendable, Identifiable {
    public var set: String
    public var title: String
    public var mine: Bool
    public var cover: String?
    public var added: Bool
    public var archived: Bool
    public var stickers: [MadeSticker]
    /// Where an imported set came from; nil for a set made in the app.
    public var source: StickerSetOrigin?

    public var id: String { self.set }
    public init(set: String, title: String, mine: Bool, cover: String? = nil, added: Bool, archived: Bool = false, stickers: [MadeSticker], source: StickerSetOrigin? = nil) {
        self.set = set; self.title = title; self.mine = mine; self.cover = cover; self.added = added; self.archived = archived; self.stickers = stickers; self.source = source
    }
    // The binary protocol leaves defaults out: a missing flag is false, a missing list is empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        set = try c.decode(String.self, forKey: .set)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        mine = try c.decodeIfPresent(Bool.self, forKey: .mine) ?? false
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        added = try c.decodeIfPresent(Bool.self, forKey: .added) ?? false
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        stickers = try c.decodeIfPresent([MadeSticker].self, forKey: .stickers) ?? []
        source = try c.decodeIfPresent(StickerSetOrigin.self, forKey: .source)
    }

    /// Imported by its owner: others see it, but do not add or share it.
    public var imported: Bool { source != nil }

    public func ref(_ sticker: MadeSticker) -> StickerRef { StickerRef(set: set, name: sticker.id, emoji: sticker.emoji.first ?? "", file: sticker.file, video: sticker.video) }
    public var refs: [StickerRef] { stickers.map(ref) }
    /// The file of the set's icon in the panel: its cover, else its first sticker.
    public var coverFile: String? { cover ?? stickers.first?.file }
    /// The link that opens the set's sheet.
    public var link: URL { URL(string: "https://\(Brand.links)/stickers/\(set)")! }
}

/// Where an imported set came from: `kind` `telegram`, its name there and its link.
public struct StickerSetOrigin: Codable, Equatable, Sendable {
    public var kind: String
    public var name: String
    public var url: String
    public init(kind: String, name: String, url: String) { self.kind = kind; self.name = name; self.url = url }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
    }
    /// The original's page, only on Telegram's own hosts.
    public var link: URL? {
        guard let url = URL(string: url), url.scheme == "https", ["t.me", "telegram.me"].contains(url.host ?? "") else { return nil }
        return url
    }
}

/// `sticker_import_preview`: what a link holds before anything is made.
public struct StickerImportPreview: Decodable, Equatable, Sendable {
    public var source: String
    public var title: String
    public var count: Int
    public var pictures: Int
    public var videos: Int
    public var animated: Int
    /// The stickers the set will get.
    public var importable: Int
    public init(source: String, title: String, count: Int, pictures: Int, videos: Int, animated: Int, importable: Int) {
        self.source = source; self.title = title; self.count = count; self.pictures = pictures; self.videos = videos; self.animated = animated; self.importable = importable
    }
    enum CodingKeys: String, CodingKey { case source, title, count, pictures, videos, animated, importable }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        pictures = try c.decodeIfPresent(Int.self, forKey: .pictures) ?? 0
        videos = try c.decodeIfPresent(Int.self, forKey: .videos) ?? 0
        animated = try c.decodeIfPresent(Int.self, forKey: .animated) ?? 0
        importable = try c.decodeIfPresent(Int.self, forKey: .importable) ?? 0
    }
}

/// An import in the background: `running`, `done` with its set, or `failed` with the person's `message`.
public struct StickerImport: Decodable, Equatable, Sendable {
    public var id: String
    public var source: String
    public var title: String
    public var status: String
    public var total: Int
    public var done: Int
    public var skipped: Int
    public var animated: Int
    public var set: MadeStickerSet?
    public var message: String?

    public var running: Bool { status == "running" }
    public var finished: Bool { status == "done" }
    public var failed: Bool { status == "failed" }
    /// 0…1 for the progress bar.
    public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }

    public init(id: String, source: String, title: String, status: String, total: Int, done: Int = 0, skipped: Int = 0, animated: Int = 0, set: MadeStickerSet? = nil, message: String? = nil) {
        self.id = id; self.source = source; self.title = title; self.status = status; self.total = total; self.done = done
        self.skipped = skipped; self.animated = animated; self.set = set; self.message = message
    }
    enum CodingKeys: String, CodingKey { case id = "import_id", source, title, status, total, done, skipped, animated, set, message }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "running"
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        done = try c.decodeIfPresent(Int.self, forKey: .done) ?? 0
        skipped = try c.decodeIfPresent(Int.self, forKey: .skipped) ?? 0
        animated = try c.decodeIfPresent(Int.self, forKey: .animated) ?? 0
        set = try c.decodeIfPresent(MadeStickerSet.self, forKey: .set)
        message = try c.decodeIfPresent(String.self, forKey: .message)
    }
}

public struct StickerFavorite: Codable, Equatable, Sendable {
    public var set: String
    public var id: String
    public var emoji: [String]
    public var file: String
    public var video: Bool
    public var ref: StickerRef { StickerRef(set: set, name: id, emoji: emoji.first ?? "", file: file, video: video) }
    public init(set: String, id: String, emoji: [String], file: String, video: Bool = false) { self.set = set; self.id = id; self.emoji = emoji; self.file = file; self.video = video }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        set = try c.decode(String.self, forKey: .set)
        id = try c.decode(String.self, forKey: .id)
        emoji = try c.decodeIfPresent([String].self, forKey: .emoji) ?? []
        file = try c.decode(String.self, forKey: .file)
        video = try c.decodeIfPresent(Bool.self, forKey: .video) ?? false
    }
}

/// A person's library, the same on every device: the sets of the panel in their order, the archived ones, the
/// favourites (at most five).
public struct StickerLibrary: Codable, Equatable, Sendable {
    public var sets: [MadeStickerSet]
    public var archived: [MadeStickerSet]
    public var favorites: [StickerFavorite]
    public static let empty = StickerLibrary(sets: [], archived: [], favorites: [])
    public init(sets: [MadeStickerSet], archived: [MadeStickerSet], favorites: [StickerFavorite]) { self.sets = sets; self.archived = archived; self.favorites = favorites }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sets = try c.decodeIfPresent([MadeStickerSet].self, forKey: .sets) ?? []
        archived = try c.decodeIfPresent([MadeStickerSet].self, forKey: .archived) ?? []
        favorites = try c.decodeIfPresent([StickerFavorite].self, forKey: .favorites) ?? []
    }
}

/// A one-off link for one PNG, or for a video sticker's packed MP4 (`kind` `video`): `PUT` to
/// the origin + `path`.
public struct StickerUploadTicket: Decodable, Equatable, Sendable {
    public var token: String
    public var path: String
    public var max_bytes: Int
    public var side: Int
    public var kind: String?
    public var seconds: Int?
    public var fps: Int?
    public init(token: String, path: String, max_bytes: Int, side: Int, kind: String? = nil, seconds: Int? = nil, fps: Int? = nil) {
        self.token = token; self.path = path; self.max_bytes = max_bytes; self.side = side; self.kind = kind; self.seconds = seconds; self.fps = fps
    }
    public var isVideo: Bool { kind == "video" }
}

/// Puts a sticker's PNG (or packed MP4) where `sticker_upload_begin` said and answers with the file's id.
public protocol StickerUploading: Sendable {
    func put(_ body: Data, ticket: StickerUploadTicket) async throws -> String
}

/// `PUT {origin}{path}` with the PNG or the MP4. An ephemeral session
/// without cookies; a video waits while the server makes the sticker.
public struct StickerHTTPUploader: StickerUploading {
    let origin: URL
    public init(origin: URL) { self.origin = origin }

    public func put(_ body: Data, ticket: StickerUploadTicket) async throws -> String {
        guard ticket.path.hasPrefix("/stickers/upload/"), let url = URL(string: ticket.path, relativeTo: origin) else { throw ChatError.transport(Strings.Story.badLink) }
        guard body.count <= ticket.max_bytes else { throw ChatError.server(code: 413, message: ticket.isVideo ? Strings.Sticker.videoTooBig : Strings.Sticker.imageTooBig) }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue(ticket.isVideo ? "video/mp4" : "image/png", forHTTPHeaderField: "Content-Type")
        AppLanguage.tell(&request)
        request.timeoutInterval = ticket.isVideo ? 150 : 60
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        let (data, response) = try await ServerRoute.shared.send(request) { try await session.upload(for: $0, from: body) }
        struct Answer: Decodable { let file: String?; let message: String? }
        let answer = try? JSONDecoder().decode(Answer.self, from: data)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let file = answer?.file else {
            throw ChatError.server(code: status, message: answer?.message ?? Strings.Sticker.loadFailed)
        }
        return file
    }
}

/// The sticker sets of one signed-in chat: the library kept on the device for the
/// panel to open at once and refreshed from the server; the `sticker_*` operations over the chat socket. Answers that
/// come after the store is torn down are dropped.
@MainActor public final class StickerLibraryStore: ObservableObject {
    @Published public private(set) var library: StickerLibrary
    /// Grows with every set the store learns of, for an open sheet to show the set as it is now.
    @Published public private(set) var revision = 0
    /// Sets opened by name (from a sticker or a link), for the sheet to show at once next time.
    private var seen: [String: MadeStickerSet] = [:]
    private let client: ChatClientProtocol
    private let file: URL?
    private let demo: Bool
    private var loading: Task<Void, Never>?
    private var closed = false
    /// Sets of «Недавние» outside the library already asked about this session (pruneRecents).
    private var recentSetsChecked: Set<String> = []
    /// Every change, for the UIKit panel.
    public var onChange: (() -> Void)?

    /// `file` nil keeps the library in memory only (the demonstration, tests).
    public init(client: ChatClientProtocol, file: URL?, demo: Bool) {
        self.client = client
        self.file = file
        self.demo = demo
        library = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(StickerLibrary.self, from: $0) } ?? .empty
    }

    public var available: Bool { demo || client.supports("sticker_sets") }

    /// The library's file of an account, for sign-out to remove.
    nonisolated public static func file(account: String) -> URL {
        let support = Brand.support
        let key = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "account"
        return support.appendingPathComponent("pairx-stickers/library-v1/\(key).json")
    }

    public func close() { closed = true; loading?.cancel(); onChange = nil }

    /// Fetches the library; one request at a time. A failure keeps what is shown.
    public func refresh() {
        guard available, loading == nil, !closed else { return }
        loading = Task { [weak self] in
            guard let self else { return }
            if let fresh = try? await self.client.request("sticker_library", [:], as: StickerLibrary.self) {
                self.apply(fresh)
                await self.pruneRecents()
            }
            self.loading = nil
        }
    }

    /// «Недавние» without what the authors have deleted: a sticker of a set in the library that the set no longer has;
    /// for a set outside the library the server is asked once a session — gone altogether (404), all its stickers leave,
    /// otherwise the ones it no longer has. A failure to ask keeps them.
    func pruneRecents(_ defaults: UserDefaults = .standard) async {
        guard !demo else { return }
        let recents = StickerRecents.list(defaults).filter { StickerCatalog.isMade($0) }
        guard !recents.isEmpty else { return }
        var sets: [String: MadeStickerSet] = [:]
        for set in library.sets + library.archived { sets[set.set] = set }
        for name in Set(recents.map(\.set)) where sets[name] == nil && !recentSetsChecked.contains(name) && recentSetsChecked.count < 40 {
            recentSetsChecked.insert(name)
            do {
                sets[name] = try await set(named: name)
            } catch let error as ChatError where error.code == 404 {
                recents.filter { $0.set == name }.forEach { StickerRecents.remove($0, defaults) }
            } catch {}
        }
        for sticker in recents {
            guard let set = sets[sticker.set], !set.stickers.contains(where: { $0.id == sticker.name }) else { continue }
            StickerRecents.remove(sticker, defaults)
        }
        if StickerRecents.list(defaults).filter({ StickerCatalog.isMade($0) }).count != recents.count, !closed { onChange?() }
    }

    /// A sticker the server says is gone (its author deleted it or its set): out of «Недавние» and favourites at once,
    /// and the library asked again, so the panel stops offering it.
    public func forget(_ sticker: StickerRef) {
        StickerRecents.remove(sticker)
        var next = library
        next.favorites.removeAll { $0.set == sticker.set && $0.id == sticker.name }
        apply(next)
        refreshNow()
    }

    private func apply(_ fresh: StickerLibrary) {
        guard !closed else { return }
        if fresh != library {
            library = fresh
            if let file {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? JSONEncoder().encode(fresh).write(to: file, options: .atomic)
            }
        }
        for set in fresh.sets + fresh.archived { seen[set.set] = set }
        onChange?()
    }

    private func remember(_ set: MadeStickerSet) {
        guard !closed else { return }
        seen[set.set] = set
        revision += 1
        onChange?()
    }

    // MARK: Reading

    /// A set the device knows already, from the library or opened before.
    public func known(_ name: String) -> MadeStickerSet? {
        seen[name] ?? library.sets.first { $0.set == name } ?? library.archived.first { $0.set == name }
    }

    public func isFavorite(_ sticker: StickerRef) -> Bool { library.favorites.contains { $0.set == sticker.set && $0.id == sticker.name } }

    /// The stickers of the panel's sets with all their emoji, for suggestions.
    public var suggestible: [(StickerRef, [String])] {
        library.sets.flatMap { set in set.stickers.map { (set.ref($0), $0.emoji) } }
    }

    /// A set by its name, as the server has it now.
    public func set(named name: String) async throws -> MadeStickerSet {
        let set = try await client.request("sticker_set", ["set": name], as: MadeStickerSet.self)
        remember(set)
        return set
    }

    public func mine() async throws -> [MadeStickerSet] {
        struct Answer: Decodable { let sets: [MadeStickerSet]? }
        let sets = try await client.request("sticker_sets_mine", [:], as: Answer.self).sets ?? []
        sets.forEach(remember)
        return sets
    }

    // MARK: The library

    /// Adds a set to the panel (or brings it back from the archive), first.
    @discardableResult public func add(_ name: String) async throws -> MadeStickerSet {
        let set = try await client.request("sticker_library_add", ["set": name], as: MadeStickerSet.self)
        var next = library
        next.archived.removeAll { $0.set == name }
        next.sets.removeAll { $0.set == name }
        next.sets.insert(set, at: 0)
        apply(next)
        refresh()
        return set
    }

    public func remove(_ name: String) async throws {
        _ = try await client.request("sticker_library_remove", ["set": name], as: EmptyPayload.self)
        var next = library
        next.sets.removeAll { $0.set == name }
        next.archived.removeAll { $0.set == name }
        next.favorites.removeAll { $0.set == name }
        if var set = seen[name] { set.added = false; set.archived = false; seen[name] = set }
        apply(next)
    }

    public func archive(_ name: String, _ on: Bool) async throws {
        _ = try await client.request("sticker_library_archive", ["set": name, "archived": on], as: MadeStickerSet.self)
        refreshNow()
    }

    /// The panel's order: the named sets first. Shown at once; the server's answer settles it.
    public func order(_ names: [String]) async throws {
        var next = library
        next.sets.sort { (names.firstIndex(of: $0.set) ?? .max) < (names.firstIndex(of: $1.set) ?? .max) }
        apply(next)
        apply(try await client.request("sticker_library_order", ["sets": names], as: StickerLibrary.self))
    }

    /// At most five favourites: a sixth pushes out the oldest.
    public func favorite(_ sticker: StickerRef, _ on: Bool) async throws {
        apply(try await client.request("sticker_favorite", ["sticker": sticker.name, "on": on], as: StickerLibrary.self))
    }

    public func report(_ name: String, reason: String) async throws {
        _ = try await client.request("sticker_report", ["set": name, "reason": reason], as: EmptyPayload.self)
    }

    private func refreshNow() {
        loading?.cancel(); loading = nil
        refresh()
    }

    // MARK: The person's own sets

    /// A sticker's picture on the server: a one-off link, then the PNG. The answer is the file's id.
    public func upload(_ body: Data, video: Bool = false, with uploader: StickerUploading) async throws -> String {
        let ticket = try await client.request("sticker_upload_begin", video ? ["kind": "video"] : [:], as: StickerUploadTicket.self)
        // A server before video stickers hands out a PNG link: the video would be refused, so it is not sent.
        if video && !ticket.isVideo { throw ChatError.server(code: 400, message: Strings.Sticker.videoUnavailable) }
        return try await uploader.put(body, ticket: ticket)
    }

    /// A new set with its first sticker; it is added to the panel at once. Without a link name the server gives one.
    public func create(title: String, shortName: String?, file: String, emoji: [String]) async throws -> MadeStickerSet {
        var params: [String: Any] = ["title": title, "stickers": [["file": file, "emoji": emoji]]]
        if let shortName, !shortName.isEmpty { params["short_name"] = shortName }
        let set = try await client.request("sticker_set_create", params, as: MadeStickerSet.self)
        remember(set)
        refreshNow()
        return set
    }

    /// A sticker at the end of one of the person's sets.
    public func addSticker(to name: String, file: String, emoji: [String]) async throws -> MadeStickerSet {
        let set = try await client.request("sticker_add", ["set": name, "file": file, "emoji": emoji], as: MadeStickerSet.self)
        remember(set)
        if set.added { refreshNow() }
        return set
    }

    public func edit(_ name: String, title: String? = nil, cover: String? = nil) async throws -> MadeStickerSet {
        var params: [String: Any] = ["set": name]
        if let title { params["title"] = title }
        if let cover { params["cover"] = cover }
        let set = try await client.request("sticker_set_edit", params, as: MadeStickerSet.self)
        remember(set)
        if set.added { refreshNow() }
        return set
    }

    public func delete(_ name: String) async throws {
        _ = try await client.request("sticker_set_delete", ["set": name], as: EmptyPayload.self)
        seen[name] = nil
        var next = library
        next.sets.removeAll { $0.set == name }
        next.archived.removeAll { $0.set == name }
        next.favorites.removeAll { $0.set == name }
        apply(next)
    }

    /// A sticker's emoji or place in its set.
    public func editSticker(_ sticker: String, emoji: [String]? = nil, position: Int? = nil) async throws -> MadeStickerSet {
        var params: [String: Any] = ["sticker": sticker]
        if let emoji { params["emoji"] = emoji }
        if let position { params["position"] = position }
        let set = try await client.request("sticker_edit", params, as: MadeStickerSet.self)
        remember(set)
        if set.added { refreshNow() }
        return set
    }

    public func deleteSticker(_ sticker: String) async throws -> MadeStickerSet {
        let set = try await client.request("sticker_delete", ["sticker": sticker], as: MadeStickerSet.self)
        remember(set)
        if set.added { refreshNow() }
        return set
    }

    // MARK: Imports

    /// What a pasted link holds.
    public func importPreview(_ link: String) async throws -> StickerImportPreview {
        try await client.request("sticker_import_preview", ["link": link], as: StickerImportPreview.self)
    }

    /// Starts an import in the background; its state as it is now.
    public func importStart(_ link: String) async throws -> StickerImport {
        try await client.request("sticker_import_start", ["link": link], as: StickerImport.self)
    }

    /// An import's state; without an id, the person's latest (nil: they never imported). A finished one puts its set in
    /// the panel.
    public func importStatus(_ id: String? = nil) async throws -> StickerImport? {
        /// No `import_id` at all: nothing was ever imported.
        struct Answer: Decodable {
            let state: StickerImport?
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: StickerImport.CodingKeys.self)
                state = c.contains(.id) ? try StickerImport(from: decoder) : nil
            }
        }
        let params: [String: Any] = id.map { ["import_id": $0] } ?? [:]
        guard let state = try await client.request("sticker_import_status", params, as: Answer.self).state else { return nil }
        if state.finished, let set = state.set, known(set.set) == nil {
            remember(set)
            refreshNow()
        }
        return state
    }
}
