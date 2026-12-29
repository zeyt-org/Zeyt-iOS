import Foundation

/// Fixtures are created only in preview. They never invoke the session bridge.
enum FriendsDemo {
    /// What the screen says about the demonstration is the interface's, in its language.
    static var notice: String { Strings.Contacts.demoAddedNotice }
    static var nameNotice: String { Strings.Friends.demoNameNotice }
    /// Names the demonstration treats as taken, so its editor shows both answers.
    static let takenNames: Set<String> = ["alexander", "maria", "daniil", "ivan_ivanov"]

    /// Directory of demo people that lookup / add-by-code can find.
    static let directory: [(id: String, publicName: String, username: String?, code: String)] = [
        ("demo-1", "Adam", "adam", "demo-adam"),
        ("demo-2", "John", "john", "demo-john"),
        ("demo-3", "Ethan", "ethan", "demo-ethan"),
        ("demo-4", "Ryan", "rdev", "demo-ryan"),
        ("demo-5", "Noah", "noah", "demo-noah"),
    ]

    static func document(empty: Bool = false) -> FriendsDocument {
        let contacts: [FriendsFriend] = empty ? [] : [
            FriendsFriend(id: "demo-1", name: "Adam (Design)", publicName: "Adam", username: "adam", customName: "Adam (Design)", note: "Works on iOS layouts, prefers short voice notes."),
            FriendsFriend(id: "demo-2", name: "John", publicName: "John", username: "john"),
            FriendsFriend(id: "demo-3", name: "Ethan", publicName: "Ethan", username: "ethan"),
        ]
        let notes: [PersonNote] = empty ? [] : [
            PersonNote(id: "demo-1", customName: "Adam (Design)", note: "Works on iOS layouts, prefers short voice notes."),
            PersonNote(id: "demo-5", customName: "Noah · Lab", note: "Met at the audio workshop."),
        ]
        return FriendsDocument(code: "demo-self", username: nil, usernameChangeAt: nil, friends: contacts, notes: notes)
    }

    static func lookup(_ code: String, in document: FriendsDocument) -> ContactLookupPerson? {
        let needle = FriendsUsername.normalize(code)
        guard let hit = directory.first(where: { $0.username == needle || $0.code == needle || $0.id == needle }) else { return nil }
        let note = document.notes.first { $0.id == hit.id }
        let isContact = document.friends.contains { $0.id == hit.id }
        let shown = note?.customName ?? hit.publicName
        return ContactLookupPerson(id: hit.id, name: shown, publicName: hit.publicName, username: hit.username,
                                   isContact: isContact, customName: note?.customName, note: note?.note)
    }

    static func apply(_ change: FriendsChange, to document: FriendsDocument) -> FriendsDocument {
        var value = document
        switch change {
        case .add(let code, let customName, let note):
            if let found = lookup(code, in: value) {
                value = apply(.addAccount(found.id, customName: customName, note: note), to: value)
            }
        case .addAccount(let id, let customName, let note):
            let cleanedName = customName.flatMap(ContactsLimits.normalizedCustomName)
            let cleanedNote = note.flatMap(ContactsLimits.normalizedNote)
            if customName != nil || note != nil {
                value = apply(.note(account: id, customName: cleanedName, note: cleanedNote), to: value)
            }
            if !value.friends.contains(where: { $0.id == id }) {
                let dir = directory.first { $0.id == id }
                let savedNote = value.notes.first { $0.id == id }
                let pub = dir?.publicName ?? id
                let shown = savedNote?.customName ?? pub
                value.friends.append(FriendsFriend(id: id, name: shown, publicName: pub, username: dir?.username,
                                                   customName: savedNote?.customName, note: savedNote?.note))
            }
        case .remove(let id):
            value.friends.removeAll { $0.id == id }
        case .note(let account, let customName, let note):
            let cleanedName = customName.flatMap(ContactsLimits.normalizedCustomName)
            let cleanedNote = note.flatMap(ContactsLimits.normalizedNote)
            value.notes.removeAll { $0.id == account }
            if cleanedName != nil || cleanedNote != nil {
                value.notes.append(PersonNote(id: account, customName: cleanedName, note: cleanedNote, updatedAt: Date().timeIntervalSince1970))
            }
            if let idx = value.friends.firstIndex(where: { $0.id == account }) {
                let pub = value.friends[idx].publicName ?? value.friends[idx].name
                let shown = cleanedName ?? pub
                value.friends[idx] = FriendsFriend(id: account, name: shown, publicName: pub, username: value.friends[idx].username,
                                                   customName: cleanedName, note: cleanedNote, createdAt: value.friends[idx].createdAt)
            }
        case .username(let name):
            value.username = name.isEmpty ? nil : name
        }
        return value
    }
}
