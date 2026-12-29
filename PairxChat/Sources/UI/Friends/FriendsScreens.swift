import SwiftUI
import UIKit

/// Parses a scanned QR string into a contact code / username, accepting Zeyt profile URLs (`https://zeyt.me/add/<code>`,
/// `pairx://add/<code>`) or a direct `@username`/code.
enum ContactQRParser {
    static func parse(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let code = FriendLink.parse(url) { return code }
        if trimmed.hasPrefix("@") {
            let norm = FriendsUsername.normalize(trimmed)
            return FriendsUsername.problem(norm) == nil ? norm : nil
        }
        return nil
    }
}

/// Sheet for adding a one-way contact by `@username`, contact code, or QR scan, with lookup preview and optional personal name & note.
struct FriendsAddSheet: View {
    @ObservedObject var model: FriendsPresentation
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var lookupResult: ContactLookupPerson?
    @State private var lookupError = ""
    @State private var lookingUp = false
    @State private var customName = ""
    @State private var note = ""
    @State private var savingNote = false
    @FocusState private var typing: Bool
    private var store: FriendsStore { model.store }

    private var nameValid: Bool { ContactsLimits.validCustomName(customName) }
    private var noteValid: Bool { ContactsLimits.validNote(note) }
    private var canSubmit: Bool {
        guard !store.busy, !lookingUp, !savingNote, nameValid, noteValid else { return false }
        if let person = lookupResult {
            return !person.isContact || customNameChanged(person) || noteChanged(person)
        }
        return FriendsCode.normalized(code) != nil
    }

    private func customNameChanged(_ person: ContactLookupPerson) -> Bool {
        ContactsLimits.normalizedCustomName(customName) != person.customName
    }
    private func noteChanged(_ person: ContactLookupPerson) -> Bool {
        ContactsLimits.normalizedNote(note) != person.note
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        TextField(Strings.Friends.nameOrCode, text: $code)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($typing)
                            .onSubmit { performLookup() }
                            .accessibilityLabel(Strings.Friends.nameOrCode)
                            .onChange(of: code) { value in
                                if value.count > FriendsCode.limit { code = String(value.prefix(FriendsCode.limit)) }
                                lookupError = ""
                                if lookupResult != nil { lookupResult = nil }
                            }
                        if lookingUp {
                            ProgressView()
                        } else if FriendsCode.normalized(code) != nil {
                            Button(Strings.Contacts.lookupAction) { performLookup() }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.friendsAccent)
                                .buttonStyle(.plain)
                        }
                    }
                    Button { scanQR() } label: {
                        Label(Strings.Contacts.scanQr, systemImage: "qrcode.viewfinder")
                            .foregroundStyle(Color.friendsAccent)
                    }
                }
                if let person = lookupResult {
                    Section {
                        HStack(spacing: 12) {
                            FriendsAvatar(name: person.name, image: model.image(for: person.id), size: 48, id: FriendsAvatar.chatID(account: person.id))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(person.name).font(.body.weight(.semibold)).lineLimit(1)
                                if let pub = person.publicName, !pub.isEmpty, pub != person.name {
                                    Text(Strings.Contacts.nameInApp(pub)).font(.footnote).foregroundStyle(Color.friendsMuted).lineLimit(1)
                                }
                                if let username = person.username, !username.isEmpty, "@" + username != person.name {
                                    Text("@" + username).font(.footnote).foregroundStyle(Color.friendsMuted).lineLimit(1)
                                }
                                if person.isContact {
                                    Text(Strings.Contacts.alreadyInContacts).font(.footnote.weight(.medium)).foregroundStyle(Color.friendsAccent)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                    }
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField(Strings.Contacts.personalNamePlaceholder, text: $customName)
                                .accessibilityLabel(Strings.Contacts.personalName)
                            counterRow(count: ContactsLimits.visibleCount(customName), limit: ContactsLimits.customName)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            ZStack(alignment: .topLeading) {
                                if note.isEmpty {
                                    Text(Strings.Contacts.notePlaceholder)
                                        .foregroundStyle(Color.friendsMuted.opacity(0.7))
                                        .padding(.top, 8)
                                        .allowsHitTesting(false)
                                }
                                TextEditor(text: $note)
                                    .frame(minHeight: 72)
                                    .scrollContentBackground(.hidden)
                                    .accessibilityLabel(Strings.Contacts.note)
                            }
                            counterRow(count: ContactsLimits.visibleCount(note), limit: ContactsLimits.note)
                        }
                    } header: {
                        Text(Strings.Contacts.addPersonalFields).textCase(nil)
                    } footer: {
                        Text(Strings.Contacts.personalNameFooter)
                    }
                }
                if !lookupError.isEmpty {
                    Section { Text(lookupError).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently) }
                }
                if !store.notice.isEmpty {
                    Section { Text(store.notice).accessibilityAddTraits(.updatesFrequently) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(Strings.Friends.add)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(Strings.Common.close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.busy || savingNote { ProgressView() }
                    else {
                        let label = lookupResult?.isContact == true ? Strings.Common.save : Strings.Contacts.addAction
                        CommitButton(label, action: submit).disabled(!canSubmit)
                    }
                }
            }
        }
        .pairxTint()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            store.clearNotice()
            if let pending = model.pendingAdd {
                code = pending
                model.pendingAdd = nil
                performLookup()
            } else {
                typing = true
            }
        }
        .onChange(of: store.added) { _ in
            dismiss()
        }
    }

    private func counterRow(count: Int, limit: Int) -> some View {
        HStack {
            Spacer()
            Text("\(count) / \(limit)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(count > limit ? .red : Color.friendsMuted)
        }
    }

    private func performLookup() {
        guard let normalized = FriendsCode.normalized(code), !lookingUp else { return }
        lookingUp = true
        lookupError = ""
        store.clearNotice()
        Task {
            do {
                let person = try await store.lookup(normalized)
                // The code was changed meanwhile: this person is not the one it names.
                guard FriendsCode.normalized(code) == normalized else { lookingUp = false; return }
                lookupResult = person
                customName = person.customName ?? ""
                note = person.note ?? ""
            } catch {
                lookupResult = nil
                lookupError = error.localizedDescription
            }
            lookingUp = false
        }
    }

    private func scanQR() {
        ScreenFront.whenFree { host in scan(from: host) }
    }
    private func scan(from host: UIViewController) {
        Task {
            do {
                guard let raw = try await AppQRScanController.scan(from: host, hint: Strings.Contacts.scanQrHint) else { return }
                guard let parsed = ContactQRParser.parse(raw) else {
                    lookupError = Strings.Contacts.scanQrInvalid
                    return
                }
                code = parsed
                performLookup()
            } catch {
                lookupError = error.localizedDescription
            }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        let cleanedName = ContactsLimits.normalizedCustomName(customName)
        let cleanedNote = ContactsLimits.normalizedNote(note)
        if let person = lookupResult {
            if person.isContact {
                savingNote = true
                Task {
                    defer { savingNote = false }
                    if let run = ChatRuntime.shared.friendAction {
                        do {
                            try await run(model.account, .note(account: person.id, customName: cleanedName, note: cleanedNote))
                            store.load()
                            dismiss()
                        } catch {
                            lookupError = (error as? ApiError)?.message ?? Strings.Contacts.saveFailed
                        }
                    } else {
                        store.saveNote(account: person.id, customName: cleanedName, note: cleanedNote)
                        dismiss()
                    }
                }
            } else {
                store.addAccount(person.id, customName: cleanedName, note: cleanedNote)
            }
        } else {
            store.add(code)
        }
    }
}

/// Sheet for editing a viewer-private personal name (max 64 visible chars) and note (max 500 visible chars) for any person.
struct ContactNoteEditorSheet: View {
    let account: String
    let publicName: String?
    let initialCustomName: String
    let initialNote: String
    let save: @MainActor (_ customName: String?, _ note: String?) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var customName: String
    @State private var note: String
    @State private var saving = false
    @State private var error = ""
    @State private var confirmDiscard = false
    @FocusState private var nameFocused: Bool

    init(account: String, publicName: String?, initialCustomName: String, initialNote: String,
         save: @escaping @MainActor (_ customName: String?, _ note: String?) async throws -> Void) {
        self.account = account
        self.publicName = publicName
        self.initialCustomName = initialCustomName
        self.initialNote = initialNote
        self.save = save
        _customName = State(initialValue: initialCustomName)
        _note = State(initialValue: initialNote)
    }

    private var nameCount: Int { ContactsLimits.visibleCount(customName) }
    private var noteCount: Int { ContactsLimits.visibleCount(note) }
    private var valid: Bool { ContactsLimits.validCustomName(customName) && ContactsLimits.validNote(note) }
    private var changed: Bool {
        ContactsLimits.normalizedCustomName(customName) != ContactsLimits.normalizedCustomName(initialCustomName)
            || ContactsLimits.normalizedNote(note) != ContactsLimits.normalizedNote(initialNote)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(publicName ?? Strings.Contacts.personalNamePlaceholder, text: $customName)
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .accessibilityLabel(Strings.Contacts.personalName)
                        HStack {
                            if let publicName, !publicName.isEmpty {
                                Text(Strings.Contacts.nameInApp(publicName)).font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(1)
                            }
                            Spacer()
                            Text("\(nameCount) / \(ContactsLimits.customName)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(nameCount > ContactsLimits.customName ? .red : Color.friendsMuted)
                        }
                    }
                } header: {
                    Text(Strings.Contacts.personalName).textCase(nil)
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        ZStack(alignment: .topLeading) {
                            if note.isEmpty {
                                Text(Strings.Contacts.notePlaceholder)
                                    .foregroundStyle(Color.friendsMuted.opacity(0.7))
                                    .padding(.top, 8)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $note)
                                .frame(minHeight: 110)
                                .scrollContentBackground(.hidden)
                                .accessibilityLabel(Strings.Contacts.note)
                        }
                        HStack {
                            Spacer()
                            Text("\(noteCount) / \(ContactsLimits.note)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(noteCount > ContactsLimits.note ? .red : Color.friendsMuted)
                        }
                    }
                } header: {
                    Text(Strings.Contacts.note).textCase(nil)
                } footer: {
                    Text(Strings.Contacts.personalNameFooter)
                }

                if !error.isEmpty {
                    Section { Text(error).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(Strings.Contacts.editTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Strings.Common.cancel) {
                        if changed { confirmDiscard = true } else { dismiss() }
                    }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else { CommitButton(Strings.Common.done, action: commit).disabled(!changed || !valid) }
                }
            }
            .confirmationDialog(Strings.Contacts.discardTitle, isPresented: $confirmDiscard, titleVisibility: .visible) {
                if valid { Button(Strings.Contacts.discardSave) { commit() } }
                Button(Strings.Contacts.discardDontSave, role: .destructive) { dismiss() }
                Button(Strings.Contacts.discardKeepEditing, role: .cancel) {}
            }
        }
        .pairxTint()
        .interactiveDismissDisabled(changed)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { nameFocused = true }
    }

    private func commit() {
        guard changed, valid, !saving else { return }
        saving = true
        error = ""
        let nextName = ContactsLimits.normalizedCustomName(customName)
        let nextNote = ContactsLimits.normalizedNote(note)
        Task {
            do {
                try await save(nextName, nextNote)
                dismiss()
            } catch {
                self.error = (error as? ApiError)?.message ?? (error as? ChatError)?.message ?? Strings.Contacts.saveFailed
                saving = false
            }
        }
    }
}

/// The optional username people can type instead of the 12-character code.
struct FriendsNameSheet: View {
    @ObservedObject var model: FriendsPresentation
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var removing = false
    @FocusState private var typing: Bool
    private var store: FriendsStore { model.store }
    private var current: String { store.document?.username ?? "" }
    init(model: FriendsPresentation) { self.model = model; _name = State(initialValue: model.store.document?.username ?? "") }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField(Strings.Username.example, text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                        .focused($typing).onSubmit(save).accessibilityLabel(Strings.Settings.username)
                        .onChange(of: name) { value in
                            if value.count > 21 { name = String(value.prefix(21)) }
                            store.clearNotice(); store.checkUsername(name)
                        }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let status = checkStatus {
                            Text(status.text).foregroundStyle(status.color).accessibilityAddTraits(.updatesFrequently)
                        }
                        Text(Strings.Username.rule)
                        Text(current.isEmpty ? Strings.Username.why : Strings.Username.releaseNote)
                        if !current.isEmpty, let date = store.document?.usernameChangeAt {
                            Text(Strings.Username.nextChange(Self.day(date)))
                        }
                    }
                }
                if !store.notice.isEmpty { Section { Text(store.notice).accessibilityAddTraits(.updatesFrequently) } }
                if !current.isEmpty { Section { Button(Strings.Username.remove, role: .destructive) { removing = true }.disabled(store.busy) } }
            }.scrollDismissesKeyboard(.interactively).navigationTitle(current.isEmpty ? Strings.Username.create : Strings.Username.change).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() }.disabled(store.busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        if store.busy { ProgressView() } else { CommitButton(Strings.Common.done, action: save).disabled(!savable) }
                    }
                }
        }.pairxTint().presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            .onAppear { store.clearNotice(); store.resetUsernameCheck(); typing = true }
            .onDisappear { store.resetUsernameCheck() }
            .onChange(of: store.named) { _ in dismiss() }
            .confirmationDialog(Strings.Username.removeQuestion(current), isPresented: $removing, titleVisibility: .visible) {
                Button(Strings.Study.remove, role: .destructive) { store.rename("") }
            } message: { Text(Strings.Username.removeNote) }
    }
    private var unchanged: Bool { let value = FriendsUsername.normalize(name); return value.isEmpty || value == current }
    private var savable: Bool {
        guard !unchanged, store.usernameCheck.name == FriendsUsername.normalize(name) else { return false }
        return store.usernameCheck.allowsSaving
    }
    private var checkStatus: (text: String, color: Color)? {
        guard let text = store.usernameCheck.text, store.usernameCheck.name == FriendsUsername.normalize(name) else { return nil }
        switch store.usernameCheck {
        case .available: return (text, .green)
        case .taken, .invalid: return (text, .red)
        default: return (text, Color.friendsMuted)
        }
    }
    private func save() { guard savable, !store.busy else { return }; store.rename(name) }
    private static func day(_ seconds: Double) -> String {
        Date.formatter("d MMMM").string(from: Date(timeIntervalSince1970: seconds))
    }
}

/// A contact's page: the unified person page (PersonProfile), wired to this contacts screen's store.
struct FriendsProfileScreen: UIViewControllerRepresentable {
    @ObservedObject var model: FriendsPresentation
    /// Their account and the name the list shows.
    let id: String
    let name: String
    let close: () -> Void

    final class Coordinator { var person: PersonProfile? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> PairxProfileController {
        let controller = PairxProfileController()
        guard let session = ChatRuntime.shared.session, session.store.account == model.account else {
            let store = model.store, id = id, close = close
            controller.onAction = { action, _, _ in
                switch action {
                case "back": close()
                case "addFriend": store.addAccount(id)
                case "removeFriend": store.remove(id)
                default: break
                }
            }
            controller.apply(fallback)
            return controller
        }
        let contact = model.store.document?.friends.first { $0.id == id }
        let person = PersonProfile(session: session, known: .init(user: FriendsAvatar.chatID(account: id), account: id, name: name, username: contact?.username))
        let store = model.store, model = model
        person.close = close
        person.openChat = { [weak controller] then in
            if let nav = controller?.navigationController, let open = ChatRuntime.shared.openChatIn { open(nav, then) } else { model.openChat(then) }
        }
        person.runFriendship = { change in
            switch change {
            case .remove(let account): store.remove(account)
            case .add(let code, let cn, let nt): store.add(code, customName: cn, note: nt)
            case .addAccount(let account, let cn, let nt): store.addAccount(account, customName: cn, note: nt)
            case .note(let account, let cn, let nt): store.saveNote(account: account, customName: cn, note: nt)
            case .username(let name): store.rename(name)
            }
        }
        person.friendship = { account in Self.friendship(store, account) }
        person.onChange = { [weak controller, weak person] in if let person { controller?.apply(person.snapshot()) } }
        controller.onAction = { [weak person] action, messageID, text in person?.handle(action, messageID, text) }
        context.coordinator.person = person
        controller.apply(person.snapshot())
        Task { @MainActor in person.load() }
        return controller
    }

    func updateUIViewController(_ controller: PairxProfileController, context: Context) {
        controller.apply(context.coordinator.person?.snapshot() ?? fallback)
    }

    /// How the contacts list has them now (strictly one-way: "friend" = in contacts, "none" = not in contacts).
    private static func friendship(_ store: FriendsStore, _ account: String) -> (relation: String, busy: Bool, notice: String) {
        let contact = store.document?.friends.first { $0.id == account }
        return (contact != nil ? "friend" : "none", store.busy, store.notice)
    }

    private var fallback: PairxProfileSnapshot {
        let state = Self.friendship(model.store, id)
        let contact = model.store.document?.friends.first { $0.id == id }
        let savedNote = model.store.note(for: id)
        var snap = PairxProfileSnapshot(account: model.account, peer: id, dark: model.dark, name: contact?.name ?? name, avatar_url: model.store.avatar(for: id),
                                        status: state.relation == "friend" ? Strings.Profile.isFriend : "", online: false, bio: "", group: "", friend: state.relation,
                                        friendActions: true, canMessage: false, busy: state.busy, notice: state.notice, chat: nil, mediaTicket: "")
        snap.username = contact?.username
        snap.publicName = contact?.publicName
        snap.customName = savedNote?.customName ?? contact?.customName
        snap.note = savedNote?.note ?? contact?.note
        snap.canEditNote = true
        return snap
    }
}
