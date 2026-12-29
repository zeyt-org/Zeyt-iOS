import SwiftUI
import UIKit

extension Notification.Name {
    /// A chat session began: screens outside the chat tab attach to it (ChatRuntime.session(for:)).
    static let pairxChatSession = Notification.Name("pairx.chatSession")
    /// A friend request came while the app is open: an open friends screen reads its list again.
    static let pairxFriendRequest = Notification.Name("pairx.friendRequest")
    /// A person's photo became known: rows outside the chat draw it (AvatarCache).
    static let pairxAvatarsChanged = Notification.Name("pairx.avatarsChanged")
}

/// The calls tab: the account's personal calls from the chat session, the missed ones
/// for the tab's badge, and the call going on.
@MainActor final class CallsPresentation: ObservableObject {
    @Published private(set) var store: CallHistoryStore?
    /// Bumped on every change of the store, the photos or the call going on.
    @Published private(set) var revision = 0
    @Published var dark: Bool
    /// The tab is on screen: its list is read again and its missed calls are seen.
    var visible = false {
        didSet {
            guard visible != oldValue, visible else { return }
            store?.load()
            store?.markSeen()
        }
    }
    /// Opens a chat in the chat tab.
    var openChat: ((String) -> Void)?
    /// A line for the person from the list itself: what a tap could not do.
    var say: ((String) -> Void)?
    let account: String
    private weak var session: ChatSession?
    private var observers: [NSObjectProtocol] = []
    private var watch: Task<Void, Never>?
    /// Whether the call row was drawn last time.
    private var shownCall = false

    init(account: String, dark: Bool) {
        self.account = account
        self.dark = dark
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .pairxChatSession, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.attach() } },
            center.addObserver(forName: .pairxAvatarsChanged, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.revision += 1 } },
            center.addObserver(forName: .pairxGroupCallsChanged, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.revision += 1 } },
        ]
        attach()
    }

    func teardown() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        watch?.cancel()
        session?.store.onCallRecord = nil
        session = nil
        store = nil
    }

    private func attach() {
        guard let session = ChatRuntime.shared.session, session !== self.session, session.config.account == account else { return }
        self.session = session
        let store = CallHistoryStore(service: ChatCallHistoryService(client: session.store.client), account: account)
        store.onChange = { [weak self, weak store] in
            guard let self, let store else { return }
            // The tab on screen sees what arrives in it.
            if self.visible, store.unseenMissed > 0 { store.markSeen() }
            self.revision += 1
        }
        session.store.onCallRecord = { [weak store] in store?.load() }
        self.store = store
        // After every (re)connect the list is read again, as CallCenter reads the video chats: records written while the
        // app was away come with it.
        watch?.cancel()
        watch = Task { [weak self, weak session] in
            var seen = -1
            while !Task.isCancelled, let self, let session, self.session === session {
                let client = session.store.client
                if client.isConnected, client.socketID != seen, session.config.preview || client.supports("call_history") {
                    seen = client.socketID
                    self.store?.load()
                }
                // The call going on shows as a row; it starts and ends without a notification of its own.
                if self.inCall != self.shownCall { self.shownCall = self.inCall; self.revision += 1 }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// Whether this server keeps the calls of chats (`call_history`); always in the demonstration.
    var supported: Bool {
        guard let session else { return true }
        return session.config.preview || session.store.client.supports("call_history") || !session.store.client.isConnected
    }

    var inCall: Bool { CallCenter.shared.store.map { !$0.phase.ended } ?? false }
    var callTitle: String { CallCenter.shared.store?.title ?? "" }
    func returnToCall() { CallCenter.shared.expand() }

    func avatar(_ item: CallHistoryItem) -> String? { session?.avatars.url(for: item.peer_account_id) }

    /// The personal chats one may call: as the chat header offers a call.
    var people: [Conversation] {
        (session?.store.conversations ?? []).filter { !$0.isGroup && !$0.is_saved && !$0.blocked }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    func call(_ item: CallHistoryItem, video: Bool) {
        guard let conversation = session?.store.conversations.first(where: { $0.id == item.conversation_id }) else { openChat?(item.conversation_id); return }
        call(conversation, video: video)
    }
    func call(_ conversation: Conversation, video: Bool) { CallCenter.shared.call(conversation, video: video) }
    /// Several people may be called at once where the server takes such calls.
    var groupOffered: Bool { CallCenter.shared.groupCallsOffered }
    func callGroup(_ people: [Conversation], video: Bool) { CallCenter.shared.callGroup(people, video: video) }
    /// A row tapped: a call people were added to is come back into while it goes on, and placed again to all of them once
    /// it is over; any other is called back the way it went.
    func open(_ item: CallHistoryItem, video: Bool) {
        guard let party = item.party else { call(item, video: video); return }
        CallCenter.shared.openGroupCall(party.call_id, title: party.names, running: party.running == true, video: video, over: { [weak self] in
            // The row was read while the call went on: the list says how it stands now.
            self?.say?(Strings.Calls.alreadyOver)
            self?.store?.load()
        }, fallback: { [weak self] in self?.call(item, video: video) })
    }
    func message(_ item: CallHistoryItem) { openChat?(item.conversation_id) }
}

/// The chat list's avatar in SwiftUI, for the «Новый звонок» sheet: UIAvatarView's initials, colours and photo loading.
private struct CallsAvatar: View {
    let url: String?
    let name: String
    let seed: Int
    let revision: Int
    @State private var image: UIImage?
    var body: some View {
        GeometryReader { box in
            Group {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else {
                    let tone = UIAvatarView.tone(forSeed: seed)
                    Text(UIAvatarView.initials(from: name)).font(.system(size: box.size.width * 0.36, weight: .semibold)).foregroundStyle(Color(uiColor: tone.ink))
                        .frame(width: box.size.width, height: box.size.height)
                        .background(Color(uiColor: tone.fill))
                }
            }.frame(width: box.size.width, height: box.size.height).clipShape(Circle())
        }
        .accessibilityHidden(true)
        .task(id: "\(url ?? "")|\(revision)") { image = await Self.load(url) }
    }
    private static func load(_ value: String?) async -> UIImage? {
        guard let value, !value.isEmpty else { return nil }
        if value.hasPrefix("data:") {
            guard let encoded = value.split(separator: ",", maxSplits: 1).last, let bytes = Data(base64Encoded: String(encoded)), bytes.count <= 512 * 1024 else { return nil }
            return UIImage(data: bytes)
        }
        guard let url = value.hasPrefix("http") ? URL(string: value) : URL(string: value, relativeTo: PairxChatMedia.baseURL) else { return nil }
        let key = url.absoluteString
        if let cached = await ImageCache.shared.get(key) { return cached }
        guard let (data, _) = try? await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)), let image = await UIImage.decodedForDisplay(data) else { return nil }
        await ImageCache.shared.set(image, for: key, originalData: data)
        return image
    }
}

/// «Новый звонок»: the people of one's personal chats, each with a call and a video call, found by name.
struct CallsNewCall: View {
    @ObservedObject var model: CallsPresentation
    let close: () -> Void
    @State private var query = ""
    /// «Групповой звонок»: several people are ticked and called at once.
    @State private var picking = false
    @State private var chosen: [String] = []
    /// A call holds ten: nine beside me.
    private static let limit = 9
    private func toggle(_ person: Conversation) {
        if let index = chosen.firstIndex(of: person.id) { chosen.remove(at: index) }
        else if chosen.count < Self.limit { chosen.append(person.id) }
    }
    private func place(video: Bool) {
        let picked = model.people.filter { chosen.contains($0.id) }
        close()
        model.callGroup(picked, video: video)
    }
    private var people: [Conversation] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? model.people : model.people.filter {
            $0.name.localizedCaseInsensitiveContains(term) || ($0.public_name ?? "").localizedCaseInsensitiveContains(term) || ($0.username ?? "").localizedCaseInsensitiveContains(term)
        }
    }
    var body: some View {
        NavigationStack {
            List {
                if !picking, model.groupOffered, query.isEmpty, model.people.count > 1 {
                    Button { withAnimation(.easeInOut(duration: 0.2)) { picking = true } } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "person.2.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 40, height: 40).background(Circle().fill(Color.friendsAccent))
                            Text(Strings.Calls.groupCall).font(.body.weight(.medium)).foregroundStyle(Color.friendsAccent)
                            Spacer(minLength: 8)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).listRowBackground(Color.friendsBackground).listRowSeparator(.hidden, edges: .top)
                }
                ForEach(people, id: \.id) { person in
                    let ticked = chosen.contains(person.id)
                    HStack(spacing: 14) {
                        CallsAvatar(url: ChatRuntime.shared.session?.avatars.url(for: person.mobile_account_id), name: person.name,
                                    seed: UIAvatarView.colorSeed(id: person.peer_id, name: person.name), revision: model.revision).frame(width: 40, height: 40)
                        Text(person.name).font(.body.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 8)
                        if picking {
                            Image(systemName: ticked ? "checkmark.circle.fill" : "circle").font(.title3)
                                .foregroundStyle(ticked ? Color.friendsAccent : Color.friendsMuted).frame(width: 40, height: 40)
                        } else {
                            Button { close(); model.call(person, video: false) } label: { Image(systemName: "phone").frame(width: 40, height: 40) }
                                .buttonStyle(.plain).foregroundStyle(Color.friendsAccent).accessibilityLabel(Strings.Calls.callNamed(person.name))
                            Button { close(); model.call(person, video: true) } label: { Image(systemName: "video").frame(width: 40, height: 40) }
                                .buttonStyle(.plain).foregroundStyle(Color.friendsAccent).accessibilityLabel(Strings.Calls.videoCallNamed(person.name))
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if picking { toggle(person) } }
                    .opacity(picking && !ticked && chosen.count >= Self.limit ? 0.5 : 1)
                    .accessibilityAddTraits(picking && ticked ? .isSelected : [])
                    .listRowBackground(Color.friendsBackground).listRowSeparator(.hidden, edges: person.id == people.first?.id && picking ? .top : [])
                }
                if picking {
                    Text(Strings.Calls.groupPickNote).font(.footnote).foregroundStyle(Color.friendsMuted)
                        .listRowBackground(Color.friendsBackground).listRowSeparator(.hidden)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if picking {
                    HStack(spacing: 12) {
                        Button { place(video: false) } label: { Label(Strings.Profile.audioCall, systemImage: "phone.fill").frame(maxWidth: .infinity) }
                            .glassButton()
                        Button { place(video: true) } label: { Label(Strings.Chat.videoCall, systemImage: "video.fill").frame(maxWidth: .infinity) }
                            .glassButton()
                    }
                    .disabled(chosen.isEmpty).opacity(chosen.isEmpty ? 0.5 : 1)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(Color.friendsBackground.ignoresSafeArea())
            .overlay {
                if people.isEmpty {
                    Text(query.isEmpty ? Strings.Calls.whoCanCall : Strings.Common.nobodyFound).font(.subheadline)
                        .foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center).padding(.horizontal, 40)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.ChatList.search)
            .navigationTitle(picking ? Strings.Calls.groupNew : Strings.Calls.newCall).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { close() } label: { Image(systemName: "xmark") }.tint(Color.friendsText).accessibilityLabel(Strings.Common.close)
                }
            }
        }.foregroundStyle(Color.friendsText).pairxTint()
    }
}
