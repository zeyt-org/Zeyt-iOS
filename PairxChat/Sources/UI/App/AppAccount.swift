import Combine
import SwiftUI

/// The account section of the profile and its sheets: name, address and password, devices. The shell presents the
/// sheets.
@MainActor final class AccountPresentation: ObservableObject {
    enum Sheet: String, Identifiable {
        case name, email, password, devices
        /// End-to-end encryption (UI/Keys): the recovery code, confirming a new device by its QR or by a code.
        case recovery, approveScan, approveCode
        /// «Одобрить» on a sign-in that types a code: 6 digits for the device signing in (KeysStore.approveSignIn).
        case approveSignIn
        /// «Ключ входа»: the account's passkey (UI/Keys/KeysPasskey.swift).
        case passkey
        /// «Сохраните доступ к переписке» (UI/Keys/KeysKeepAccess.swift), from its row or by itself, and the rare «Код
        /// восстановления ещё у вас?».
        case keepAccess, checkCode
        /// «Устройство украдено»: of `stolen`, or the replacement that is not finished.
        case stolen
        var id: String { rawValue }
    }
    let store: AccountStore
    let sessions: SessionsStore
    /// What waits 7 days (a new key, an email): every device shows it with «Отменить».
    let pending: PendingStore
    /// This device's end-to-end encryption; its rows show only once the server does it (KeysStore `.off`).
    let keys: KeysStore?
    /// «Подтвердить это устройство» brings the step back after «Позже».
    var openConfirm: (() -> Void)?
    private var keysLink: AnyCancellable?
    @Published var sheet: Sheet?
    private(set) var stolen: AccountSession?
    /// Called after every change of the store, once its state is final (for the profile row's value).
    var onUpdate: (() -> Void)?
    init(store: AccountStore, sessions: SessionsStore, pending: PendingStore, keys: KeysStore? = nil, preview: Bool = false) {
        self.store = store; self.sessions = sessions; self.pending = pending; self.keys = keys
        store.onChange = { [weak self] in self?.objectWillChange.send(); self?.onUpdate?() }
        sessions.onChange = { [weak self] in self?.objectWillChange.send() }
        pending.onChange = { [weak self] in self?.objectWillChange.send() }
        if !preview { sessions.confirmOwner = { await OwnerCheck.confirm($0) } }
        keysLink = keys?.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
    var summary: String? {
        store.info?.email != nil ? Strings.Auth.email : nil
    }
    func open(_ sheet: Sheet, stolen session: AccountSession? = nil) {
        store.clearNotice()
        sessions.clearMessages()
        stolen = session
        self.sheet = sheet
    }
}

/// The "Аккаунт" page inside the profile.
struct AppAccountPage: View {
    @ObservedObject var model: AccountPresentation
    private var muted: Color { Color(uiColor: .pairxMuted) }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !model.pending.actions.isEmpty { AppPendingGroup(model: model) }
            if let info = model.store.info {
                ProfileGroup(Strings.Tabs.profile, footer: Strings.Settings.nameNote) {
                    ProfileRow(icon: "person", tint: Color(uiColor: .pairxAccent), title: Strings.Auth.namePlaceholder, value: info.name, plain: true) { model.open(.name) }
                }
                ProfileGroup(Strings.Settings.signIn, footer: info.email == nil ? Strings.Account.addEmailNote : "") {
                    ProfileRow(icon: "envelope", tint: Color(uiColor: .pairxAccent), title: Strings.Auth.email, value: info.email ?? Strings.Group.add, plain: true) { model.open(.email) }
                    if info.hasPassword {
                        ProfileDivider()
                        ProfileRow(icon: "key", tint: Color(uiColor: .pairxAccent), title: Strings.Auth.password, value: Strings.Chat.edit, plain: true) { model.open(.password) }
                    }
                    ProfileDivider()
                    ProfileRow(icon: "iphone", tint: Color(uiColor: .pairxAccent), title: Strings.Account.devices, plain: true) { model.open(.devices) }
                }
                if let keys = model.keys { KeysAccountGroup(keys: keys, model: model) }
            } else if model.store.loading {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
            } else {
                VStack(spacing: 12) {
                    Text(model.store.error ?? Strings.Account.unavailable).dashboardNote().multilineTextAlignment(.center)
                    Button(Strings.Common.retry) { model.store.load() }.dashboardGlass()
                }.frame(maxWidth: .infinity).padding(.vertical, 24)
            }
            if let notice = model.store.notice, model.sheet == nil { Text(notice).dashboardNote().accessibilityAddTraits(.updatesFrequently) }
        }
        .onAppear { if model.store.info == nil { model.store.load() }; model.pending.load() }
    }
}

/// «Ожидающие изменения»: what takes effect in 7 days, with «Отменить».
struct AppPendingGroup: View {
    @ObservedObject var model: AccountPresentation
    @State private var asking: PendingAction?
    var body: some View {
        ProfileGroup(Strings.Pending.title, footer: model.pending.notice ?? Strings.Pending.note) {
            ForEach(Array(model.pending.actions.enumerated()), id: \.element.id) { index, action in
                if index > 0 { ProfileDivider() }
                HStack(spacing: 14) {
                    PairxGlyph.image(action.kind == .email ? "envelope.badge" : "key.horizontal", size: 19, weight: .regular)
                        .foregroundStyle(Color.orange).frame(width: 30, height: 30).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title).font(.body).foregroundStyle(Color(uiColor: .pairxText)).lineLimit(2)
                        Text(Strings.Pending.until(action.untilText)).font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted))
                    }
                    Spacer(minLength: 8)
                    if model.pending.busy == action.id || (model.keys?.busy == true && model.keys?.keyWait?.id == action.id) {
                        ProgressView()
                    } else {
                        Button(Strings.Pending.cancel) { asking = action }.font(.subheadline.weight(.semibold)).foregroundStyle(Color.red)
                    }
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
        }
        .alert(Strings.Pending.cancelQuestion, isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { action in
            Button(Strings.Pending.cancel, role: .destructive) { Task { await cancel(action) } }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: { action in Text(action.title) }
    }
    private func cancel(_ action: PendingAction) async {
        // The key this phone made for its own wait goes with it.
        if let keys = model.keys, keys.keyWait?.id == action.id {
            _ = await keys.cancelKeyWait()
            model.pending.load()
        } else {
            _ = await model.pending.cancel(action.id)
        }
    }
}

/// The account sheets. Name, address and password are steps in the style of the sign-in screens; the devices
/// are a list, as in the system settings.
struct AppAccountSheet: View {
    @ObservedObject var model: AccountPresentation
    let sheet: AccountPresentation.Sheet
    @Environment(\.dismiss) private var dismiss
    @State private var first = ""
    @State private var second = ""
    @State private var code = ""
    @State private var sentAt = Date()
    @State private var askWait = false
    @FocusState private var focus: AuthFocus?
    private var store: AccountStore { model.store }
    private var info: AccountInfo? { store.info }
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        Group {
            switch sheet {
            case .devices: devices
            case .recovery: if let keys = model.keys { KeysRecoverySheet(keys: keys, close: close) }
            case .passkey: if let keys = model.keys { KeysPasskeySheet(keys: keys, close: close) }
            case .keepAccess: if let keys = model.keys { KeysKeepAccessSheet(keys: keys, close: close) }
            case .checkCode: if let keys = model.keys { KeysRecoverySheet(keys: keys, start: .reminder, close: close) }
            case .approveScan: if let keys = model.keys { KeysApproveSheet(keys: keys, start: .scan, close: close) }
            case .approveCode: if let keys = model.keys { KeysApproveSheet(keys: keys, start: .code, close: close) }
            case .approveSignIn: if let keys = model.keys { KeysApproveSheet(keys: keys, start: .signIn, close: close) }
            case .stolen: if let keys = model.keys { KeysStolenSheet(keys: keys, model: model, session: model.stolen, close: close) }
            case .name: nameStep
            case .password: passwordStep
            case .email:
                if let pending = store.emailCode {
                    if pending.askingOld { oldEmailCodeStep(pending) } else { emailCodeStep(pending) }
                } else { emailStep }
            }
        }
        .holdsSheet(store.busy || model.sessions.busy)
        .onAppear { if sheet == .name { first = info?.name ?? "" } }
    }

    // MARK: Steps
    private var nameStep: some View {
        AuthStep(title: Strings.Auth.namePlaceholder, subtitle: Strings.Account.nameShown, back: close, closes: true, busy: store.busy) {
            AuthField(placeholder: Strings.Auth.namePlaceholder, text: $first, focus: $focus, id: .name, content: .name, submit: .done) { submit() }
            AuthNotice(text: store.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.save, busy: store.busy, enabled: !first.trimmingCharacters(in: .whitespaces).isEmpty) { submit() }
        }.onAppear { focus = .name }
    }
    private var passwordStep: some View {
        AuthStep(title: Strings.Auth.newPassword, subtitle: Strings.Account.passwordRuleDevices, back: close, closes: true, busy: store.busy) {
            AuthField(placeholder: Strings.Account.currentPassword, text: $first, focus: $focus, id: .password, kind: .password, content: .password) { focus = .newPassword }
            AuthField(placeholder: Strings.Auth.newPassword, text: $second, focus: $focus, id: .newPassword, kind: .password, content: .newPassword, submit: .done) { submit() }
            AuthNotice(text: store.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.save, busy: store.busy, enabled: !first.isEmpty && second.count >= 8) { submit() }
        }.onAppear { focus = .password }
    }
    private var emailStep: some View {
        let hasPassword = info?.hasPassword == true
        return AuthStep(title: info?.email == nil ? Strings.Auth.credentialsTitle : Strings.Account.newEmail,
                        subtitle: hasPassword ? Strings.Account.newEmailNote
                                              : Strings.Account.emailPasswordNote,
                        back: close, closes: true, busy: store.busy) {
            AuthField(placeholder: Strings.Auth.email, text: $first, focus: $focus, id: .email, kind: .email, content: .username) { focus = .password }
            AuthField(placeholder: hasPassword ? Strings.Account.currentPassword : Strings.Auth.password, text: $second, focus: $focus, id: .password, kind: .password,
                      content: hasPassword ? .password : .newPassword, submit: .go) { submit() }
            if !hasPassword { Text(Strings.Auth.passwordRule).font(.footnote).foregroundStyle(muted).padding(.leading, 4) }
            AuthNotice(text: store.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.getCode, busy: store.busy, enabled: AuthEmail.looksValid(first) && (hasPassword ? !second.isEmpty : second.count >= 8)) { submit() }
        }.onAppear { focus = .email }
    }
    private func emailCodeStep(_ pending: AccountStore.Pending) -> some View {
        AuthStep(title: Strings.Auth.codeTitle, subtitle: Strings.Auth.codeSent(pending.detail),
                 back: { code = ""; store.cancelEmail() }, busy: store.busy) {
            AuthCodeBoxes(code: $code, focus: $focus)
            AuthNotice(text: store.notice ?? "")
            AuthResend(sentAt: sentAt, busy: store.busy) {
                let (a, b) = (first, second)
                Task { if await store.setEmail(a, password: b) == .code { sentAt = Date(); code = "" } }
            }.padding(.top, 4)
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.codeConfirm, busy: store.busy, enabled: code.count == 6) { submit() }
        }
        .onAppear { sentAt = Date() }
        .task { try? await Task.sleep(nanoseconds: 350_000_000); focus = .code }
        .onChange(of: code) { value in if value.count == 6, !store.busy { submit() } }
    }
    /// Decision 13.4: the second code, from the address the account has now. Without it the change waits 7 days.
    private func oldEmailCodeStep(_ pending: AccountStore.Pending) -> some View {
        AuthStep(title: Strings.Account.oldEmailCodeTitle, subtitle: Strings.Account.oldEmailCodeSent(pending.oldDetail ?? ""),
                 back: { code = ""; store.retypeNewCode() }, busy: store.busy) {
            AuthCodeBoxes(code: $code, focus: $focus)
            AuthNotice(text: store.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.codeConfirm, busy: store.busy, enabled: code.count == 6) { submit() }
            AuthSecondaryButton(title: Strings.Account.noOldEmail) { askWait = true }.disabled(store.busy)
        }
        .task { try? await Task.sleep(nanoseconds: 350_000_000); focus = .code }
        .onChange(of: code) { value in if value.count == 6, !store.busy { submit() } }
        .alert(Strings.Account.noOldEmailQuestion, isPresented: $askWait) {
            Button(Strings.Account.changeIn7Days) {
                Task { if await store.confirmEmailWithoutOld() == .waiting { model.pending.load(); model.sheet = nil } }
            }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: { Text(Strings.Account.noOldEmailNote) }
    }
    // MARK: Devices
    private var devices: some View { AppSessionsView(model: model, close: close) }

    private func submit() {
        guard !store.busy else { return }
        let (a, b, c) = (first, second, code)
        Task {
            let step: AccountStore.Step
            switch sheet {
            case .name: step = await store.rename(a)
            case .email: step = store.emailCode != nil ? await store.confirmEmail(c) : await store.setEmail(a, password: b)
            case .password: step = await store.changePassword(current: a, new: b)
            case .devices, .recovery, .passkey, .keepAccess, .checkCode, .approveScan, .approveCode, .approveSignIn, .stolen: return
            }
            switch step {
            case .done: model.sheet = nil
            case .waiting: model.pending.load(); model.sheet = nil
            case .code: code = ""; focus = .code
            case .failed: if store.emailCode != nil { code = "" }
            }
        }
    }
    private func close() {
        if sheet == .email { store.cancelEmail() }
        dismiss()
    }
}
