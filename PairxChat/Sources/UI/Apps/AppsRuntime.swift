import CryptoKit
import SwiftUI
import UIKit

/// How an app looks before the service answers its opening: its name and what else a list or the last opening told.
struct AppFace {
    var name: String
    /// The hash of its icon file.
    var icon: String?
    var official = false
    var game = false
    var colors: AppColors?

    init(name: String, icon: String? = nil, official: Bool = false) { self.name = name; self.icon = icon; self.official = official }
    init(_ app: AppInfo) {
        let manifest = app.version.manifest
        self.init(name: manifest.name, icon: manifest.icon.flatMap { path in app.version.files.first { $0.path == path }?.hash }, official: app.isOfficial)
        game = app.catalog?.category == "games"
        colors = manifest.background_color
    }
    init(_ app: CatalogApp) {
        self.init(name: app.name, icon: app.icon, official: app.official == true)
        game = app.category == "games"
    }
}

/// Apps of one signed-in account: the client of the apps service (or the
/// demonstration's own apps), the file cache, and the openings — from a chat message, a link, the profile, a preview.
/// Installed by the root view for the shell and removed with it: signing out cancels everything and clears the cache.
@MainActor final class AppsRuntime: ObservableObject {
    static let shared = AppsRuntime()

    private(set) var backend: (any AppsBackend)?
    /// Signing the apps CLI in («Для разработчиков»): requests of the accounts service, or the demonstration's.
    private(set) var cli: CliLogins?
    private(set) var cache: AppFileCache?
    private(set) var preview = false
    /// Pairx's official apps (`GET /official`): their cards in chats get Pairx's check. Kept per account on the device so a chat
    /// shows the check at once, refreshed on install and when the attachments open; cards follow `officialChanged`.
    @Published private(set) var official: [OfficialApp] = []
    static let officialChanged = Notification.Name("PairxOfficialAppsChanged")
    private var officialKey: String?
    /// The apps in the person's chat list, kept on the device to draw the rows at
    /// once and refreshed from the service.
    @Published private(set) var chatApps: [ChatApp] = []
    static let chatAppsChanged = Notification.Name("PairxChatAppsChanged")
    private var chatAppsKey: String?
    /// The account's name, for profile.basic when a launch token does not carry it (the demonstration).
    private(set) var profileName = ""
    private var account: String?
    /// The signed-in account's app files; «Хранилище» shows their size and clears them.
    private(set) var cacheDirectory: URL?
    /// A link that came before the signed-in shell: opened once it has appeared.
    private var pendingLink: URL?

    // MARK: - «В приложении «…»»

    /// The app open now: told to the chat, so that whoever sees my «в сети» sees it.
    private var openApp: String?
    private static let activityKey = "pairx.apps.activity.shown"

    /// «Показывать открытое приложение» in «Конфиденциальность», on this device and on by default; off, what was shown is
    /// withdrawn at once.
    var showsActivity: Bool {
        get { UserDefaults.standard.object(forKey: Self.activityKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.activityKey); objectWillChange.send(); tellActivity() }
    }

    /// An app's container opened (`app`) or closed (nil). Previews and operators' looks are not openings.
    func appOpened(_ app: String?) { openApp = app; tellActivity() }

    private func tellActivity() { ChatRuntime.shared.session?.store.appOpened(showsActivity ? openApp : nil) }

    /// `client` reads the apps service's session token for the apps' own client; without it (the demonstration)
    /// the apps are the demonstration's and nothing reaches a server.
    func install(client: AuthClient?, account: String, name: String, preview: Bool) {
        profileName = name
        guard self.account != account || self.preview != preview else { return }
        uninstall()
        self.account = account
        self.preview = preview
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pairx-apps", isDirectory: true)
            .appendingPathComponent(SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24).description, isDirectory: true)
        cacheDirectory = directory
        cache = AppFileCache(directory: directory)
        let key = "pairx.apps.official." + directory.lastPathComponent
        officialKey = key
        if let data = UserDefaults.standard.data(forKey: key), let saved = try? JSONDecoder().decode([OfficialApp].self, from: data) { setOfficial(saved, save: false) }
        chatAppsKey = "pairx.apps.chats." + directory.lastPathComponent
        if let chatAppsKey, let data = UserDefaults.standard.data(forKey: chatAppsKey), let saved = try? JSONDecoder().decode([ChatApp].self, from: data) { setChatApps(saved, save: false) }
        defer { openPendingLink(); refreshOfficial(); refreshChatApps() }
        if preview || client == nil {
            backend = DemoAppsBackend()
            cli = CliLogins(request: nil)
            return
        }
        if let client {
            cli = CliLogins { path, body in
                if let body { return try await client.post(path, body: body) }
                return try await client.get(path)
            }
        }
        guard let client, let base = Self.base() else { return }
        backend = AppsClient(base: base.appendingPathComponent("apps"), developerBase: base.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("apps/v1"),
                             session: {
                                 let data = try await client.post("/apps/session", body: Data("{}".utf8))
                                 let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                                 guard let token = object["token"] as? String, let expires = (object["expires_at"] as? NSNumber)?.doubleValue else {
                                     throw AppsError(code: "internal", message: Strings.Apps.badResponse, status: 502)
                                 }
                                 return (token, expires)
                             })
    }

    /// Signing out: no request of this account goes on, its downloaded apps go. With `account`, only that account's
    /// (a shell of the next account may appear before the previous one is gone).
    func uninstall(account only: String? = nil) {
        if let only, only != account { return }
        backend = nil
        cli = nil
        if let cache { Task { await cache.clear() } }
        cache = nil
        account = nil
        cacheDirectory = nil
        if let officialKey { UserDefaults.standard.removeObject(forKey: officialKey) }
        officialKey = nil
        setOfficial([], save: false)
        if let chatAppsKey { UserDefaults.standard.removeObject(forKey: chatAppsKey) }
        chatAppsKey = nil
        setChatApps([], save: false)
        openApp = nil
        faces = [:]
    }

    func isOfficial(_ id: String) -> Bool { official.contains { $0.id == id } }

    /// A failed refresh keeps the list shown: a check never disappears because the network did.
    func refreshOfficial() {
        guard let backend else { return }
        let key = officialKey
        Task { [weak self] in
            guard let list = try? await backend.officialApps(), let self, self.officialKey == key else { return }
            self.setOfficial(list, save: true)
        }
    }

    // MARK: - Apps in the chat list

    func isInChats(_ id: String) -> Bool { chatApps.contains { $0.id == id } }

    /// A failed refresh keeps the rows shown.
    func refreshChatApps() {
        guard let backend else { return }
        let key = chatAppsKey
        Task { [weak self] in
            guard let me = try? await backend.me(), let self, self.chatAppsKey == key else { return }
            self.setChatApps(me.chats, save: true)
        }
    }

    /// Adds the app to the chat list or takes it out; the list as the service answers it, or the error's words.
    @discardableResult
    func setInChats(_ id: String, _ on: Bool) async -> String? {
        guard let backend else { return nil }
        let key = chatAppsKey
        do {
            let list = on ? try await backend.addToChats(app: id) : try await backend.removeFromChats(app: id)
            if chatAppsKey == key { setChatApps(list, save: true) }
            return nil
        } catch let error as AppsError {
            return error.message
        } catch {
            return Strings.Apps.offline
        }
    }

    /// The person's order: shown at once, then as the service keeps it.
    func orderChatApps(_ ids: [String]) {
        guard let backend else { return }
        let byID = Dictionary(chatApps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        setChatApps(ids.compactMap { byID[$0] } + chatApps.filter { !ids.contains($0.id) }, save: true)
        let key = chatAppsKey
        Task { [weak self] in
            guard let list = try? await backend.orderChats(ids), let self, self.chatAppsKey == key else { return }
            self.setChatApps(list, save: true)
        }
    }

    private func setChatApps(_ list: [ChatApp], save: Bool) {
        guard list != chatApps else { return }
        chatApps = list
        if save, let chatAppsKey, let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: chatAppsKey) }
        NotificationCenter.default.post(name: Self.chatAppsChanged, object: nil)
    }

    private func setOfficial(_ list: [OfficialApp], save: Bool) {
        guard list != official else { return }
        official = list
        if save, let officialKey, let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: officialKey) }
        NotificationCenter.default.post(name: Self.officialChanged, object: nil)
    }

    /// The mobile API root, as the app's AuthClient has it (`…/api/mobile/v2`).
    private static func base() -> URL? {
        let origin = Bundle.main.object(forInfoDictionaryKey: "PairxAPIURL") as? String ?? Brand.api
        #if DEBUG
        let development = URLComponents(string: origin)?.host.map { ["127.0.0.1", "localhost", "::1"].contains($0) } ?? false
        #else
        let development = false
        #endif
        return AuthConfig.apiBase(origin, development: development).flatMap(URL.init(string:))
    }

    // MARK: - Icons

    private let icons = NSCache<NSString, UIImage>()
    /// An app's icon, the file its manifest names (`icon`, PNG, WebP or JPEG): from the account's file cache by its hash, or
    /// downloaded and checked against it. Nil until it is there, and for one that is not a picture.
    func icon(_ hash: String) async -> UIImage? {
        guard AppsHash.isHash(hash) else { return nil }
        if let image = icons.object(forKey: hash as NSString) { return image }
        guard let cache else { return nil }
        var data = await cache.data(hash)
        if data == nil, let backend, let fetched = try? await backend.file(hash), AppsHash.sha256(fetched) == hash {
            try? await cache.store(fetched, hash: hash)
            data = fetched
        }
        guard let data, let image = UIImage(data: data) else { return nil }
        icons.setObject(image, forKey: hash as NSString)
        return image
    }

    // MARK: - Openings

    /// The faces of the apps opened since the sign-in: the next opening shows them at once.
    private var faces: [String: AppFace] = [:]

    /// An app the service has just opened for the account of `cache`; one of an account signed out meanwhile is not kept.
    func remember(_ app: AppInfo, for cache: AppFileCache) { if cache === self.cache { faces[app.id] = AppFace(app) } }

    private func face(_ id: String) -> AppFace? {
        if let face = faces[id] { return face }
        if let app = official.first(where: { $0.id == id }) { return AppFace(name: app.name, icon: app.icon, official: true) }
        guard let app = chatApps.first(where: { $0.id == id }), let name = app.name else { return nil }
        return AppFace(name: name, icon: app.icon, official: app.official == true)
    }

    /// The app of a chat message: the chat vouches for the reader with a context token. The message carries its
    /// start_param when an app shared itself there.
    /// A video chat's app names its chat and app, its message being in no list on
    /// screen, and carries the video chat's strip under the header.
    func openInChat(messageID: String, author: String?, dark: Bool, from presenter: UIViewController, conversation: String? = nil, appID: String? = nil,
                    strip: UIViewController? = nil) {
        guard let backend, let store = ChatRuntime.shared.session?.store else { return }
        let message = store.messages.first { $0.id == messageID }
        let start = message?.app?.start.flatMap { AppRef.isStart($0) ? $0 : nil }
        let tokens = AppChatTokens { try await store.appContext(messageID, appID: appID) }
        let known = (message?.app?.id ?? appID).flatMap { face($0) } ?? (message?.app).map { AppFace(name: $0.name) }
        let card: AppContainerController.CardSetter = { text, turn, others in try await store.setAppCard(messageID, text: text, turn: turn, others: others) }
        present(dark: dark, from: presenter, chat: message?.conversation_id ?? conversation, message: messageID, strip: strip, card: card, face: known) {
            // The service's session is got while the chat gives its token.
            Task { await backend.prepare() }
            let opened = try await tokens.use { token in try await backend.open(contextToken: token, start: start) }
            return (opened, tokens, author)
        }
    }

    /// An app by its link, from the profile, or from a bot's `web_app` button (`onBotSendData` set for `KeyboardButton.web_app`).
    func open(appID: String, start: String? = nil, dark: Bool, from presenter: UIViewController, known: CatalogApp? = nil,
              onBotSendData: (@MainActor (String) async throws -> Void)? = nil) {
        guard let backend else { return }
        present(dark: dark, from: presenter, face: face(appID) ?? known.map { AppFace($0) }, onBotSendData: onBotSendData) { (try await backend.open(app: appID, start: start), nil, nil) }
    }

    /// An operator's look at one version of any app, in the sandbox people get, with data of its own.
    func openPreview(appID: String, version: Int, dark: Bool, from presenter: UIViewController) {
        guard let backend else { return }
        present(dark: dark, from: presenter, previewing: true) { (try await backend.open(app: appID, preview: version), nil, nil) }
    }

    /// `zeyt.me/app/<id>?start=…` (or the short name of an app in the catalog) from Universal Links.
    func openLink(_ url: URL) {
        guard let id = AppLinkPath.appID(url) else { return }
        guard backend != nil, let presenter = Self.topController() else { pendingLink = url; return }
        let start = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "start" }?.value
        open(appID: id, start: start, dark: presenter.traitCollection.userInterfaceStyle == .dark, from: presenter)
    }

    /// Unsent code in the composer: runs on a throwaway demonstration backend, so nothing is saved or sent.
    func preview(html: String, title: String, dark: Bool, from presenter: UIViewController) {
        let local = DemoAppsBackend()
        present(dark: dark, from: presenter, backend: local, previewing: true) {
            let made = try await local.quick(html: html, title: title, ageRating: nil)
            _ = try await local.grant(app: made.app.id, permissions: ["storage"] + made.app.version.manifest.permissions, version: made.app.version.number)
            return (try await local.open(app: made.app.id, start: nil), nil, nil)
        }
    }

    private func openPendingLink() {
        guard let url = pendingLink else { return }
        pendingLink = nil
        // The shell is still appearing: a presentation now would be dropped.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.openLink(url) }
    }

    private func present(dark: Bool, from presenter: UIViewController, backend override: (any AppsBackend)? = nil, previewing: Bool = false, chat: String? = nil,
                         message: String? = nil, strip: UIViewController? = nil, card: AppContainerController.CardSetter? = nil,
                         face: AppFace? = nil, onBotSendData: (@MainActor (String) async throws -> Void)? = nil,
                         open: @escaping () async throws -> (AppOpened, AppChatTokens?, String?)) {
        guard let backend = override ?? backend, let cache else { return }
        // This very instance is open already (from the chat, then «Открыть» in the call): it stays as it is.
        if let message, (presenter as? AppContainerController)?.messageID == message { return }
        presenter.whenFree { [weak self] in
            // Signed out while the last app was closing: this one is of the account before.
            guard self?.cache === cache else { return }
            let container = AppContainerController(backend: backend, cache: cache, previewing: previewing, chat: chat, card: card, face: face, open: open)
            container.messageID = message
            container.onBotSendData = onBotSendData
            // During a call any app carries its strip: the call's capsule would float over the app's page.
            container.strip = strip ?? CallCenter.shared.ongoingStrip()
            container.overrideUserInterfaceStyle = dark ? .dark : .light
            // Over the screen, as the chat itself is: the views beneath do not disappear (and the shell keeps its apps).
            container.modalPresentationStyle = .overFullScreen
            container.modalPresentationCapturesStatusBarAppearance = true
            presenter.present(container, animated: true)
        }
    }

    /// The top of the app's own window. The call's screen and its capsule have windows of their own above it (CallCenter) and
    /// may stay key after the call folds away: an app opened there went hidden with the call's screen, or drew inside the capsule.
    /// A screen on its way out is not the top any more: what it presents goes with it (`whenFree` waits for it).
    static func topController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        let windows = scene?.windows.filter { $0.windowLevel == .normal && !$0.isHidden } ?? []
        var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

/// `https://zeyt.me/app/<id>` (or an earlier host, Brand.linkHosts): the public id of an app (128 random bits in base62), or the short name an app of the
/// catalog has (`zeyt.me/app/lab_queue`); the service takes either.
enum AppLinkPath {
    static func appID(_ url: URL) -> String? {
        guard url.scheme == "https", Brand.isLinkHost(url.host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "app" else { return nil }
        let id = String(parts[1])
        return AppRef.isID(id) || CatalogSubmission.isSlug(id) ? id : nil
    }
}
