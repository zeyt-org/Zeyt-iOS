import UIKit
import QuickLook
import AVKit
import SwiftUI

/// Another person's profile, built by the Swift chat or supplied by the friends-list bridge.
struct PairxProfileSnapshot: Decodable, Equatable {
    struct Chat: Decodable, Equatable {
        let conversation: String
        let connected: Bool
        let blocked: Bool
        let muted: Bool
        let pinned: Bool
        let preferences: Bool
        let reports: Bool
        let busy: Bool
        let mediaSupported: Bool
        let category: String
        let media: [PairxMessage]
        let hasMore: Bool
        let mediaBusy: Bool
        let mediaError: String
        var selfID: String? = nil
        /// A call can be placed from the profile.
        var calls: Bool? = nil
        /// «Ссылки» beside «Медиа · Файлы · Голосовые», where the server lists them.
        var links: Bool? = nil
        /// «Приложения» beside them: the apps sent into the chat.
        var apps: Bool? = nil
        /// The chat's auto-delete timer in seconds, and whether the server keeps one.
        var autoDelete: Int? = nil
        var autoDeleteSupported: Bool? = nil
    }
    let account: String
    let peer: String
    let dark: Bool
    let name: String
    let avatar_url: String?
    var status: String
    let online: Bool
    let bio: String
    let group: String
    let friend: String
    var friendActions: Bool
    let canMessage: Bool
    let busy: Bool
    let notice: String
    let chat: Chat?
    let mediaTicket: String
    /// Saved Messages: the bookmark and the shared media, with nothing to write, mute or block.
    var saved: Bool? = nil
    /// The person's chat id (`users.id` of the chat server, a dialog's `peer_id`): their stories, highlights and the
    /// colour of their chat row and messages are keyed by it, not by `peer`, their Pairx account. nil when unknown.
    var user: String? = nil
    /// Their username without «@», shown on the cover and copied by a tap.
    var username: String? = nil
    /// Their own Zeyt display name when visible (never a private personal name); shown under personal name in header.
    var publicName: String? = nil
    /// Viewer-private personal name and note (visible only to the current account across all devices).
    var customName: String? = nil
    var note: String? = nil
    /// True for any non-bot, non-saved person with an account ID (contact or not).
    var canEditNote: Bool = false
    /// A protected chat, and since when (seconds Unix; nil when the server did not say).
    var protected: Bool? = nil
    var protectedSince: Double? = nil
    /// A bot's page: its mark, description, commands and whether it may be asked.
    struct Bot: Decodable, Equatable {
        var username: String
        var about: String? = nil
        var commands: [BotCommand] = []
        var official = false
        /// It answers inline queries: «Запретить запросы» / «Разрешить запросы» is on the page.
        var inline = false
        var inlineAllowed: Bool? = nil
    }
    var bot: Bot? = nil
}


/// Another person's page (and «Заметки»), Zeyt's own rather than a messenger's copy: the same cover,
/// glass buttons, tiles and grouped rows as my profile. The page itself is SwiftUI (PeerProfilePage); this controller
/// keeps what the hosts know — `apply`, `onAction`, `onMediaForward` — and does the UIKit parts: confirmations, stories,
/// the photo, and the page of shared things (PairxSharedMediaController).
/// What the chat keeps of the page it pushes for a dialog: the person's page, or «Заметки» (PairxNotesProfileController).
@MainActor protocol PairxProfilePage: UIViewController {
    var onAction: ((_ action: String, _ id: String, _ text: String) -> Void)? { get set }
    var onMediaForward: ((String) -> Void)? { get set }
    /// Shown as a layer over the chat (ProfileOverChat): the page leaves its ground to it.
    var overChat: Bool { get set }
    func apply(_ value: PairxProfileSnapshot)
}
extension PairxNotesProfileController: PairxProfilePage {}

final class PairxProfileController: UIViewController, PairxProfilePage {
    var onAction: ((_ action: String, _ id: String, _ text: String) -> Void)?
    var onMediaForward: ((String) -> Void)?
    /// The shared things open on the navigation controller this page is pushed on (the chat). Elsewhere (the friends
    /// screen's SwiftUI stack) they open as a sheet.
    var pushesShared = false
    /// Opened from the person's own chat (its header): the page leaves out «Написать», which would only go back.
    var opensFromChat = false { didSet { model.fromChat = opensFromChat } }

    /// Shown as a layer over the chat (ProfileOverChat): the chat is seen blurred through the page.
    var overChat = false { didSet { model.overChat = overChat } }

    private var snapshot: PairxProfileSnapshot?
    private let model = PeerProfileModel()
    private lazy var host = UIHostingController(rootView: PeerProfilePage(model: model))
    private weak var shared: PairxSharedMediaController?
    private weak var photoViewer: PhotoViewerController?
    private var storiesListener: UUID?
    private lazy var voiceOverlay = PairxVoiceOverlay(owner: self)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = overChat ? .clear : .appBackground
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor), host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)

        model.emit = { [weak self] action, id, text in self?.onAction?(action, id, text) }
        model.openShared = { [weak self] category in self?.openShared(category) }
        model.openPhoto = { [weak self] message in self?.openPhoto(message) }
        model.confirmBlock = { [weak self] in self?.confirmBlock() }
        model.confirmRemove = { [weak self] title in self?.confirmRemoveFriend(title) }
        model.chooseAutoDelete = { [weak self] in self?.chooseAutoDelete() }
        model.openAvatar = { [weak self] in self?.openAvatar() }
        // The name comes into the bar once it has scrolled under it.
        model.titleShown = { [weak self] shown in
            guard let self else { return }
            self.navigationItem.title = shown ? self.snapshot?.name : nil
        }
        if let kit = ChatRuntime.shared.session?.stories { storiesListener = kit.listen { [weak self] in self?.refreshStories() } }
        if let snapshot { render(snapshot, previous: nil) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        voiceOverlay.layout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The system's bar and back button; the person's colour shows through it over the top of the page.
        SystemNavigationBar.appear(self, animated: animated, transparent: true) { [weak self] in self?.onAction?("back", "", "") }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        SystemNavigationBar.disappear(self, animated: animated)
        // Leaving for good: popped, dismissed, or inside a navigation controller that is dismissed (the friends screen).
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            if let listener = storiesListener { ChatRuntime.shared.session?.stories?.stopListening(listener); storiesListener = nil }
        }
    }

    func apply(_ value: PairxProfileSnapshot) {
        let previous = snapshot
        guard value != previous else { return }
        if previous?.account != value.account || previous?.peer != value.peer || previous?.chat?.conversation != value.chat?.conversation {
            if let previous, previous.account != value.account, AudioPlayerManager.shared.account == previous.account {
                AudioPlayerManager.shared.reset()
            }
            if presentedViewController != nil { dismiss(animated: false) }
        }
        snapshot = value
        if value.chat != nil { PairxChatMedia.configure(account: value.account, ticket: value.mediaTicket) }
        shared?.apply(value)
        // An empty list still loading says nothing about the photo on screen.
        if let photoViewer, let chat = value.chat, chat.category == "media", !(chat.media.isEmpty && chat.mediaBusy) {
            photoViewer.update(photoItems(chat.media, value))
        }
        if isViewLoaded { render(value, previous: previous) }
    }

    private func render(_ value: PairxProfileSnapshot, previous: PairxProfileSnapshot?) {
        overrideUserInterfaceStyle = value.dark ? .dark : .light
        voiceOverlay.configure(account: value.account, dark: value.dark) { [weak self] item in
            self?.onAction?("voiceMessage", String(item.messageId), item.conversationID)
        }
        model.snapshot = value
        navigationItem.rightBarButtonItem = value.canEditNote
            ? UIBarButtonItem(title: Strings.Contacts.editAction, style: .plain, target: self, action: #selector(openNoteEditor))
            : nil
        if previous == nil || previous?.peer != value.peer || previous?.user != value.user { loadHighlights(value) }
        refreshStories()
        model.refreshShared(previous: previous)
        model.refreshDetails()
    }

    // MARK: Stories

    private func refreshStories() {
        guard let snapshot, let kit = ChatRuntime.shared.session?.stories, kit.available, snapshot.saved != true,
              let user = snapshot.user, !user.isEmpty else { if model.ring != nil { model.ring = nil }; return }
        let ring = kit.store.ring(for: user)
        if model.ring != ring { model.ring = ring }
    }

    private func loadHighlights(_ value: PairxProfileSnapshot) {
        guard let kit = ChatRuntime.shared.session?.stories, kit.available, value.saved != true, let user = value.user, !user.isEmpty else { model.highlights = []; return }
        model.highlights = kit.knownHighlights(user)
        Task { [weak self] in
            guard let found = try? await kit.highlights(user), let self, self.snapshot?.user == user else { return }
            self.model.highlights = found
        }
    }

    /// With stories the photo opens them, as a ring around a photo does everywhere; without, the photo itself.
    private func openAvatar() { whenFree { [weak self] in self?.showAvatar() } }
    private func showAvatar() {
        guard let snapshot else { return }
        if model.ring != nil, let user = snapshot.user, let session = ChatRuntime.shared.session, let kit = session.stories {
            present(StoryViewerController(kit: kit, session: session, peers: [user], start: user), animated: true)
            return
        }
        guard snapshot.saved != true, let value = snapshot.avatar_url else { return }
        Task { [weak self] in
            guard let image = await PeerPhotoViewer.load(value), let self, self.snapshot?.avatar_url == value else { return }
            PeerPhotoViewer.present(image, name: snapshot.name, from: self)
        }
    }

    // MARK: Shared things

    /// Newest first, as the tiles: the one to the right there is the next to the right here.
    private func photoItems(_ messages: [PairxMessage], _ value: PairxProfileSnapshot) -> [PhotoViewerItem] {
        messages.sorted { $0.created_at > $1.created_at }.compactMap { PhotoViewerItem($0, selfID: value.chat?.selfID ?? "", peer: value.name) }
    }

    /// A tile of the preview opens its own photo or video; the sideways swipe goes on through the chat's list, or through
    /// the preview while that list is another kind's or has not come.
    private func openPhoto(_ message: PairxMessage) { whenFree { [weak self] in self?.showPhoto(message) } }
    private func showPhoto(_ message: PairxMessage) {
        guard let snapshot, let chat = snapshot.chat, photoViewer == nil, shared == nil else { return }
        let listed = chat.category == "media" && chat.media.contains { $0.id == message.id }
        guard let viewer = PhotoViewerController(items: photoItems(listed ? chat.media : model.thumbs, snapshot), current: message.id) else {
            showShared("media"); return
        }
        viewer.actions.source = { [weak self] id in
            self?.model.tile(id).map { PhotoViewerSource(view: $0, image: $0.image, radius: $0.radius) }
        }
        viewer.actions.hide = { [weak self] id in self?.model.hiddenPhoto = id }
        viewer.actions.showInChat = { [weak self] id in self?.onAction?("mediaJump", id, "") }
        if onMediaForward != nil { viewer.actions.forward = { [weak self] id in self?.onMediaForward?(id) } }
        photoViewer = viewer
        present(viewer, animated: false)
    }

    private func openShared(_ category: String) { whenFree { [weak self] in self?.showShared(category) } }
    private func showShared(_ category: String) {
        guard let snapshot, snapshot.chat?.mediaSupported == true, shared == nil else { return }
        let page = PairxSharedMediaController(category: category)
        page.onAction = { [weak self] action, id, text in self?.onAction?(action, id, text) }
        if onMediaForward != nil { page.onMediaForward = { [weak self] id in self?.onMediaForward?(id) } }
        page.onClose = { [weak self] in self?.sharedClosed() }
        page.apply(snapshot)
        shared = page
        onAction?("mediaCategory", "", category)
        if pushesShared, let nav = navigationController {
            nav.pushViewController(page, animated: true)
        } else {
            page.closes = true
            let nav = UINavigationController(rootViewController: page)
            nav.setNavigationBarHidden(true, animated: false)
            nav.overrideUserInterfaceStyle = snapshot.dark ? .dark : .light
            present(nav, animated: true)
        }
    }

    /// Back from the shared things: the chat's list is the photos again (the page's preview strip reads its own copy),
    /// and the preview is read again, as something may have been sent meanwhile.
    private func sharedClosed() {
        shared = nil
        if let chat = snapshot?.chat, chat.category != "media" { onAction?("mediaCategory", "", "media") }
        model.refreshShared(previous: nil, force: true)
    }

    // MARK: Confirmations

    private func confirm(title: String, message: String?, action: String, destructive: Bool = true, from anchor: CGRect = .null, handler: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: action, style: destructive ? .destructive : .default) { _ in handler() })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        point(alert, at: anchor)
        presentWhenFree(alert)
    }
    /// A sheet points at the button it came from (`anchor`, in the window), else at the middle of the page.
    private func point(_ sheet: UIAlertController, at anchor: CGRect) {
        guard let popover = sheet.popoverPresentationController else { return }
        if !anchor.isNull, let window = view.window {
            popover.sourceView = window
            popover.sourceRect = anchor
        } else {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
    }
    private func confirmBlock() {
        guard let snapshot, let chat = snapshot.chat else { return }
        // A stopped bot comes back with /start.
        if let bot = snapshot.bot {
            if chat.blocked { onAction?("botRestart", "", ""); return }
            confirm(title: Strings.Bots.pageStopTitle(bot.username), message: Strings.Bots.pageStopText, action: Strings.Bots.pageStop) { [weak self] in
                self?.onAction?("block", "", "true")
            }
            return
        }
        if chat.blocked { onAction?("block", "", "false"); return }
        confirm(title: Strings.Chat.blockQuestion(snapshot.name), message: Strings.Chat.blockNote, action: Strings.Chat.block) { [weak self] in
            self?.onAction?("block", "", "true")
        }
    }
    private func confirmRemoveFriend(_ title: String) {
        guard let snapshot else { return }
        confirm(title: Strings.Friends.removeQuestion, message: Strings.Profile.removeFriendNote(snapshot.name), action: title, from: model.friendAnchor) { [weak self] in
            self?.onAction?("removeFriend", "", "")
        }
    }
    @objc private func openNoteEditor() { whenFree { [weak self] in self?.showNoteEditor() } }
    private func showNoteEditor() {
        guard let snapshot, snapshot.canEditNote, !snapshot.peer.isEmpty else { return }
        let owner = snapshot.account, target = snapshot.peer
        let sheet = UIHostingController(rootView: ContactNoteEditorSheet(
            account: target,
            publicName: snapshot.publicName,
            initialCustomName: snapshot.customName ?? "",
            initialNote: snapshot.note ?? "",
            save: { [weak self] customName, note in
                guard let run = ChatRuntime.shared.friendAction else { throw ApiError(message: Strings.Contacts.saveFailed, status: 0) }
                try await run(owner, .note(account: target, customName: customName, note: note))
                self?.onAction?("noteSaved", "", "")
            }
        ).environment(\.colorScheme, snapshot.dark ? .dark : .light))
        present(sheet, animated: true)
    }
    /// The auto-delete row's choices: new messages of this chat go for both after the chosen time.
    private func chooseAutoDelete() {
        guard let chat = snapshot?.chat else { return }
        let current = chat.autoDelete ?? 0
        let sheet = UIAlertController(title: Strings.Profile.autoDeleteTitle, message: Strings.Profile.autoDeleteNote, preferredStyle: .actionSheet)
        for option in AutoDelete.options {
            let action = UIAlertAction(title: option.seconds == 0 ? Strings.Profile.off : option.title, style: option.seconds == 0 ? .destructive : .default) { [weak self] _ in
                self?.onAction?("autoDelete", "", String(option.seconds))
            }
            action.isEnabled = chat.connected && !chat.busy && option.seconds != current
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        presentWhenFree(sheet)
    }
}

// MARK: - Glass

/// The same Liquid Glass the chat uses for its capsules; thin material before iOS 26.
enum PairxGlass {
    static var available: Bool { if #available(iOS 26.0, *) { return true } else { return false } }
    static func view(interactive: Bool) -> UIVisualEffectView {
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = interactive
            return UIVisualEffectView(effect: effect)
        }
        return UIVisualEffectView(effect: nil)
    }
    static func button(fallback: UIColor = .pairxSurface) -> UIButton.Configuration {
        if #available(iOS 26.0, *) { var config = UIButton.Configuration.glass(); config.cornerStyle = .capsule; return config }
        var config = UIButton.Configuration.filled(); config.cornerStyle = .capsule; config.baseBackgroundColor = fallback
        return config
    }
    static func averageColor(_ image: UIImage) -> UIColor? {
        guard let source = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }
}
