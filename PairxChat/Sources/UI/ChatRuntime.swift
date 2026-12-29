import AVFoundation
import Network
import UIKit
import UserNotifications

/// What the app shell tells the chat about the signed-in account (`AppChat` builds it).
struct ChatHostConfig: Equatable {
    var account: String
    var dark: Bool
    var haptics: Bool
    var active: Bool
    var preview: Bool
    var scenario: DemoScenario
    var friends: [FriendRef]
    /// The demonstration's personal names and notes keyed by mobile account ID.
    var notes: [String: PersonNote] = [:]
    /// The sealed records of personal names the server keeps: the store opens them (ChatStore+PersonalNames.swift).
    var sealedNotes: [SealedNoteRow] = []
    /// Legacy friend requests map (always empty with one-way contacts).
    var requests: [String: String] = [:]
    /// The signed-in person's own name: initials of «Ваша история» and of one's own avatar without a photo.
    var name: String = ""

    static func parse(_ json: String) -> ChatHostConfig? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], let account = object["account"] as? String, !account.isEmpty else { return nil }
        let friends = (object["friends"] as? [[String: Any]] ?? []).compactMap { friend -> FriendRef? in
            guard let id = friend["id"] as? String, let name = friend["name"] as? String else { return nil }
            return FriendRef(id: id, name: name)
        }
        return ChatHostConfig(account: account, dark: object["dark"] as? Bool ?? false, haptics: object["haptics"] as? Bool ?? true, active: object["active"] as? Bool ?? false,
                              preview: object["preview"] as? Bool ?? false, scenario: DemoScenario(rawValue: object["scenario"] as? String ?? "data") ?? .data, friends: friends,
                              name: object["name"] as? String ?? "")
    }
    /// Changing any of these needs a new store; the rest is applied to the running one.
    var identity: String { "\(account)|\(preview)|\(preview ? scenario.rawValue : "")" }
}

/// Tickets and avatars come from the app shell, which owns the account session (`AppScreens.chatEvent` in
/// AppShell.swift). Each request gets an id, the shell answers through `ChatRuntime.respond`; an unanswered request
/// fails after `timeout` seconds.
@MainActor final class BridgeSessionProvider: SessionProvider {
    let account: String
    private let timeout: TimeInterval
    private var next = 0
    private var waiting: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    init(account: String, timeout: TimeInterval = 8) { self.account = account; self.timeout = timeout }

    private func request(kind: String, peer: String? = nil) async throws -> [String: Any] {
        next += 1
        let id = next
        var body: [String: Any] = ["id": id, "kind": kind, "account": account]
        if let peer { body["peer"] = peer }
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            ChatRuntime.shared.sendEvent?("onSessionRequest", body)
            Task { [weak self, timeout] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let pending = self.waiting.removeValue(forKey: id) else { return }
                pending.resume(throwing: ChatError.ticket(code: 0, message: Strings.Error.noAppResponse))
            }
        }
    }
    func respond(id: Int, ok: Bool, payload: [String: Any]) {
        guard let pending = waiting.removeValue(forKey: id) else { return }
        if ok { pending.resume(returning: payload) }
        else { pending.resume(throwing: ChatError.ticket(code: (payload["code"] as? NSNumber)?.intValue ?? 0, message: payload["message"] as? String ?? Strings.Error.chatUnavailable)) }
    }
    nonisolated func ticket() async throws -> ChatTicket {
        let payload = try await request(kind: "ticket")
        guard let ticket = payload["ticket"] as? String, let url = (payload["url"] as? String).flatMap(URL.init(string:)) else { throw ChatError.ticket(code: 502, message: Strings.Error.badResponse) }
        return ChatTicket(ticket: ticket, url: url)
    }
    nonisolated func avatar(account: String) async throws -> String? {
        let payload = try await request(kind: "avatar", peer: account)
        return payload["avatar"] as? String
    }
    /// A person's public details for their page (`account/profile`), asked of the shell as the avatar is.
    nonisolated func profile(account: String) async throws -> ProfileDetails {
        let payload = try await request(kind: "profile", peer: account)
        guard let text = payload["profile"] as? String else { throw ChatError.ticket(code: 502, message: Strings.Error.badResponse) }
        do { return try ProfileDetails.decode(Data(text.utf8)) } catch { throw ChatError.ticket(code: 502, message: Strings.Error.badResponse) }
    }
}

/// Avatars as data URLs, fetched once per peer through the session bridge; the view state re-renders when one arrives.
/// The last launch's photo (AvatarFiles) is shown until then.
@MainActor final class AvatarCache {
    private let provider: SessionProvider
    private var values: [String: String?] = [:]
    private var loading = Set<String>()
    /// When a fetch failed (offline, a timeout): asked again after a pause, not kept as «no photo» for the session.
    private var failed: [String: Date] = [:]
    private static let retryAfter: TimeInterval = 30
    private let files: AvatarFiles?
    /// What the device kept of each person asked about, until the server answers.
    private var kept: [String: String?] = [:]
    var onChange: (() -> Void)?
    init(provider: SessionProvider, files: AvatarFiles? = nil) { self.provider = provider; self.files = files }
    private func stored(_ account: String) -> String? {
        guard let files else { return nil }
        if let known = kept[account] { return known }
        let photo = files.photo(of: account)
        kept[account] = .some(photo)
        return photo
    }
    func url(for account: String?) -> String? {
        guard let account, !account.isEmpty else { return nil }
        if let cached = values[account] { return cached }
        let shown = stored(account)
        guard !loading.contains(account) else { return shown }
        if let at = failed[account], Date().timeIntervalSince(at) < Self.retryAfter { return shown }
        loading.insert(account)
        Task { [weak self, provider] in
            let result: Result<String?, Error>
            do { result = .success(try await provider.avatar(account: account)) } catch { result = .failure(error) }
            guard let self else { return }
            self.loading.remove(account)
            switch result {
            case .success(let value):
                self.failed[account] = nil
                self.values[account] = .some(AvatarFiles.settled(value, shown: shown))
                self.kept[account] = nil
                if value != shown { self.files?.save(value, of: account); self.onChange?(); NotificationCenter.default.post(name: .pairxAvatarsChanged, object: nil) }
            case .failure:
                self.failed[account] = Date()
            }
        }
        return shown
    }
    /// The person changed their photo (realtime/src/profiles.rs): read again, the old one shown until the new arrives.
    func refresh(_ account: String) {
        guard !account.isEmpty, values[account] != nil, !loading.contains(account) else { return }
        failed[account] = nil
        loading.insert(account)
        Task { [weak self, provider] in
            let result: String??
            do { result = .some(try await provider.avatar(account: account)) } catch { result = nil }
            guard let self else { return }
            self.loading.remove(account)
            // A failure keeps what is shown; the next change or session asks again. No photo now is an answer too.
            guard let value = result else { return }
            if self.values[account] != .some(value) {
                self.values[account] = .some(value)
                self.files?.save(value, of: account)
                self.onChange?(); NotificationCenter.default.post(name: .pairxAvatarsChanged, object: nil)
            }
        }
    }
}

/// One signed-in chat: the store with its transports and caches, plus what the UI needs around it.
@MainActor final class ChatSession {
    let config: ChatHostConfig
    let store: ChatStore
    let bridge: BridgeSessionProvider?
    let avatars: AvatarCache
    /// Stories of this account.
    private(set) var stories: StoriesKit!
    private var ticketFeed: Task<Void, Never>?
    private var hostConfig: ChatHostConfig
    private var demoDirectory: URL?
    private var demoPosters = Set<String>()
    private var playback: NSObjectProtocol?
    private var language: NSObjectProtocol?
    private var profiles: NSObjectProtocol?
    /// Fetches ahead what is likely to be opened; not in the demonstration.
    private var reserve: ReserveKeeper?

    init(config: ChatHostConfig) {
        self.config = config
        hostConfig = config
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("pairx-chat/history-v1", isDirectory: true)
        ChatDriveCell.preview = config.preview
        if config.preview {
            let server = DemoChatServer(empty: config.scenario == .empty, group: true, calls: true, bots: true, keyHold: true)
            let provider = DemoSessionProvider(scenario: config.scenario)
            bridge = nil
            avatars = AvatarCache(provider: provider)
            let dependencies = ChatStore.Dependencies(session: provider, transports: DemoTransportFactory(server: server), outbox: Outbox(storage: MemoryOutboxStorage()),
                                                      history: HistoryCache(account: config.account, storage: MemoryHistoryStorage()), media: nil, demoMedia: DemoMediaStore())
            store = ChatStore(account: config.account, demo: config.scenario, dependencies: dependencies)
        } else {
            let provider = BridgeSessionProvider(account: config.account)
            bridge = provider
            avatars = AvatarCache(provider: provider, files: AvatarFiles(account: config.account))
            // What is written into a protected chat waits in the device's encrypted archive (SealedArchive.swift).
            let storage = SealedOutboxStorage(plain: (try? FileOutboxStorage(account: config.account, documents: documents)) ?? MemoryOutboxStorage())
            let tickets = TicketCache(provider: provider)
            var dependencies = ChatStore.Dependencies(session: provider, transports: WebSocketTransportFactory(), outbox: Outbox(storage: storage),
                                                      history: HistoryCache(account: config.account, storage: FileHistoryStorage(directory: support)), media: MediaClient(tickets: tickets))
            dependencies.sealedOutbox = storage
            dependencies.address = .defaults
            dependencies.protectedChats = FileHistoryStorage(directory: support)
            store = ChatStore(account: config.account, demo: nil, dependencies: dependencies)
            store.sentMedia = MediaCache.shared
            // What was being made ready when the app was closed is made ready again.
            store.pickedMedia = PickedFiles()
            store.onProtectedChats = { ChatPushShared.setProtectedChats($0) }
        }
        PairxChatMedia.configure(account: config.account, ticket: "")
        // Transcripts of voice messages: kept beside the cached history, in memory only in the demonstration.
        TranscriptionService.shared.open(account: config.account, storage: config.preview ? MemoryHistoryStorage() : FileHistoryStorage(directory: support))
        // A model download started earlier and not finished goes on (SpeechModelCenter).
        SpeechModelCenter.shared.resume()
        stories = StoriesKit(account: config.account, client: store.client, preview: config.preview, empty: config.scenario == .empty)
        StickerImages.demo = config.preview
        StickerVideos.demo = config.preview
        store.setFriends(config.friends)
        if config.preview { store.setNotes(config.notes) } else { store.setSealedNotes(config.sealedNotes) }
        store.setActive(config.active)
        store.setForeground(UIApplication.shared.applicationState != .background)
        if config.preview {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-demo-\(UUID().uuidString)", isDirectory: true)
            if (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil {
                demoDirectory = directory
                PairxChatMedia.demoDirectory = directory
                // The demonstration clip's picture is made before any of its messages is drawn: a bubble drawn without
                // it is not drawn again when it comes.
                if let clip = Bundle.main.resourceURL?.appendingPathComponent("PairxDemo/encore.mp4") {
                    Task { await Self.makePoster(clip, to: directory.appendingPathComponent(DemoClip.id + "-poster.jpg")) }
                }
            }
        }
        // Voice and round video messages that start playing are marked «прослушано».
        playback = NotificationCenter.default.addObserver(forName: AudioPlayerManager.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                let player = AudioPlayerManager.shared
                guard let self, player.isPlaying, player.account == self.config.account, let item = player.currentItem else { return }
                self.store.markListened(String(item.messageId))
            }
        }
        language = NotificationCenter.default.addObserver(forName: AppLanguage.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.languageChanged() }
        }
        // Someone's new photo (realtime/src/profiles.rs): read again where the chats keep it.
        profiles = NotificationCenter.default.addObserver(forName: .pairxProfileChanged, object: nil, queue: .main) { [weak self] note in
            guard let account = note.userInfo?["account"] as? String else { return }
            MainActor.assumeIsolated { self?.avatars.refresh(account) }
        }
        if !config.preview { reserve = ReserveKeeper(store: store) }
        Task { await store.start() }
    }

    func apply(_ next: ChatHostConfig) {
        hostConfig = next
        store.setFriends(next.friends)
        if next.preview { store.setNotes(next.notes) } else { store.setSealedNotes(next.sealedNotes) }
        store.setActive(next.active)
        feedMediaTicket()
    }
    var current: ChatHostConfig { hostConfig }

    /// The Oplexx cells load attachments through `PairxChatMedia`; keep its ticket fresh while the chat is visible.
    func feedMediaTicket() {
        guard let media = store.media else { return }
        ticketFeed?.cancel()
        guard hostConfig.active else { return }
        ticketFeed = Task { [weak self] in
            while !Task.isCancelled {
                if let ticket = try? await media.prepare(), !Task.isCancelled, let self,
                   PairxChatMedia.account == self.config.account {
                    PairxChatMedia.ticket = ticket.ticket; self.store.notifyMediaReady()
                }
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }
    func refreshMediaTicket() { store.media?.tickets.invalidate(); feedMediaTicket() }

    /// AVPlayer and Quick Look need file URLs. Demo bytes never leave this disposable directory.
    /// A group's photo for the list, the header and the group page: the thumbnail, versioned by the photo id.
    /// The photo of a group someone is invited to, served to the holder of a working link.
    func invitePhotoURL(conversation: String, photo: String, code: String) -> String? {
        guard store.demoMedia == nil, let origin = store.media?.origin, var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/chat/photos/group/" + conversation
        components.queryItems = [URLQueryItem(name: "v", value: photo), URLQueryItem(name: "preview", value: "1"), URLQueryItem(name: "invite", value: code),
                                 URLQueryItem(name: "pairx_session", value: store.account)]
        return components.url?.absoluteString
    }
    /// A community's photo: kept as a group's, by the community's id; a channel shows its community's.
    func spacePhotoURL(_ id: String, photo: String?) -> String? {
        guard let photo else { return nil }
        var c = Conversation(id: id, peer_id: "", name: "")
        c.kind = "group"; c.photo = photo
        return groupPhotoURL(c)
    }
    func groupPhotoURL(_ c: Conversation) -> String? {
        if c.isSection, let space = c.space_id { return spacePhotoURL(space, photo: c.photo) }
        // A protected group's photo is a file of the media storage, its key in the sealed profile.
        if c.isGroup, c.isProtected {
            guard let photo = store.sealedPhoto(c.id), let origin = store.media?.origin,
                  let url = MediaURL.file(base: origin, object: photo.object, preview: photo.thumbnail != nil),
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "pairx_session", value: store.account)]
            return components.url?.absoluteString
        }
        guard c.isGroup, let photo = c.photo else { return nil }
        if let directory = demoDirectory, let demo = store.demoMedia {
            guard let bytes = demo.photos[photo] else { return nil }
            let url = directory.appendingPathComponent("group-" + photo + ".jpg")
            if !FileManager.default.fileExists(atPath: url.path) { try? bytes.write(to: url, options: .atomic) }
            return url.absoluteString
        }
        guard let origin = store.media?.origin, var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/chat/photos/group/" + c.id
        components.queryItems = [URLQueryItem(name: "v", value: photo), URLQueryItem(name: "preview", value: "1"), URLQueryItem(name: "pairx_session", value: store.account)]
        return components.url?.absoluteString
    }
    /// A demonstration video's picture in the feed: its first frame, made once (the real server's file has a thumbnail).
    func demoPoster(_ message: Message) -> String? {
        guard let directory = demoDirectory, let media = message.media, media.kind == .video, let source = demoAttachment(message).flatMap(URL.init(string:)) else { return nil }
        let poster = directory.appendingPathComponent(media.id + "-poster.jpg")
        if FileManager.default.fileExists(atPath: poster.path) { return poster.absoluteString }
        // Sent from here: the picture its message already shows, so nothing blinks when it arrives.
        if let shown = store.demoMedia?.media[media.id]?.poster, (try? shown.write(to: poster, options: .atomic)) != nil { return poster.absoluteString }
        guard demoPosters.insert(media.id).inserted else { return nil }
        Task { await Self.makePoster(source, to: poster) }
        return nil
    }
    private static func makePoster(_ video: URL, to poster: URL) async {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        guard let image = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image,
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.8) else { return }
        try? jpeg.write(to: poster, options: .atomic)
    }
    func demoAttachment(_ message: Message) -> String? {
        guard let directory = demoDirectory, let demo = store.demoMedia else { return nil }
        let bytes: Data?, name: String
        if let id = message.photo_id { bytes = demo.photos[id]; name = id + ".jpg" }
        else if let media = message.media {
            bytes = demo.media[media.id]?.bytes
            name = media.id + "-" + URL(fileURLWithPath: media.name).lastPathComponent
        } else { return nil }
        guard let bytes else { return nil }
        let url = directory.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            do { try bytes.write(to: url, options: .atomic) } catch { return nil }
        }
        return url.absoluteString
    }

    func teardown() {
        if let playback { NotificationCenter.default.removeObserver(playback) }
        if let language { NotificationCenter.default.removeObserver(language) }
        if let profiles { NotificationCenter.default.removeObserver(profiles) }
        reserve?.teardown()
        stories.teardown()
        CallCenter.shared.detach(self)
        ticketFeed?.cancel()
        store.teardown()
        TranscriptionService.shared.close(account: config.account)
        PairxChatMedia.reset(account: config.account)
        AudioPlayerManager.shared.reset()
        VideoCirclePreviews.shared.reset()
        ChatListStore.shared.clear()
        if let demoDirectory { try? FileManager.default.removeItem(at: demoDirectory) }
    }
}

/// The one chat session of the signed-in account; the app shell and the chat tab talk to it.
@MainActor final class ChatRuntime {
    static let shared = ChatRuntime()
    /// Set by the app shell: the chat's requests and events to it (session tickets, unread count, push permission).
    var sendEvent: ((String, [String: Any]) -> Void)?
    /// Friendship belongs to the app, not to the chat: a change from a profile in the chat goes through the app's own
    /// friends request, which keeps the choice of friends for attendance in step. The account guards against a stale session.
    var friendAction: ((String, FriendsChange) async throws -> Void)?
    /// Set by the app shell: a friend request told while the app is open (`friend_request`), with
    /// the account it came to.
    var friendRequested: ((String, FriendRequestFrame) -> Void)?
    /// A chat opens in another tab's stack (ChatHostController.openChat(in:)) and while it is open: the chat runs as if its
    /// tab were in front.
    var chatElsewhereChanged: ((Bool) -> Void)?
    /// Set by the app shell: told after every change of the chats (AppShell `offerAccess`).
    var chatsChanged: ((ChatStore) -> Void)?
    /// Opens a conversation over a page of another tab's stack: the stack, and what asks the store for the chat.
    var openChatIn: ((UINavigationController, @escaping () -> Void) -> Void)?
    /// The stack over the app's tabs (AppShell.RootStack): chats and community pages are pushed into it, over the tab bar.
    weak var rootNav: UINavigationController?
    /// The tab in front (AppShell): its page owns the bar of the stack over the tabs; the chats write into it only then.
    var frontTab = "chat"
    private(set) var session: ChatSession?
    private var observers: [NSObjectProtocol] = []
    private let network = NWPathMonitor()
    /// The network's interfaces as last told, to know another network from the same one told again (ServerRouteMonitor).
    private var lastPath: String?

    private init() {
        // What a development build of the chats on the shared core left behind (CoreChatLeftovers).
        Task.detached(priority: .background) { CoreChatLeftovers.remove() }
        // Wi-Fi to cellular and back: the chat reconnects at once instead of sitting out its backoff; without a network
        // its title waits for one instead of «connecting».
        network.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let signature = "\(path.status)|" + path.availableInterfaces.map(\.name).joined(separator: ",")
            Task { @MainActor in
                guard let self else { return }
                let moved = self.lastPath.map { $0 != signature } ?? false
                self.lastPath = signature
                self.session?.store.setNetwork(available: available, moved: moved)
            }
        }
        network.start(queue: .main)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.comingBack() } },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.cameBack() } },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.wentAway() } },
            center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
                AvatarThumbnails.clear()
                Task { await ImageCache.shared.clear() }
            },
        ]
    }

    /// The chat stays connected a little after the app is put away: a quick return
    /// needs no reconnect. About 20 seconds, within the time iOS gives a background task; the server already counts
    /// the app as away, so pushes and «был(а)» are as with a closed app. Messages on their way hold it as long as iOS allows.
    private static let linger: TimeInterval = 20
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// Before the account is deleted: out of every protected group chat for good (ChatStore+SealedGroups.swift).
    func leaveProtectedGroupsForGood() async {
        await session?.store.leaveProtectedGroupsForGood()
    }

    private func wentAway() {
        guard let store = session?.store else { return }
        saveSharedChats()
        // A big file's next parts are given to the system now, while the app still runs (MediaUploads).
        MediaUploads.shared.away = true
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "pairx-chat") { [weak self] in
            // The system wants the time back: close now and give it.
            MainActor.assumeIsolated { self?.closed(unsent: self?.session?.store.endBackground()) }
        }
        store.putAway(linger: backgroundTask == .invalid ? 0 : Self.linger) { [weak self] unsent in self?.closed(unsent: unsent) }
    }
    /// The chat's socket closed with the app off the screen. A message that did not go is told of first: the app does nothing
    /// more until it is opened.
    private func closed(unsent: String?) {
        let task = backgroundTask
        guard let unsent else { endBackgroundTask(); return }
        AppNotifications.shared.tellUnsent(unsent) { [weak self] in
            // The app may have come back and gone away again meanwhile: that time is another one's.
            if let self, self.backgroundTask == task { self.endBackgroundTask() }
        }
    }
    /// The system finished the uploads it was given and woke the app (MediaUploads): their messages go now, off the screen.
    func uploadsFinished() {
        guard let store = session?.store, UIApplication.shared.applicationState == .background else { return }
        let time = BackgroundTime("pairx-uploads") { [weak store] in store?.endErrands() }
        Task { @MainActor in
            if await store.finishUploads() { AppNotifications.shared.forgetUnsent() }
            time.end()
        }
    }
    /// The app is on its way to the screen: the chat reconnects under the opening animation, not after it.
    private func comingBack() {
        MediaUploads.shared.away = false
        AppNotifications.shared.forgetUnsent()
        session?.store.leaveBackground()
        endBackgroundTask()
    }
    private func cameBack() {
        comingBack()
        deliverShares()
    }

    /// The chats the Share Extension offers (Core/Share/ShareInbox.swift), left as the app is put away: then a share comes.
    private func saveSharedChats() {
        guard let session, !session.config.preview, session.store.cacheReady else { return }
        ShareInbox.saveChats(account: session.config.account, chats: session.store.sharedChats())
    }
    /// What the Share Extension left for this account goes through the chat's queue once it is read, oldest first.
    private var delivering = false
    func deliverShares() {
        guard let session, !session.config.preview, !delivering else { return }
        let store = session.store
        let entries = ShareInbox.pending(account: session.config.account)
        guard !entries.isEmpty else { return }
        delivering = true
        Task { @MainActor [weak self] in
            defer { self?.delivering = false }
            var waits = 0
            // A cold start: the queue and the cache first, then the chats as the server lists them (at most 10 s).
            let known = { entries.allSatisfy { entry in store.conversations.contains { $0.id == entry.conversation } } }
            while !store.outboxReady || !store.cacheReady || !known(), waits < 100 { waits += 1; try? await Task.sleep(nanoseconds: 100_000_000) }
            for entry in entries {
                guard self?.session?.store === store else { return }
                if await store.sendShared(entry, read: { ShareInbox.data($0, of: entry) }) { ShareInbox.remove(entry.id) }
            }
        }
    }
    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func session(for config: ChatHostConfig) -> ChatSession {
        if let session, session.config.identity == config.identity { session.apply(config); return session }
        session?.teardown()
        let created = ChatSession(config: config)
        session = created
        if network.currentPath.status != .satisfied { created.store.setNetwork(available: false) }
        created.store.onUnread = { [weak self] count in
            self?.sendEvent?("onUnread", ["account": config.account, "count": count])
            UNUserNotificationCenter.current().setBadgeCount(count) { _ in }
        }
        created.store.onPushPermissionWanted = { [weak self] in self?.sendEvent?("onPushPermissionWanted", ["account": config.account]) }
        created.store.onRead = { ids in AppNotifications.shared.removeDelivered(conversations: ids) }
        // While the app is open the server sends no push: another chat's message is told by a banner (InAppBanner.swift).
        created.store.onInAppNotice = { notice in InAppBanner.shared.show(notice) }
        created.store.client.onFriendRequest = { [weak self] frame in self?.friendRequested?(config.account, frame) }
        _ = created.store.observe { [weak self, weak store = created.store] in if let store { self?.chatsChanged?(store) } }
        // End-to-end encryption follows what the server offers; «Новый вход» goes to the keys (AppKeys.swift).
        if !config.preview {
            created.store.onFeatures = { features in AppKeys.shared.features(account: config.account, features) }
            created.store.client.onKeyLink = { id in AppKeys.shared.keyLink(account: config.account, id) }
            // An invitation to a shared folder or a request for access at once, not at the next look (`drive_shares`); the chat says it only where «Общие» listen, as the Mac does.
            if !ChatClient.extraCapabilities.contains("drive_shares") { ChatClient.extraCapabilities.append("drive_shares") }
            created.store.client.onDriveShares = { share, kind in
                Task { @MainActor in await FilesPresentation.shared(preview: false).shares.heard(share: share, kind: kind) }
            }
            // Protected chats are read with this device's keys while it is confirmed (ChatStore+Sealed.swift).
            AppKeys.shared.attach(chat: created.store, account: config.account)
        }
        InAppBanner.shared.hide(animated: false)
        AppNotifications.shared.chatStarted(account: config.account, preview: config.preview)
        if let code = pendingInvite { pendingInvite = nil; created.store.openInvite(code) }
        storyWait = nil
        waitForStories()
        CallCenter.shared.attach(created)
        NotificationCenter.default.post(name: .pairxChatSession, object: nil)
        deliverShares()
        return created
    }
    func respond(id: Int, ok: Bool, payload: [String: Any]) { session?.bridge?.respond(id: id, ok: ok, payload: payload) }
    func setPushToken(platform: String, token: String, environment: String) {
        guard let platform = PushToken.Platform(rawValue: platform), let environment = PushToken.Environment(rawValue: environment) else { return }
        // The Notification Service Extension draws what is sealed with this phone's key (Core/Push/ChatPushSeal.swift).
        session?.store.setPushToken(PushToken(platform: platform, token: token, environment: environment, key: ChatPushKey.current(create: true)?.base64EncodedString()))
    }
    /// A chat asked for by a push, a banner or a call: what covers the chats and holds no work goes (ChatHostController.uncover).
    var uncover: (() -> Void)?
    /// Whether a tap opens this chat now: one on its way in already is not opened twice (ChatHostController.takesChat).
    var takesChat: ((String) -> Bool)?
    func openConversation(_ id: String) { uncover?(); session?.store.openConversation(id: id) }
    func openConversation(_ id: String, messageID: String?) { session?.store.openConversationAndJump(conversationID: id, messageID: messageID) }
    func insertBrowserDraft(_ text: String, replyToID: String?, in conversationID: String) {
        session?.store.insertBrowserDraft(text, replyToID: replyToID, in: conversationID)
    }
    /// The conversation on screen right now, if any.
    var shownConversation: String? { session.flatMap { $0.store.active ? $0.store.selected?.id : nil } }
    /// An invite link; before there is a chat session it waits for the next one.
    private var pendingInvite: String?
    func openInvite(_ code: String) {
        if let session { session.store.openInvite(code) } else { pendingInvite = code }
    }
    /// A public community's link: its preview, shown by the chats once they have
    /// a session; until then it waits.
    private var pendingCommunity: String?
    var showCommunity: ((String) -> Void)? { didSet { if let showCommunity, let name = pendingCommunity { pendingCommunity = nil; showCommunity(name) } } }
    func openCommunity(_ name: String) {
        if let showCommunity { showCommunity(name) } else { pendingCommunity = name }
    }
    /// A sticker set's link (`zeyt.me/stickers/<set>`): the set's sheet over whatever is on screen; on a cold start it
    /// waits for the chats, as a community's link does (ChatHostController calls `resumeStickerSet`).
    private var pendingStickerSet: String?
    func openStickerSet(_ set: String) {
        guard let library = StickerSheets.library, let presenter = AppsRuntime.topController() else { pendingStickerSet = set; return }
        pendingStickerSet = nil
        let source = StickerCatalog.sets.first { $0.set == set }.map { StickerSetSource.carried($0) } ?? .made(set)
        presenter.present(StickerSheets.sheet(source, library: library, dark: presenter.traitCollection.userInterfaceStyle == .dark, send: nil), animated: true)
    }
    /// A bot's link (`zeyt.me/<bot>?start=…`, BotLink): its chat, with «Начать» sending the parameter; on a cold start it
    /// waits for the chats, as a sticker set's link does.
    private var pendingBotLink: BotLink.Target?
    func openBotLink(_ link: BotLink.Target) {
        guard let store = session?.store, store.connected else { pendingBotLink = link; return }
        pendingBotLink = nil
        Task { @MainActor in
            do { try await store.openBotLink(link) } catch { store.setError((error as? ChatError)?.message ?? Strings.Store.openChatFailed) }
        }
    }
    func resumeBotLink() {
        guard let link = pendingBotLink else { return }
        DispatchQueue.main.async { [weak self] in if self?.pendingBotLink == link { self?.openBotLink(link) } }
    }
    func resumeStickerSet() {
        guard let set = pendingStickerSet else { return }
        DispatchQueue.main.async { [weak self] in if self?.pendingStickerSet == set { self?.openStickerSet(set) } }
    }
    /// A story push opens the author's stories; on a cold start they wait until the chat
    /// session is up and the server said it has stories.
    private var pendingStory: String?
    private var storyWait: (kit: StoriesKit, id: UUID)?
    func openStories(of user: String) {
        if let kit = session?.stories, kit.available, !kit.store.selfID.isEmpty {
            pendingStory = nil
            StoryPresenter.person(user)
            return
        }
        pendingStory = user
        waitForStories()
    }
    private func waitForStories() {
        guard pendingStory != nil, let kit = session?.stories else { return }
        if let storyWait, storyWait.kit === kit { return }
        if let storyWait { storyWait.kit.stopListening(storyWait.id) }
        storyWait = (kit, kit.listen { [weak self] in self?.storiesChanged() })
    }
    private func storiesChanged() {
        guard let user = pendingStory, let wait = storyWait, wait.kit === session?.stories, wait.kit.available, !wait.kit.store.selfID.isEmpty else { return }
        wait.kit.stopListening(wait.id)
        storyWait = nil
        pendingStory = nil
        // The shell settles first after a cold start from the push.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { StoryPresenter.person(user) }
    }
    func reset(account: String) {
        guard let session, session.config.account == account else { return }
        session.teardown()
        self.session = nil
        InAppBanner.shared.hide(animated: false)
    }
    func erase(account: String) {
        if session?.config.account == account { reset(account: account) }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("pairx-chat/history-v1", isDirectory: true)
        LocalData.erase(account: account, documents: documents, history: FileHistoryStorage(directory: support))
        ChatPushShared.setProtectedChats([])
        CoreChatLeftovers.remove()
        StoriesKit.erase(account: account)
        try? FileManager.default.removeItem(at: StickerLibraryStore.file(account: account))
        StickerImages.clear()
        StickerVideos.clear()
    }
}
