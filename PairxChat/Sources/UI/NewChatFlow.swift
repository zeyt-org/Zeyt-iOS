import SwiftUI

/// The people a new chat or group offers before anything is typed: friends who use the
/// chat and the people of my personal dialogs, by name.
enum KnownPeople {
    @MainActor static func list(_ session: ChatSession, contacts: [Person]) -> [Person] {
        let store = session.store
        let dialogs = store.conversations.filter { !$0.isGroup && !$0.is_saved && !$0.blocked && !$0.isRequest && !$0.peer_id.isEmpty && $0.peer_id != store.selfID }
            .map { Person(id: $0.peer_id, name: $0.name, mobile_account_id: $0.mobile_account_id, username: $0.username, public_name: $0.public_name) }
        var seen = Set<String>()
        return (contacts + dialogs).filter { seen.insert($0.id).inserted }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }
    /// Whether a known person matches what is typed: by personal name, Zeyt name or username.
    static func matches(_ person: Person, _ term: String) -> Bool {
        term.isEmpty || person.name.localizedCaseInsensitiveContains(term) || (person.public_name ?? "").localizedCaseInsensitiveContains(term) || (person.username ?? "").localizedCaseInsensitiveContains(term)
    }
}

/// A person in a list of people to write to or to add: avatar, name and the username under it.
struct PersonRow: View {
    let session: ChatSession
    let person: Person
    var body: some View {
        HStack(spacing: 14) {
            FriendsAvatar(name: person.name, image: GroupAvatars.image(session.avatars.url(for: person.mobile_account_id)), size: 40, id: person.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).lineLimit(1)
                // The name may already be the username (someone who hides their name): then it is not repeated.
                if let username = person.username, "@" + username != person.name {
                    Text("@" + username).font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }.contentShape(Rectangle())
    }
}

/// «Новый чат»: a new group and a new community first, then friends and the people of my
/// dialogs, and below them anyone found by the beginning of the username. A group is created in the same sheet; a community
/// over the chats, as its pages open.
struct NewChatFlow: View {
    let session: ChatSession
    /// «Создать сообщество»: the sheet closes and the community's first step opens.
    var community: (() -> Void)? = nil
    /// The person picked to write to, or nil when the sheet only closes (cancelled, or a group was made and opened).
    let close: (Person?) -> Void
    @State private var query = ""
    @State private var found: [Person] = []
    @State private var contacts: [Person] = []
    @State private var searching = false
    @State private var error = ""
    @State private var creatingGroup = false

    private var term: String { query.trimmingCharacters(in: .whitespaces) }
    private var known: [Person] {
        let me = session.store.selfID
        let people = KnownPeople.list(session, contacts: contacts).filter { $0.id != me && KnownPeople.matches($0, term) }
        // Found by name among the people I know, but not in the list yet (a friend without a dialog, say).
        let more = found.filter { person in person.global != true && person.id != me && !people.contains { $0.id == person.id } }
        return people + more
    }
    /// Found by the beginning of the username: people I do not know yet.
    private var global: [Person] {
        found.filter { person in person.global == true && person.id != session.store.selfID && !known.contains { $0.id == person.id } }
    }

    var body: some View {
        if creatingGroup {
            NewGroupFlow(session: session, back: { withAnimation { creatingGroup = false } }) { close(nil) }
                .transition(.move(edge: .trailing))
        } else {
            NavigationStack {
                List {
                    if term.isEmpty, session.store.groupsSupported {
                        Section {
                            Button { withAnimation { creatingGroup = true } } label: {
                                Label { Text(Strings.NewChat.createGroup) } icon: { PairxGlyph.image("pairx.groups", size: 17) }.foregroundStyle(Color.friendsAccent)
                            }
                            if let community, session.store.spacesSupported {
                                Button { community() } label: {
                                    Label { Text(Strings.Empty.createCommunity) } icon: { PairxGlyph.image("pairx.communities", size: 17) }.foregroundStyle(Color.friendsAccent)
                                }
                            }
                        }
                    }
                    Section {
                        ForEach(known, id: \.id) { person in
                            Button { close(person) } label: { PersonRow(session: session, person: person) }.buttonStyle(.plain)
                        }
                    } header: {
                        if !known.isEmpty { Text(Strings.NewChat.known) }
                    } footer: {
                        if searching && global.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                        else if !error.isEmpty { Text(error) }
                        else if known.isEmpty && global.isEmpty {
                            Text(term.count < 2 ? Strings.NewChat.hint : Strings.NewChat.nobody)
                        }
                    }
                    if !global.isEmpty {
                        Section(Strings.ChatList.sectionGlobal) {
                            ForEach(global, id: \.id) { person in
                                Button { close(person) } label: { PersonRow(session: session, person: person) }.buttonStyle(.plain)
                            }
                        }
                    }
                }.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.NewChat.prompt)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .task(id: query) { await search() }
                    .onAppear { if contacts.isEmpty { contacts = session.store.knownContacts } }
                    .task { if let fresh = try? await session.store.contacts() { contacts = fresh } }
                    .navigationTitle(Strings.Chat.newChat).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { close(nil) } } }
            }.pairxTint()
        }
    }

    private func search() async {
        error = ""
        let term = self.term
        guard term.count >= 2 else { found = []; searching = false; return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        searching = true
        do { let people = try await session.store.findPeople(term); if !Task.isCancelled { found = people } }
        catch { if !Task.isCancelled { self.error = GroupInfoModel.message(error) } }
        if !Task.isCancelled { searching = false }
    }
}
