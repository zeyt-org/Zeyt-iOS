import Combine
import SwiftUI
import UIKit

// Shared media of a group, as the tabs under Telegram's group info: photos and videos in a grid, files and voice
// messages in a list. As in Telegram a tap opens the thing itself in place (the gallery, the file, the voice message
// playing here); the conversation only from «Показать в чате» in the long-press menu or the gallery.

enum GroupMediaLoader {
    /// A private picture through the chat's media session (or a demo file), cached like the conversation's.
    static func image(_ address: String?) async -> UIImage? {
        guard let address, let url = URL(string: address) else { return nil }
        if let cached = ImageCache.shared.getFromMemory(address) { return cached }
        guard let (data, _) = try? await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)), let image = await UIImage.decodedForDisplay(data) else { return nil }
        await ImageCache.shared.set(image, for: address, originalData: data)
        return image
    }
    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    static func duration(_ seconds: Double) -> String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
    static func day(_ seconds: Double) -> String {
        Date.formatter("d MMM yyyy").string(from: Date(timeIntervalSince1970: seconds))
    }
}

private struct GroupThumbnail: View {
    let address: String?
    @State private var image: UIImage?
    var body: some View {
        // A square cell: the picture fills it and is cut to it, and so is where it can be touched. A filled picture is
        // larger than its cell and `clipped` only hides the rest, so without the shape a tall photo took taps meant for the
        // rows above and a wide video those of the cells beside it.
        Color.friendsSurface
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false) } }
            .clipped()
            .contentShape(Rectangle())
            .task(id: address) { image = await GroupMediaLoader.image(address) }
    }
}

private struct GroupMediaStatus: View {
    @ObservedObject var model: GroupInfoModel
    let empty: String
    var body: some View {
        if !model.mediaError.isEmpty {
            VStack(spacing: 8) {
                PairxAnimationImage(animation: .error).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                Text(model.mediaError).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                // With some already there only the next page is asked for again: the list kept its place.
                Button(Strings.Common.retry) { if !model.mediaItems.isEmpty, model.mediaHasMore { model.mediaMore() } else { model.store.mediaRetry() } }
            }.frame(maxWidth: .infinity).padding(24)
        } else if model.mediaBusy && model.mediaItems.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(24)
        } else if model.mediaItems.isEmpty {
            VStack(spacing: 8) {
                PairxAnimationImage(animation: .folder(model.tab.rawValue)).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                Text(empty).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(24)
        } else if model.mediaHasMore {
            Button(Strings.Common.showMore) { model.mediaMore() }.frame(maxWidth: .infinity, minHeight: 44).disabled(model.mediaBusy)
        }
    }
}

struct GroupMediaGrid: View {
    @ObservedObject var model: GroupInfoModel
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)
    var body: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(model.mediaItems, id: \.id) { m in
                    Button { model.open(m) } label: {
                        GroupThumbnail(address: model.thumbnail(m))
                            .overlay(alignment: .bottomTrailing) {
                                if m.media != nil {
                                    Label(m.media?.metadata?.duration.map(GroupMediaLoader.duration) ?? Strings.Chat.previewVideo, systemImage: "play.fill")
                                        .font(.caption2.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                                        .background(.black.opacity(0.5), in: Capsule()).padding(4)
                                }
                            }
                    }.buttonStyle(.plain)
                        .contentShape(.contextMenuPreview, Rectangle())
                        .accessibilityLabel(m.media != nil ? Strings.Media.videoOn(GroupMediaLoader.day(m.created_at)) : Strings.Media.photoOn(GroupMediaLoader.day(m.created_at)))
                        .accessibilityHint(Strings.Common.open)
                        .contextMenu { GroupMediaMenu(model: model, message: m) }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            GroupMediaStatus(model: model, empty: Strings.Media.emptyMedia)
        }
    }
}

struct GroupMediaList: View {
    @ObservedObject var model: GroupInfoModel
    var body: some View {
        VStack(spacing: 8) {
            if !model.mediaItems.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(model.mediaItems.enumerated()), id: \.element.id) { index, m in
                        if model.tab == .apps, let app = m.app {
                            // «Приложения»: the apps sent into the group, newest first; a tap opens its instance, as its card does.
                            Button { model.openApp(m) } label: { row(app, m) }.buttonStyle(.plain)
                                .accessibilityLabel(Strings.Media.appLabel(app.name, sender(m), GroupMediaLoader.day(m.created_at))).accessibilityHint(Strings.Common.open)
                                .contextMenu { Button(Strings.Profile.showInChat, systemImage: "bubble.left.and.text.bubble.right") { model.jump(m.id) } }
                        } else if model.tab == .links, let link = SharedLink.of(m) {
                            // «Ссылки»: the page's title, where it leads; a tap opens it, holding shows it in the chat.
                            Button { model.openLink(link.url) } label: { row(link, m) }.buttonStyle(.plain)
                                .contextMenu { Button(Strings.Profile.showInChat, systemImage: "bubble.left.and.text.bubble.right") { model.jump(m.id) } }
                        } else {
                            Button { model.open(m) } label: { row(m) }.buttonStyle(.plain)
                                .accessibilityHint(model.isVoice(m) ? Strings.Profile.listen : Strings.Common.open)
                                .contextMenu { GroupMediaMenu(model: model, message: m) }
                        }
                        if index < model.mediaItems.count - 1 { Divider().padding(.leading, 70) }
                    }
                }.background(Color.friendsSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            GroupMediaStatus(model: model, empty: model.tab == .voice ? Strings.Media.emptyVoice : model.tab == .links ? Strings.Media.emptyLinks
                             : model.tab == .apps ? Strings.Media.emptyApps : Strings.Media.emptyFiles)
        }
    }
    private func sender(_ m: Message) -> String { m.sender_id == model.store.selfID ? Strings.Chat.you : m.sender_name ?? "" }
    /// The app's name over who sent it and when: beside each other, a long date would leave the name little room.
    private func row(_ app: AppRef, _ m: Message) -> some View {
        HStack(spacing: 14) {
            Text(String(app.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()).font(.title3.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(Color(uiColor: UIAvatarView.paletteGradient(forSeed: UIAvatarView.colorSeed(id: nil, name: app.name)).bottom),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).lineLimit(2)
                Text([sender(m), GroupMediaLoader.day(m.created_at)].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 62).contentShape(Rectangle())
    }
    private func row(_ link: SharedLink, _ m: Message) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "link").font(.title3).foregroundStyle(Color.friendsOnAccentFill)
                .frame(width: 42, height: 42).background(Color.friendsAccentFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(link.title).lineLimit(1)
                Text(link.shown + " · " + GroupMediaLoader.day(m.created_at)).font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 16).frame(minHeight: 62).contentShape(Rectangle())
            .accessibilityElement(children: .combine).accessibilityLabel(link.title + ", " + link.site)
    }
    private func row(_ m: Message) -> some View {
        let voice = m.media?.kind == .voice
        let author = m.sender_id == model.store.selfID ? Strings.Chat.you : m.sender_name ?? Strings.ChatSearch.member
        return HStack(spacing: 14) {
            GroupMediaIcon(model: model, message: m)
            VStack(alignment: .leading, spacing: 3) {
                Text(voice ? author : m.media?.name ?? Strings.Chat.previewFile).lineLimit(1)
                Text([voice ? m.media?.metadata?.duration.map(GroupMediaLoader.duration) : m.media.map { GroupMediaLoader.size($0.size) },
                      voice ? nil : author, GroupMediaLoader.day(m.created_at)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 16).frame(minHeight: 62).contentShape(Rectangle())
    }
}

/// The icon of a file or voice row: a voice message's play or pause, a file's download arrow, the ring of
/// its download (a tap stops it), or the file itself once it is on the phone.
private struct GroupMediaIcon: View {
    @ObservedObject var model: GroupInfoModel
    let message: Message
    /// Bumped when a download moves or the player changes, to read their state anew.
    @State private var tick = 0
    var body: some View {
        let voice = model.isVoice(message)
        let _ = tick
        ZStack {
            if case .loading(let share) = state {
                Circle().stroke(.white.opacity(0.3), lineWidth: 2.5).padding(7)
                Circle().trim(from: 0, to: max(0.03, share)).stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(7).animation(.linear(duration: 0.2), value: share)
                Image(systemName: "xmark").font(.caption.weight(.bold))
            } else {
                Image(systemName: symbol(voice: voice)).font(.title3)
            }
        }
        .foregroundStyle(Color.friendsOnAccentFill)
        .frame(width: 42, height: 42).background(Color.friendsAccentFill, in: RoundedRectangle(cornerRadius: voice ? 21 : 10, style: .continuous))
        .onReceive(NotificationCenter.default.publisher(for: AttachmentStore.changed)) { _ in if !voice { tick &+= 1 } }
        .onReceive(NotificationCenter.default.publisher(for: AudioPlayerManager.didChange)) { _ in if voice { tick &+= 1 } }
        .accessibilityHidden(true)
    }
    private var state: AttachmentStore.State? {
        guard !model.isVoice(message), let url = model.attachment(message) else { return nil }
        return AttachmentStore.shared.state(for: url)
    }
    private func symbol(voice: Bool) -> String {
        if voice {
            let player = AudioPlayerManager.shared
            let current = player.currentItem.map { String($0.messageId) == message.id && $0.conversationID == model.id } ?? false
            return current && (player.isPlaying || player.isLoading) ? "pause.fill" : "play.fill"
        }
        if case .local = state { return "doc.fill" }
        return model.attachment(message) == nil ? "doc.fill" : "arrow.down"
    }
}

/// A shared thing held: what Telegram offers on it, with the way to its message in the chat.
private struct GroupMediaMenu: View {
    @ObservedObject var model: GroupInfoModel
    let message: Message
    var body: some View {
        let available = model.attachment(message) != nil
        Button(Strings.Profile.showInChat, systemImage: "bubble.left.and.text.bubble.right") { model.jump(message.id) }
        Button(model.isVoice(message) ? Strings.Profile.listen : Strings.Common.open, systemImage: "play.rectangle") { model.open(message) }
            .disabled(!available)
        if model.onForward != nil {
            Button(Strings.Chat.forward, systemImage: "arrowshape.turn.up.right") { model.forward(message) }.disabled(!model.forwards)
        }
        Button(Strings.Chat.linkShare, systemImage: "square.and.arrow.up") { model.share(message) }.disabled(!available)
        Button(Strings.Profile.saveToFiles, systemImage: "folder") { model.save(message) }.disabled(!available)
        if !model.caption(message).isEmpty {
            Button(Strings.Profile.copyCaption, systemImage: "doc.on.doc") { UIPasteboard.general.string = model.caption(message) }
        }
    }
}

/// The group's page: the SwiftUI screen with the bar of the voice message playing over it, as over the chat.
final class GroupPageController: UIHostingController<GroupInfoScreen> {
    private lazy var voiceOverlay = PairxVoiceOverlay(owner: self)
    private var watch: AnyCancellable?
    private weak var model: GroupInfoModel?
    /// The way back where the page is the first of its layer (ProfileOverChat); pushed, it has the system's button.
    var onBack: (() -> Void)?
    private lazy var editItem = UIBarButtonItem(title: Strings.Chat.edit, primaryAction: UIAction { [weak self] _ in self?.model?.editing = true })
    private lazy var savingItem: UIBarButtonItem = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let item = UIBarButtonItem(customView: spinner)
        item.accessibilityLabel = Strings.Group.saving
        return item
    }()

    /// «Редактировать» in the bar, set here before the page is pushed: put by the SwiftUI toolbar, it came only once the
    /// page was drawn and the group's details had come, after the push had begun, so the chat's button vanished instead of
    /// flowing into it (and back it flowed, the chat's being there already). Shown at once for whoever may edit, dimmed
    /// until the details come; a spinner while a change is on its way.
    func bind(_ model: GroupInfoModel) {
        self.model = model
        updateItem()
        watch = model.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.updateItem() } }
    }
    private func updateItem() {
        guard let model else { return }
        let item: UIBarButtonItem? = !model.edits ? nil : model.saving ? savingItem : editItem
        editItem.isEnabled = model.info != nil
        if navigationItem.rightBarButtonItem !== item { navigationItem.rightBarButtonItem = item }
    }
    /// The account and theme of the bar, and where its round video leads (its message in the chat).
    func configureVoice(account: String, dark: Bool, onMessage: @escaping (AudioPlayerManager.Item) -> Void) {
        voiceOverlay.configure(account: account, dark: dark, onMessage: onMessage)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        voiceOverlay.layout()
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        SystemNavigationBar.appear(self, animated: animated, back: onBack)
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        SystemNavigationBar.disappear(self, animated: animated)
    }
}
