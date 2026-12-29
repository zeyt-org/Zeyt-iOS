import Foundation

/// Owns the one-way contacts list, personal notes and the change in flight. Auth and the shell's copy stay in the host.
@MainActor final class FriendsStore {
    typealias Request = @MainActor (FriendsCall) async throws -> Data
    var onChange: (() -> Void)?
    private(set) var document: FriendsDocument? { didSet { if let document, !preview { memory?.keep(document, Self.memoryKey) } } }
    /// Where the list stays between openings of the screen: the next one starts from it, not from a spinner.
    var memory: ScreenMemory? { didSet { if document == nil, !preview, let kept = memory?.recall(Self.memoryKey, as: FriendsDocument.self) { document = named(kept) } } }
    private static let memoryKey = "friends"
    /// The list the shell has read already (AppPersonal), in the form `.list` answers: the first opening starts from it.
    static func seed(_ data: Data, in memory: ScreenMemory) {
        if let document = try? FriendsDocument.decode(data) { memory.keep(document, memoryKey) }
    }
    /// The app's photos of people (AvatarCache), which outlive this screen; without them the store asks for its own.
    var photos: (@MainActor (String) -> String?)?
    private(set) var loading = false
    private(set) var busy = false
    private(set) var error: String?
    private(set) var notice = ""
    /// Counts added contacts, so the sheet closes only after the server accepted it.
    private(set) var added = 0
    /// Counts saved usernames, so the editor closes only after the name was really stored.
    private(set) var named = 0
    /// Whether the name being typed is free.
    private(set) var usernameCheck: UsernameCheck = .idle
    private var checkTask: Task<Void, Never>?
    /// The pause after the last keystroke before the server is asked; tests shorten it.
    var checkDelay: UInt64 = 300_000_000
    private(set) var active = false
    private(set) var selectedID: String?
    private var avatars: [String: String?] = [:]
    private var avatarRequests = Set<String>()
    private var scenario: String
    let preview: Bool
    private let request: Request
    private var task: Task<Void, Never>?
    private var generation = UUID()
    /// The personal names the chat opened (ChatStore+PersonalNames.swift): the server's document has none.
    var names: (@MainActor () -> [String: PersonNote])? { didSet { renamed() } }
    private func named(_ value: FriendsDocument) -> FriendsDocument { names.map { value.named($0()) } ?? value }
    private func renamed() {
        guard let names, let document else { return }
        let next = document.named(names())
        if next != document { self.document = next; onChange?() }
    }
    init(preview: Bool, scenario: String, request: @escaping Request) {
        self.preview = preview; self.scenario = scenario; self.request = request
        // A new photo of someone (realtime/src/profiles.rs): asked again the next time the screen shows them.
        profiles = NotificationCenter.default.addObserver(forName: .pairxProfileChanged, object: nil, queue: .main) { [weak self] note in
            guard let account = note.userInfo?["account"] as? String else { return }
            MainActor.assumeIsolated { self?.forgetAvatar(account) }
        }
        contactsChanged = NotificationCenter.default.addObserver(forName: .pairxContactsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.active == true, self?.preview == false { self?.load() } }
        }
        namesChanged = NotificationCenter.default.addObserver(forName: .pairxPersonalNamesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.renamed() }
        }
    }
    private var namesChanged: NSObjectProtocol?
    private var profiles: NSObjectProtocol?
    private var contactsChanged: NSObjectProtocol?
    func forgetAvatar(_ id: String) {
        guard avatars.removeValue(forKey: id) != nil else { return }
        onChange?()
    }
    var selected: FriendsFriend? { document?.friends.first { $0.id == selectedID } }
    func note(for account: String) -> PersonNote? { document?.notes.first { $0.id == account } }
    func setActive(_ value: Bool) {
        guard active != value else { return }; active = value
        if value { load() } else { cancel(); onChange?() }
    }
    func setScenario(_ value: String) {
        guard scenario != value else { return }; scenario = value
        document = nil; notice = ""; selectedID = nil; load()
    }
    func open(_ id: String) {
        guard document?.friends.contains(where: { $0.id == id }) == true else { return }
        notice = ""; selectedID = id; onChange?()
    }
    func close() { guard selectedID != nil else { return }; selectedID = nil; onChange?() }
    func clearNotice() { guard !notice.isEmpty else { return }; notice = ""; onChange?() }
    /// Called as the name is typed: a rule it breaks is shown at once; a name of the right form is asked about after a
    /// short pause, and an answer about a name no longer in the field is dropped.
    func checkUsername(_ typed: String) {
        checkTask?.cancel(); checkTask = nil
        let name = FriendsUsername.normalize(typed)
        let next: UsernameCheck
        if name.isEmpty || name == (document?.username ?? "") { next = .idle }
        else if let problem = FriendsUsername.problem(name) { next = .invalid(name, problem) }
        else { next = .checking(name) }
        if usernameCheck != next { usernameCheck = next; onChange?() }
        guard case .checking = next else { return }
        if preview {
            usernameCheck = FriendsDemo.takenNames.contains(name) ? .taken(name) : .available(name); onChange?(); return
        }
        checkTask = Task { [weak self, request, checkDelay] in
            try? await Task.sleep(nanoseconds: checkDelay)
            guard !Task.isCancelled else { return }
            let result: UsernameCheck
            do {
                let data = try await request(.checkUsername(name))
                let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                switch reply?["status"] as? String {
                case "available": result = .available(name)
                case "taken": result = .taken(name)
                case "invalid": result = .invalid(name, reply?["message"] as? String ?? Strings.Username.unavailable)
                case "unchanged": result = .idle
                default: result = .unknown(name)
                }
            } catch { result = .unknown(name) }
            guard !Task.isCancelled, let self, self.usernameCheck == .checking(name) else { return }
            self.usernameCheck = result; self.onChange?()
        }
    }
    func resetUsernameCheck() { checkTask?.cancel(); checkTask = nil; if usernameCheck != .idle { usernameCheck = .idle; onChange?() } }
    private func cancel() { generation = UUID(); task?.cancel(); task = nil; loading = false }
    private func reconcile() { if selectedID != nil && selected == nil { selectedID = nil } }
    func load() {
        cancel(); error = nil
        guard active else { onChange?(); return }
        if preview {
            // Demo changes live in this document; a refresh must not bring removed people back.
            if scenario == "error" { error = Strings.Friends.notUpdated }
            else if document == nil { document = FriendsDemo.document(empty: scenario == "empty") }
            onChange?(); return
        }
        loading = true; onChange?(); let token = generation
        task = Task { [weak self, request] in
            do {
                let data = try await request(.list); try Task.checkCancellation()
                let value = try FriendsDocument.decode(data)
                guard let self, self.active, token == self.generation else { return }
                self.document = self.named(value); self.loading = false; self.reconcile(); self.onChange?()
            } catch {
                guard let self, self.active, token == self.generation, !Task.isCancelled else { return }
                self.loading = false; self.error = error.localizedDescription; self.onChange?()
            }
        }
    }
    /// Looks up a person by `@username` or contact code before adding them (preview in Add Contact sheet).
    func lookup(_ code: String) async throws -> ContactLookupPerson {
        guard let normalized = FriendsCode.normalized(code) else {
            throw FriendsFailure.message(Strings.Contacts.lookupNotFound)
        }
        if preview {
            if let found = FriendsDemo.lookup(normalized, in: document ?? FriendsDemo.document()) { return found }
            throw FriendsFailure.message(Strings.Contacts.lookupNotFound)
        }
        return try ContactLookupPerson.decode(try await request(.lookup(normalized)))
    }
    func add(_ code: String, customName: String? = nil, note: String? = nil) {
        if let value = FriendsCode.normalized(code) { change(.add(value, customName: customName, note: note)) }
    }
    /// Someone whose account is known (a person's profile or lookup preview).
    func addAccount(_ id: String, customName: String? = nil, note: String? = nil) {
        change(.addAccount(id, customName: customName, note: note))
    }
    func remove(_ id: String) { change(.remove(id)) }
    func saveNote(account: String, customName: String?, note: String?) {
        change(.note(account: account, customName: customName, note: note))
    }
    /// An empty name removes it. A name of the wrong form is explained here and never sent.
    func rename(_ value: String) {
        let name = FriendsUsername.normalize(value)
        if !name.isEmpty, let problem = FriendsUsername.problem(name) { notice = problem; onChange?(); return }
        change(.username(name))
    }
    /// One change at a time and never repeated on its own: after a failure the list is read again instead.
    private func change(_ value: FriendsChange) {
        guard !busy else { return }
        notice = ""
        if preview {
            guard let current = document else { return }
            document = FriendsDemo.apply(value, to: current)
            switch value {
            case .add, .addAccount: notice = Strings.Contacts.demoAddedNotice; added += 1
            case .remove: notice = Strings.Contacts.removed
            case .note: notice = Strings.Contacts.demoNoteNotice
            case .username(let name): notice = name.isEmpty ? "" : FriendsDemo.nameNotice; named += 1
            }
            reconcile(); onChange?(); return
        }
        busy = true; onChange?()
        Task { [weak self, request] in
            do {
                let data = try await request(.change(value))
                guard let self else { return }
                self.cancel(); self.error = nil
                if case .note(let account, let customName, let noteText) = value {
                    self.applyLocalNote(account: account, customName: customName, note: noteText)
                    self.busy = false; self.notice = Strings.Common.saved
                } else {
                    let document = try FriendsDocument.decode(data)
                    self.document = self.named(document); self.busy = false
                    switch value {
                    case .add, .addAccount: self.notice = Strings.Contacts.added; self.added += 1
                    case .remove: self.notice = Strings.Contacts.removed
                    case .username: self.notice = Strings.Common.saved; self.named += 1
                    case .note: self.notice = Strings.Common.saved
                    }
                }
                self.reconcile(); self.onChange?()
            } catch {
                guard let self else { return }
                self.busy = false
                if !(error is CancellationError) { self.notice = error.localizedDescription }
                self.onChange?()
                if self.active { self.load() }
            }
        }
    }
    private func applyLocalNote(account: String, customName: String?, note: String?) {
        guard var doc = document else { return }
        let cleanedName = customName.flatMap(ContactsLimits.normalizedCustomName)
        let cleanedNote = note.flatMap(ContactsLimits.normalizedNote)
        doc.notes.removeAll { $0.id == account }
        if cleanedName != nil || cleanedNote != nil {
            doc.notes.append(PersonNote(id: account, customName: cleanedName, note: cleanedNote, updatedAt: Date().timeIntervalSince1970))
        }
        if let idx = doc.friends.firstIndex(where: { $0.id == account }) {
            let pub = doc.friends[idx].publicName ?? doc.friends[idx].name
            let shown = cleanedName ?? pub
            doc.friends[idx] = FriendsFriend(id: doc.friends[idx].id, name: shown, publicName: pub, username: doc.friends[idx].username,
                                             customName: cleanedName, note: cleanedNote, createdAt: doc.friends[idx].createdAt)
        }
        document = doc
    }
    /// A photo is requested once per person, even when the request fails: the screen then keeps the initials.
    func avatar(for id: String) -> String? {
        if let photos { return photos(id) }
        if let known = avatars[id] { return known }
        guard active, !preview, !avatarRequests.contains(id) else { return nil }
        avatarRequests.insert(id)
        Task { [weak self, request] in
            struct Wire: Decodable { let avatar: String? }
            let data = try? await request(.avatar(id))
            guard let self else { return }
            let value = data.flatMap { try? JSONDecoder().decode(Wire.self, from: $0) }?.avatar
            self.avatarRequests.remove(id); self.avatars.updateValue(value, forKey: id)
            if value != nil { self.onChange?() }
        }
        return nil
    }
}
