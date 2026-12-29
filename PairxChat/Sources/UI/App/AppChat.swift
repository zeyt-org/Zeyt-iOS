import SwiftUI

/// The chat tab in the native shell. The chat itself is unchanged: it still asks for its ticket and avatars through `onSessionRequest`, and Swift answers where JavaScript used to.
struct AppChat: UIViewControllerRepresentable {
    let config: ChatHostConfig
    func makeUIViewController(context: Context) -> ChatHostController { ChatHostController() }
    func updateUIViewController(_ controller: ChatHostController, context: Context) {
        controller.attach(ChatRuntime.shared.session(for: config)); controller.render()
    }
}
/// The friends screen presented by the native shell.
struct AppFriends: View {
    @StateObject private var holder: Holder
    @MainActor final class Holder: ObservableObject {
        let model: FriendsPresentation
        init(personal: AppPersonal, account: String, preview: Bool, dark: Bool, add: String? = nil, remembers: Bool = true, close: @escaping () -> Void, openChat: @escaping (@escaping () -> Void) -> Void) {
            let store = FriendsStore(preview: preview, scenario: "data") { [weak personal] call in
                guard let personal else { throw CancellationError() }
                return try await personal.friendsRequest(call)
            }
            // Personal names are opened by the chat, which holds the keys of protected chats (ChatStore+PersonalNames.swift).
            if !preview { store.names = { ChatRuntime.shared.session?.store.notes ?? [:] } }
            // Opened again, the screen starts from the list and the photos it had: it asks for them anew behind that.
            if !preview, let session = ChatRuntime.shared.session, session.config.account == account {
                if remembers {
                    // Opened for the first time too: what the shell read last, at launch or after a change.
                    if let known = personal.contactsDocument { FriendsStore.seed(known, in: session.store.memory) }
                    store.memory = session.store.memory
                }
                store.photos = { [weak session] in session?.avatars.url(for: $0) }
            }
            model = FriendsPresentation(store: store, account: account, dark: dark, close: close)
            model.openChat = openChat
            model.pendingAdd = add
            store.setActive(true)
        }
    }
    /// The theme of the moment: the screen follows a change made while it is open (the system's at sunset).
    private let dark: Bool
    /// A page of the profile's stack rather than a screen over everything (FriendsRoot.embedded).
    private let embedded: Bool
    init(personal: AppPersonal, account: String, preview: Bool, dark: Bool, embedded: Bool = false, add: String? = nil, close: @escaping () -> Void,
         openChat: @escaping (@escaping () -> Void) -> Void = { $0() }) {
        _holder = StateObject(wrappedValue: Holder(personal: personal, account: account, preview: preview, dark: dark, add: add, close: close, openChat: openChat))
        self.dark = dark
        self.embedded = embedded
    }
    var body: some View {
        // As a page it also disappears under a friend's profile pushed over it, which still needs the store, and comes back.
        FriendsRoot(model: holder.model, embedded: embedded)
            .onAppear { holder.model.store.setActive(true) }
            .onDisappear { if !embedded || holder.model.store.selected == nil { holder.model.store.setActive(false) } }
            .onChange(of: dark) { holder.model.dark = $0 }
    }
}
/// The username editor the profile opens: the friends screen's sheet over a friends store of its own, so a new name
/// goes through `AppPersonal` exactly as it did from the friends screen.
struct AppUsername: View {
    @StateObject private var holder: AppFriends.Holder
    private let dark: Bool
    private let personal: AppPersonal
    private let preview: Bool
    init(personal: AppPersonal, account: String, preview: Bool, dark: Bool) {
        _holder = StateObject(wrappedValue: AppFriends.Holder(personal: personal, account: account, preview: preview, dark: dark, remembers: false, close: {}, openChat: { $0() }))
        self.dark = dark; self.personal = personal; self.preview = preview
    }
    var body: some View {
        // The demonstration has no server to answer through AppPersonal: the profile takes the new name from the sheet.
        AppUsernameContent(model: holder.model, named: { [personal, preview] name in if preview { personal.previewUsername(name) } })
            .onDisappear { holder.model.store.setActive(false) }
            .onChange(of: dark) { holder.model.dark = $0 }
    }
}
/// The sheet waits for the list, so that it starts from the name the person already has.
private struct AppUsernameContent: View {
    @ObservedObject var model: FriendsPresentation
    let named: (String?) -> Void
    var body: some View {
        if model.store.document != nil {
            FriendsNameSheet(model: model).onChange(of: model.store.named) { _ in named(model.store.document?.username) }
        }
        else {
            Group {
                if let error = model.store.error { FriendsErrorView(message: error) { model.store.load() }.padding(20) } else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.friendsBackground)
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }
}
