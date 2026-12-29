import UIKit

/// Stories of one signed-in chat: the store, the queue of publications and the file
/// cache, all bound to the account. The demonstration gets the same screens on an in-memory service with pictures
/// drawn on the device and never touches the network.
@MainActor final class StoriesKit {
    let store: StoriesStore
    let queue: StoryUploadQueue
    let cache: StoryMediaCache
    /// The story being edited, kept for «Продолжить черновик».
    let drafts: StoryDraftStore
    let preview: Bool
    /// What the stories' screens were last answered: opened again, they show it at once.
    let memory = ScreenMemory()
    private weak var client: (any ChatClientProtocol)?
    private var connected = false
    /// Changes of the store or the queue; the chat list and open viewers follow.
    var onChange: (() -> Void)?
    private var listeners: [UUID: () -> Void] = [:]

    static let origin = PairxServer.origin

    init(account: String, client: ChatClientProtocol, preview: Bool, empty: Bool) {
        self.preview = preview
        self.client = client
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let key = JSEncoding.encodeURIComponent(account)
        if preview {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-demo-stories-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let service = DemoStoriesService(empty: empty) { index, caption in StoryDemoArt.file(index: index, caption: caption, in: directory) }
            store = StoriesStore(service: service, selfID: demoSelfID)
            queue = StoryUploadQueue(directory: nil, service: service, uploader: DemoStoryUploader(service: service))
            cache = StoryMediaCache(directory: directory.appendingPathComponent("cache"), origin: nil)
            drafts = StoryDraftStore(directory: directory.appendingPathComponent("draft", isDirectory: true))
        } else {
            let service = ChatStoriesService(client: client)
            store = StoriesStore(service: service, selfID: "")
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            queue = StoryUploadQueue(directory: support.appendingPathComponent("pairx-stories/outbox-v1/\(key)", isDirectory: true),
                                     service: service, uploader: StoryHTTPUploader(origin: Self.origin))
            cache = StoryMediaCache(directory: caches.appendingPathComponent("pairx-stories/media-v1/\(key)", isDirectory: true), origin: Self.origin)
            drafts = StoryDraftStore(directory: support.appendingPathComponent("pairx-stories/drafts-v1/\(key)", isDirectory: true))
            // What earlier runs left over the limit.
            let kept = cache
            Task { await kept.trim() }
            client.onStories = { [weak service] frame in service?.onFrame?(frame) }
            // Where the server has the media storage, stories' files go there encrypted (StoryUploadQueue.publishStored).
            queue.storage = { [weak client] in
                guard let client, client.supports("encrypted_media"), EncryptedMedia.shared.available else { return nil }
                return { op, params in try JSONEncoder().encode(try await client.request(op, params, as: JSONValue.self)) }
            }
        }
        store.onChange = { [weak self] in self?.changed() }
        store.onFeed = { [weak self] in self?.warmFeed() }
        // Asked now, so that the network is known by the time the feed comes (MediaAutoload).
        _ = UnmeteredNetwork.shared
        queue.onChange = { [weak self] in self?.changed() }
        queue.onPublished = { [weak self] story in self?.store.published(story) }
        if preview { connected = true; queue.setConnected(true); store.refresh() }
    }

    private func changed() {
        onChange?()
        for listener in listeners.values { listener() }
    }

    /// Someone's sections of «Актуальное», kept for the next opening of their page.
    func highlights(_ user: String) async throws -> [StoryHighlight] {
        let found = try await store.service.highlights(user)
        memory.keep(found, "highlights:" + user)
        return found
    }
    func knownHighlights(_ user: String) -> [StoryHighlight] { memory.recall("highlights:" + user) ?? [] }

    /// Screens that live beside the chat list (viewer, archive, profile) listen too.
    func listen(_ action: @escaping () -> Void) -> UUID {
        let id = UUID(); listeners[id] = action; return id
    }
    func stopListening(_ id: UUID) { listeners[id] = nil }

    /// «Актуальное» changed from a sheet (a section made, a story added or taken out): the profile reads it again.
    func highlightsChanged() { changed() }

    /// Stories are offered when the server has them, and always in the demo.
    var available: Bool { preview || (client?.supports("stories") ?? false) }
    /// Stories are shown (the profile's cover, tile, strip and ring) when the server had them on its last connection: they
    /// do not flicker away while the chat reconnects.
    var offered: Bool { preview || (client?.offers("stories") ?? false) }

    /// Follows the chat connection: on (re)connect the feed is fetched and waiting stories go out.
    func sync(connected now: Bool, selfID: String) {
        store.setSelf(selfID)
        let up = now && available && !store.selfID.isEmpty
        guard up != connected else { return }
        connected = up
        queue.setConnected(up)
        if up { store.reconnected() }
    }

    func teardown() {
        onChange = nil
        listeners.removeAll()
        warming?.cancel()
        Task { await store.flushViews() }
        let cache = self.cache
        Task { await cache.clear() }
        StoryCovers.clear()
    }

    /// Account deletion and sign-out wipe: the queue and the files of this account.
    static func erase(account: String) {
        let key = JSEncoding.encodeURIComponent(account)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: support.appendingPathComponent("pairx-stories/outbox-v1/\(key)", isDirectory: true))
        try? FileManager.default.removeItem(at: caches.appendingPathComponent("pairx-stories/media-v1/\(key)", isDirectory: true))
        try? FileManager.default.removeItem(at: support.appendingPathComponent("pairx-stories/drafts-v1/\(key)", isDirectory: true))
    }

    /// The local file of a story's media (loaded once and kept by its key); nil while it cannot be loaded.
    func file(_ media: StoryMedia, poster: Bool = false, want: FetchWant = .shown) async -> URL? {
        let url = poster ? media.poster : media.url, key = poster ? media.posterKey : media.cacheKey, cache = self.cache
        return try? await FetchWant.$current.withValue(want) { try await cache.file(url: url, key: key) }
    }

    /// Whether a story's media are on the phone: they are shown at once, without a spinner.
    func has(_ media: StoryMedia) async -> Bool { await cache.has(url: media.url, key: media.cacheKey) }

    /// Whether anything of the next stories may be loaded ahead at all.
    var mayPrefetch: Bool { preview || MediaAutoload.shared.loads(.nextStory, size: nil) }

    private var warming: Task<Void, Never>?
    /// The first unseen story of the first three people, so that a tap on the bar opens it at once; of a video only its cover
    /// on a mobile network. Nothing is marked as seen.
    private func warmFeed() {
        warming?.cancel()
        warming = Task { [weak self] in
            guard let people = self?.store.unseen.prefix(3) else { return }
            for user in people {
                guard !Task.isCancelled, let story = await self?.store.upcoming(user) else { continue }
                guard !Task.isCancelled, let self else { return }
                self.prefetch([story], watching: false)
            }
        }
    }

    /// Loads the next stories ahead: posters and photos whole, videos too. `watching`: the viewer is open, and the next one comes
    /// in a moment. Before that the rules of the chats' media decide (MediaAutoload), and everything else goes first.
    func prefetch(_ stories: [Story], watching: Bool = true) {
        let files = stories.compactMap(\.media).prefix(3).flatMap { media -> [StoryMediaCache.Ahead] in
            // The files of the stories' former store say no size: their pictures are small.
            let picture = media.isVideo ? media.file?.thumbnail?.size : media.file?.size
            let cover = StoryMediaCache.Ahead(url: media.isVideo ? media.poster : media.url, key: media.isVideo ? media.posterKey : media.cacheKey,
                                              what: watching ? .nextStory : .photo, size: picture ?? Int64(MediaLimits.photoBytes))
            guard media.isVideo else { return [cover] }
            return [cover, StoryMediaCache.Ahead(url: media.url, key: media.cacheKey, what: watching ? .nextStory : .video, size: media.file?.size)]
        }
        let cache = self.cache
        Task { await cache.prefetch(files, want: watching ? .next : .reserve) }
    }
}

/// Pictures for demo stories: one of the demonstration's photos (assets/demo), or a gradient under the caption when the
/// build has none, drawn once into a JPEG.
enum StoryDemoArt {
    static func file(index: Int, caption: String, in directory: URL) -> URL? {
        let url = directory.appendingPathComponent("demo-\(index).jpg")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let palettes: [[UIColor]] = [
            [UIColor(red: 0.13, green: 0.42, blue: 0.94, alpha: 1), UIColor(red: 0.45, green: 0.18, blue: 0.85, alpha: 1)],
            [UIColor(red: 0.95, green: 0.42, blue: 0.27, alpha: 1), UIColor(red: 0.93, green: 0.18, blue: 0.47, alpha: 1)],
            [UIColor(red: 0.14, green: 0.55, blue: 0.42, alpha: 1), UIColor(red: 0.11, green: 0.31, blue: 0.55, alpha: 1)],
            [UIColor(red: 0.98, green: 0.74, blue: 0.18, alpha: 1), UIColor(red: 0.93, green: 0.36, blue: 0.16, alpha: 1)],
        ]
        let colors = palettes[index % palettes.count]
        let size = CGSize(width: 1080, height: 1920)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let photos: [DemoPhoto] = [.river, .lake, .desk, .city, .pizza, .valley, .concert, .desk, .lake, .city, .valley]
        let photo = photos[(index - 1 + photos.count) % photos.count].data.flatMap(UIImage.init(data:))
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let style = NSMutableParagraphStyle(); style.alignment = .center
            if let photo {
                // Aspect-fill, then a shade at the bottom for the caption.
                let scale = max(size.width / photo.size.width, size.height / photo.size.height)
                let drawn = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
                photo.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
                let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.55).cgColor] as CFArray, locations: [0, 1])!
                // The viewer shows the story's caption over this shade; the picture carries none of its own.
                context.cgContext.drawLinearGradient(shade, start: CGPoint(x: 0, y: size.height * 0.6), end: CGPoint(x: 0, y: size.height), options: [])
                return
            }
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            let text = NSAttributedString(string: caption, attributes: [.font: UIFont.systemFont(ofSize: 96, weight: .heavy), .foregroundColor: UIColor.white, .paragraphStyle: style])
            let box = text.boundingRect(with: CGSize(width: size.width - 160, height: CGFloat.greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil)
            text.draw(with: CGRect(x: 80, y: (size.height - box.height) / 2, width: size.width - 160, height: box.height), options: [.usesLineFragmentOrigin], context: nil)
        }
        guard let data = image.jpegData(compressionQuality: 0.85), (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }
}
