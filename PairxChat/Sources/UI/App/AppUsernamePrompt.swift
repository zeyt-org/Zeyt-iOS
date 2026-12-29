import SwiftUI

/// Asks for a username: after a sign-up until one is chosen, and once, with «Позже», for an older
/// account without one. The field starts with a free name made from the person's name or address, so most people only
/// tap «Готово». The name is saved through `AppPersonal` like the profile's editor saves it, so the profile shows it at once.
@MainActor final class AppUsernamePromptModel: ObservableObject {
    @Published private(set) var mode: UsernamePrompt.Mode?
    @Published var text = ""
    /// A free name is being looked for; the field waits for it.
    @Published private(set) var suggesting = false
    /// The tabs are on screen: a cover asked for while the shell is still sliding in is never shown by iOS.
    @Published private(set) var ready = false
    /// Whether the step is on screen now.
    var shown: Bool { ready && mode != nil }
    let store: FriendsStore
    private let account: String
    private let name: String
    private let preview: Bool
    private let email: () -> String?
    private let request: FriendsStore.Request
    /// The demonstration's profile learns the name here; with the server `AppPersonal` already has it from the reply.
    private let onNamed: (String) -> Void
    private var decided = false
    private var named = 0

    init(personal: AppPersonal, account: String, name: String, preview: Bool, email: @escaping () -> String?, onNamed: @escaping (String) -> Void) {
        let request: FriendsStore.Request = { [weak personal] call in
            guard let personal else { throw CancellationError() }
            return try await personal.friendsRequest(call)
        }
        self.request = request
        store = FriendsStore(preview: preview, scenario: "data", request: request)
        self.account = account; self.name = name; self.preview = preview; self.email = email; self.onNamed = onNamed
        store.onChange = { [weak self] in self?.changed() }
    }
    /// Reads the account's username once per launch; a failed read asks nothing until the next one.
    func start() { guard !decided else { return }; store.setActive(true) }
    /// Called when the tabs appear; the step follows once the shell has settled.
    func appeared() {
        guard !ready else { return }
        Task { [weak self] in try? await Task.sleep(nanoseconds: 600_000_000); self?.ready = true }
    }

    private func changed() {
        objectWillChange.send()
        if store.named != named {
            named = store.named
            if let chosen = store.document?.username, !chosen.isEmpty {
                UsernamePrompt.chosen(account); onNamed(chosen); mode = nil; store.setActive(false)
            }
            return
        }
        guard !decided, let document = store.document else { return }
        decided = true
        let next = UsernamePrompt.mode(username: document.username, required: UsernamePrompt.isRequired(account), dismissed: UsernamePrompt.wasDismissed(account))
        if next == nil {
            if !(document.username ?? "").isEmpty { UsernamePrompt.chosen(account) }
            store.setActive(false); return
        }
        mode = next
        suggest()
    }
    private func suggest() {
        let names = UsernameSuggestion.candidates(name: name, email: email() ?? "")
        guard let first = names.first else { return }
        suggesting = true
        Task { [weak self] in
            let free = await UsernameSuggestion.firstFree(names) { [weak self] candidate in await self?.isFree(candidate) }
            guard let self, self.mode != nil, self.text.isEmpty else { self?.suggesting = false; return }
            self.suggesting = false
            self.text = free ?? first
            // The step may not be on screen yet to see the change: the answer under the field is asked for here.
            self.typed()
        }
    }
    /// What the server says of a name; nil when it could not be asked.
    private func isFree(_ candidate: String) async -> Bool? {
        if preview { return !FriendsDemo.takenNames.contains(candidate) }
        guard let data = try? await request(.checkUsername(candidate)),
              let status = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["status"] as? String else { return nil }
        return status == "available"
    }
    /// «Готово» for a name known to be free, or one the check could not reach: saving checks it again.
    var savable: Bool {
        guard !suggesting, !store.busy, store.usernameCheck.name == FriendsUsername.normalize(text) else { return false }
        return store.usernameCheck.allowsSaving
    }
    func typed() { store.clearNotice(); store.checkUsername(text) }
    func save() { guard savable else { return }; store.rename(text) }
    func later() {
        guard mode == .optional else { return }
        UsernamePrompt.dismiss(account); mode = nil; store.setActive(false)
    }
}

/// The step itself: the sign-up steps' look, one field with «@», the answer about the name under it.
struct AppUsernamePromptView: View {
    @ObservedObject var model: AppUsernamePromptModel
    @FocusState private var focus: AuthFocus?
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var store: FriendsStore { model.store }

    var body: some View {
        // An older account may put it off: «Позже» is the corner ✕, as on «Подтвердите этот iPhone».
        AuthStep(title: Strings.Username.promptTitle, subtitle: Strings.Username.promptSubtitle, busy: store.busy,
                 close: model.mode == .optional ? { model.later() } : nil) {
            field
            VStack(alignment: .leading, spacing: 6) {
                if let status { Text(status.text).foregroundStyle(status.color).accessibilityAddTraits(.updatesFrequently) }
                Text(Strings.Username.promptRule).foregroundStyle(muted)
            }.font(.footnote).padding(.leading, 4)
            if store.notice != Strings.Common.saved { AuthNotice(text: store.notice) }
        } actions: {
            AuthPrimaryButton(title: Strings.Common.done, busy: store.busy, enabled: model.savable) { submit() }
        }
        .onChange(of: model.text) { value in
            let cleaned = String(value.prefix(21))
            if cleaned != value { model.text = cleaned; return }
            model.typed()
        }
        .task { try? await Task.sleep(nanoseconds: 350_000_000); focus = .login }
        .interactiveDismissDisabled()
    }
    private var field: some View {
        HStack(spacing: 2) {
            Text("@").foregroundStyle(muted)
            TextField(model.suggesting ? Strings.Username.checking : Strings.Username.example, text: $model.text)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                .textContentType(.username).submitLabel(.done).onSubmit(submit)
                .focused($focus, equals: .login).accessibilityLabel(Strings.Username.promptField)
            if model.suggesting { ProgressView().tint(muted) }
        }
        .font(.body)
        .padding(.horizontal, 16).frame(minHeight: 56)
        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(uiColor: .pairxAccent).opacity(focus == .login ? 0.9 : 0), lineWidth: 1.5))
        .contentShape(Rectangle()).onTapGesture { focus = .login }
    }
    /// As in the profile's editor: the answer for the name in the field, green when free, red when not.
    private var status: (text: String, color: Color)? {
        guard !model.suggesting, let text = store.usernameCheck.text, store.usernameCheck.name == FriendsUsername.normalize(model.text) else { return nil }
        switch store.usernameCheck {
        case .available: return (text, .green)
        case .taken, .invalid: return (text, .red)
        default: return (text, muted)
        }
    }
    private func submit() { guard model.savable else { return }; focus = nil; model.save() }
}
