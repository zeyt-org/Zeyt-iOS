import SwiftUI

/// Who put a message's reactions: «Все» and a tab for
/// each reaction with its count, newest first, 50 at a time; a person opens their page.
struct ReactorsSheet: View {
    let session: ChatSession
    let messageID: String
    let open: (String) -> Void
    @State private var emoji: String?
    @State private var pages: [String: Page] = [:]
    @State private var error = ""

    init(session: ChatSession, messageID: String, emoji: String?, embedded: Bool = false, open: @escaping (String) -> Void) {
        self.session = session; self.messageID = messageID; self.open = open; self.embedded = embedded
        _emoji = State(initialValue: emoji)
        // Opened with what the device knows; the server is asked behind it.
        let reactions = session.store.messages.first { $0.id == messageID }?.reactions ?? []
        if let known = session.store.knownReactors(messageID, emoji: emoji, reactions: reactions) {
            _pages = State(initialValue: [emoji ?? Self.all: Page(known)])
        }
    }

    /// `fresh`: the server's answer of this opening; until then what was known. `partial`: some of the people are not here yet.
    private struct Page {
        var users: [Reactor] = []; var next: String?; var loading = false; var loaded = false, fresh = false, partial = false
        init() {}
        init(_ known: KnownReactors) { users = known.users; next = known.next; partial = known.partial; loaded = true }
    }
    private static let all = ""
    private var key: String { emoji ?? Self.all }
    private var reactions: [Reaction] { session.store.messages.first { $0.id == messageID }?.reactions ?? [] }
    private var total: Int { reactions.reduce(0) { $0 + $1.count } }

    /// Inside «Просмотры | Реакции» (MessageSeenSheet): the lists without a navigation of their own.
    var embedded = false

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack {
                content.navigationTitle(Strings.Chat.reactionsCount(total)).navigationBarTitleDisplayMode(.inline)
            }.pairxTint()
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if reactions.count > 1 { tabs }
            list
        }
        .task(id: key) { if pages[key]?.fresh != true { await load(cursor: nil) } }
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                tab(nil, label: Strings.Chat.reactionsAll, count: total)
                ForEach(reactions, id: \.emoji) { reaction in tab(reaction.emoji, label: reaction.emoji, count: reaction.count) }
            }.padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    /// A reaction's people are among «Все» when that list is whole; else what the device knows of them.
    private func choose(_ value: String?) {
        if pages[value ?? Self.all]?.loaded != true {
            if let value, let all = pages[Self.all], all.loaded, all.next == nil, !all.partial {
                pages[value] = Page(KnownReactors(users: all.users.filter { $0.emoji == value }, next: nil))
            } else if let known = session.store.knownReactors(messageID, emoji: value, reactions: reactions) {
                pages[value ?? Self.all] = Page(known)
            }
        }
        emoji = value
    }

    private func tab(_ value: String?, label: String, count: Int) -> some View {
        let chosen = emoji == value
        return Button { choose(value) } label: {
            HStack(spacing: 4) {
                Text(label)
                Text("\(count)").monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 4).frame(minHeight: 32)
            .foregroundStyle(chosen ? Color.friendsOnAccentFill : Color.friendsAccent)
            .background(Capsule().fill(chosen ? Color.friendsAccentFill : Color.friendsAccent.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(count)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    @ViewBuilder private var list: some View {
        let page = pages[key]
        if let page, page.loaded, page.users.isEmpty {
            Text(error.isEmpty ? Strings.Chat.noReactions : error).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let page, page.loaded {
            List {
                ForEach(Array(page.users.enumerated()), id: \.offset) { index, person in
                    Button { if person.id != session.store.selfID { open(person.id) } } label: { row(person) }
                        .buttonStyle(.plain)
                        .onAppear { if index == page.users.count - 1, let next = page.next { Task { await load(cursor: next) } } }
                }
                if let next = page.next {
                    // The next page did not come: why, and another try, not a spinner for good.
                    if error.isEmpty { ProgressView().frame(maxWidth: .infinity).id(next).onAppear { Task { await load(cursor: next) } } }
                    else { ListProblem(text: error) { Task { await load(cursor: next) } } }
                } else if page.partial, !error.isEmpty {
                    ListProblem(text: error) { Task { await load(cursor: nil) } }
                }
            }.listStyle(.plain).listSectionSeparator(.hidden)
        } else if !error.isEmpty {
            VStack(spacing: 10) {
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(Strings.Common.retry) { Task { await load(cursor: nil) } }.glassButton()
            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ person: Reactor) -> some View {
        let mine = person.id == session.store.selfID
        return HStack(spacing: 12) {
            // My own face as everywhere in the app: my name's initials and my photo.
            FriendsAvatar(name: mine ? session.current.name : person.name,
                          image: GroupAvatars.image(session.avatars.url(for: mine ? session.store.account : person.mobile_account_id)), size: 40, id: person.id)
            Text(mine ? Strings.Chat.you : person.name).lineLimit(1)
            Spacer()
            Text(person.emoji).font(.title3)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func load(cursor: String?) async {
        let key = self.key, emoji = self.emoji
        if pages[key]?.loading == true { return }
        pages[key, default: Page()].loading = true
        error = ""
        do {
            let page = try await session.store.reactors(messageID, emoji: emoji, cursor: cursor)
            var current = pages[key] ?? Page()
            current.users = (cursor == nil ? [] : current.users) + page.users
            current.next = page.next
            current.loaded = true; current.fresh = true; current.partial = false
            current.loading = false
            pages[key] = current
            error = ""
        } catch {
            pages[key]?.loading = false
            self.error = (error as? ChatError)?.message ?? Strings.Chat.reactorsFailed
        }
    }
}
