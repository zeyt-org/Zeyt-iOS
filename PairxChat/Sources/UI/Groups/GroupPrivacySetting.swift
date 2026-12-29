import Combine
import SwiftUI

/// A privacy value as the chat's store has it now: a choice the server refuses goes back on the screen too, and without a
/// connection it is shown but cannot be changed. The demonstration keeps its own.
@MainActor private final class StorePrivacy: ObservableObject {
    @Published private(set) var value: String?
    @Published private(set) var connected = true
    private let read: (@MainActor (ChatStore) -> String?)?
    private weak var store: ChatStore?
    private var unobserve: (() -> Void)?

    init(preview: Bool, read: @escaping @MainActor (ChatStore) -> String?) {
        self.read = preview ? nil : read
        guard !preview else { value = "everyone"; return }
        store = ChatRuntime.shared.session?.store
        refresh()
        unobserve = store?.observe { [weak self] in self?.refresh() }
    }
    deinit { MainActor.assumeIsolated { unobserve?() } }

    private func refresh() {
        guard let store, let read else { return }
        let now = read(store)
        if now != value { value = now }
        if store.connected != connected { connected = store.connected }
    }
    /// The store shows the choice at once and takes it back if it has to; `refresh` follows it.
    func choose(_ choice: String, _ set: @MainActor (ChatStore) -> Void) {
        guard read != nil else { value = choice; return }
        guard let store else { return }
        set(store)
        refresh()
    }
    func load(_ work: @MainActor (ChatStore) async -> Void) async {
        guard read != nil, value == nil, let store else { return }
        await work(store)
        refresh()
    }
}

/// Who may add me to groups (`users.group_privacy`). Like the other messenger switches, it belongs
/// to the chat session and is changed only while the chat is connected; the gateway checks it on every addition.
struct GroupPrivacySetting: View {
    let preview: Bool
    @StateObject private var setting: StorePrivacy
    // Read when the screen is built: with nothing to show the group never appears, so `onAppear` would not run.
    init(preview: Bool) {
        self.preview = preview
        _setting = StateObject(wrappedValue: StorePrivacy(preview: preview) { ChatStore.canonicalPrivacy($0.groupPrivacy) })
    }

    var body: some View {
        Group {
            if let value = setting.value {
                let isContacts = value == "contacts" || value == "friends"
                ProfileGroup(footer: isContacts ? Strings.Privacy.groupsFriendsNote : Strings.Privacy.groupsEveryoneNote) {
                    ProfileCell {
                        Picker(Strings.Privacy.whoGroups, selection: Binding(get: { isContacts ? "contacts" : value }, set: { choice in
                            setting.choose(choice) { $0.setGroupPrivacy(choice) }
                        })) {
                            Text(Strings.Privacy.everyone).tag("everyone")
                            Text(Strings.Privacy.friends).tag("contacts")
                        }
                        .disabled(!setting.connected)
                    }
                }
            }
        }
    }
}

/// «Кто может мне писать»: everyone, or my contacts (others go to Message Requests).
struct MessagePrivacySetting: View {
    let preview: Bool
    @StateObject private var setting: StorePrivacy
    init(preview: Bool) {
        self.preview = preview
        _setting = StateObject(wrappedValue: StorePrivacy(preview: preview) { ChatStore.canonicalPrivacy($0.messagePrivacy) })
    }

    var body: some View {
        Group {
            if let value = setting.value {
                let isContacts = value == "contacts" || value == "friends"
                ProfileGroup(footer: isContacts ? Strings.Privacy.messagesFriendsNote : Strings.Privacy.messagesEveryoneNote) {
                    ProfileCell {
                        Picker(Strings.Privacy.whoMessages, selection: Binding(get: { isContacts ? "contacts" : value }, set: { choice in
                            setting.choose(choice) { $0.setMessagePrivacy(choice) }
                        })) {
                            Text(Strings.Privacy.everyone).tag("everyone")
                            Text(Strings.Privacy.friends).tag("contacts")
                        }
                        .disabled(!setting.connected)
                    }
                }
            }
        }
    }
}

/// «Кто может мне звонить»: read when the screen opens, where the server has calls;
/// the calls service refuses the others' calls with «не принимает звонки».
struct CallPrivacySetting: View {
    let preview: Bool
    @StateObject private var setting: StorePrivacy
    init(preview: Bool) {
        self.preview = preview
        _setting = StateObject(wrappedValue: StorePrivacy(preview: preview) { $0.callPrivacy.map(CallPrivacy.canonical) })
    }

    var body: some View {
        VStack(spacing: 0) {
            if let value = setting.value {
                let isContacts = value == "contacts" || value == "friends"
                ProfileGroup(footer: isContacts ? Strings.Privacy.callsFriendsNote
                             : value == "nobody" ? Strings.Privacy.callsNobodyNote : Strings.Privacy.callsEveryoneNote) {
                    ProfileCell {
                        Picker(Strings.Privacy.whoCalls, selection: Binding(get: { isContacts ? "contacts" : value }, set: { choice in
                            setting.choose(choice) { $0.setCallPrivacy(choice) }
                        })) {
                            Text(Strings.Privacy.everyone).tag("everyone")
                            Text(Strings.Privacy.friends).tag("contacts")
                            Text(Strings.Privacy.nobody).tag("nobody")
                        }
                        .disabled(!setting.connected)
                    }
                }
            }
        }
        // Nothing shows until the server answers: the stack is there, empty, to ask it.
        .task {
            await setting.load { await $0.loadCallPrivacy() }
        }
    }
}
