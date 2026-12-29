import SwiftUI

/// The chat's own avatar in SwiftUI rows: UIAvatarView, which also loads a group's private photo with the chat ticket.
struct ChatAvatar: UIViewRepresentable {
    let url: String?
    let name: String
    let seed: Int?
    var size: CGFloat = 40
    func makeUIView(context: Context) -> UIAvatarView {
        let view = UIAvatarView()
        view.avatarSize = size
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }
    func updateUIView(_ view: UIAvatarView, context: Context) { view.configure(url: url, name: name, colorSeed: seed) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIAvatarView, context: Context) -> CGSize? { CGSize(width: size, height: size) }
}

/// «Переслать»: a sheet with search, Saved Messages first, then the chats with their avatars. An app's
/// «Отправить в чат» (pairx.share.toChat) is the same sheet with its own title and only the chats an app may go to.
struct ForwardPicker: View {
    let session: ChatSession
    var title = Strings.Chat.forward
    /// Which chats are offered besides Saved Messages.
    var allows: (Conversation) -> Bool = { _ in true }
    /// Saved Messages first (nil): off where only another person's chat makes sense («Совместная работа»).
    var offersSaved = true
    /// The chat picked (nil: Saved Messages); the sheet closes either way.
    let pick: (Conversation?) -> Void
    let cancel: () -> Void
    @State private var query = ""
    /// A chat is picked and the sheet is going: a second tap sent the same thing once more.
    @State private var picked = false
    /// The chats' order as the sheet opened: a new message must not move the row under the finger (PickerOrder).
    @State private var order: [String] = []

    private var term: String { query.trimmingCharacters(in: .whitespaces) }
    private var chats: [Conversation] {
        PickerOrder.arrange(session.store.conversations, frozen: order, key: \.id)
            .filter { !$0.is_saved && !$0.blocked && !$0.isRequest && allows($0) && (term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || ($0.public_name ?? "").localizedCaseInsensitiveContains(term) || ($0.username ?? "").localizedCaseInsensitiveContains(term)) }
    }
    private var showsSaved: Bool { offersSaved && (term.isEmpty || Strings.ChatList.notes.localizedCaseInsensitiveContains(term)) }

    private func choose(_ chat: Conversation?) {
        guard !picked else { return }
        picked = true
        pick(chat)
    }

    var body: some View {
        NavigationStack {
            List {
                if showsSaved {
                    Button { choose(nil) } label: {
                        HStack(spacing: 14) {
                            Image(uiImage: NotesGlyph.image(side: 40)).renderingMode(.template).foregroundStyle(Color(uiColor: UIAvatarView.systemTone.ink))
                                .frame(width: 40, height: 40).background(Color(uiColor: UIAvatarView.systemTone.fill), in: Circle())
                            Text(Strings.ChatList.notes)
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                ForEach(chats, id: \.id) { c in
                    Button { choose(c) } label: {
                        HStack(spacing: 14) {
                            ChatAvatar(url: c.isGroup ? session.groupPhotoURL(c) : session.avatars.url(for: c.mobile_account_id), name: c.name, seed: c.colorSeed)
                                .frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).lineLimit(1)
                                if c.isGroup { Text(Strings.Forward.group).font(.caption).foregroundStyle(Color.friendsMuted) }
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if !showsSaved && chats.isEmpty {
                    Text(Strings.ChatList.noResults).foregroundStyle(Color.friendsMuted).frame(maxWidth: .infinity)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.ChatList.search)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { if !picked { cancel() } } } }
        }
        .pairxTint()
        .onAppear { if order.isEmpty { order = session.store.conversations.map(\.id) } }
    }
}
