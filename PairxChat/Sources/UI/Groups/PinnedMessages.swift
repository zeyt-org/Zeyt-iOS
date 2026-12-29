import SwiftUI

/// «Закреплённые сообщения»: every pinned message of the chat, newest
/// first, with its author and time; a tap shows it in the chat, a swipe unpins it, and «Открепить все» clears them.
/// The store keeps the list current while the sheet is open.
/// Follows the store for the sheet: the host tells it of every change, as it does the group page.
@MainActor final class PinnedMessagesModel: ObservableObject {
    func storeChanged() { objectWillChange.send() }
}

struct PinnedMessagesSheet: View {
    let session: ChatSession
    @ObservedObject var model: PinnedMessagesModel
    let jump: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var clearing = false

    private var store: ChatStore { session.store }
    private var chat: Conversation? { store.selected }
    private func canUnpin(_ m: Message) -> Bool { chat.map { GroupRights.canPin($0) } == true || store.pinsOnlyMe.contains(m.id) }

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.pins, id: \.id) { m in
                    Button { jump(m.id); dismiss() } label: { row(m) }
                        .buttonStyle(.plain)
                        .swipeActions {
                            if canUnpin(m) { Button(Strings.ChatList.unpin, role: .destructive) { store.unpin(m.id) } }
                        }
                }
                if store.pins.isEmpty { Text(Strings.Pinned.none).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
            }
            .navigationTitle(store.pins.count > 1 ? Strings.Pinned.count(store.pins.count) : Strings.Pinned.list)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } }
                if store.pins.count > 1, chat.map({ GroupRights.canPin($0) || !$0.isGroup }) == true {
                    ToolbarItem(placement: .bottomBar) { Button(Strings.Pinned.unpinAll, role: .destructive) { clearing = true } }
                }
            }
            .confirmationDialog(Strings.Pinned.unpinAllQuestion, isPresented: $clearing, titleVisibility: .visible) {
                Button(Strings.Pinned.unpinAll, role: .destructive) { store.unpin(nil); dismiss() }
            } message: { Text(chat?.isGroup == true ? Strings.Pinned.unpinAllGroupNote : Strings.Pinned.unpinAllBothNote) }
        }
    }
    private func row(_ m: Message) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(m.sender_id == store.selfID ? Strings.Chat.you : m.sender_name ?? chat?.name ?? Strings.ChatSearch.member).font(.subheadline.weight(.semibold)).foregroundStyle(Color.friendsAccent)
                if store.pinsOnlyMe.contains(m.id) { Text(Strings.Pinned.onlyYou).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(Date(timeIntervalSince1970: m.created_at).formatted(.dateTime.day().month().hour().minute().locale(AppLanguage.locale)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(PreviewMark.plain(messageText(m))).font(.body).foregroundStyle(Color.friendsText).lineLimit(3)
        }.padding(.vertical, 4).contentShape(Rectangle())
    }
}
